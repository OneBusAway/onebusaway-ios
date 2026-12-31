//
//  RouteEntityQueryTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class RouteEntityQueryTests: OBATestCase {

    private var cache: StopCacheRepository!

    override init() async throws {
        try await super.init()
        cache = StopCacheRepository(database: try StopCacheDatabase(inMemory: true))
    }

    private func makeQuery(withCache: Bool = true, withDefaults: Bool = true) -> RouteEntityQuery {
        let suite = userDefaultsSuiteName
        let repository = withCache ? self.cache : nil
        return RouteEntityQuery(
            userDefaultsProvider: { withDefaults ? UserDefaults(suiteName: suite) : nil },
            routeCacheProvider: { repository }
        )
    }

    private func setCurrentRegion(_ regionID: Int) {
        userDefaults.set(regionID, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
    }

    /// Caches `routes` the way the map and a region sync do: as the routes of a stop.
    private func cacheRoutes(_ routes: [Route], regionID: Int) {
        let stop = Stop(id: "\(regionID)_stop", name: "Stop", code: "", location: CLLocation(latitude: 47.6, longitude: -122.3), regionIdentifier: regionID)
        stop.routes = routes
        cache.saveStops([stop], regionId: regionID)
    }

    private func route(_ id: RouteID, _ shortName: String, description: String? = nil) throws -> Route {
        try RouteEntityMappingTests.makeRoute(id: id, shortName: shortName, description: description)
    }

    /// Offering only bookmarked routes would leave the picker empty here.
    @Test func `Suggestions offer the current region's cached routes by name`() async throws {
        setCurrentRegion(1)
        cacheRoutes([try route("1_10", "10"), try route("1_2", "2"), try route("1_44", "44")], regionID: 1)
        cacheRoutes([try route("2_7", "7")], regionID: 2)

        let suggested = try await makeQuery().suggestedEntities()

        #expect(suggested.map(\.id) == ["region_1_route_1_2", "region_1_route_1_10", "region_1_route_1_44"])
    }

    @Test func `Search finds cached routes by short name and where they go`() async throws {
        setCurrentRegion(1)
        cacheRoutes([try route("1_44", "44", description: "ballard/montlake"), try route("1_4", "4"), try route("1_14", "14")], regionID: 1)
        let query = makeQuery()

        #expect(try await query.entities(matching: "4").map(\.routeID) == ["1_4", "1_44"])
        #expect(try await query.entities(matching: "Ballard").map(\.routeID) == ["1_44"])
    }

    /// Read from the app group, so Shortcuts has them before the app launches.
    @Test func `Saved and recent routes are suggested first, and their ids resolve without the cache`() async throws {
        setCurrentRegion(1)
        cacheRoutes([try route("1_2", "2")], regionID: 1)
        let store = UserDefaultsStore(userDefaults: userDefaults)
        store.addRecentRoute(try RouteEntityMappingTests.makeRoute(id: "1_10", shortName: "10", region: 1))
        store.add(savedRoute: try SavedRoutesStoreTests.makeSavedRoute("1_44", shortName: "44"))

        #expect(try await makeQuery().suggestedEntities().map(\.title) == ["44", "10", "2"])
        let resolved = try await makeQuery(withCache: false).entities(for: ["region_1_route_1_10", "region_1_route_1_44"])
        #expect(resolved.map(\.title) == ["10", "44"])
    }

    /// Spotlight and saved shortcuts can name a route in any region.
    @Test func `An id resolves from the cache of the region it names`() async throws {
        setCurrentRegion(1)
        cacheRoutes([try route("2_7", "7", description: "Plac Wolności")], regionID: 2)

        let resolved = try await makeQuery().entities(for: ["region_2_route_2_7", "region_1_route_2_7"])

        #expect(resolved.map(\.title) == ["7", "Route 2_7"])
        #expect(resolved.first?.subtitle == "Plac Wolności")
    }

    /// Before launch finishes `Application` hasn't handed over its cache.
    @Test func `Without the cache, suggestions are bookmarked routes and ids fall back`() async throws {
        setCurrentRegion(1)
        cacheRoutes([try route("1_44", "44")], regionID: 1)
        let query = makeQuery(withCache: false)

        #expect(try await query.suggestedEntities().isEmpty)
        #expect(try await query.entities(for: ["region_1_route_1_44"]).map(\.title) == ["Route 1_44"])
    }

    /// A saved shortcut still opens its route without the app-group suite.
    @Test func `Without the app group, ids still resolve but nothing is suggested`() async throws {
        setCurrentRegion(1)
        cacheRoutes([try route("1_44", "44")], regionID: 1)
        let query = makeQuery(withDefaults: false)

        #expect(try await query.suggestedEntities().isEmpty)
        #expect(try await query.entities(matching: "44").isEmpty)
        #expect(try await query.entities(for: ["region_1_route_1_44"]).map(\.title) == ["44"])
    }
}
