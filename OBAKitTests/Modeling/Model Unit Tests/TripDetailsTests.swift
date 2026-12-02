//
//  TripDetailsTests.swift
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

// swiftlint:disable force_try force_cast

@Suite(.serialized)
final class TripDetailsTests: OBATestCase {

    private func loadTripDetailsPayload(file: String = "trip_details_1_18196913.json") throws -> (entry: TripDetails, references: References) {
        let data = Fixtures.loadData(file: file)
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: data)
        let references = try #require(response.references, "Expected references in \(file)")
        return (response.entry, references)
    }

    // MARK: - Full Payload Decoding & Structure

    @Test func `Decode full trip details with references`() throws {
        let (tripDetails, _) = try loadTripDetailsPayload(file: "trip_details_1_18196913.json")

        #expect(tripDetails.tripID == "1_18196913")
        #expect(tripDetails.id == "1_18196913")
        #expect(tripDetails.timeZone == "America/Los_Angeles")
        #expect(tripDetails.frequency == nil)
        #expect(tripDetails.serviceDate == Date.fromComponents(year: 2012, month: 07, day: 30, hour: 07, minute: 00, second: 00))

        // References loaded
        #expect(tripDetails.trip != nil)
        #expect(try #require(tripDetails.trip).id == "1_18196913")
        #expect(try #require(tripDetails.trip).headsign == "LAKE CITY WEDGWOOD")
        #expect(try #require(tripDetails.trip).routeID == "1_65")
        #expect(try #require(tripDetails.trip).blockID == "1_2955396")

        // Stop times loaded and serviceDate distributed
        #expect(tripDetails.stopTimes.count == 53)
        let firstStopTime = try #require(tripDetails.stopTimes.first)
        #expect(firstStopTime.stopID == "1_9610")
        #expect(firstStopTime.stop != nil)
        #expect(try #require(firstStopTime.stop).id == "1_9610")
        #expect(firstStopTime.arrivalDate != nil)
        #expect(firstStopTime.departureDate != nil)

        // Status is nil in trip_details_1_18196913.json
        #expect(tripDetails.status == nil)
    }

    // MARK: - Service Date Distribution into StopTimes

    @Test func `Service date distributes to all stop times and computes arrival and departure dates`() throws {
        let (tripDetails, _) = try loadTripDetailsPayload(file: "trip_details_1_18196913_no_status.json")

        #expect(!tripDetails.stopTimes.isEmpty)

        // Check each stop time has correct calendar offset relative to serviceDate
        for stopTime in tripDetails.stopTimes {
            let arrivalDate = try #require(stopTime.arrivalDate)
            let departureDate = try #require(stopTime.departureDate)

            // Departure is on or after arrival
            #expect(departureDate >= arrivalDate)
            // Both are on or after the start of serviceDate
            #expect(arrivalDate >= tripDetails.serviceDate)
        }
    }

    // MARK: - Block Links (Previous & Next Trips)

    @Test func `Block navigation properties resolve when previous and next trips exist`() throws {
        let (tripDetails, _) = try loadTripDetailsPayload(file: "trip_details_1_18196913.json")

        // In this specific fixture blockId is 1_2955396
        #expect(try #require(tripDetails.trip).blockID == "1_2955396")
        
        let previousTrip = try #require(tripDetails.previousTrip)
        #expect(previousTrip.id == "1_18196851")
        #expect(previousTrip.headsign == "UNIVERSITY DISTRICT ROOSEVELT")

        let nextTrip = try #require(tripDetails.nextTrip)
        #expect(nextTrip.id == "1_18196555")
        #expect(nextTrip.headsign == "UNIVERSITY DISTRICT WEDGWOOD")
    }

    // MARK: - Missing or Nil Components Handling

    @Test func `Decode trip details with no status`() throws {
        let (tripDetails, _) = try loadTripDetailsPayload(file: "trip_details_1_18196913_no_status.json")

        #expect(tripDetails.status == nil)
        #expect(tripDetails.tripID == "1_18196913")
        #expect(tripDetails.stopTimes.count == 53)
    }

    @Test func `Region identifier propagates to trip details and child references`() throws {
        let (tripDetails, references) = try loadTripDetailsPayload(file: "trip_details_1_18196913.json")

        tripDetails.loadReferences(references, regionIdentifier: 42)
        #expect(tripDetails.regionIdentifier == 42)

        for stopTime in tripDetails.stopTimes {
            #expect(stopTime.regionIdentifier == 42)
        }
    }
    // MARK: - Unresolved References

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
