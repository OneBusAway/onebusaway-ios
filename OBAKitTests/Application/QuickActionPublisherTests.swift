//
//  QuickActionPublisherTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// When the Home Screen quick action menu is written.
@Suite(.serialized)
final class QuickActionPublisherTests: OBATestCase {
    /// Every menu the publisher wrote, as the stop IDs in it.
    private final class Writes {
        var menus: [[StopID]] = []

        func record(_ items: [UIApplicationShortcutItem]) {
            menus.append(items.map { $0.userInfo?[StopQuickAction.UserInfoKeys.stopID] as? String ?? "?" })
        }
    }

    private let puget = Fixtures.pugetSoundRegion
    private var regionID: Int?

    private func makePublisher(store: UserDataStore, writes: Writes) -> QuickActionPublisher {
        QuickActionPublisher(userDataStore: store, currentRegionID: { [unowned self] in regionID }, publish: writes.record)
    }

    private func stop(_ id: StopID, region: Int = 1) -> Stop {
        Stop(id: id, name: "Stop \(id)", regionIdentifier: region)
    }

    override init() async throws {
        try await super.init()
        regionID = puget.regionIdentifier
    }

    /// An empty menu is written too: it's what replaces items an older version left (#182).
    @Test func `It writes the menu when created, even an empty one`() {
        let writes = Writes()
        let publisher = makePublisher(store: UserDefaultsStore(userDefaults: userDefaults), writes: writes)

        #expect(writes.menus == [[]])
        #expect(publisher.published == [])
    }

    @Test func `A bookmark change rewrites the menu`() {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let writes = Writes()
        let publisher = makePublisher(store: store, writes: writes)

        let bookmark = Bookmark(name: "Work", regionIdentifier: puget.regionIdentifier, stop: stop("1_1"))
        store.add(bookmark)
        #expect(writes.menus == [[], ["1_1"]])

        store.delete(bookmark: bookmark)
        #expect(writes.menus == [[], ["1_1"], []])
        withExtendedLifetime(publisher) {}
    }

    @Test func `A recent stop change rewrites the menu`() {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let writes = Writes()
        let publisher = makePublisher(store: store, writes: writes)

        store.addRecentStop(stop("1_1"), region: puget)
        store.addRecentStop(stop("1_2"), region: puget)
        #expect(writes.menus == [[], ["1_1"], ["1_2", "1_1"]])

        store.deleteAllRecentStops()
        #expect(writes.menus.last == [])
        withExtendedLifetime(publisher) {}
    }

    /// Viewing a stop rewrites the recent stops even when the order stays the same.
    @Test func `An unchanged menu isn't written again`() {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let writes = Writes()
        let publisher = makePublisher(store: store, writes: writes)

        store.addRecentStop(stop("1_1"), region: puget)
        store.addRecentStop(stop("1_1"), region: puget)
        publisher.refresh()

        #expect(writes.menus == [[], ["1_1"]])
    }

    @Test func `Another store's changes don't touch the menu`() {
        let writes = Writes()
        let publisher = makePublisher(store: UserDefaultsStore(userDefaults: userDefaults), writes: writes)

        let other = UserDefaultsStore(userDefaults: buildUserDefaults(suiteName: "\(userDefaultsSuiteName).other"))
        other.addRecentStop(stop("1_1"), region: puget)
        other.add(Bookmark(name: "Work", regionIdentifier: puget.regionIdentifier, stop: stop("1_2")))

        #expect(writes.menus == [[]])
        withExtendedLifetime(publisher) {}
    }

    /// A region change doesn't post either notification, so `Application` refreshes the menu itself.
    @Test func `A region change rewrites the menu for the new region`() {
        let app = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name))
        app.userDataStore.add(Bookmark(name: "Work", regionIdentifier: puget.regionIdentifier, stop: stop("1_1")), to: nil)
        let writes = Writes()
        app.quickActionPublisher = makePublisher(store: app.userDataStore, writes: writes)
        #expect(writes.menus == [["1_1"]])

        regionID = nil
        app.regionsService(app.regionsService, updatedRegion: puget)
        #expect(writes.menus == [["1_1"], []])
    }
}
