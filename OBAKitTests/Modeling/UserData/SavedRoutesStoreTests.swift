//
//  SavedRoutesStoreTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// `UserDefaultsStore`'s saved routes.
@MainActor
@Suite(.serialized)
final class SavedRoutesStoreTests: OBATestCase {

    private var store: UserDefaultsStore!

    override init() async throws {
        try await super.init()
        store = UserDefaultsStore(userDefaults: userDefaults)
    }

    /// What the next launch would read.
    private var reloaded: [SavedRoute] {
        UserDefaultsStore(userDefaults: userDefaults).savedRoutes
    }

    static func makeSavedRoute(_ id: RouteID, region: Int = 1, shortName: String? = nil) throws -> SavedRoute {
        SavedRoute(regionIdentifier: region, route: try RouteEntityMappingTests.makeRoute(id: id, shortName: shortName ?? id))
    }

    /// The server sends a route with only its agency's ID; the agency itself comes
    /// from the response's references. A row shows the agency's name, so it has to
    /// be stored with the route.
    @Test func `A saved route keeps its name, colors and agency after a reload`() throws {
        let route = try Fixtures.loadRESTAPIPayload(type: Route.self, fileName: "route_hart_5.json")

        #expect(store.add(savedRoute: SavedRoute(regionIdentifier: 0, route: route)))

        let saved = try #require(reloaded.first)
        #expect(saved.regionIdentifier == 0)
        #expect(saved.route == route)
        #expect(saved.route.shortName == "5")
        #expect(saved.route.longName == "40th Street")
        #expect(saved.route.color?.toHex == route.color?.toHex)
        #expect(saved.route.color != nil)
        #expect(saved.route.agency?.name == "Hillsborough Area Regional Transit")
    }

    @Test func `Saving a route again replaces its stored copy, in place`() throws {
        store.add(savedRoute: try Self.makeSavedRoute("1_8", shortName: "8"))
        store.add(savedRoute: try Self.makeSavedRoute("1_44", shortName: "44"))

        store.add(savedRoute: try Self.makeSavedRoute("1_8", shortName: "8 Express"))

        #expect(reloaded.map(\.route.shortName) == ["8 Express", "44"])
    }

    /// Route IDs are only unique within a region.
    @Test func `The same route ID in two regions is two saved routes`() throws {
        store.add(savedRoute: try Self.makeSavedRoute("1_44", region: 1))
        store.add(savedRoute: try Self.makeSavedRoute("1_44", region: 2))
        #expect(reloaded.map(\.regionIdentifier) == [1, 2])

        store.delete(savedRoute: try Self.makeSavedRoute("1_44", region: 1))

        #expect(reloaded.map(\.regionIdentifier) == [2])
    }

    @Test func `Deleting a region's routes leaves the other regions' and posts one change`() throws {
        for (id, region) in [("1_44", 1), ("c_1", 1500), ("1_8", 1), ("c_2", 1500)] {
            store.add(savedRoute: try Self.makeSavedRoute(id, region: region))
        }
        let posted = NotificationCounter([.savedRoutesDidChange], object: store)

        #expect(store.deleteSavedRoutes(inRegion: 1500))
        #expect(reloaded.map(\.route.id) == ["1_44", "1_8"])
        #expect(posted.names.count == 1)

        #expect(store.deleteSavedRoutes(inRegion: 1500))
        #expect(posted.names.count == 1)
    }

    /// Decoded as one array, the bad entry would empty the list, and the next save
    /// would write that empty list over the other routes.
    @Test func `One unreadable entry is skipped, and saving another route keeps the rest`() throws {
        for id in ["1_1", "1_2", "1_3"] {
            store.add(savedRoute: try Self.makeSavedRoute(id))
        }
        let key = UserDefaultsStore.UserDefaultsKeys.savedRoutes
        let data = try #require(userDefaults.data(forKey: key))
        var entries = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]])
        entries[1]["route"] = "not a route"
        userDefaults.set(try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0), forKey: key)

        #expect(reloaded.map(\.route.id) == ["1_1", "1_3"])

        store.add(savedRoute: try Self.makeSavedRoute("1_4"))
        #expect(reloaded.map(\.route.id) == ["1_1", "1_3", "1_4"])
    }

    /// `.bookmarksDidChange` makes the widget, the watch and Spotlight redo their
    /// bookmarks, none of which a saved route changes.
    @Test func `Each change posts its own notification, and not the bookmarks one`() throws {
        let posted = NotificationCounter([.savedRoutesDidChange, .bookmarksDidChange], object: store)

        store.add(savedRoute: try Self.makeSavedRoute("1_44"))
        #expect(posted.names == [.savedRoutesDidChange])

        store.delete(savedRoute: try Self.makeSavedRoute("1_44"))
        #expect(posted.names == [.savedRoutesDidChange, .savedRoutesDidChange])
    }

    @Test func `A write that fails changes nothing, and says so`() throws {
        let saved = try Self.makeSavedRoute("1_44")
        store.add(savedRoute: saved)
        let posted = NotificationCounter([.savedRoutesDidChange], object: store)
        store.simulatedPersistenceError = NSError(domain: "test.persistence", code: 500)

        let added = store.add(savedRoute: try Self.makeSavedRoute("1_8"))
        let deleted = store.delete(savedRoute: saved)
        let deletedRegion = store.deleteSavedRoutes(inRegion: 1)

        #expect(!added)
        #expect(!deleted)
        #expect(!deletedRegion)
        #expect(posted.names.isEmpty)
        #expect(reloaded.map(\.route.id) == ["1_44"])
    }
}

/// Records which of `names` were posted by `object`, in order.
@MainActor
final class NotificationCounter: NSObject {
    private(set) var names: [Notification.Name] = []

    init(_ names: [Notification.Name], object: AnyObject) {
        super.init()
        for name in names {
            NotificationCenter.default.addObserver(self, selector: #selector(record), name: name, object: object)
        }
    }

    @objc private func record(_ notification: Notification) {
        names.append(notification.name)
    }
}
