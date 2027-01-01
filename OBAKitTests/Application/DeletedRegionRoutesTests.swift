//
//  DeletedRegionRoutesTests.swift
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

/// What deleting a custom region does to the routes the rider saved or opened there.
@MainActor
@Suite(.serialized)
final class DeletedRegionRoutesTests: OBATestCase {

    /// Puget Sound, region 1, is current. Deletes a custom region that has
    /// `regionIdentifier`, after saving and opening one of its routes and one of
    /// Puget Sound's.
    private func deleteCustomRegion(_ regionIdentifier: RegionIdentifier) async throws -> UserDataStore {
        let custom = Region(
            name: "Custom Region",
            OBABaseURL: try #require(URL(string: "https://example.com")),
            coordinateRegion: .init(Fixtures.customMinneapolisRegion.serviceRect),
            contactEmail: "contact@example.com",
            regionIdentifier: regionIdentifier
        )
        let files = MockRegionsFileStorage()
        files.storedCustomRegions = [custom]
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name), regionsFileStorage: files)
        let store: UserDataStore = application.userDataStore
        for (id, region) in [("1_44", 1), ("c_1", regionIdentifier)] {
            let route = try RouteEntityMappingTests.makeRoute(id: id, shortName: id, region: region)
            store.add(savedRoute: SavedRoute(regionIdentifier: region, route: route))
            store.addRecentRoute(route)
        }

        try await application.regionsService.delete(customRegion: custom)
        try #require(files.storedCustomRegions.isEmpty)
        return store
    }

    /// Nothing could show them again, and a later custom region can be given the same identifier.
    @Test func `Deleting a custom region deletes its saved and recent routes, and no other region's`() async throws {
        let store = try await deleteCustomRegion(1500)

        #expect(store.savedRoutes.map(\.route.id) == ["1_44"])
        #expect(store.recentRoutes.map(\.id) == ["1_44"])
    }

    /// A link can add a custom region under a server region's identifier, here Tampa's.
    @Test func `Routes stay when a server region has the same identifier`() async throws {
        let store = try await deleteCustomRegion(Fixtures.tampaRegion.regionIdentifier)

        #expect(store.savedRoutes.map(\.route.id) == ["1_44", "c_1"])
        #expect(store.recentRoutes.map(\.id) == ["c_1", "1_44"])
    }
}
