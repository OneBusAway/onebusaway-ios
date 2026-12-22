//
//  VehicleStatusModelExtendedTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `VehicleStatus` model JSON decoding, zero-timestamp edge-cases,
/// reference loading, and location coordinate parsing.
@Suite(.serialized)
final class VehicleStatusModelExtendedTests: OBATestCase {

    private func makeVehicleStatusJSON(
        vehicleID: String = "1_4321",
        lastUpdateTime: Int = 1541141749000,
        lastLocationUpdateTime: Int = 1541141749000,
        tripID: String = "1_40984902",
        phase: String = "in_progress",
        status: String = "default"
    ) -> Data {
        let dict: [String: Any] = [
            "vehicleId": vehicleID,
            "lastUpdateTime": lastUpdateTime,
            "lastLocationUpdateTime": lastLocationUpdateTime,
            "location": [
                "lat": 47.6097,
                "lon": -122.3331
            ],
            "tripId": tripID,
            "phase": phase,
            "status": status,
            "tripStatus": [
                "activeTripId": tripID,
                "blockTripSequence": 1,
                "serviceDate": 1541055600000,
                "scheduledDistanceAlongTrip": 1000.0,
                "totalDistanceAlongTrip": 5000.0,
                "distanceAlongTrip": 1200.0,
                "closestStop": "1_9650",
                "closestStopTimeOffset": 0,
                "nextStopTimeOffset": 0,
                "orientation": 0.0,
                "scheduleDeviation": 0,
                "situationIds": [] as [String],
                "lastKnownDistanceAlongTrip": 1200.0,
                "phase": phase,
                "status": status,
                "predicted": true,
                "lastUpdateTime": lastUpdateTime,
                "lastLocationUpdateTime": lastLocationUpdateTime
            ]
        ]
        return try! JSONSerialization.data(withJSONObject: dict)
    }

    // MARK: - Decoding and Fields

    @Test func `VehicleStatus decodes fields and coordinates accurately`() throws {
        let data = makeVehicleStatusJSON()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970

        let status = try decoder.decode(VehicleStatus.self, from: data)

        #expect(status.vehicleID == "1_4321")
        #expect(status.id == "1_4321")
        #expect(status.phase == "in_progress")
        #expect(status.status == "default")
        let location = try #require(status.location)
        #expect(abs(location.coordinate.latitude - 47.6097) < 0.0001)
        #expect(abs(location.coordinate.longitude - (-122.3331)) < 0.0001)
    }

    @Test func `VehicleStatus treats zero epoch lastLocationUpdateTime as nil`() throws {
        // Zero epoch indicates no location update received from vehicle yet
        let data = makeVehicleStatusJSON(lastLocationUpdateTime: 0)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970

        let status = try decoder.decode(VehicleStatus.self, from: data)
        #expect(status.lastLocationUpdateTime == nil)
    }

    @Test func `VehicleStatus loadReferences populates trip and regionIdentifier`() throws {
        let data = makeVehicleStatusJSON(tripID: "1_trip_ref")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970

        let status = try decoder.decode(VehicleStatus.self, from: data)
        #expect(status.trip == nil)
        #expect(status.regionIdentifier == nil)

        let referencesData: [String: Any] = [
            "agencies": [],
            "routes": [],
            "stops": [
                [
                    "id": "1_9650",
                    "name": "Test Stop",
                    "code": "9650",
                    "direction": "N",
                    "lat": 47.6097,
                    "lon": -122.3331,
                    "locationType": 0,
                    "routeIds": ["1_10"],
                    "wheelchairBoarding": "UNKNOWN"
                ]
            ],
            "trips": [
                [
                    "id": "1_trip_ref",
                    "routeId": "1_10",
                    "serviceId": "s1",
                    "tripHeadsign": "Downtown",
                    "routeShortName": "10",
                    "tripShortName": "10",
                    "blockId": "b1",
                    "timeZone": "America/Los_Angeles"
                ]
            ]
        ]
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: referencesData)
        status.loadReferences(references, regionIdentifier: 42)

        #expect(status.regionIdentifier == 42)
        #expect(status.trip != nil)
        #expect(status.trip?.id == "1_trip_ref")
        #expect(status.trip?.headsign == "Downtown")
    }

    // MARK: - Not on a Trip

    /// The entry of a live Puget Sound response for a vehicle that isn't on a
    /// trip: a blank `tripId` and no `tripStatus`.
    private func notOnTripEntry() throws -> [String: Any] {
        let data = Fixtures.loadData(file: "api_where_vehicle_1_7195_not_on_trip.json")
        let envelope = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require((envelope["data"] as? [String: Any])?["entry"] as? [String: Any])
    }

    /// The key a `keyNotFound` names when `entry` is decoded, or nil if it decodes.
    private func missingKey(decoding entry: [String: Any]) throws -> String? {
        do {
            _ = try JSONDecoder.RESTDecoder().decode(VehicleStatus.self, from: JSONSerialization.data(withJSONObject: entry))
            return nil
        } catch let DecodingError.keyNotFound(key, _) {
            return key.stringValue
        }
    }

    @Test func `A blank tripId with no tripStatus is reported as a missing tripId`() throws {
        #expect(try missingKey(decoding: notOnTripEntry()) == "tripId")
    }

    @Test func `A real tripId with no tripStatus is still reported as a missing tripStatus`() throws {
        var entry = try notOnTripEntry()
        entry["tripId"] = "1_40984902"
        #expect(try missingKey(decoding: entry) == "tripStatus")
    }

    @Test func `A blank tripId with a tripStatus still decodes`() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970

        let status = try decoder.decode(VehicleStatus.self, from: makeVehicleStatusJSON(tripID: ""))
        #expect(status.vehicleID == "1_4321")
    }
}
