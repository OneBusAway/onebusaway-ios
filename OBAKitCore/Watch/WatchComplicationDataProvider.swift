//
//  WatchComplicationDataProvider.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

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

/// Resolves the top-favorite synced watch bookmark and its departure timeline
/// directly from the shared App Group `UserDefaults` and `BookmarkArrivalsLoader`.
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
                value: "Shows the next departure for your top favorite bookmark.",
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

    public init(
        userDefaults: UserDefaults,
        bundledRegionsFilePath: String?,
        restServerAPIKey: String?,
        appVersion: String,
        dataLoader: URLDataLoader = URLSession.shared,
        savedArrivals: SavedArrivalsStore?,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.userDefaults = userDefaults
        self.bundledRegionsFilePath = bundledRegionsFilePath
        self.restServerAPIKey = restServerAPIKey
        self.appVersion = appVersion
        self.dataLoader = dataLoader
        self.savedArrivals = savedArrivals
        self.now = now
    }

    public convenience init(
        userDefaults: UserDefaults,
        bundledRegionsFilePath: String?,
        restServerAPIKey: String?,
        appVersion: String,
        appGroupIdentifier: String? = nil,
        dataLoader: URLDataLoader = URLSession.shared,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsFilePath,
            restServerAPIKey: restServerAPIKey,
            appVersion: appVersion,
            dataLoader: dataLoader,
            savedArrivals: Self.defaultSavedArrivalsStore(appGroupIdentifier: appGroupIdentifier),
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
            savedArrivals: defaultSavedArrivalsStore(
                appGroupIdentifier: appGroup,
                containerURL: containerURL
            ),
            now: now
        )
    }

    /// Orders regional bookmarks by synced group order (ungrouped last)
    /// and selects the first favorited bookmark, falling back to the first regional bookmark.
    public static func topFavoriteBookmark(
        from bookmarks: [WatchBookmark],
        groups: [WatchBookmarkGroup],
        regionIdentifier: Int
    ) -> WatchBookmark? {
        let regional = bookmarks.filter { Int($0.regionIdentifier) == regionIdentifier }
        guard !regional.isEmpty else { return nil }

        let groupRank = Dictionary(
            groups.enumerated().map { ($0.element.id, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        let ordered = regional.enumerated()
            .sorted { lhs, rhs in
                let lhsRank = lhs.element.groupID.flatMap { groupRank[$0] } ?? Int.max
                let rhsRank = rhs.element.groupID.flatMap { groupRank[$0] } ?? Int.max
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        return ordered.first(where: \.isFavorite) ?? ordered.first
    }

    /// Resolves the active region and top-favorite bookmark without making a network request.
    public func localSnapshot() -> WatchComplicationSnapshot {
        let currentDate = now()
        let bookmarkStore = WatchBookmarkStore(userDefaults: userDefaults, quarantineCorrupted: false)
        guard let region = resolvedRegion(bookmarkStore: bookmarkStore) else {
            return .empty(at: currentDate)
        }

        let bookmark = Self.topFavoriteBookmark(
            from: bookmarkStore.bookmarks,
            groups: bookmarkStore.groups,
            regionIdentifier: region.regionIdentifier
        )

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

    /// Fetches departures for the top-favorite regional bookmark and plans a
    /// `WidgetTimelinePlanner` timeline spanning upcoming departure boundaries.
    public func loadTimeline() async -> WatchComplicationSnapshot {
        let currentDate = now()
        let bookmarkStore = WatchBookmarkStore(userDefaults: userDefaults, quarantineCorrupted: false)
        guard let region = resolvedRegion(bookmarkStore: bookmarkStore) else {
            return .empty(at: currentDate)
        }

        guard let bookmark = Self.topFavoriteBookmark(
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

        guard let restServerAPIKey else {
            Logger.error("WatchComplicationDataProvider: missing REST API key.")
            return localSnapshot()
        }

        let apiService = RESTAPIService.standalone(
            region: region,
            apiKey: restServerAPIKey,
            appVersion: appVersion,
            uuid: UserUUID.value(in: userDefaults),
            dataLoader: dataLoader
        )

        let request = BookmarkArrivalsRequest(watchBookmark: bookmark)
        let loader = BookmarkArrivalsLoader(
            minutesAfter: 90,
            savedArrivals: savedArrivals,
            agencyTimeZoneProvider: .shared,
            now: now
        )

        var fetchResult: Result<[ArrivalDeparture], Error>?
        for await (_, result) in loader.arrivals(for: [request], using: apiService) {
            fetchResult = result
        }

        return buildSnapshot(
            region: region,
            bookmark: bookmark,
            request: request,
            result: fetchResult,
            now: now()
        )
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
        let matchingLiveArrivals: [ArrivalDeparture]
        let matchingFallbackScheduled: [ScheduledDeparture]
        let savedAt: Date?

        switch result {
        case .success(let arrivals):
            matchingLiveArrivals = request.matching(arrivals).filter { $0.arrivalDepartureDate > now }
            matchingFallbackScheduled = []
            savedAt = nil
        case .failure(let fallback as SavedArrivalsFallback):
            matchingLiveArrivals = request.matching(fallback.arrivals).filter { $0.arrivalDepartureDate > now }
            matchingFallbackScheduled = fallback.scheduledDepartures
                .filter { departure in
                    departure.date > now && (request.tripKey.map {
                        departure.matches($0, timetableHeadsigns: fallback.timetableHeadsigns[$0] ?? [])
                    } ?? true)
                }
                .sorted { $0.date < $1.date }
            savedAt = fallback.savedAt
        case .failure(let error):
            Logger.error("WatchComplicationDataProvider: arrivals failed for stop \(request.stopID): \(error.localizedDescription)")
            matchingLiveArrivals = []
            matchingFallbackScheduled = []
            savedAt = nil
        case .none:
            matchingLiveArrivals = []
            matchingFallbackScheduled = []
            savedAt = nil
        }

        let boundaryDates = matchingLiveArrivals.map(\.arrivalDepartureDate)
            + matchingFallbackScheduled.map(\.date)
        let plan = WidgetTimelinePlanner(minimumEntrySpacing: 0, maximumEntries: 64)
            .plan(departureDates: boundaryDates, now: now)

        let entries = plan.entryDates.map { entryDate in
            let nextArrival = matchingLiveArrivals.first { $0.arrivalDepartureDate > entryDate }
            let nextScheduled = nextArrival == nil
                ? matchingFallbackScheduled.first { $0.date > entryDate }
                : nil
            let departure: WatchBookmarkDeparture? = if nextArrival != nil || nextScheduled != nil {
                WatchBookmarkDeparture(arrival: nextArrival, scheduledDeparture: nextScheduled, savedAt: savedAt)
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
}
