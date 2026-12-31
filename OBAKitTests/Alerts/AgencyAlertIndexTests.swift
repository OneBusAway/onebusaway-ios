//
//  AgencyAlertIndexTests.swift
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

/// Which agency alerts mark a trip bookmark, a saved stop and a route, looked up
/// in the index the store builds when its alerts change.
@Suite(.serialized)
final class AgencyAlertIndexTests: OBATestCase {

    // Stop 1_10914 and routes that serve it, as the feed names them.
    private let stopID = "10914"
    private let route49 = "100447"
    private let route43 = "100223"
    private let route44 = "100224"

    private let fixtureFile = "arrivals-and-departures-for-stop-1_10914.json"

    private func fixtureStop() throws -> Stop {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile)
        let stop = try #require(arrivals.arrivalsAndDepartures.first?.stop)
        try #require(stop.routeIDs.contains("1_\(route44)"))
        return stop
    }

    /// A route 49 trip bookmark at stop 1_10914.
    private func tripBookmark() throws -> Bookmark {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile)
        let arrivalDeparture = try #require(arrivals.arrivalsAndDepartures.first)
        let bookmark = try #require(Bookmark(name: "Route 49", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture))
        try #require(bookmark.isTripBookmark && bookmark.routeID == "1_\(route49)")
        return bookmark
    }

    private func savedStop() throws -> Bookmark {
        Bookmark(name: "Campus Pkwy", regionIdentifier: pugetSoundRegionIdentifier, stop: try fixtureStop())
    }

    private func makeIndex(_ entities: [TransitRealtime_FeedEntity]) throws -> AgencyAlertIndex {
        AgencyAlertIndex(alerts: try AgencyAlertFeed.alerts(entities))
    }

    private func entity(_ id: String, _ targets: [AgencyAlertFeed.Target], from start: Date? = nil, until end: Date? = nil) -> TransitRealtime_FeedEntity {
        AgencyAlertFeed.entity(id, title: id, targets, from: start, until: end)
    }

    // MARK: - Trip bookmarks

    @Test func `A trip bookmark is marked by its route at its stop, not by another route there or its route at another stop`() throws {
        let index = try makeIndex([
            entity("here", [.route(route49, at: stopID)]),
            entity("other-route", [.route(route43, at: stopID)]),
            entity("elsewhere", [.route(route49, at: "10911")])
        ])

        let trip = try tripBookmark()

        #expect(index.alerts(for: trip).map(\.id) == ["here"])
    }

    @Test func `A trip bookmark is marked by an alert for its whole route or its whole stop`() throws {
        let index = try makeIndex([
            entity("route", [.route(route49)]),
            entity("other", [.route(route43)]),
            entity("stop", [.stop(stopID)])
        ])

        let trip = try tripBookmark()

        #expect(index.alerts(for: trip).map(\.id) == ["route", "stop"])
    }

    // MARK: - Saved stops

    @Test func `A saved stop is marked by its own alerts and its routes', and not by a route that doesn't stop there`() throws {
        let index = try makeIndex([
            entity("stop", [.stop(stopID)]),
            entity("route43", [.route(route43)]),
            entity("route44-here", [.route(route44, at: stopID)]),
            entity("route44-elsewhere", [.route(route44, at: "10911")]),
            entity("not-here", [.route("100001")])
        ])

        let saved = try savedStop()

        #expect(index.alerts(for: saved).map(\.id) == ["stop", "route43", "route44-here"])
    }

    /// The routes a rider hid at a stop leave its departures, so they leave its
    /// alerts too. The stop's own alert stays.
    @Test func `A route the rider hid at a saved stop marks it with nothing`() throws {
        let index = try makeIndex([
            entity("stop", [.stop(stopID)]),
            entity("route44", [.route(route44)]),
            entity("route44-here", [.route(route44, at: stopID)])
        ])

        let saved = try savedStop()
        let hidden = "1_\(route44)"
        let alerts = index.alerts(for: saved, showingRoute: { $0 != hidden })

        #expect(alerts.map(\.id) == ["stop"])
    }

    // MARK: - Agency-wide and active

    @Test func `An alert for the whole agency marks no bookmark and no route`() throws {
        let index = try makeIndex([entity("agency", [.agency])])

        let trip = try tripBookmark()
        let saved = try savedStop()

        #expect(index.alerts(for: trip).isEmpty)
        #expect(index.alerts(for: saved).isEmpty)
        #expect(index.alerts(forRoute: "1_\(route49)").isEmpty)
    }

    /// The index keeps alerts whatever their dates, so the same one answers for
    /// the moment it is asked.
    @Test func `Only the alerts active at the time asked mark anything`() throws {
        let now = Date()
        let index = try makeIndex([
            entity("ended", [.route(route49)], from: now.addingTimeInterval(-7_200), until: now.addingTimeInterval(-3_600)),
            entity("now", [.route(route49)], from: now.addingTimeInterval(-3_600), until: now.addingTimeInterval(3_600)),
            entity("later", [.route(route49)], from: now.addingTimeInterval(3_600), until: now.addingTimeInterval(7_200))
        ])
        let trip = try tripBookmark()

        #expect(index.alerts(for: trip, activeAt: now).map(\.id) == ["now"])
        #expect(index.alerts(for: trip, activeAt: now.addingTimeInterval(5_400)).map(\.id) == ["later"])
        #expect(index.alerts(forRoute: "1_\(route49)", activeAt: now).map(\.id) == ["now"])
    }

    // MARK: - Routes

    @Test func `A route's alerts are those for the whole route and for its stops, each once, in the store's order`() throws {
        let index = try makeIndex([
            entity("stops", [.route(route49, at: stopID), .route(route49, at: "10911")]),
            entity("other", [.route(route43)]),
            entity("whole", [.route(route49)]),
            entity("stop-only", [.stop(stopID)])
        ])

        #expect(index.alerts(forRoute: "1_\(route49)").map(\.id) == ["stops", "whole"])
    }

    // MARK: - The store's index

    @Test @MainActor func `The store builds its index again once its alerts change, and not before`() throws {
        let dataLoader = MockDataLoader(testName: name)
        try AgencyAlertFeed.stub(dataLoader, [])
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        // No API service, so nothing but this test changes its alerts.
        let store = AgencyAlertsStore(userDefaults: userDefaults, regionsService: application.regionsService)

        let first = store.alertIndex
        #expect(store.alertIndex.revision == first.revision)
        #expect(first.alerts(forRoute: "1_\(route49)").isEmpty)

        store.insertAlerts(try AgencyAlertFeed.alerts([entity("route", [.route(route49)])]))

        let rebuilt = store.alertIndex
        #expect(rebuilt.revision != first.revision)
        #expect(rebuilt.alerts(forRoute: "1_\(route49)").map(\.id) == ["route"])
    }
}
