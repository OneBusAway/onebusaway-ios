//
//  RecentRoutesStoreTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// `UserDefaultsStore`'s recent routes.
@MainActor
@Suite(.serialized)
final class RecentRoutesStoreTests: OBATestCase {

    private var store: UserDefaultsStore!

    override init() async throws {
        try await super.init()
        store = UserDefaultsStore(userDefaults: userDefaults)
    }

    /// What the next launch would read.
    private var reloaded: UserDefaultsStore { UserDefaultsStore(userDefaults: userDefaults) }

    private func open(_ id: RouteID, shortName: String? = nil, region: Int? = 1) throws {
        store.addRecentRoute(try RouteEntityMappingTests.makeRoute(id: id, shortName: shortName ?? id, region: region))
    }

    /// The API service tags what it decodes with its region, which is the only
    /// place a recent route's region is kept.
    @Test func `A route from the API keeps its region, name, color and agency after a reload`() throws {
        let data = Fixtures.loadData(file: "stops_for_route_1_102574.json")
        let stopsForRoute = try JSONDecoder.RESTDecoder(regionIdentifier: 1).decode(RESTAPIResponse<StopsForRoute>.self, from: data).entry
        let route = try #require(stopsForRoute.route)
        try #require(route.color != nil)

        store.addRecentRoute(route)

        let stored = try #require(reloaded.recentRoutes(in: Fixtures.pugetSoundRegion).first)
        #expect(stored.regionIdentifier == 1)
        #expect(stored == route)
        #expect(stored.agency?.name == "Metro Transit")
    }

    @Test func `Opening a route again moves it first and replaces its stored copy`() throws {
        try open("1_8")
        try open("1_44", shortName: "44")
        try open("1_10")

        try open("1_44", shortName: "44 Express")

        #expect(reloaded.recentRoutes.map(\.shortName) == ["44 Express", "1_10", "1_8"])
    }

    /// Route IDs are only unique within a region.
    @Test func `The same route ID in two regions is two routes, each listed in its own`() throws {
        try open("1_44", shortName: "Puget", region: 1)
        try open("1_44", shortName: "Tampa", region: 0)

        #expect(reloaded.recentRoutes.map(\.shortName) == ["Tampa", "Puget"])
        #expect(reloaded.recentRoutes(in: Fixtures.pugetSoundRegion).map(\.shortName) == ["Puget"])
        #expect(reloaded.recentRoutes(in: Fixtures.tampaRegion).map(\.shortName) == ["Tampa"])
        #expect(reloaded.recentRoutes(in: nil).isEmpty)
    }

    /// Kept, it would take a place in the list and never be shown.
    @Test func `A route with no region isn't kept`() throws {
        try open("1_8")
        try open("1_44", region: nil)

        #expect(reloaded.recentRoutes.map(\.id) == ["1_8"])
    }

    @Test func `Only the newest routes are kept, up to the maximum`() throws {
        let ids = (0...store.maximumRecentRoutesCount).map { "1_\($0)" }
        for id in ids {
            try open(id)
        }

        #expect(reloaded.recentRoutes.map(\.id) == ids.dropFirst().reversed())
        #expect(store.maximumRecentRoutesCount == 20)
    }

    @Test func `One unreadable entry is skipped, and opening another route keeps the rest`() throws {
        for id in ["1_1", "1_2", "1_3"] {
            try open(id)
        }
        let key = UserDefaultsStore.UserDefaultsKeys.recentRoutes
        let data = try #require(userDefaults.data(forKey: key))
        var entries = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]])
        entries[1].removeValue(forKey: "id")
        userDefaults.set(try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0), forKey: key)

        #expect(reloaded.recentRoutes.map(\.id) == ["1_3", "1_1"])

        try open("1_4")
        #expect(reloaded.recentRoutes.map(\.id) == ["1_4", "1_3", "1_1"])
    }

    @Test func `Deleting a region's recent routes leaves the other regions', in order`() throws {
        for (id, region) in [("1_8", 1), ("c_1", 1500), ("1_44", 1)] {
            try open(id, region: region)
        }

        store.deleteRecentRoutes(inRegion: 1500)

        #expect(reloaded.recentRoutes.map(\.id) == ["1_44", "1_8"])
    }

    @Test func `Clearing the recent routes leaves the saved ones`() throws {
        try open("1_44")
        store.add(savedRoute: try SavedRoutesStoreTests.makeSavedRoute("1_44"))

        store.deleteAllRecentRoutes()

        #expect(reloaded.recentRoutes.isEmpty)
        #expect(reloaded.savedRoutes.map(\.route.id) == ["1_44"])
    }
}
