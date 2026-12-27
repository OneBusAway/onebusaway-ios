//
//  StopArrivalsTests.swift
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

@Suite(.serialized)
final class StopArrivalsTests: OBATestCase {

    // MARK: - Unresolved References

    /// Loading references that omit the stop must leave it nil instead of
    /// trapping.
    @Test func `Loading references without the stop leaves it unresolved`() throws {
        let arrivals = try Fixtures.dictionaryToModel(
            type: StopArrivals.self,
            dictionary: [
                "arrivalsAndDepartures": [],
                "nearbyStopIds": [],
                "situationIds": [],
                "stopId": "missing_stop"
            ]
        )

        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        arrivals.loadReferences(references, regionIdentifier: nil)

        #expect(arrivals.stop == nil)
    }

    /// Loading references that include the stop resolves it.
    @Test func `Loading references with the stop resolves it`() throws {
        let arrivals = try Fixtures.dictionaryToModel(
            type: StopArrivals.self,
            dictionary: [
                "arrivalsAndDepartures": [],
                "nearbyStopIds": [],
                "situationIds": [],
                "stopId": "stop_1"
            ]
        )

        let references = try Fixtures.dictionaryToModel(
            type: References.self,
            dictionary: [
                "stops": [[
                    "id": "stop_1",
                    "lat": 47.6097,
                    "lon": -122.3331,
                    "name": "Test Stop",
                    "code": "12345",
                    "direction": "N",
                    "locationType": 0,
                    "routeIds": [],
                    "staticRouteIds": [],
                    "wheelchairBoarding": "UNKNOWN"
                ]]
            ]
        )
        arrivals.loadReferences(references, regionIdentifier: nil)

        let stop = try #require(arrivals.stop)
        #expect(stop.id == "stop_1")
    }

    @Test(arguments: [["stop-alert"], []])
    func `Stop alerts include unique alerts for the returned trips`(stopSituationIDs: [String]) throws {
        var departure = Self.report(vehicleID: "coach", lastUpdateTime: 1_700_000_000, time: 1_700_000_000)
        departure["situationIds"] = ["stop-alert", "trip-alert"]
        let arrivals = try Fixtures.dictionaryToModel(
            type: StopArrivals.self,
            dictionary: [
                "arrivalsAndDepartures": [departure],
                "nearbyStopIds": [],
                "situationIds": stopSituationIDs,
                "stopId": "stop_1"
            ]
        )
        let situations: [[String: Any]] = ["stop-alert", "trip-alert", "unrelated"].map { id in
            [
                "id": id,
                "activeWindows": [],
                "allAffects": [],
                "consequences": [],
                "creationTime": 1_700_000_000,
                "publicationWindows": [],
                "reason": "OTHER",
                "severity": "WARNING"
            ]
        }
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: ["situations": situations])

        arrivals.loadReferences(references, regionIdentifier: 1)

        #expect(arrivals.serviceAlerts.map(\.id) == ["stop-alert", "trip-alert"])
    }

    // MARK: - Decode Order

    /// Implausible dates are dropped before duplicate reports collapse. The collapse
    /// keeps the most recently updated report, so in the other order a newer
    /// epoch-sentinel twin would win and then be dropped, taking the real arrival with it.
    @Test func `A newer epoch sentinel twin does not take the real arrival with it`() throws {
        let arrivals = try Fixtures.dictionaryToModel(
            type: StopArrivals.self,
            dictionary: [
                "arrivalsAndDepartures": [
                    Self.report(vehicleID: "coach_real", lastUpdateTime: 1_700_000_000, time: 1_700_000_000),
                    Self.report(vehicleID: "coach_sentinel", lastUpdateTime: 1_700_000_500, time: 0)
                ],
                "nearbyStopIds": [],
                "situationIds": [],
                "stopId": "stop_1"
            ]
        )

        #expect(arrivals.arrivalsAndDepartures.count == 1)
        #expect(arrivals.arrivalsAndDepartures.first?.vehicleID == "coach_real")
    }

    /// One report for the same trip visit, so two of them share an `id`.
    private static func report(vehicleID: String, lastUpdateTime: Int64, time: Int64) -> [String: Any] {
        [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 50.0,
            "lastUpdateTime": lastUpdateTime,
            "numberOfStopsAway": 1,
            "predicted": false,
            "routeId": "route_1",
            "scheduledArrivalTime": time,
            "scheduledDepartureTime": time,
            "serviceDate": 1_700_000_000,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "stop_1",
            "stopSequence": 1,
            "tripId": "trip_dup",
            "vehicleId": vehicleID
        ]
    }
}
