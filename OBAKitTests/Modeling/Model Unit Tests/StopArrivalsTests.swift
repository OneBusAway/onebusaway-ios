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
}
