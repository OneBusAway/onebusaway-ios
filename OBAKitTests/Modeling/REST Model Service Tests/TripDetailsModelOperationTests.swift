//
//  TripDetailsModelOperationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import CoreLocation
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_cast

@Suite(.serialized)
final class TripDetailsModelOperationTests: OBATestCase {
    let vehicleID = "1_1234"
    let tripID = "1_18196913"
    lazy var vehicleTripAPIPath = "https://www.example.com/api/where/trip-for-vehicle/\(vehicleID).json"
    lazy var tripDetailsAPIPath = "https://www.example.com/api/where/trip-details/\(tripID).json"

    var dataLoader: MockDataLoader!

    override init() async throws {
        try await super.init()

        dataLoader = (restService.dataLoader as! MockDataLoader)
    }

    func checkExpectations(_ tripDetails: TripDetails) {
        #expect(tripDetails.frequency == nil)

        #expect(tripDetails.tripID == self.tripID)
        #expect(tripDetails.id == self.tripID)
        let trip = tripDetails.trip!
        #expect(trip.id == self.tripID)
        #expect(trip.headsign == "LAKE CITY WEDGWOOD")
        #expect(trip.routeID == "1_65")
        #expect(trip.blockID == "1_2955396")

        #expect(tripDetails.serviceDate == Date.fromComponents(year: 2012, month: 07, day: 30, hour: 07, minute: 00, second: 00))
        #expect(tripDetails.timeZone == "America/Los_Angeles")

        #expect(tripDetails.status == nil)

        #expect(tripDetails.stopTimes.count == 53)

        let stopTime = tripDetails.stopTimes.first!
        #expect(stopTime.arrivalDate.timeIntervalSince1970 == 1343690462)
        #expect(stopTime.departureDate.timeIntervalSince1970 == 1343690462)
        #expect(stopTime.stopID == "1_9610")
        #expect(stopTime.stop?.id == "1_9610")
        #expect(stopTime.distanceAlongTrip == 0)
        expectClose(tripDetails.stopTimes[1].distanceAlongTrip!, 337.331, within: 0.001)
        for time in tripDetails.stopTimes {
            #expect(time.arrivalDate >= tripDetails.serviceDate)
            #expect(time.departureDate >= time.arrivalDate)
        }

        #expect(tripDetails.previousTrip!.id == "1_18196851")
        #expect(tripDetails.previousTrip!.headsign == "UNIVERSITY DISTRICT ROOSEVELT")

        #expect(tripDetails.nextTrip!.id == "1_18196555")
        #expect(tripDetails.nextTrip!.headsign == "UNIVERSITY DISTRICT WEDGWOOD")

        #expect(tripDetails.serviceAlerts.count == 0)
    }

    @Test func `Loading vehicle details success`() async throws {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        dataLoader.mock(URLString: vehicleTripAPIPath, with: data)

        let trip = try await restService.getVehicleTrip(vehicleID: vehicleID).entry
        self.checkExpectations(trip)
    }

    @Test func `Loading trip details success`() async throws {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        dataLoader.mock(URLString: tripDetailsAPIPath, with: data)

        let trip = try await restService.getTrip(tripID: tripID, vehicleID: "12345", serviceDate: Date()).entry
        self.checkExpectations(trip)
    }

    /// Not every server sends a stop's distance. An absent one is `nil`, not `0`.
    @Test func `Stop time without distance along trip decodes as nil`() throws {
        let stopTime = try Fixtures.dictionaryToModel(
            type: TripStopTime.self,
            dictionary: ["arrivalTime": 100, "departureTime": 110, "stopId": "1_1"]
        )
        #expect(stopTime.distanceAlongTrip == nil)
    }

    // MARK: - References

    @Test func `Region identifier propagates to trip details and their stop times`() throws {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: data)
        let tripDetails = response.entry

        tripDetails.loadReferences(try #require(response.references), regionIdentifier: 42)

        #expect(tripDetails.regionIdentifier == 42)
        for stopTime in tripDetails.stopTimes {
            #expect(stopTime.regionIdentifier == 42)
        }
    }

    /// Loading references that omit the trip must leave it nil instead of
    /// trapping, and the stop times' stops must stay nil too.
    @Test func `Loading references without the trip leaves it unresolved`() throws {
        let details = try Fixtures.dictionaryToModel(
            type: TripDetails.self,
            dictionary: [
                "tripId": "missing_trip",
                "serviceDate": 1_700_000_000,
                "schedule": [
                    "timeZone": "America/Los_Angeles",
                    "stopTimes": [[
                        "arrivalTime": 3600,
                        "departureTime": 3660,
                        "stopId": "missing_stop"
                    ]]
                ],
                "situationIds": []
            ]
        )

        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        details.loadReferences(references, regionIdentifier: nil)

        #expect(details.trip == nil)
        #expect(details.stopTimes.first?.stop == nil)
    }
}
