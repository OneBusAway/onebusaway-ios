//
//  RouteEntity.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import CoreSpotlight
import OBAKitCore

/// A route the app is asked to open: its region, and its id there.
nonisolated struct RouteDestination: Equatable, Sendable {
    let regionID: Int
    let routeID: RouteID
}

/// A transit route, as Shortcuts, Siri and Spotlight see it. The route
/// counterpart of `StopEntity`.
///
/// Everything stored is a plain value, so the entity is `Sendable`. A route the
/// app has no copy of (see `RouteEntityMapping.entities(forIdentifiers:bookmarks:cachedRoute:)`)
/// has only `regionID` and `routeID`, and is titled with its route id.
///
/// App Entity types are extracted off the main actor; OBAKit defaults to `@MainActor`.
/// Strings come from `AppIntents.strings`; see `TrackBookmarkIntent` for why.
nonisolated public struct RouteEntity: IndexedEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("route_entity.type_name", defaultValue: "Route", table: "AppIntents")
    )
    public static let defaultQuery = RouteEntityQuery()

    let regionID: Int
    let routeID: RouteID
    /// `Route.displayName`: the short name riders know it by, else a longer one.
    let name: String?
    /// Matched from its start by search, so "4" finds 4, 40 and 44.
    let shortName: String?
    /// Where the route goes, as an agency's route list says it.
    let summary: String?
    let agencyName: String?

    public var id: String {
        RouteEntityMapping.identifier(regionID: regionID, routeID: routeID)
    }

    var destination: RouteDestination {
        RouteDestination(regionID: regionID, routeID: routeID)
    }

    /// The route's name, or "Route 1_100479" when the app has none.
    var title: String {
        name ?? String(
            format: OBALoc("route_entity.fallback_title_fmt", value: "Route %@", comment: "Title of a transit route in Shortcuts and Siri when the app has no name for it. The parameter is the route's ID, such as 1_100479."),
            routeID
        )
    }

    /// Where the route goes, then its agency, as the route rows join them.
    var subtitle: String? {
        let parts = [summary, agencyName].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: subtitle.map { "\($0)" })
    }

    /// Lets Spotlight match the route's number and where it goes as keywords,
    /// not only through the title and subtitle it shows.
    public var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        let keywords = [shortName, summary].compactMap { $0 }
        if !keywords.isEmpty {
            attributes.keywords = keywords
        }
        return attributes
    }
}

/// Offers the current region's routes: the ones the rider bookmarked first, then
/// the ones they recently opened, then every route in the stop cache, which a
/// region sync fills with the whole region. The rider's own come from the
/// app-group suite, like `StopEntityQuery`; the cache only through `routeCache`,
/// which `Application` sets at launch.
nonisolated public struct RouteEntityQuery: EntityStringQuery {
    /// The stop cache `Application` runs, which this query can't otherwise
    /// reach. Weak, so `Application` still owns it. Nil before launch finishes,
    /// and then the query offers the rider's own routes only.
    @MainActor static weak var routeCache: StopCacheRepository?

    private let userDefaultsProvider: @Sendable () -> UserDefaults?
    private let routeCacheProvider: @Sendable () async -> StopCacheRepository?

    public init() {
        self.userDefaultsProvider = Self.appGroupDefaults
        self.routeCacheProvider = { await MainActor.run { RouteEntityQuery.routeCache } }
    }

    init(
        userDefaultsProvider: @escaping @Sendable () -> UserDefaults?,
        routeCacheProvider: @escaping @Sendable () async -> StopCacheRepository?
    ) {
        self.userDefaultsProvider = userDefaultsProvider
        self.routeCacheProvider = routeCacheProvider
    }

    /// Without the app-group suite an id still resolves, from the cache or as
    /// a fallback entity, so a saved shortcut still opens its route.
    public func entities(for identifiers: [RouteEntity.ID]) async throws -> [RouteEntity] {
        let riderRoutes = userDefaultsProvider().map { RiderRoutes(store: UserDefaultsStore(userDefaults: $0)) } ?? RiderRoutes()
        let cache = await routeCacheProvider()
        return RouteEntityMapping.entities(forIdentifiers: identifiers, riderRoutes: riderRoutes) { destination in
            cache?.route(id: destination.routeID, regionId: destination.regionID)
        }
    }

    /// Without these the Shortcuts picker is empty.
    public func suggestedEntities() async throws -> [RouteEntity] {
        await suggested()
    }

    public func entities(matching string: String) async throws -> [RouteEntity] {
        RouteEntityMapping.matching(string, in: await suggested())
    }

    private func suggested() async -> [RouteEntity] {
        guard let defaults = userDefaultsProvider(),
              let regionID = defaults.object(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) as? Int else {
            return []
        }
        let riderRoutes = RiderRoutes(store: UserDefaultsStore(userDefaults: defaults))
        let cachedRoutes = await routeCacheProvider().map { RouteEntityMapping.cachedRoutes(in: $0, regionID: regionID) } ?? []
        return RouteEntityMapping.suggested(riderRoutes: riderRoutes, cachedRoutes: cachedRoutes, regionID: regionID)
    }

    private static func appGroupDefaults() -> UserDefaults? {
        guard let suite = Bundle.main.appGroup,
              let defaults = UserDefaults(suiteName: suite) else {
            Logger.error("Route entity query: app group UserDefaults unavailable; offering cached routes only by id.")
            return nil
        }
        return defaults
    }
}

/// Lets Spotlight ask for routes again from iOS 27, as `StopEntityQuery` does
/// for stops. Each method returns once the app's `RouteSpotlightIndexer` has
/// indexed the routes, because the system keeps the process alive only until
/// then, and throws if that failed. The app keeps its routes in one index, so
/// `indexDescription` isn't read.
@available(iOS 27.0, *)
nonisolated extension RouteEntityQuery: IndexedEntityQuery {
    public func reindexEntities(for identifiers: [RouteEntity.ID], indexDescription: CSSearchableIndexDescription) async throws {
        try await RouteSpotlightIndexer.reindexCurrent(.routes(identifiers))
    }

    public func reindexAllEntities(indexDescription: CSSearchableIndexDescription) async throws {
        try await RouteSpotlightIndexer.reindexCurrent(.all)
    }
}

/// What the rider's own lists hold about routes, in every region.
nonisolated struct RiderRoutes {
    var saved: [SavedRoute] = []
    var bookmarks: [Bookmark] = []
    var recent: [Route] = []
}

nonisolated extension RiderRoutes {
    init(store: UserDataStore) {
        self.init(saved: store.savedRoutes, bookmarks: store.bookmarks, recent: store.recentRoutes)
    }
}

/// The route entity's rules, as pure functions so they can be tested without
/// the app-group suite or a database.
nonisolated enum RouteEntityMapping {
    /// At most this many search results, so a short query doesn't flood the picker.
    static let searchResultLimit = 20

    /// The most cached routes the query reads, in pages of `cachePageSize`.
    /// The largest regions have a few thousand routes; this only bounds a
    /// cache that has gone wrong.
    static let cachedRouteLimit = 5_000
    static let cachePageSize = 500

    /// The entity's id. Saved shortcuts store it, so changing it orphans what
    /// they hold.
    static func identifier(regionID: Int, routeID: RouteID) -> String {
        "region_\(regionID)_route_\(routeID)"
    }

    /// Splits at the first `_route_` after the region, so a route id that
    /// itself contains `_route_` survives.
    static func destination(fromIdentifier identifier: String) -> RouteDestination? {
        let prefix = "region_"
        guard identifier.hasPrefix(prefix) else { return nil }
        let rest = identifier.dropFirst(prefix.count)
        guard let separator = rest.range(of: "_route_"),
              let regionID = Int(rest[..<separator.lowerBound]) else { return nil }
        let routeID = rest[separator.upperBound...]
        guard !routeID.isEmpty else { return nil }
        return RouteDestination(regionID: regionID, routeID: String(routeID))
    }

    static func entity(for route: Route, regionID: Int) -> RouteEntity {
        let name = route.displayName
        let summary = (route.distinctLongName ?? route.routeDescription)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty || $0 == name ? nil : $0 }
        let agencyName = route.agency?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return RouteEntity(
            regionID: regionID,
            routeID: route.id,
            name: name,
            shortName: nonBlank(route.shortName),
            summary: summary,
            agencyName: agencyName.flatMap { $0.isEmpty ? nil : $0 }
        )
    }

    /// The route of a trip bookmark: the bookmarked stop's copy of it where
    /// that has one, which carries its long name and agency, else the short
    /// name the bookmark kept.
    static func entity(for bookmark: Bookmark) -> RouteEntity? {
        guard bookmark.isTripBookmark, let routeID = bookmark.routeID else { return nil }
        if let route = bookmark.stop.routes?.first(where: { $0.id == routeID }) {
            return entity(for: route, regionID: bookmark.regionIdentifier)
        }
        let shortName = nonBlank(bookmark.routeShortName)
        return RouteEntity(regionID: bookmark.regionIdentifier, routeID: routeID, name: shortName, shortName: shortName, summary: nil, agencyName: nil)
    }

    /// Reads up to `cachedRouteLimit` of `regionID`'s cached routes.
    static func cachedRoutes(in cache: StopCacheRepository, regionID: Int) -> [Route] {
        var routes = [Route]()
        var cursor: RouteID?
        repeat {
            let page = cache.routes(regionId: regionID, after: cursor, limit: cachePageSize)
            routes += page.routes
            cursor = page.cursor
        } while cursor != nil && routes.count < cachedRouteLimit
        return Array(routes.prefix(cachedRouteLimit))
    }

    /// The routes the rider bookmarked in `regionID`, each once: those saved from
    /// the route's page by name, then those of trip bookmarks in store order.
    static func bookmarkedRoutes(_ riderRoutes: RiderRoutes, regionID: Int) -> [RouteEntity] {
        var seen = Set<RouteID>()
        let saved = riderRoutes.saved
            .filter { $0.regionIdentifier == regionID }
            .map { entity(for: $0.route, regionID: regionID) }
            .sorted(by: isOrderedByName)
        let tripBookmarked = riderRoutes.bookmarks
            .filter { $0.regionIdentifier == regionID }
            .compactMap { entity(for: $0) }
        return (saved + tripBookmarked).filter { seen.insert($0.routeID).inserted }
    }

    /// `regionID`'s bookmarked routes, then its recent ones, newest first, then
    /// its cached ones by name ("2" before "10"), each route once.
    static func suggested(riderRoutes: RiderRoutes, cachedRoutes: [Route], regionID: Int?) -> [RouteEntity] {
        guard let regionID else { return [] }
        let bookmarked = bookmarkedRoutes(riderRoutes, regionID: regionID)
        var seen = Set(bookmarked.map(\.routeID))
        let recent = riderRoutes.recent
            .filter { $0.regionIdentifier == regionID && seen.insert($0.id).inserted }
            .map { entity(for: $0, regionID: regionID) }
        let cached = cachedRoutes
            .filter { seen.insert($0.id).inserted }
            .map { entity(for: $0, regionID: regionID) }
            .sorted(by: isOrderedByName)
        return bookmarked + recent + cached
    }

    /// Looks each id up in the cache, then among the rider's own routes, in any
    /// region, so a shortcut saved in another region still names its route
    /// and `Application.queueOrOpenRoute(_:)` can say why it won't open. An id
    /// the app has no copy of still opens, as a fallback entity titled with
    /// its route id. An id that doesn't parse is dropped.
    static func entities(
        forIdentifiers identifiers: [String],
        riderRoutes: RiderRoutes,
        cachedRoute: (RouteDestination) -> Route?
    ) -> [RouteEntity] {
        identifiers.compactMap { identifier in
            guard let destination = destination(fromIdentifier: identifier) else {
                Logger.warn("Route entity id \(identifier) doesn't name a region and route; dropping it.")
                return nil
            }
            // A trip bookmark goes last: it may have kept only the short name.
            let route = cachedRoute(destination)
                ?? riderRoutes.saved.first { $0.regionIdentifier == destination.regionID && $0.route.id == destination.routeID }?.route
                ?? riderRoutes.recent.first { $0.regionIdentifier == destination.regionID && $0.id == destination.routeID }
            if let route {
                return entity(for: route, regionID: destination.regionID)
            }
            let bookmarked = riderRoutes.bookmarks.lazy
                .filter { $0.regionIdentifier == destination.regionID && $0.routeID == destination.routeID }
                .compactMap { entity(for: $0) }
                .first
            return bookmarked ?? RouteEntity(regionID: destination.regionID, routeID: destination.routeID, name: nil, shortName: nil, summary: nil, agencyName: nil)
        }
    }

    /// The first `searchResultLimit` of `entities` that match `query`.
    static func matching(_ query: String, in entities: [RouteEntity]) -> [RouteEntity] {
        Array(entities.lazy.filter { matches(query, $0) }.prefix(searchResultLimit))
    }

    static func matches(_ query: String, _ entity: RouteEntity) -> Bool {
        match(query, entity) != nil
    }

    /// What a query found a route by.
    nonisolated enum Match {
        case name
        case place
    }

    /// A query of several words can also match word by word, so "44 ballard" finds
    /// the 44 that goes to Ballard. It then counts as found by name if any word was.
    static func match(_ query: String, _ entity: RouteEntity) -> Match? {
        if let match = matchWhole(query, entity) { return match }
        let words = query.split(whereSeparator: \.isWhitespace)
        guard words.count > 1 else { return nil }
        var result = Match.place
        for word in words {
            guard let match = matchWhole(String(word), entity) else { return nil }
            if match == .name { result = .name }
        }
        return result
    }

    /// A short name matches from its start, so "4" doesn't find 14. Where the
    /// route goes, and the name of a route with no short name (a ferry's
    /// "Seattle - Bainbridge Island"), match anywhere. All of them ignore case
    /// and diacritics (KiedyBus riders search Polish names), and read the digits
    /// an Arabic keyboard types.
    private static func matchWhole(_ query: String, _ entity: RouteEntity) -> Match? {
        if let shortName = entity.shortName {
            if shortName.localizedStandardRange(of: query)?.lowerBound == shortName.startIndex {
                return .name
            }
        } else if entity.name?.localizedStandardContains(query) == true {
            return .name
        }
        return entity.summary?.localizedStandardContains(query) == true ? .place : nil
    }

    static func isOrderedByName(_ lhs: RouteEntity, _ rhs: RouteEntity) -> Bool {
        switch lhs.title.localizedStandardCompare(rhs.title) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: lhs.routeID < rhs.routeID
        }
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
