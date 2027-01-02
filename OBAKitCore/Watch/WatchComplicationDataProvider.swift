//
//  WatchComplicationDataProvider.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

/// Resolved state for a single timeline entry shown by watchOS complications.
public struct WatchComplicationTimelineItem: Equatable, Sendable {
    public let date: Date
    public let regionName: String?
    public let bookmark: WatchBookmark?
    public let departure: WatchBookmarkDeparture?

    public init(
        date: Date,
        regionName: String?,
        bookmark: WatchBookmark?,
        departure: WatchBookmarkDeparture?
    ) {
        self.date = date
        self.regionName = regionName
        self.bookmark = bookmark
        self.departure = departure
    }

    public var nextDepartureDate: Date? {
        departure?.date
    }

    public var routeShortName: String? {
        let candidate = departure?.arrival?.routeShortName
            ?? departure?.scheduledDeparture?.route?.shortName
            ?? bookmark?.routeShortName
        guard let candidate, !candidate.isEmpty else { return nil }
        return candidate
    }

    public var tripHeadsign: String? {
        let liveHeadsign = departure?.arrival?.tripHeadsign
        if let liveHeadsign, !liveHeadsign.isEmpty {
            return liveHeadsign
        }
        let scheduledHeadsign = departure?.scheduledDeparture?.tripHeadsign
        if let scheduledHeadsign, !scheduledHeadsign.isEmpty {
            return scheduledHeadsign
        }
        if let bookmarkHeadsign = bookmark?.tripHeadsign, !bookmarkHeadsign.isEmpty {
            return bookmarkHeadsign
        }
        return bookmark?.stopName ?? bookmark?.name
    }

    public var displayTitle: String? {
        bookmark?.name ?? bookmark?.stopName
    }

    public var isRealTime: Bool {
        (departure?.arrival?.predicted ?? false) && departure?.savedAt == nil
    }

    public var isSavedFallback: Bool {
        departure?.savedAt != nil
    }

    /// Non-negative whole minutes remaining from `referenceDate` until the departure.
    public func minutesUntilDeparture(from referenceDate: Date? = nil) -> Int? {
        guard let nextDepartureDate else { return nil }
        let anchor = referenceDate ?? date
        return max(0, Int(floor(nextDepartureDate.timeIntervalSince(anchor) / 60)))
    }
}

/// Timeline output produced for `OBAWatchWidget` without instantiating `CoreApplication`.
public struct WatchComplicationSnapshot: Equatable, Sendable {
    public let region: Region?
    public let bookmark: WatchBookmark?
    public let reloadDate: Date
    public let entries: [WatchComplicationTimelineItem]

    public init(
        region: Region?,
        bookmark: WatchBookmark?,
        reloadDate: Date,
        entries: [WatchComplicationTimelineItem]
    ) {
        self.region = region
        self.bookmark = bookmark
        self.reloadDate = reloadDate
        self.entries = entries
    }

    public static func empty(at date: Date = Date()) -> WatchComplicationSnapshot {
        WatchComplicationSnapshot(
            region: nil,
            bookmark: nil,
            reloadDate: date.addingTimeInterval(WidgetTimelinePlanner.reloadIntervalWithoutDepartures),
            entries: [WatchComplicationTimelineItem(date: date, regionName: nil, bookmark: nil, departure: nil)]
        )
    }
}

/// Thread-safe, bounded multi-slot cache keeping independent timeline snapshots per
/// `(regionIdentifier, bookmarkID)` so simultaneous complications (e.g. Home vs Office)
/// never collide or overwrite each other while avoiding redundant network fetches within TTL.
public final class WatchComplicationSlotCache: Sendable {
    public nonisolated static let defaultTTL: TimeInterval = 45
    public nonisolated static let maxSlots = 16

    private struct SlotKey: Hashable, Sendable {
        let regionIdentifier: Int
        let bookmarkID: UUID
    }

    private struct Entry: Sendable {
        let snapshot: WatchComplicationSnapshot
        let payloadRevision: String
        let cachedAt: Date
    }

    private let entries = Mutex<[SlotKey: Entry]>([:])

    public init() {}

    public func snapshot(
        regionIdentifier: Int,
        bookmarkID: UUID,
        payloadRevision: String,
        at now: Date,
        ttl: TimeInterval = WatchComplicationSlotCache.defaultTTL
    ) -> WatchComplicationSnapshot? {
        guard ttl > 0 else { return nil }
        let key = SlotKey(regionIdentifier: regionIdentifier, bookmarkID: bookmarkID)
        return entries.withLock { store in
            guard let entry = store[key],
                  entry.payloadRevision == payloadRevision,
                  now.timeIntervalSince(entry.cachedAt) <= ttl else {
                return nil
            }
            return entry.snapshot
        }
    }

    public func store(
        _ snapshot: WatchComplicationSnapshot,
        regionIdentifier: Int,
        bookmarkID: UUID,
        payloadRevision: String,
        at now: Date
    ) {
        let key = SlotKey(regionIdentifier: regionIdentifier, bookmarkID: bookmarkID)
        entries.withLock { store in
            store[key] = Entry(snapshot: snapshot, payloadRevision: payloadRevision, cachedAt: now)
            while store.count > Self.maxSlots {
                if let oldestKey = store.min(by: { $0.value.cachedAt < $1.value.cachedAt })?.key {
                    store.removeValue(forKey: oldestKey)
                } else {
                    break
                }
            }
        }
    }

    public func removeAll() {
        entries.withLock { $0.removeAll() }
    }

    public var count: Int {
        entries.withLock { $0.count }
    }
}

/// Resolves synced watch bookmarks and their departure timelines directly from
/// the shared App Group `UserDefaults` and `BookmarkArrivalsLoader`.
///
/// Deliberately avoids `CoreApplication` so complication reloads stay fast and
/// never run launch side effects, region fetches, or SQLite migrations.
@MainActor
public final class WatchComplicationDataProvider {
    /// Localized strings for watchOS complication metadata and placeholders.
    public enum WatchComplicationStrings {
        public static var displayName: String {
            OBALoc(
                "watch_complication.display_name",
                value: "Next Departure",
                comment: "Display name for the watchOS Next Departure complication."
            )
        }

        public static var description: String {
            OBALoc(
                "watch_complication.description",
                value: "Shows the next departure for a selected bookmark.",
                comment: "Description for the watchOS Next Departure complication in the complication gallery."
            )
        }

        public static var placeholderStopName: String {
            OBALoc(
                "watch_complication.placeholder.stop_name",
                value: "Next Stop",
                comment: "Placeholder stop name shown in watchOS complication gallery previews."
            )
        }
    }

    private let userDefaults: UserDefaults
    private let bundledRegionsFilePath: String?
    private let restServerAPIKey: String?
    private let appVersion: String
    private let dataLoader: URLDataLoader
    private let savedArrivals: SavedArrivalsStore?
    private let slotCache: WatchComplicationSlotCache
    private let slotCacheTTL: TimeInterval
    private let now: @Sendable () -> Date

    /// Resolves the shared App Group `SavedArrivalsStore`, falling back to `.appDefault`
    /// when the App Group identifier is missing or its container URL is unavailable.
    public static func defaultSavedArrivalsStore(
        appGroupIdentifier: String?,
        containerURL: (String) -> URL? = {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
    ) -> SavedArrivalsStore {
        SavedArrivalsStore.appGroup(identifier: appGroupIdentifier, containerURL: containerURL) ?? .appDefault
    }

    static func resolvedSavedArrivalsStore(
        appGroupIdentifier: String?,
        containerURL: (String) -> URL? = {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
    ) -> SavedArrivalsStore {
        defaultSavedArrivalsStore(appGroupIdentifier: appGroupIdentifier, containerURL: containerURL)
    }

    public init(
        userDefaults: UserDefaults,
        bundledRegionsFilePath: String?,
        restServerAPIKey: String?,
        appVersion: String,
        dataLoader: URLDataLoader = URLSession.shared,
        savedArrivals: SavedArrivalsStore?,
        slotCache: WatchComplicationSlotCache = WatchComplicationSlotCache(),
        slotCacheTTL: TimeInterval = WatchComplicationSlotCache.defaultTTL,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.userDefaults = userDefaults
        self.bundledRegionsFilePath = bundledRegionsFilePath
        self.restServerAPIKey = restServerAPIKey
        self.appVersion = appVersion
        self.dataLoader = dataLoader
        self.savedArrivals = savedArrivals
        self.slotCache = slotCache
        self.slotCacheTTL = slotCacheTTL
        self.now = now
    }

    public convenience init(
        userDefaults: UserDefaults,
        bundledRegionsFilePath: String?,
        restServerAPIKey: String?,
        appVersion: String,
        appGroupIdentifier: String? = Bundle.main.appGroup,
        dataLoader: URLDataLoader = URLSession.shared,
        slotCache: WatchComplicationSlotCache = WatchComplicationSlotCache(),
        slotCacheTTL: TimeInterval = WatchComplicationSlotCache.defaultTTL,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsFilePath,
            restServerAPIKey: restServerAPIKey,
            appVersion: appVersion,
            dataLoader: dataLoader,
            savedArrivals: Self.resolvedSavedArrivalsStore(appGroupIdentifier: appGroupIdentifier),
            slotCache: slotCache,
            slotCacheTTL: slotCacheTTL,
            now: now
        )
    }

    /// Creates a provider configured from the watch widget bundle's `OBAKitConfig`.
    public static func fromMainBundle(bundle: Bundle = .main) -> WatchComplicationDataProvider? {
        fromMainBundle(
            bundle: bundle,
            dataLoader: URLSession.shared,
            containerURL: { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
        )
    }

    static func fromMainBundle(
        bundle: Bundle,
        dataLoader: URLDataLoader,
        containerURL: (String) -> URL?,
        now: @escaping @Sendable () -> Date = Date.init
    ) -> WatchComplicationDataProvider? {
        guard let appGroup = bundle.appGroup,
              let userDefaults = UserDefaults(suiteName: appGroup) else {
            return nil
        }

        return WatchComplicationDataProvider(
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundle.bundledRegionsFilePath,
            restServerAPIKey: bundle.restServerAPIKey,
            appVersion: bundle.appVersion,
            dataLoader: dataLoader,
            savedArrivals: resolvedSavedArrivalsStore(
                appGroupIdentifier: appGroup,
                containerURL: containerURL
            ),
            now: now
        )
    }

    /// Orders regional bookmarks by synced group order (ungrouped last).
    public static func orderedRegionalBookmarks(
        from bookmarks: [WatchBookmark],
        groups: [WatchBookmarkGroup],
        regionIdentifier: Int
    ) -> [WatchBookmark] {
        let regional = bookmarks.filter { Int($0.regionIdentifier) == regionIdentifier }
        guard !regional.isEmpty else { return [] }

        let groupRank = Dictionary(
            groups.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        return regional.enumerated()
            .sorted { lhs, rhs in
                let lhsRank = lhs.element.groupID.flatMap { groupRank[$0] } ?? Int.max
                let rhsRank = rhs.element.groupID.flatMap { groupRank[$0] } ?? Int.max
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Orders regional bookmarks by synced group order (ungrouped last)
    /// and selects the first favorited bookmark, falling back to the first regional bookmark.
    public static func topFavoriteBookmark(
        from bookmarks: [WatchBookmark],
        groups: [WatchBookmarkGroup],
        regionIdentifier: Int
    ) -> WatchBookmark? {
        let ordered = orderedRegionalBookmarks(from: bookmarks, groups: groups, regionIdentifier: regionIdentifier)
        return ordered.first(where: \.isFavorite) ?? ordered.first
    }

    /// Resolves an explicit `bookmarkID` override within `regionIdentifier`, falling back
    /// cleanly to `topFavoriteBookmark` when `bookmarkID` is nil or no longer exists.
    public static func resolveBookmark(
        bookmarkID: UUID?,
        from bookmarks: [WatchBookmark],
        groups: [WatchBookmarkGroup],
        regionIdentifier: Int
    ) -> WatchBookmark? {
        let ordered = orderedRegionalBookmarks(from: bookmarks, groups: groups, regionIdentifier: regionIdentifier)
        if let bookmarkID, let explicit = ordered.first(where: { $0.id == bookmarkID }) {
            return explicit
        }
        return ordered.first(where: \.isFavorite) ?? ordered.first
    }

    /// Returns all synced bookmarks in the active region ordered with favorites first.
    public func availableBookmarks() -> [WatchBookmark] {
        let bookmarkStore = WatchBookmarkStore(userDefaults: userDefaults, quarantineCorrupted: false)
        guard let region = resolvedRegion(bookmarkStore: bookmarkStore) else { return [] }
        let ordered = Self.orderedRegionalBookmarks(
            from: bookmarkStore.bookmarks,
            groups: bookmarkStore.groups,
            regionIdentifier: region.regionIdentifier
        )
        return ordered.filter(\.isFavorite) + ordered.filter { !$0.isFavorite }
    }

    /// Resolves synced bookmarks matching `ids` in the active region, preserving requested order.
    public func bookmarks(withIDs ids: [UUID]) -> [WatchBookmark] {
        let availableByID = Dictionary(
            availableBookmarks().map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return ids.compactMap { availableByID[$0] }
    }

    /// Clears all cached multi-slot timelines.
    public func invalidateCache() {
        slotCache.removeAll()
    }

    /// Number of distinct `(region, bookmark)` slot timelines currently cached.
    public var cachedSlotCount: Int {
        slotCache.count
    }

    /// Resolves the active region and target bookmark (or top favorite) without making a network request.
    public func localSnapshot(bookmarkID: UUID? = nil) -> WatchComplicationSnapshot {
        let currentDate = now()
        let bookmarkStore = WatchBookmarkStore(userDefaults: userDefaults, quarantineCorrupted: false)
        guard let region = resolvedRegion(bookmarkStore: bookmarkStore) else {
            return .empty(at: currentDate)
        }

        let bookmark = Self.resolveBookmark(
            bookmarkID: bookmarkID,
            from: bookmarkStore.bookmarks,
            groups: bookmarkStore.groups,
            regionIdentifier: region.regionIdentifier
        )

        if let bookmark {
            let revision = bookmarkStore.payload?.revision ?? ""
            if let cached = slotCache.snapshot(
                regionIdentifier: region.regionIdentifier,
                bookmarkID: bookmark.id,
                payloadRevision: revision,
                at: currentDate,
                ttl: slotCacheTTL
            ) {
                return cached
            }
        }

        return WatchComplicationSnapshot(
            region: region,
            bookmark: bookmark,
            reloadDate: currentDate.addingTimeInterval(WidgetTimelinePlanner.reloadIntervalWithoutDepartures),
            entries: [
                WatchComplicationTimelineItem(
                    date: currentDate,
                    regionName: region.name,
                    bookmark: bookmark,
                    departure: nil
                )
            ]
        )
    }

    /// Fetches departures for the specified bookmark (falling back to top-favorite if deleted/nil)
    /// and caches the resulting `WatchComplicationSnapshot` independently per slot.
    public func loadTimeline(bookmarkID: UUID? = nil) async -> WatchComplicationSnapshot {
        let currentDate = now()
        let bookmarkStore = WatchBookmarkStore(userDefaults: userDefaults, quarantineCorrupted: false)
        guard let region = resolvedRegion(bookmarkStore: bookmarkStore) else {
            return .empty(at: currentDate)
        }

        guard let bookmark = Self.resolveBookmark(
            bookmarkID: bookmarkID,
            from: bookmarkStore.bookmarks,
            groups: bookmarkStore.groups,
            regionIdentifier: region.regionIdentifier
        ) else {
            return WatchComplicationSnapshot(
                region: region,
                bookmark: nil,
                reloadDate: currentDate.addingTimeInterval(WidgetTimelinePlanner.reloadIntervalWithoutDepartures),
                entries: [
                    WatchComplicationTimelineItem(
                        date: currentDate,
                        regionName: region.name,
                        bookmark: nil,
                        departure: nil
                    )
                ]
            )
        }

        let payloadRevision = bookmarkStore.payload?.revision ?? ""
        if let cached = slotCache.snapshot(
            regionIdentifier: region.regionIdentifier,
            bookmarkID: bookmark.id,
            payloadRevision: payloadRevision,
            at: currentDate,
            ttl: slotCacheTTL
        ) {
            return cached
        }

        let outcome = await fetchAndBuildSnapshot(region: region, bookmark: bookmark)
        if outcome.shouldCache {
            slotCache.store(
                outcome.snapshot,
                regionIdentifier: region.regionIdentifier,
                bookmarkID: bookmark.id,
                payloadRevision: payloadRevision,
                at: outcome.cachedAt
            )
        }
        return outcome.snapshot
    }

    private struct FetchOutcome: Sendable {
        let snapshot: WatchComplicationSnapshot
        let shouldCache: Bool
        let cachedAt: Date
    }

    private func fetchAndBuildSnapshot(
        region: Region,
        bookmark: WatchBookmark
    ) async -> FetchOutcome {
        guard let restServerAPIKey else {
            Logger.error("WatchComplicationDataProvider: missing REST API key.")
            return FetchOutcome(
                snapshot: localSnapshot(bookmarkID: bookmark.id),
                shouldCache: false,
                cachedAt: now()
            )
        }

        let uuid = UserUUID.value(in: userDefaults)
        let apiService = RESTAPIService.standalone(
            region: region,
            apiKey: restServerAPIKey,
            appVersion: appVersion,
            uuid: uuid,
            dataLoader: dataLoader
        )

        let request = BookmarkArrivalsRequest(watchBookmark: bookmark)
        let loader = BookmarkArrivalsLoader(
            minutesAfter: 90,
            savedArrivals: savedArrivals,
            agencyTimeZoneProvider: .shared,
            now: now
        )

        // Build and return the complication snapshot as soon as the single stop
        // reports, while letting the background stream finish saving today's
        // timetable without terminating early.
        let fetchResult: Result<[ArrivalDeparture], Error>? = await withCheckedContinuation { continuation in
            Task {
                var delivered = false
                for await (_, result) in loader.arrivals(for: [request], using: apiService) where !delivered {
                    delivered = true
                    continuation.resume(returning: result)
                }
                if !delivered {
                    continuation.resume(returning: nil)
                }
            }
        }

        let resolvedNow = now()
        let shouldCache: Bool = if case .success = fetchResult { true } else { false }
        let snapshot = buildSnapshot(
            region: region,
            bookmark: bookmark,
            request: request,
            result: fetchResult,
            now: resolvedNow
        )
        return FetchOutcome(snapshot: snapshot, shouldCache: shouldCache, cachedAt: resolvedNow)
    }

    private func resolvedRegion(bookmarkStore: WatchBookmarkStore) -> Region? {
        let regionStore = ResolvedRegionStore(userDefaults: userDefaults)
        if let resolved = regionStore.region(bundledRegionsFilePath: bundledRegionsFilePath),
           !RegionsService.isDroppedRegionIdentifier(resolved.regionIdentifier, userDefaults: userDefaults) {
            return resolved
        }
        if let synced = bookmarkStore.syncedRegion,
           !RegionsService.isDroppedRegionIdentifier(synced.regionIdentifier, userDefaults: userDefaults) {
            return synced
        }
        return nil
    }

    private func buildSnapshot(
        region: Region,
        bookmark: WatchBookmark,
        request: BookmarkArrivalsRequest,
        result: Result<[ArrivalDeparture], Error>?,
        now: Date
    ) -> WatchComplicationSnapshot {
        let extracted = extractDepartures(request: request, result: result, now: now)
        let boundaryDates = extracted.live.map(\.arrivalDepartureDate) + extracted.scheduled.map(\.date)
        let plan = WidgetTimelinePlanner(minimumEntrySpacing: 0, maximumEntries: 64)
            .plan(departureDates: boundaryDates, now: now)

        let entries = plan.entryDates.map { entryDate in
            let nextArrival = extracted.live.first { $0.arrivalDepartureDate > entryDate }
            let nextScheduled = nextArrival == nil
                ? extracted.scheduled.first { $0.date > entryDate }
                : nil
            let departure: WatchBookmarkDeparture? = if nextArrival != nil || nextScheduled != nil {
                WatchBookmarkDeparture(arrival: nextArrival, scheduledDeparture: nextScheduled, savedAt: extracted.savedAt)
            } else {
                nil
            }

            return WatchComplicationTimelineItem(
                date: entryDate,
                regionName: region.name,
                bookmark: bookmark,
                departure: departure
            )
        }

        return WatchComplicationSnapshot(
            region: region,
            bookmark: bookmark,
            reloadDate: plan.reloadDate,
            entries: entries
        )
    }

    private struct ExtractedDepartures {
        let live: [ArrivalDeparture]
        let scheduled: [ScheduledDeparture]
        let savedAt: Date?
    }

    private func extractDepartures(
        request: BookmarkArrivalsRequest,
        result: Result<[ArrivalDeparture], Error>?,
        now: Date
    ) -> ExtractedDepartures {
        switch result {
        case .success(let arrivals):
            return ExtractedDepartures(
                live: request.matching(arrivals).filter { $0.arrivalDepartureDate > now },
                scheduled: [],
                savedAt: nil
            )
        case .failure(let fallback as SavedArrivalsFallback):
            let live = request.matching(fallback.arrivals).filter { $0.arrivalDepartureDate > now }
            let scheduled = fallback.scheduledDepartures
                .filter { departure in
                    departure.date > now && (request.tripKey.map {
                        departure.matches($0, timetableHeadsigns: fallback.timetableHeadsigns[$0] ?? [])
                    } ?? true)
                }
                .sorted { $0.date < $1.date }
            return ExtractedDepartures(live: live, scheduled: scheduled, savedAt: fallback.savedAt)
        case .failure(let error):
            Logger.error("WatchComplicationDataProvider: arrivals failed for stop \(request.stopID): \(error.localizedDescription)")
            return ExtractedDepartures(live: [], scheduled: [], savedAt: nil)
        case .none:
            return ExtractedDepartures(live: [], scheduled: [], savedAt: nil)
        }
    }
}
