//
//  WatchBackgroundRefreshCoordinator.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

/// Cached departure summary written to the shared App Group `UserDefaults`
/// during watch background refresh for zero-network reads by complications.
public struct WatchCachedArrivalSummary: Codable, Equatable, Sendable {
    public let bookmarkID: UUID
    public let stopID: StopID
    public let routeShortName: String?
    public let tripHeadsign: String?
    public let departureDate: Date
    public let isRealTime: Bool

    public init(
        bookmarkID: UUID,
        stopID: StopID,
        routeShortName: String?,
        tripHeadsign: String?,
        departureDate: Date,
        isRealTime: Bool
    ) {
        self.bookmarkID = bookmarkID
        self.stopID = stopID
        self.routeShortName = routeShortName
        self.tripHeadsign = tripHeadsign
        self.departureDate = departureDate
        self.isRealTime = isRealTime
    }
}

/// Persisted snapshot of top-favorite departures fetched during watch background refresh.
public struct WatchBackgroundArrivalsSnapshot: Codable, Equatable, Sendable {
    public static let userDefaultsKey = "watch_background_arrivals_snapshot"

    public let regionIdentifier: Int
    public let updatedAt: Date
    public let departures: [WatchCachedArrivalSummary]

    public init(
        regionIdentifier: Int,
        updatedAt: Date,
        departures: [WatchCachedArrivalSummary]
    ) {
        self.regionIdentifier = regionIdentifier
        self.updatedAt = updatedAt
        self.departures = departures
    }

    public static func load(from userDefaults: UserDefaults) -> WatchBackgroundArrivalsSnapshot? {
        guard let data = userDefaults.data(forKey: userDefaultsKey) else { return nil }
        return try? PropertyListDecoder().decode(WatchBackgroundArrivalsSnapshot.self, from: data)
    }

    @discardableResult
    public func save(to userDefaults: UserDefaults) -> Bool {
        do {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(self)
            userDefaults.set(data, forKey: Self.userDefaultsKey)
            return true
        } catch {
            Logger.error("WatchBackgroundRefreshCoordinator: Failed to encode snapshot: \(error.localizedDescription)")
            return false
        }
    }
}

/// Coordinates watchOS `.backgroundTask(.appRefresh)` execution and scheduling within
/// watchOS's strict background runtime budget.
///
/// Pre-fetches top favorite bookmarks' arrivals under an early-termination 7.5-second
/// cap (inside the 8-second watchOS ceiling) using `withTaskCancellationHandler`, persists
/// partial or completed results into the shared App Group store, and schedules the next
/// refresh window cleanly.
public final class WatchBackgroundRefreshCoordinator: Sendable {
    public enum RefreshStatus: Equatable, Sendable {
        case completed
        case timedOutEarly
        case cancelled
        case skippedMissingRegionOrService
        case skippedNoBookmarks
    }

    public struct RefreshOutcome: Equatable, Sendable {
        public let status: RefreshStatus
        public let cachedBookmarkCount: Int
        public let scheduledNextRefreshDate: Date?

        public init(status: RefreshStatus, cachedBookmarkCount: Int, scheduledNextRefreshDate: Date?) {
            self.status = status
            self.cachedBookmarkCount = cachedBookmarkCount
            self.scheduledNextRefreshDate = scheduledNextRefreshDate
        }
    }

    public typealias FetchDepartures = @Sendable (
        _ bookmarks: [WatchBookmark],
        _ apiService: RESTAPIService,
        _ onUpdate: @escaping @Sendable ([UUID: WatchBookmarkDeparture]) -> Void
    ) async -> Void

    public typealias ScheduleRefresh = @Sendable (_ preferredDate: Date, _ taskIdentifier: String) -> Void

    /// Default background task identifier suffix for watchOS app refresh.
    public static let taskIdentifierSuffix = "watch.appRefresh"

    /// Hard watchOS runtime ceiling enforced by the coordinator.
    public static let hardRuntimeBudget: Duration = .seconds(8)

    /// Early termination budget leaving margin for persistence and completion before 8s.
    public static let earlyTerminationBudget: Duration = .milliseconds(7500)

    /// Default cadence between background refresh attempts (15 minutes).
    public static let defaultRefreshInterval: TimeInterval = 15 * 60

    /// Maximum number of top bookmarks pre-fetched per background wakeup.
    public static let defaultMaxPrefetchBookmarks = 4

    /// Builds a bundle-scoped `.appRefresh` identifier matching Info.plist/SwiftUI scene registration.
    public static func taskIdentifier(for bundle: Bundle = .main) -> String {
        let bundleID = bundle.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bundleID.isEmpty {
            return "\(bundleID).\(taskIdentifierSuffix)"
        }
        return "org.onebusaway.\(taskIdentifierSuffix)"
    }

    /// Selects up to `maxCount` regional bookmarks, prioritizing favorites first.
    public static func targetBookmarks(
        from bookmarks: [WatchBookmark],
        regionIdentifier: Int,
        maxCount: Int = defaultMaxPrefetchBookmarks
    ) -> [WatchBookmark] {
        guard maxCount > 0 else { return [] }
        let regional = bookmarks.filter { Int($0.regionIdentifier) == regionIdentifier }
        let favorites = regional.filter(\.isFavorite)
        let others = regional.filter { !$0.isFavorite }
        return Array((favorites + others).prefix(maxCount))
    }

    /// Background task identifier passed when scheduling `.appRefresh` tasks.
    public let taskIdentifier: String

    // `UserDefaults` is documented thread-safe by Apple.
    nonisolated(unsafe) private let userDefaults: UserDefaults
    private let clock: any Clock<Duration>
    private let now: @Sendable () -> Date
    private let budgetDuration: Duration
    private let refreshInterval: TimeInterval
    private let maxPrefetchBookmarks: Int
    private let fetchDepartures: FetchDepartures
    private let scheduleRefresh: ScheduleRefresh

    public convenience init(
        userDefaults: UserDefaults,
        savedArrivals: SavedArrivalsStore? = nil,
        taskIdentifier: String = WatchBackgroundRefreshCoordinator.taskIdentifier(for: .main),
        refreshInterval: TimeInterval = defaultRefreshInterval,
        maxPrefetchBookmarks: Int = defaultMaxPrefetchBookmarks,
        scheduleRefresh: @escaping ScheduleRefresh
    ) {
        let loader = BookmarkArrivalsLoader(
            savedArrivals: savedArrivals,
            agencyTimeZoneProvider: .shared
        )
        self.init(
            userDefaults: userDefaults,
            clock: ContinuousClock(),
            now: Date.init,
            taskIdentifier: taskIdentifier,
            budgetDuration: Self.earlyTerminationBudget,
            refreshInterval: refreshInterval,
            maxPrefetchBookmarks: maxPrefetchBookmarks,
            fetchDepartures: { bookmarks, apiService, onUpdate in
                let requests = bookmarks.map { ($0.id, BookmarkArrivalsRequest(watchBookmark: $0)) }
                for await (stopID, result) in loader.arrivals(for: requests.map(\.1), using: apiService) {
                    var stopDepartures = [UUID: WatchBookmarkDeparture]()
                    let current = Date()
                    for (bookmarkID, request) in requests where request.stopID == stopID {
                        if let departure = BookmarkArrivalsLoader.departure(for: request, result: result, now: current) {
                            stopDepartures[bookmarkID] = departure
                        }
                    }
                    if !stopDepartures.isEmpty {
                        onUpdate(stopDepartures)
                    }
                }
            },
            scheduleRefresh: scheduleRefresh
        )
    }

    init(
        userDefaults: UserDefaults,
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping @Sendable () -> Date = Date.init,
        taskIdentifier: String = WatchBackgroundRefreshCoordinator.taskIdentifier(for: .main),
        budgetDuration: Duration = earlyTerminationBudget,
        refreshInterval: TimeInterval = defaultRefreshInterval,
        maxPrefetchBookmarks: Int = defaultMaxPrefetchBookmarks,
        fetchDepartures: @escaping FetchDepartures,
        scheduleRefresh: @escaping ScheduleRefresh
    ) {
        self.userDefaults = userDefaults
        self.clock = clock
        self.now = now
        self.taskIdentifier = taskIdentifier
        self.budgetDuration = min(budgetDuration, Self.hardRuntimeBudget)
        self.refreshInterval = max(60, refreshInterval)
        self.maxPrefetchBookmarks = maxPrefetchBookmarks
        self.fetchDepartures = fetchDepartures
        self.scheduleRefresh = scheduleRefresh
    }

    /// Requests the next watchOS background refresh window relative to `now()`.
    @discardableResult
    public func scheduleNextRefresh(preferredDate: Date? = nil) -> Date {
        let nextDate = preferredDate ?? now().addingTimeInterval(refreshInterval)
        scheduleRefresh(nextDate, taskIdentifier)
        return nextDate
    }

    /// Executes one bounded background refresh pass for `bookmarks` in `region`.
    @discardableResult
    public func performRefresh(
        bookmarks: [WatchBookmark],
        region: Region?,
        apiService: RESTAPIService?
    ) async -> RefreshOutcome {
        guard let region, let apiService else {
            let next = scheduleNextRefresh()
            return RefreshOutcome(
                status: .skippedMissingRegionOrService,
                cachedBookmarkCount: 0,
                scheduledNextRefreshDate: next
            )
        }

        let targets = Self.targetBookmarks(
            from: bookmarks,
            regionIdentifier: region.regionIdentifier,
            maxCount: maxPrefetchBookmarks
        )
        guard !targets.isEmpty else {
            let next = scheduleNextRefresh()
            return RefreshOutcome(
                status: .skippedNoBookmarks,
                cachedBookmarkCount: 0,
                scheduledNextRefreshDate: next
            )
        }

        let latestDepartures = Mutex<[UUID: WatchBookmarkDeparture]>([:])
        let fetchDepartures = self.fetchDepartures
        let clock = self.clock
        let effectiveBudget = self.budgetDuration

        enum BudgetRaceOutcome: Sendable {
            case fetched
            case budgetExpired
        }

        let fetchFinished = AsyncStream<Void>.makeStream()
        let fetchTask = Task<Void, Never> {
            defer { fetchFinished.continuation.finish() }
            await fetchDepartures(targets, apiService) { updated in
                latestDepartures.withLock { store in
                    for (id, departure) in updated {
                        store[id] = departure
                    }
                }
            }
        }

        // The group waits for a cancellation-aware signal. Awaiting the fetch
        // task directly would hold the group open until the loader returned.
        let raceOutcome: BudgetRaceOutcome = await withTaskCancellationHandler {
            await withTaskGroup(of: BudgetRaceOutcome.self) { group in
                group.addTask {
                    var finished = fetchFinished.stream.makeAsyncIterator()
                    _ = await finished.next()
                    return .fetched
                }
                group.addTask {
                    do {
                        try await clock.sleep(for: effectiveBudget)
                        return .budgetExpired
                    } catch {
                        return .fetched
                    }
                }
                let first = await group.next() ?? .fetched
                group.cancelAll()
                return first
            }
        } onCancel: {
            fetchTask.cancel()
        }
        fetchTask.cancel()

        let cachedCount = persistSnapshot(
            departures: latestDepartures.withLock { $0 },
            bookmarks: targets,
            regionIdentifier: region.regionIdentifier
        )

        let nextDate = scheduleNextRefresh()
        let status: RefreshStatus
        if Task.isCancelled {
            status = .cancelled
        } else if raceOutcome == .budgetExpired {
            status = .timedOutEarly
        } else {
            status = .completed
        }

        return RefreshOutcome(
            status: status,
            cachedBookmarkCount: cachedCount,
            scheduledNextRefreshDate: nextDate
        )
    }

    private func persistSnapshot(
        departures: [UUID: WatchBookmarkDeparture],
        bookmarks: [WatchBookmark],
        regionIdentifier: Int
    ) -> Int {
        guard !departures.isEmpty else { return 0 }

        var summaries: [WatchCachedArrivalSummary] = []
        for bookmark in bookmarks {
            guard let departure = departures[bookmark.id],
                  let departureDate = departure.date else {
                continue
            }
            summaries.append(
                WatchCachedArrivalSummary(
                    bookmarkID: bookmark.id,
                    stopID: bookmark.stopID,
                    routeShortName: departure.arrival?.routeShortName ?? bookmark.routeShortName,
                    tripHeadsign: departure.arrival?.tripHeadsign
                        ?? departure.scheduledDeparture?.tripHeadsign
                        ?? bookmark.tripHeadsign,
                    departureDate: departureDate,
                    isRealTime: (departure.arrival?.predicted ?? false) && departure.savedAt == nil
                )
            )
        }

        guard !summaries.isEmpty else { return 0 }
        let snapshot = WatchBackgroundArrivalsSnapshot(
            regionIdentifier: regionIdentifier,
            updatedAt: now(),
            departures: summaries
        )
        return snapshot.save(to: userDefaults) ? summaries.count : 0
    }
}
