//
//  SavedRoutesModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// `Application.savedRoutes`, and the button and rows that show it.
@MainActor
@Suite(.serialized)
final class SavedRoutesModelTests: OBATestCase {

    private var application: Application!
    private var model: SavedRoutesModel { application.savedRoutes }
    private var store: UserDataStore { application.userDataStore }

    /// Puget Sound, region 1.
    override init() async throws {
        try await super.init()
        let dataLoader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
    }

    private func makeRoute(_ id: RouteID, _ shortName: String, longName: String? = nil, agencyName: String? = nil) throws -> Route {
        try RouteEntityMappingTests.makeRoute(id: id, shortName: shortName, longName: longName, agencyName: agencyName)
    }

    private func save(_ route: Route, region: Int = 1) {
        store.add(savedRoute: SavedRoute(regionIdentifier: region, route: route))
    }

    // MARK: - The list

    @Test func `Routes are listed by name, with numbers in order`() throws {
        for (id, shortName) in [("1_a", "E Line"), ("1_b", "44"), ("1_c", "8")] {
            save(try makeRoute(id, shortName))
        }

        #expect(model.routes.map(\.route.shortName) == ["8", "44", "E Line"])
    }

    @Test func `Only the current region's routes are listed, and a new region brings its own`() throws {
        let tampa = Fixtures.tampaRegion
        save(try makeRoute("1_44", "44"))
        save(try makeRoute("hart_5", "5"), region: tampa.regionIdentifier)
        #expect(model.routes.map(\.route.id) == ["1_44"])

        application.regionsService.currentRegion = tampa

        #expect(model.routes.map(\.route.id) == ["hart_5"])
    }

    @Test func `Deleting a route in the middle leaves the others`() throws {
        for (id, shortName) in [("1_1", "1"), ("1_2", "2"), ("1_3", "3")] {
            save(try makeRoute(id, shortName))
        }

        model.delete(model.routes[1])

        #expect(model.routes.map(\.route.id) == ["1_1", "1_3"])
        #expect(store.savedRoutes.map(\.route.id) == ["1_1", "1_3"])
    }

    /// `queueOrOpenRoute(_:isUIReady:)` holds the route until there's a root UI,
    /// which this test has none of.
    @Test func `Opening a route asks for it in its own region`() throws {
        for (id, shortName) in [("1_1", "1"), ("1_2", "2"), ("1_3", "3")] {
            save(try makeRoute(id, shortName))
        }

        model.open(model.routes[1])

        #expect(application.pendingRouteDestination == RouteDestination(regionID: 1, routeID: "1_2"))
    }

    @Test func `A row says where the route goes, then who runs it`() throws {
        let named = try makeRoute("1_44", "44", longName: "Ballard - Montlake", agencyName: "Metro Transit")
        let described = try RouteEntityMappingTests.makeRoute(id: "1_8", shortName: "8", description: "Uptown", agencyName: "Metro Transit")
        let bare = try makeRoute("1_9", "9")

        #expect(SavedRouteRows.subtitle(for: named) == "Ballard - Montlake · Metro Transit")
        #expect(SavedRouteRows.subtitle(for: described) == "Uptown · Metro Transit")
        #expect(SavedRouteRows.subtitle(for: bare) == nil)
    }

    // MARK: - The stored copy

    @Test func `Opening a saved route's page updates its stored name and agency`() throws {
        save(try makeRoute("1_44", "44"))

        model.refresh(with: try makeRoute("1_44", "44 Rapid"))
        #expect(model.routes.map(\.route.shortName) == ["44 Rapid"])

        model.refresh(with: try makeRoute("1_44", "44 Rapid", agencyName: "Metro Transit"))
        #expect(model.routes.first?.route.agency?.name == "Metro Transit")
        #expect(store.savedRoutes.count == 1)
    }

    @Test func `Opening a page writes nothing when the route is unchanged or isn't saved`() throws {
        let route = try Fixtures.loadRESTAPIPayload(type: Route.self, fileName: "route_hart_5.json")
        save(route)
        let posted = NotificationCounter([.savedRoutesDidChange], object: store)

        model.refresh(with: route)
        model.refresh(with: try makeRoute("1_8", "8"))

        #expect(posted.names.isEmpty)
        #expect(model.routes.map(\.route.id) == [route.id])
    }

    // MARK: - The button

    /// Decoded without a region, as in this fixture, a route is saved in the
    /// current one.
    @Test func `The button saves the route, then deletes it, and speaks each outcome`() throws {
        let route = try makeRoute("1_44", "44")
        var spoken: [String] = []
        let button = SavedRouteButton(route: route, model: model) { spoken.append($0) }
        #expect(SavedRouteButton.title(isSaved: model.isSaved(route)) == "Add Bookmark")

        button.toggle()
        #expect(model.routes.map(\.id) == ["1/1_44"])
        #expect(SavedRouteButton.title(isSaved: model.isSaved(route)) == "Delete Bookmark")

        button.toggle()
        #expect(model.routes.isEmpty)
        #expect(spoken == ["Added Bookmark", "Deleted Bookmark"])
    }

    @Test func `A save that fails says nothing, and the button still offers to add`() throws {
        let failing = try #require(store as? UserDefaultsStore)
        failing.simulatedPersistenceError = NSError(domain: "test.persistence", code: 500)
        let route = try makeRoute("1_44", "44")
        var spoken: [String] = []

        SavedRouteButton(route: route, model: model) { spoken.append($0) }.toggle()

        #expect(spoken.isEmpty)
        #expect(!model.isSaved(route))
    }
}
