//
//  WatchBookmarksModel.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation

public struct WatchBookmarkArrival: Identifiable, Equatable, Sendable {
    public let bookmark: WatchBookmark
    public let nextArrival: ArrivalDeparture?

    /// Offline, once the saved departures have left: the next one in the
    /// stop's saved timetable.
    public let nextScheduledDeparture: ScheduledDeparture?

    /// When the departure shown was saved, while the watch can't reach the
    /// server; `nil` while it's live.
    public let savedAt: Date?

    public var id: UUID { bookmark.id }

    fileprivate func upcomingDepartureDate(at now: Date) -> Date? {
        guard let departure = nextArrival?.arrivalDepartureDate ?? nextScheduledDeparture?.date,
              departure >= now else { return nil }
        return departure
    }

    public init(
        bookmark: WatchBookmark,
        nextArrival: ArrivalDeparture? = nil,
        nextScheduledDeparture: ScheduledDeparture? = nil,
        savedAt: Date? = nil
    ) {
        self.bookmark = bookmark
        self.nextArrival = nextArrival
        self.nextScheduledDeparture = nextScheduledDeparture
        self.savedAt = savedAt
    }
}

public struct WatchBookmarkSection: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let bookmarks: [WatchBookmarkArrival]

    public init(id: UUID, title: String, bookmarks: [WatchBookmarkArrival]) {
        self.id = id
        self.title = title
        self.bookmarks = bookmarks
    }

    /// Ranks upcoming live and saved departures within this group. The original bookmark order
    /// breaks ties and stays intact for rows without an upcoming time.
    public func orderedByDeparture(at now: Date) -> WatchBookmarkSection {
        let ordered = bookmarks.sorted { lhs, rhs in
            guard let left = lhs.upcomingDepartureDate(at: now) else { return false }
            return rhs.upcomingDepartureDate(at: now).map { left < $0 } ?? true
        }
        return WatchBookmarkSection(id: id, title: title, bookmarks: ordered)
    }
}

/// Drives the Bookmarks tab on Apple Watch: loads upcoming departures for synced bookmarks,
/// falling back to `SavedArrivalsStore` and saved stop timetables when offline.
@MainActor
@Observable
public final class WatchBookmarksModel {
    public enum Phase: Equatable {
        case loading
        case empty
        case loaded([WatchBookmarkSection], stale: Bool)
        case offline
        case failed(String)
        case noRegion

        public static func loaded(_ sections: [WatchBookmarkSection]) -> Phase {
            .loaded(sections, stale: false)
        }
    }

    public typealias BookmarksProvider = @MainActor () -> [WatchBookmark]
    public typealias GroupsProvider = @MainActor () -> [WatchBookmarkGroup]
    public typealias RegionProvider = @MainActor () -> Region?
    public typealias APIServiceProvider = @MainActor () -> RESTAPIService?

    public private(set) var phase: Phase
    public private(set) var lastUpdatedAt: Date?
    public private(set) var lastRefreshOutcome: WatchRefreshOutcome?

    @ObservationIgnored private let bookmarksProvider: BookmarksProvider
    @ObservationIgnored private let groupsProvider: GroupsProvider
    @ObservationIgnored private let regionProvider: RegionProvider
    @ObservationIgnored private let apiServiceProvider: APIServiceProvider
    @ObservationIgnored private let loader: BookmarkArrivalsLoader
    @ObservationIgnored private let clock: any Clock<Duration> & Sendable
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var offlineTracker = WatchBookmarkOfflineStateTracker()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var autoRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshSequence: UInt64 = 0

    public init(
        bookmarksProvider: @escaping BookmarksProvider,
        groupsProvider: @escaping GroupsProvider,
        regionProvider: @escaping RegionProvider,
        apiServiceProvider: @escaping APIServiceProvider,
        loader: BookmarkArrivalsLoader = .watchDefault,
        clock: any Clock<Duration> & Sendable = ContinuousClock(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.bookmarksProvider = bookmarksProvider
        self.groupsProvider = groupsProvider
        self.regionProvider = regionProvider
        self.apiServiceProvider = apiServiceProvider
        self.loader = loader
        self.clock = clock
        self.now = now
        self.phase = .loading
    }

    public init(phase: Phase) {
        self.bookmarksProvider = { [] }
        self.groupsProvider = { [] }
        self.regionProvider = { nil }
        self.apiServiceProvider = { nil }
        self.loader = BookmarkArrivalsLoader()
        self.clock = ContinuousClock()
        self.now = { Date() }
        self.phase = phase
    }

    deinit {
        refreshTask?.cancel()
        autoRefreshTask?.cancel()
    }

    public func cancel() {
        refreshTask?.cancel()
        autoRefreshTask?.cancel()
    }

    /// Triggers a user-initiated reload from the offline or stale banner.
    public func retry() {
        switch phase {
        case .offline, .failed, .noRegion, .empty:
            phase = .loading
        case .loading, .loaded:
            break
        }
        refresh()
    }

    public func refresh() {
        refreshTask?.cancel()
        autoRefreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.loadBookmarks()
        }
    }

    /// Starts a bookmark reload and awaits its completion so `.refreshable`
    /// keeps the indicator visible until sections update.
    public func refreshAndWait() async {
        refresh()
        await refreshTask?.value
    }

    private func loadBookmarks() async {
        let allBookmarks = bookmarksProvider()
        guard !allBookmarks.isEmpty else {
            offlineTracker.reset()
            self.phase = .empty
            recordRefreshOutcome(succeeded: true)
            return
        }

        guard let apiService = apiServiceProvider(),
              let region = regionProvider() else {
            offlineTracker.reset()
            self.phase = .noRegion
            recordRefreshOutcome(succeeded: false)
            return
        }

        let bookmarks = allBookmarks.filter { Int($0.regionIdentifier) == region.regionIdentifier }
        guard !bookmarks.isEmpty else {
            offlineTracker.reset()
            self.phase = .empty
            recordRefreshOutcome(succeeded: true)
            return
        }

        offlineTracker.setRegion(region.regionIdentifier)

        if case .loaded = self.phase {
            // Keep existing sections visible during refresh to avoid a spinner flash.
        } else {
            self.phase = .loading
        }

        let groups = groupsProvider()
        var latestEvaluation: WatchBookmarkOfflineStateTracker.Evaluation?
        for await batch in loader.nextDepartureBatchByWatchBookmark(for: bookmarks, using: apiService, now: now()) {
            guard !Task.isCancelled else { return }
            let currentNow = now()
            let evaluation = offlineTracker.evaluate(batch: batch, now: currentNow)
            latestEvaluation = evaluation
            switch evaluation.status {
            case .offline:
                // Stop background polling while offline so the watch waits for an
                // explicit Retry tap or next app activation rather than burning battery.
                self.autoRefreshTask?.cancel()
                self.lastUpdatedAt = nil
                self.phase = .offline
            case .failed:
                // Stop automatic retries on terminal server/non-connectivity errors until
                // the user taps Retry or the view refreshes on next activation.
                self.autoRefreshTask?.cancel()
                self.lastUpdatedAt = nil
                self.phase = .failed(batch.firstFailureMessage ?? Strings.error)
            case .loaded(let stale, let updatedAt):
                self.lastUpdatedAt = updatedAt
                self.publishSections(
                    bookmarks: bookmarks,
                    groups: groups,
                    departures: evaluation.departures,
                    stale: stale,
                    now: currentNow
                )
            }
        }
        guard !Task.isCancelled else { return }
        switch latestEvaluation?.status {
        case .loaded(let stale, _) where !stale:
            let departures = latestEvaluation?.departures ?? [:]
            let allLive = bookmarks.allSatisfy { bookmark in
                guard let departure = departures[bookmark.id] else { return false }
                return departure.savedAt == nil
            }
            recordRefreshOutcome(succeeded: allLive)
        case .loaded, .offline, .failed, .none:
            recordRefreshOutcome(succeeded: false)
        }
    }

    private func recordRefreshOutcome(succeeded: Bool) {
        refreshSequence &+= 1
        lastRefreshOutcome = WatchRefreshOutcome(id: refreshSequence, succeeded: succeeded)
    }

    /// Rebuilds the tab's sections from the departures and schedules the next
    /// refresh from them. Runs once every stop has reported, while the day's
    /// timetables may still be downloading.
    private func publishSections(
        bookmarks: [WatchBookmark],
        groups: [WatchBookmarkGroup],
        departures: [UUID: WatchBookmarkDeparture],
        stale: Bool,
        now currentNow: Date
    ) {
        var sections: [WatchBookmarkSection] = []

        for group in groups {
            let groupBookmarks = bookmarks.filter { $0.groupID == group.id }
            guard !groupBookmarks.isEmpty else { continue }
            let bookmarkArrivals = Self.bookmarkArrivals(for: groupBookmarks, departures: departures)
            sections.append(WatchBookmarkSection(id: group.id, title: group.name, bookmarks: bookmarkArrivals))
        }

        let ungrouped = bookmarks.filter { $0.groupID == nil }
        if !ungrouped.isEmpty {
            let bookmarkArrivals = Self.bookmarkArrivals(for: ungrouped, departures: departures)
            let title = sections.isEmpty ? "" : OBALoc("bookmarks.title", value: "Bookmarks", comment: "Section title for ungrouped bookmarks")
            let sectionID = UUID(uuidString: "00000000-0000-0000-0000-000000000000") ?? UUID()
            sections.append(WatchBookmarkSection(id: sectionID, title: title, bookmarks: bookmarkArrivals))
        }

        self.phase = sections.isEmpty ? .empty : .loaded(sections, stale: stale)
        let upcomingDepartureDates = sections.flatMap(\.bookmarks).compactMap { $0.nextArrival?.arrivalDepartureDate ?? $0.nextScheduledDeparture?.date }
        let nextRefreshDate = upcomingDepartureDates.min() ?? (sections.isEmpty ? nil : currentNow.addingTimeInterval(60.0))
        scheduleAutoRefresh(at: nextRefreshDate, from: currentNow)
    }

    /// Pairs each bookmark with its next upcoming departure.
    private static func bookmarkArrivals(for bookmarks: [WatchBookmark], departures: [UUID: WatchBookmarkDeparture]) -> [WatchBookmarkArrival] {
        bookmarks.map { bookmark in
            let departure = departures[bookmark.id]
            return WatchBookmarkArrival(
                bookmark: bookmark,
                nextArrival: departure?.arrival,
                nextScheduledDeparture: departure?.scheduledDeparture,
                savedAt: departure?.savedAt
            )
        }
    }

    private func scheduleAutoRefresh(at earliestDate: Date?, from currentNow: Date) {
        autoRefreshTask?.cancel()
        guard let earliestDate else { return }
        let delay = max(1.0, earliestDate.timeIntervalSince(currentNow) + 1.0)
        autoRefreshTask = Task { @MainActor [weak self, clock] in
            try? await clock.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
}
