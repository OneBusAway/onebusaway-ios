//
//  StopEntity.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import CoreSpotlight
import OBAKitCore

/// A transit stop, as Shortcuts, Siri and Spotlight see it (#1555).
///
/// Everything stored is a plain value, so the entity is `Sendable`; the stop's
/// coordinates are kept as `Double`s, never a `CLLocation`. A stop the app has
/// no copy of (see `StopEntityMapping.entities(forIdentifiers:bookmarks:recentStops:)`)
/// has only `regionID` and `stopID`, and is titled with its stop id.
///
/// App Entity types are extracted off the main actor; OBAKit defaults to `@MainActor`.
/// Strings come from `AppIntents.strings`; see `TrackBookmarkIntent` for why.
public struct StopEntity: IndexedEntity {
    nonisolated public static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("stop_entity.type_name", defaultValue: "Stop", table: "AppIntents")
    )
    nonisolated public static let defaultQuery = StopEntityQuery()

    @Property(title: LocalizedStringResource("stop_entity.property.region_identifier", defaultValue: "Region", table: "AppIntents"))
    public var regionIdentifier: Int

    nonisolated let stopID: StopID

    @Property(title: LocalizedStringResource("stop_entity.property.name", defaultValue: "Name", table: "AppIntents"))
    public var name: String?

    @Property(title: LocalizedStringResource("stop_entity.property.code", defaultValue: "Code", table: "AppIntents"))
    public var code: String?

    nonisolated let subtitle: String?
    nonisolated let latitude: Double?
    nonisolated let longitude: Double?
    /// The stop's transport glyph as PNG, which visual intelligence shows beside
    /// it. Nil everywhere else, so Spotlight and Shortcuts look as they did.
    nonisolated let imageData: Data?

    nonisolated var regionID: Int { regionIdentifier }

    nonisolated init(
        regionID: Int,
        stopID: StopID,
        name: String?,
        code: String?,
        subtitle: String?,
        latitude: Double?,
        longitude: Double?,
        imageData: Data? = nil
    ) {
        self.stopID = stopID
        self.subtitle = subtitle
        self.latitude = latitude
        self.longitude = longitude
        self.imageData = imageData
        self.regionIdentifier = regionID
        self.name = name
        self.code = code
    }

    nonisolated public var id: String {
        StopEntityMapping.identifier(regionID: regionID, stopID: stopID)
    }

    nonisolated var destination: AppLinksRouter.StopDestination {
        AppLinksRouter.StopDestination(stopID: stopID, regionID: regionID)
    }

    /// The stop's name, or "Stop 1_75403" when the app has none.
    nonisolated var title: String {
        name ?? StopEntityMapping.fallbackTitle(stopID: stopID)
    }

    nonisolated public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: subtitle.map { "\($0)" },
            image: imageData.map { DisplayRepresentation.Image(data: $0) }
        )
    }

    /// Lets Spotlight find the stop by its code and place it on a map. These
    /// are the stop's own coordinates, which are public; never the rider's.
    nonisolated public var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        if let code {
            attributes.keywords = [code]
        }
        if let latitude, let longitude {
            attributes.latitude = NSNumber(value: latitude)
            attributes.longitude = NSNumber(value: longitude)
        }
        return attributes
    }
}

/// Property filter comparators supported by `StopEntityQuery`.
nonisolated public enum StopQueryComparator: Sendable, Equatable {
    case name(EntityStringFilter)
    case code(EntityStringFilter)
    case regionIdentifier(Int, equal: Bool)
}

/// Reads bookmarks and recent stops from the app-group suite, like
/// `BookmarkEntityQuery`, never `Application`. Property and text searches also
/// consult `stopCache`, which `Application` sets at launch, when available.
nonisolated public struct StopEntityQuery: EntityStringQuery, EntityPropertyQuery {
    /// The stop cache `Application` runs, which this query can't otherwise
    /// reach. Weak, so `Application` still owns it. Nil before launch finishes,
    /// and then the query uses bookmarked and recent stops only.
    @MainActor static weak var stopCache: StopCacheRepository?

    private let userDefaultsProvider: @Sendable () -> UserDefaults?
    private let stopCacheProvider: @Sendable () async -> StopCacheRepository?

    public init() {
        self.userDefaultsProvider = Self.appGroupDefaults
        self.stopCacheProvider = { await MainActor.run { StopEntityQuery.stopCache } }
    }

    init(
        userDefaultsProvider: @escaping @Sendable () -> UserDefaults?,
        stopCacheProvider: @escaping @Sendable () async -> StopCacheRepository? = { nil }
    ) {
        self.userDefaultsProvider = userDefaultsProvider
        self.stopCacheProvider = stopCacheProvider
    }

    public static var properties: QueryProperties {
        QueryProperties {
            Property(\StopEntity.$name) {
                EqualToComparator { .name(.equalTo($0)) }
                NotEqualToComparator { .name(.notEqualTo($0)) }
                ContainsComparator { .name(.contains($0)) }
                HasPrefixComparator { .name(.hasPrefix($0)) }
                HasSuffixComparator { .name(.hasSuffix($0)) }
            }
            Property(\StopEntity.$code) {
                EqualToComparator { .code(.equalTo($0)) }
                NotEqualToComparator { .code(.notEqualTo($0)) }
                ContainsComparator { .code(.contains($0)) }
                HasPrefixComparator { .code(.hasPrefix($0)) }
                HasSuffixComparator { .code(.hasSuffix($0)) }
            }
            Property(\StopEntity.$regionIdentifier) {
                EqualToComparator { .regionIdentifier($0, equal: true) }
                NotEqualToComparator { .regionIdentifier($0, equal: false) }
            }
        }
    }

    public static var sortingOptions: SortingOptions {
        SortingOptions {
            SortableBy(\.$name)
            SortableBy(\.$code)
            SortableBy(\.$regionIdentifier)
        }
    }

    public static var findIntentDescription: IntentDescription? {
        IntentDescription(
            LocalizedStringResource(
                "stop_entity_query.find_description",
                defaultValue: "Find transit stops matching the given filters.",
                table: "AppIntents"
            )
        )
    }

    public func entities(for identifiers: [StopEntity.ID]) async throws -> [StopEntity] {
        guard let defaults = userDefaultsProvider() else { return [] }
        let store = UserDefaultsStore(userDefaults: defaults)
        let cache = await stopCacheProvider()
        return StopEntityMapping.entities(
            forIdentifiers: identifiers,
            bookmarks: store.bookmarks,
            recentStops: store.recentStops
        ) { destination in
            guard let regionID = destination.regionID else { return nil }
            return cache?.stop(stopID: destination.stopID, regionId: regionID)
        }
    }

    /// Without these the Shortcuts picker is empty.
    public func suggestedEntities() async throws -> [StopEntity] {
        suggested()
    }

    public func entities(matching string: String) async throws -> [StopEntity] {
        guard let defaults = userDefaultsProvider() else { return [] }
        let store = UserDefaultsStore(userDefaults: defaults)
        let regionID = defaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int
        let baseSuggested = StopEntityMapping.suggested(bookmarks: store.bookmarks, recentStops: store.recentStops, regionID: regionID)
        var hits = StopEntityMapping.matching(string, in: baseSuggested)

        if hits.count < StopEntityMapping.searchResultLimit,
           let regionID,
           let cache = await stopCacheProvider() {
            var seen = Set(hits.map(\.id))
            let cachedStops = cache.stops(matchingName: string, regionId: regionID, limit: StopEntityMapping.searchResultLimit)
                + cache.stops(codePrefix: string, regionId: regionID, limit: StopEntityMapping.searchResultLimit)
            for stop in cachedStops {
                let entity = StopEntityMapping.entity(for: stop, regionID: regionID)
                if seen.insert(entity.id).inserted {
                    hits.append(entity)
                    if hits.count >= StopEntityMapping.searchResultLimit {
                        break
                    }
                }
            }
        }

        return hits
    }

    public func entities(
        matching comparators: [StopQueryComparator],
        mode: ComparatorMode,
        sortedBy: [EntityQuerySort<StopEntity>],
        limit: Int?
    ) async throws -> [StopEntity] {
        guard let defaults = userDefaultsProvider() else { return [] }
        let store = UserDefaultsStore(userDefaults: defaults)
        let currentRegionID = defaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int
        let cache = await stopCacheProvider()
        return StopEntityMapping.entities(
            matching: comparators,
            mode: mode,
            sortedBy: sortedBy.map { ($0.by, $0.order) },
            limit: limit,
            bookmarks: store.bookmarks,
            recentStops: store.recentStops,
            currentRegionID: currentRegionID,
            stopCache: cache
        )
    }

    private func suggested() -> [StopEntity] {
        guard let defaults = userDefaultsProvider() else { return [] }
        let store = UserDefaultsStore(userDefaults: defaults)
        let regionID = defaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int
        return StopEntityMapping.suggested(bookmarks: store.bookmarks, recentStops: store.recentStops, regionID: regionID)
    }

    private static func appGroupDefaults() -> UserDefaults? {
        guard let suite = Bundle.main.appGroup,
              let defaults = UserDefaults(suiteName: suite) else {
            Logger.error("Stop entity query: app group UserDefaults unavailable; offering no stops.")
            return nil
        }
        return defaults
    }
}

/// Lets Spotlight ask for stops again from iOS 27, for instance after it loses
/// its index. Each method returns once the app's `StopSpotlightIndexer` has
/// indexed the stops, because the system keeps the process alive only until
/// then, and throws if that failed. `indexDescription` names only a protection
/// class, and the app keeps its stops in one index, so it isn't read.
@available(iOS 27.0, *)
nonisolated extension StopEntityQuery: IndexedEntityQuery {
    public func reindexEntities(for identifiers: [StopEntity.ID], indexDescription: CSSearchableIndexDescription) async throws {
        try await StopSpotlightIndexer.reindexCurrent(.stops(identifiers))
    }

    public func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
        try await StopSpotlightIndexer.reindexCurrent(.all)
    }
}

/// The stop entity's rules, as pure functions so they can be tested without
/// the app-group suite.
nonisolated enum StopEntityMapping {
    /// Keeps a busy stop's subtitle short. Past it, `Formatters` adds its
    /// translated "+ N more".
    static let subtitleRouteLimit = 5

    /// At most this many search results, so a short query doesn't flood the picker.
    static let searchResultLimit = 20

    /// Maximum cached stops scanned per region for property queries.
    static let cachedStopLimit = 5_000
    static let cachePageSize = 500

    /// The entity's id, and the stop activity's `persistentIdentifier`. Saved
    /// shortcuts and Spotlight store it, so changing it orphans what they hold.
    static func identifier(regionID: Int, stopID: StopID) -> String {
        "region_\(regionID)_stop_\(stopID)"
    }

    /// Splits at the first `_stop_` after the region, so a stop id that itself
    /// contains `_stop_` survives.
    static func destination(fromIdentifier identifier: String) -> AppLinksRouter.StopDestination? {
        let prefix = "region_"
        guard identifier.hasPrefix(prefix) else { return nil }
        let rest = identifier.dropFirst(prefix.count)
        guard let separator = rest.range(of: "_stop_"),
              let regionID = Int(rest[..<separator.lowerBound]) else { return nil }
        let stopID = rest[separator.upperBound...]
        guard !stopID.isEmpty else { return nil }
        return AppLinksRouter.StopDestination(stopID: String(stopID), regionID: regionID)
    }

    /// - Parameter includesImage: Draws the stop's transport glyph, for visual
    ///   intelligence. Spotlight and Shortcuts entities leave it out.
    static func entity(for stop: Stop, regionID: Int, includesImage: Bool = false) -> StopEntity {
        // `routes` is nil on a stop decoded from the REST API without them.
        let parts = [
            Formatters.adjectiveFormOfCardinalDirection(stop.direction),
            Formatters.formattedRoutes(stop.routes ?? [], limit: subtitleRouteLimit)
        ].compactMap { $0 }

        return StopEntity(
            regionID: regionID,
            stopID: stop.id,
            name: stop.name,
            // GTFS leaves `stop_code` blank for stops with no code shown to riders.
            code: stop.code.isEmpty ? nil : stop.code,
            subtitle: parts.isEmpty ? nil : parts.joined(separator: " • "),
            latitude: stop.location.coordinate.latitude,
            longitude: stop.location.coordinate.longitude,
            imageData: includesImage ? transportGlyph(for: stop) : nil
        )
    }

    /// The glyph the home sheet's stop rows show. `routes` is nil on a stop
    /// decoded without them, and its route type would trap on that.
    private static func transportGlyph(for stop: Stop) -> Data? {
        let routeType = stop.routes == nil ? Route.RouteType.unknown : stop.prioritizedRouteTypeForDisplay
        return Icons.squircleTransportIcon(for: routeType).pngData()
    }

    /// Bookmarked stops in store order, then recent ones, each stop once, from
    /// `regionID` only. A trip bookmark contributes its stop.
    static func suggested(bookmarks: [Bookmark], recentStops: [Stop], regionID: Int?) -> [StopEntity] {
        guard let regionID else { return [] }
        let byTier = tiers(bookmarks: bookmarks, recentStops: recentStops, regionID: regionID)
        return byTier.bookmarked + byTier.recent
    }

    /// The same stops as `suggested`, split by where they came from, which is
    /// how Spotlight ranks them. A stop that is bookmarked and recent is only
    /// in `bookmarked`.
    static func tiers(bookmarks: [Bookmark], recentStops: [Stop], regionID: Int) -> (bookmarked: [StopEntity], recent: [StopEntity]) {
        let byTier = stopTiers(bookmarks: bookmarks, recentStops: recentStops, regionID: regionID)
        return (
            byTier.bookmarked.map { entity(for: $0, regionID: regionID) },
            byTier.recent.map { entity(for: $0, regionID: regionID) }
        )
    }

    /// The stops behind `tiers`. Plan Trip's destinations come from these too.
    static func stopTiers(bookmarks: [Bookmark], recentStops: [Stop], regionID: Int) -> (bookmarked: [Stop], recent: [Stop]) {
        // One set across both tiers, so a stop lands only in the higher one. It
        // also covers stores written before `addRecentStop` deduplicated, which
        // can hold a recent stop twice.
        var seen = Set<StopID>()
        let bookmarked = bookmarks
            .filter { $0.regionIdentifier == regionID }
            .map(\.stop)
            .filter { seen.insert($0.id).inserted }
        let recent = recentStops
            .filter { $0.regionIdentifier == regionID && seen.insert($0.id).inserted }
        return (bookmarked, recent)
    }

    /// The app's copy of a stop, from a bookmark or the recent stops, in any region.
    static func storedStop(regionID: Int, stopID: StopID, bookmarks: [Bookmark], recentStops: [Stop]) -> Stop? {
        bookmarks.first { $0.regionIdentifier == regionID && $0.stopID == stopID }?.stop
            ?? recentStops.first { $0.regionIdentifier == regionID && $0.id == stopID }
    }

    /// "Stop 1_75403": the title of a stop the app has no name for.
    static func fallbackTitle(stopID: StopID) -> String {
        String(
            format: OBALoc("stop_entity.fallback_title_fmt", value: "Stop %@", comment: "Title of a transit stop in Shortcuts and Siri when the app has no name for it. The parameter is the stop's ID, such as 1_75403."),
            stopID
        )
    }

    /// Looks each id up among every bookmark and recent stop, in any region, then
    /// in the stop cache if provided, so a shortcut saved in another region still
    /// names its stop and `Application.queueOrOpenStop(_:)` can say why it won't
    /// open. An id the app has no copy of still opens, as a fallback entity titled
    /// with its stop id. An id that doesn't parse is dropped.
    static func entities(
        forIdentifiers identifiers: [String],
        bookmarks: [Bookmark],
        recentStops: [Stop],
        cachedStop: (AppLinksRouter.StopDestination) -> Stop? = { _ in nil }
    ) -> [StopEntity] {
        identifiers.compactMap { identifier in
            guard let destination = destination(fromIdentifier: identifier), let regionID = destination.regionID else {
                Logger.warn("Stop entity id \(identifier) doesn't name a region and stop; dropping it.")
                return nil
            }

            if let stored = storedStop(regionID: regionID, stopID: destination.stopID, bookmarks: bookmarks, recentStops: recentStops) {
                return entity(for: stored, regionID: regionID)
            }
            if let cached = cachedStop(destination) {
                return entity(for: cached, regionID: regionID)
            }
            return StopEntity(regionID: regionID, stopID: destination.stopID, name: nil, code: nil, subtitle: nil, latitude: nil, longitude: nil)
        }
    }

    /// A name matches anywhere, ignoring case and diacritics (KiedyBus riders
    /// search Polish names). A code matches from its start.
    static func matching(_ query: String, in entities: [StopEntity]) -> [StopEntity] {
        let hits = entities.filter { entity in
            if let name = entity.name, name.localizedStandardContains(query) {
                return true
            }
            if let code = entity.code, code.range(of: query, options: [.anchored, .caseInsensitive]) != nil {
                return true
            }
            return false
        }
        return Array(hits.prefix(searchResultLimit))
    }

    static func entities(
        matching comparators: [StopQueryComparator],
        mode: EntityQueryComparatorMode,
        sortedBy: [(PartialKeyPath<StopEntity>, EntityQuerySort<StopEntity>.Ordering)],
        limit: Int?,
        bookmarks: [Bookmark],
        recentStops: [Stop],
        currentRegionID: Int?,
        stopCache: StopCacheRepository?
    ) -> [StopEntity] {
        let regionIDs = targetRegionIDs(
            comparators: comparators,
            mode: mode,
            bookmarks: bookmarks,
            recentStops: recentStops,
            currentRegionID: currentRegionID,
            stopCache: stopCache
        )
        guard !regionIDs.isEmpty else { return [] }

        var candidates = [StopEntity]()
        var seen = Set<String>()

        for regionID in regionIDs {
            for entity in suggested(bookmarks: bookmarks, recentStops: recentStops, regionID: regionID) where seen.insert(entity.id).inserted {
                candidates.append(entity)
            }
            if let stopCache {
                for stop in cachedStops(in: stopCache, regionID: regionID, comparators: comparators, mode: mode) {
                    let entity = entity(for: stop, regionID: regionID)
                    if seen.insert(entity.id).inserted {
                        candidates.append(entity)
                    }
                }
            }
        }

        let filtered = EntityPropertyFiltering.filter(candidates, comparators: comparators, mode: mode, matches: matches)
        let sorted = EntityPropertyFiltering.sort(filtered, by: sortedBy, compare: compare)
        return EntityPropertyFiltering.limit(sorted, to: limit)
    }

    private static func targetRegionIDs(
        comparators: [StopQueryComparator],
        mode: EntityQueryComparatorMode,
        bookmarks: [Bookmark],
        recentStops: [Stop],
        currentRegionID: Int?,
        stopCache: StopCacheRepository?
    ) -> [Int] {
        let regionComparators = comparators.compactMap { comparator -> (Int, Bool)? in
            guard case .regionIdentifier(let id, let equal) = comparator else { return nil }
            return (id, equal)
        }

        guard !regionComparators.isEmpty else {
            return currentRegionID.map { [$0] } ?? []
        }

        if mode == .and {
            let required = Set(regionComparators.filter(\.1).map(\.0))
            if required.count > 1 {
                return []
            }
            if let requiredID = required.first {
                let excluded = Set(regionComparators.filter { !$0.1 }.map(\.0))
                return excluded.contains(requiredID) ? [] : [requiredID]
            }
        }

        var regionSet = Set<Int>()
        if let currentRegionID { regionSet.insert(currentRegionID) }
        regionSet.formUnion(bookmarks.map(\.regionIdentifier))
        regionSet.formUnion(recentStops.compactMap(\.regionIdentifier))
        regionSet.formUnion(regionComparators.filter(\.1).map(\.0))
        if let stopCache {
            regionSet.formUnion(stopCache.cachedRegionIDs())
        }

        return regionSet.sorted { lhs, rhs in
            if lhs == currentRegionID { return true }
            if rhs == currentRegionID { return false }
            return lhs < rhs
        }
    }

    private static func cachedStops(
        in cache: StopCacheRepository,
        regionID: Int,
        comparators: [StopQueryComparator],
        mode: EntityQueryComparatorMode
    ) -> [Stop] {
        if mode == .and {
            for comparator in comparators {
                if case .name(let filter) = comparator, let nameQuery = indexedNameQuery(from: filter) {
                    return cache.stops(matchingName: nameQuery, regionId: regionID, limit: cachedStopLimit)
                }
            }
            for comparator in comparators {
                if case .code(let filter) = comparator, let codePrefix = indexedCodePrefix(from: filter) {
                    return cache.stops(codePrefix: codePrefix, regionId: regionID, limit: cachedStopLimit)
                }
            }
        } else if !comparators.isEmpty {
            let nonRegionComparators = comparators.filter {
                if case .regionIdentifier = $0 { return false }
                return true
            }
            if !nonRegionComparators.isEmpty, nonRegionComparators.allSatisfy(isIndexedComparator) {
                var results = [Stop]()
                var seenIDs = Set<StopID>()
                for comparator in nonRegionComparators {
                    let batch: [Stop]
                    switch comparator {
                    case .name(let filter):
                        batch = indexedNameQuery(from: filter).map {
                            cache.stops(matchingName: $0, regionId: regionID, limit: cachedStopLimit)
                        } ?? []
                    case .code(let filter):
                        batch = indexedCodePrefix(from: filter).map {
                            cache.stops(codePrefix: $0, regionId: regionID, limit: cachedStopLimit)
                        } ?? []
                    case .regionIdentifier:
                        batch = []
                    }
                    for stop in batch where seenIDs.insert(stop.id).inserted {
                        results.append(stop)
                    }
                }
                return Array(results.prefix(cachedStopLimit))
            }
        }

        var stops = [Stop]()
        var cursor: StopID?
        repeat {
            let page = cache.stops(regionId: regionID, after: cursor, limit: cachePageSize)
            stops += page.stops
            cursor = page.cursor
        } while cursor != nil && stops.count < cachedStopLimit
        return Array(stops.prefix(cachedStopLimit))
    }

    private static func isIndexedComparator(_ comparator: StopQueryComparator) -> Bool {
        switch comparator {
        case .name(let filter): indexedNameQuery(from: filter) != nil
        case .code(let filter): indexedCodePrefix(from: filter) != nil
        case .regionIdentifier: false
        }
    }

    private static func indexedNameQuery(from filter: EntityStringFilter) -> String? {
        switch filter {
        case .equalTo(let value?), .contains(let value), .hasPrefix(let value):
            return EntityPropertyFiltering.nonBlank(value)
        case .equalTo(nil), .notEqualTo, .hasSuffix:
            return nil
        }
    }

    private static func indexedCodePrefix(from filter: EntityStringFilter) -> String? {
        switch filter {
        case .equalTo(let value?), .hasPrefix(let value):
            return EntityPropertyFiltering.nonBlank(value)
        case .equalTo(nil), .notEqualTo, .contains, .hasSuffix:
            return nil
        }
    }

    private static func matches(_ entity: StopEntity, _ comparator: StopQueryComparator) -> Bool {
        switch comparator {
        case .name(let filter):
            return filter.matches(entity.name)
        case .code(let filter):
            return filter.matches(entity.code)
        case .regionIdentifier(let expected, let equal):
            return equal ? (entity.regionIdentifier == expected) : (entity.regionIdentifier != expected)
        }
    }

    private static func compare(
        _ lhs: StopEntity,
        _ rhs: StopEntity,
        keyPath: PartialKeyPath<StopEntity>
    ) -> ComparisonResult {
        switch keyPath {
        case \StopEntity.$name, \StopEntity.name:
            return EntityPropertyFiltering.compareOptionalStrings(lhs.name, rhs.name)
        case \StopEntity.$code, \StopEntity.code:
            return EntityPropertyFiltering.compareOptionalStrings(lhs.code, rhs.code)
        case \StopEntity.$regionIdentifier, \StopEntity.regionIdentifier:
            return EntityPropertyFiltering.compareValues(lhs.regionIdentifier, rhs.regionIdentifier)
        default:
            return .orderedSame
        }
    }
}
