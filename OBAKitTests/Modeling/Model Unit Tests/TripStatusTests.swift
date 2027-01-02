//
//  TripStatusTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Testing
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_try

@Suite(.serialized)
final class TripStatusTests: OBATestCase {
    
    @Test func `Decode valid trip status`() {
        let statusData: [String: Any] = [
            "activeTripId": "active_trip_123",
            "blockTripSequence": 3,
            "closestStop": "stop_closest",
            "closestStopTimeOffset": -120,
            "distanceAlongTrip": 2500.75,
            "lastKnownDistanceAlongTrip": 2480,
            "lastKnownLocation": [
                "lat": 47.6097,
                "lon": -122.3331
            ],
            "lastKnownOrientation": 145.5,
            "lastLocationUpdateTime": 1234567880,
            "lastUpdateTime": 1234567890000,
            "nextStop": "stop_next",
            "nextStopTimeOffset": 180,
            "orientation": 150.0,
            "phase": "IN_PROGRESS",
            "position": [
                "lat": 47.6098,
                "lon": -122.3332
            ],
            "predicted": true,
            "scheduleDeviation": -45,
            "scheduledDistanceAlongTrip": 2545.75,
            "serviceDate": 1234512000,
            "situationIds": ["alert_trip_1"],
            "status": "default",
            "totalDistanceAlongTrip": 15000.0,
            "vehicleId": "vehicle_789"
        ]
        
        let status = try! Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: statusData)
        
        #expect(status.activeTripID == "active_trip_123")
        #expect(status.id == "active_trip_123")  // id should return activeTripID
        #expect(status.blockTripSequence == 3)
        #expect(status.closestStopID == "stop_closest")
        #expect(status.closestStopTimeOffset == -120)
        #expect(status.distanceAlongTrip == 2500.75)
        #expect(status.lastKnownDistanceAlongTrip == 2480)
        #expect(status.lastKnownLocation?.coordinate.latitude == 47.6097)
        #expect(status.lastKnownLocation?.coordinate.longitude == -122.3331)
        #expect(status.lastKnownOrientation == 145.5)
        #expect(status.lastLocationUpdateTime == 1234567880)
        #expect(status.lastUpdate?.timeIntervalSince1970 == 1234567890)
        #expect(status.nextStopID == "stop_next")
        #expect(status.nextStopTimeOffset == 180)
        #expect(status.orientation == 150.0)
        #expect(status.phase == "IN_PROGRESS")
        #expect(status.position?.coordinate.latitude == 47.6098)
        #expect(status.position?.coordinate.longitude == -122.3332)
        #expect(status.isRealTime == true)
        #expect(status.scheduleDeviation == -45)
        #expect(status.scheduledDistanceAlongTrip == 2545.75)
        #expect(status.serviceDate.timeIntervalSince1970 == 2212819200)
        #expect(status.situationIDs == ["alert_trip_1"])
        #expect(status.statusModifier == TripStatus.StatusModifier.default)
        #expect(status.totalDistanceAlongTrip == 15000.0)
        #expect(status.vehicleID == "vehicle_789")
    }
    
    @Test func `Decode minimal trip status`() {
        let minimalData: [String: Any] = [
            "activeTripId": "minimal_trip",
            "blockTripSequence": 1,
            "closestStop": "minimal_stop",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 0.0,
            "lastLocationUpdateTime": 0,
            "lastUpdateTime": 0,
            "nextStopTimeOffset": 0,
            "orientation": 0.0,
            "phase": "LAYOVER_DURING",
            "predicted": false,
            "scheduleDeviation": 0,
            "scheduledDistanceAlongTrip": 0.0,
            "serviceDate": 1000000000,
            "situationIds": [],
            "status": "default",
            "totalDistanceAlongTrip": 0.0,
            "vehicleId": ""
        ]
        
        let status = try! Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: minimalData)
        
        #expect(status.activeTripID == "minimal_trip")
        #expect(status.blockTripSequence == 1)
        #expect(status.closestStopID == "minimal_stop")
        #expect(status.lastUpdate == nil)
        #expect(status.nextStopID == nil)
        #expect(status.lastKnownDistanceAlongTrip == nil)
        #expect(status.lastKnownLocation == nil)
        #expect(status.lastKnownOrientation == nil)
        #expect(status.position == nil)
        #expect(status.frequency == nil)
        #expect(status.vehicleID == nil)
    }
    
    /// maglev emits the GPS projection in meters, fractional (`trips_helper.go`),
    /// where Java never sets it. Decoding it as `Int` threw, which dropped the
    /// whole status: `ArrivalDeparture` decodes it with `try?`, so the vehicle
    /// vanished, and `TripDetails` with `try`, so the trip failed to load.
    @Test func `Fractional last known distance along trip decodes`() throws {
        var data = Self.lastKnownDistanceData
        data["lastKnownDistanceAlongTrip"] = 1234.56
        let status = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: data)
        #expect(status.lastKnownDistanceAlongTrip == 1234.56)
    }

    /// Both servers emit `0` when they have no projection, so `0` means absent.
    @Test func `Zero last known distance along trip decodes as nil`() throws {
        var data = Self.lastKnownDistanceData
        data["lastKnownDistanceAlongTrip"] = 0
        let status = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: data)
        #expect(status.lastKnownDistanceAlongTrip == nil)
    }

    /// `ArrivalDeparture.OccupancyStatus` throws on a value it doesn't know, and
    /// a status that fails to decode takes the vehicle with it, as above.
    @Test func `Occupancy decodes, and an unknown value costs only itself`() throws {
        var data = Self.lastKnownDistanceData
        let missing = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: data)
        #expect(missing.occupancyStatus == nil)

        data["occupancyStatus"] = "FEW_SEATS_AVAILABLE"
        let status = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: data)
        #expect(status.occupancyStatus == .fewSeatsAvailable)
        #expect(status.updating(isRealTime: false).occupancyStatus == .fewSeatsAvailable)

        data["occupancyStatus"] = "ROOF_RACK_ONLY"
        let unknown = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: data)
        #expect(unknown.occupancyStatus == nil)
        #expect(unknown.vehicleID == "v")
        #expect(!unknown.isEqual(status))
    }

    private static let lastKnownDistanceData: [String: Any] = [
        "activeTripId": "trip", "blockTripSequence": 0, "closestStop": "stop",
        "closestStopTimeOffset": 0, "distanceAlongTrip": 1240.0, "lastLocationUpdateTime": 0,
        "lastUpdateTime": 0, "nextStopTimeOffset": 0, "orientation": 0.0, "phase": "in_progress",
        "predicted": true, "scheduleDeviation": 0, "scheduledDistanceAlongTrip": 1200.0,
        "serviceDate": 1000000000, "situationIds": [], "status": "SCHEDULED",
        "totalDistanceAlongTrip": 9000.0, "vehicleId": "v"
    ]

    @Test func `Status modifier decoding`() {
        let statusTestCases: [(String, TripStatus.StatusModifier)] = [
            ("default", .default),
            ("canceled", .canceled),
            ("other", .other("other"))
        ]
        
        for (statusString, expectedModifier) in statusTestCases {
            let data: [String: Any] = [
                "activeTripId": "status_test",
                "blockTripSequence": 1,
                "closestStop": "test_stop",
                "closestStopTimeOffset": 0,
                "distanceAlongTrip": 0.0,
                "lastLocationUpdateTime": 0,
                "lastUpdateTime": 0,
                "nextStopTimeOffset": 0,
                "orientation": 0.0,
                "phase": "IN_PROGRESS",
                "predicted": false,
                "scheduleDeviation": 0,
                "scheduledDistanceAlongTrip": 0.0,
                "serviceDate": 1000000000,
                "situationIds": [],
                "status": statusString,
                "totalDistanceAlongTrip": 0.0,
                "vehicleId": "test_vehicle"
            ]
            
            let status = try! Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: data)
            #expect(status.statusModifier == expectedModifier)
        }
    }
    
    @Test func `Location decoding`() {
        let dataWithLocations: [String: Any] = [
            "activeTripId": "location_test",
            "blockTripSequence": 1,
            "closestStop": "test_stop",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 0.0,
            "lastKnownLocation": [
                "lat": 47.123456,
                "lon": -122.654321
            ],
            "lastLocationUpdateTime": 0,
            "lastUpdateTime": 0,
            "nextStopTimeOffset": 0,
            "orientation": 90.0,
            "phase": "IN_PROGRESS",
            "position": [
                "lat": 47.123457,
                "lon": -122.654322
            ],
            "predicted": false,
            "scheduleDeviation": 0,
            "scheduledDistanceAlongTrip": 0.0,
            "serviceDate": 1000000000,
            "situationIds": [],
            "status": "default",
            "totalDistanceAlongTrip": 0.0,
            "vehicleId": "location_vehicle"
        ]
        
        let status = try! Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: dataWithLocations)
        
        expectClose(status.lastKnownLocation?.coordinate.latitude, 47.123456, within: 0.000001)
        expectClose(status.lastKnownLocation?.coordinate.longitude, -122.654321, within: 0.000001)
        expectClose(status.position?.coordinate.latitude, 47.123457, within: 0.000001)
        expectClose(status.position?.coordinate.longitude, -122.654322, within: 0.000001)
    }
    
    @Test func `Has references load references`() throws {
        let statusData: [String: Any] = [
            "activeTripId": "ref_trip",
            "blockTripSequence": 1,
            "closestStop": "ref_stop_closest",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 100.0,
            "lastLocationUpdateTime": 0,
            "lastUpdateTime": 0,
            "nextStop": "ref_stop_next",
            "nextStopTimeOffset": 0,
            "orientation": 0.0,
            "phase": "IN_PROGRESS",
            "predicted": false,
            "scheduleDeviation": 0,
            "scheduledDistanceAlongTrip": 100.0,
            "serviceDate": 1000000000,
            "situationIds": ["ref_alert_1"],
            "status": "default",
            "totalDistanceAlongTrip": 1000.0,
            "vehicleId": "ref_vehicle"
        ]
        
        let status = try! Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: statusData)
        
        let referencesData: [String: Any] = [
            "agencies": [[
                "id": "ref_agency",
                "name": "Test Agency",
                "url": "https://example.com",
                "timezone": "UTC",
                "lang": "en",
                "phone": "555-0123",
                "privateService": false
            ]],
            "routes": [[
                "id": "ref_route",
                "agencyId": "ref_agency",
                "shortName": "Test Route",
                "type": 3
            ]],
            "stops": [[
                "id": "ref_stop_closest",
                "lat": 47.6097,
                "lon": -122.3331,
                "name": "Closest Stop",
                "code": "12345",
                "direction": "N",
                "locationType": 0,
                "routeIds": ["ref_route"],
                "staticRouteIds": ["ref_route"],
                "wheelchairBoarding": "UNKNOWN"
            ], [
                "id": "ref_stop_next",
                "lat": 47.6098,
                "lon": -122.3332,
                "name": "Next Stop",
                "code": "12346",
                "direction": "N",
                "locationType": 0,
                "routeIds": ["ref_route"],
                "staticRouteIds": ["ref_route"],
                "wheelchairBoarding": "UNKNOWN"
            ]],
            "trips": [[
                "id": "ref_trip",
                "blockId": "ref_block",
                "routeId": "ref_route",
                "serviceId": "ref_service",
                "shapeId": "ref_shape",
                "routeShortName": "Test",
                "tripShortName": "Trip",
                "timeZone": "UTC"
            ]],
            "situations": [[
                "id": "ref_alert_1",
                "creationTime": 1234567890,
                "reason": "CONSTRUCTION",
                "severity": "MODERATE",
                "activeWindows": [],
                "publicationWindows": [],
                "allAffects": [],
                "consequences": []
            ]]
        ]
        
        let references = try! Fixtures.dictionaryToModel(type: References.self, dictionary: referencesData)
        
        status.loadReferences(references, regionIdentifier: 888)
        
        #expect(status.regionIdentifier == 888)
        #expect(status.activeTrip != nil)
        #expect(try #require(status.activeTrip).id == "ref_trip")
        #expect(status.closestStop != nil)
        #expect(try #require(status.closestStop).id == "ref_stop_closest")
        #expect(status.nextStop != nil)
        #expect(status.nextStop?.id == "ref_stop_next")
        #expect(status.serviceAlerts.count == 1)
        #expect(status.serviceAlerts.first?.id == "ref_alert_1")
    }
    
    @Test func `Trip status equality`() {
        let statusData: [String: Any] = [
            "activeTripId": "equality_trip",
            "blockTripSequence": 1,
            "closestStop": "equality_stop",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 100.0,
            "lastLocationUpdateTime": 1234567890,
            "lastUpdateTime": 0,
            "nextStopTimeOffset": 0,
            "orientation": 90.0,
            "phase": "IN_PROGRESS",
            "predicted": true,
            "scheduleDeviation": 0,
            "scheduledDistanceAlongTrip": 100.0,
            "serviceDate": 1000000000,
            "situationIds": [],
            "status": "default",
            "totalDistanceAlongTrip": 1000.0,
            "vehicleId": "equality_vehicle"
        ]
        
        let status1 = try! Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: statusData)
        let status2 = try! Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: statusData)
        
        var differentData = statusData
        differentData["activeTripId"] = "different_trip"
        let status3 = try! Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: differentData)
        
        #expect(status1.isEqual(status2) == true)
        #expect(status1.isEqual(status3) == false)
        #expect(status1.hash == status2.hash)
        #expect(status1.hash != status3.hash)
    }

    @Test func `Equality and hash compare position and lastKnownLocation by coordinate`() throws {
        let baseData: [String: Any] = [
            "activeTripId": "trip_with_coords",
            "blockTripSequence": 1,
            "closestStop": "stop_1",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 100.0,
            "lastKnownLocation": ["lat": 47.6097, "lon": -122.3331],
            "lastLocationUpdateTime": 1_700_000_000_000,
            "lastUpdateTime": 1_700_000_000_000,
            "nextStopTimeOffset": 60,
            "orientation": 90.0,
            "phase": "in_progress",
            "position": ["lat": 47.6098, "lon": -122.3332],
            "predicted": true,
            "scheduleDeviation": 0,
            "scheduledDistanceAlongTrip": 100.0,
            "serviceDate": 1_700_000_000_000,
            "situationIds": [],
            "status": "default",
            "totalDistanceAlongTrip": 1000.0,
            "vehicleId": "v1"
        ]

        let status1 = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: baseData)
        let status2 = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: baseData)
        #expect(status1 !== status2)
        #expect(status1 == status2)
        #expect(status1.hash == status2.hash)
        #expect(Set([status1, status2]).count == 1)

        var movedPosition = baseData
        movedPosition["position"] = ["lat": 47.6100, "lon": -122.3332]
        let movedPositionStatus = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: movedPosition)
        #expect(status1 != movedPositionStatus)

        var nilPosition = baseData
        nilPosition.removeValue(forKey: "position")
        let nilPositionStatus = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: nilPosition)
        #expect(status1 != nilPositionStatus)

        var movedLastKnown = baseData
        movedLastKnown["lastKnownLocation"] = ["lat": 47.6097, "lon": -122.3340]
        let movedLastKnownStatus = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: movedLastKnown)
        #expect(status1 != movedLastKnownStatus)

        var nilLastKnown = baseData
        nilLastKnown.removeValue(forKey: "lastKnownLocation")
        let nilLastKnownStatus = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: nilLastKnown)
        #expect(status1 != nilLastKnownStatus)
    }

    @Test func `ArrivalDeparture equality holds across separate decodes with live trip status`() throws {
        let firstDecode = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let secondDecode = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )

        let first = try #require(firstDecode.arrivalsAndDepartures.first)
        let second = try #require(secondDecode.arrivalsAndDepartures.first)
        try #require(first.tripStatus?.position != nil)

        #expect(first == second)
        #expect(first.hash == second.hash)
    }
    
    @Test func `Decode failure when missing required fields`() {
        var incompleteData: [String: Any] = [
            "blockTripSequence": 1,
            "closestStop": "incomplete_stop",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 100.0,
            "lastLocationUpdateTime": 0,
            "nextStopTimeOffset": 0,
            "orientation": 0.0,
            "phase": "IN_PROGRESS",
            "predicted": false,
            "scheduleDeviation": 0,
            "scheduledDistanceAlongTrip": 100.0,
            "serviceDate": 1000000000,
            "situationIds": [],
            "status": "default",
            "totalDistanceAlongTrip": 1000.0,
            "vehicleId": "incomplete_vehicle"
        ]
        // Missing activeTripId
        
        #expect(throws: (any Error).self) {
            try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: incompleteData)
        }
        
        incompleteData = [
            "activeTripId": "incomplete_trip",
            "closestStop": "incomplete_stop",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 100.0,
            "lastLocationUpdateTime": 0,
            "nextStopTimeOffset": 0,
            "orientation": 0.0,
            "phase": "IN_PROGRESS",
            "predicted": false,
            "scheduleDeviation": 0,
            "scheduledDistanceAlongTrip": 100.0,
            "serviceDate": 1000000000,
            "situationIds": [],
            "status": "default",
            "totalDistanceAlongTrip": 1000.0,
            "vehicleId": "incomplete_vehicle"
        ]
        // Missing blockTripSequence
        
        #expect(throws: (any Error).self) {
            try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: incompleteData)
        }
    }
    // MARK: - Unresolved References

    /// Loading references that omit the active trip and stops must leave them nil
    /// instead of trapping.
    @Test func `Loading references without the active trip or stops leaves them unresolved`() throws {
        let statusData: [String: Any] = [
            "activeTripId": "missing_trip",
            "blockTripSequence": 1,
            "closestStop": "missing_stop",
            "closestStopTimeOffset": 0,
            "distanceAlongTrip": 100.0,
            "lastLocationUpdateTime": 0,
            "lastUpdateTime": 0,
            "nextStop": "missing_next_stop",
            "nextStopTimeOffset": 0,
            "orientation": 0.0,
            "phase": "IN_PROGRESS",
            "predicted": false,
            "scheduleDeviation": 0,
            "scheduledDistanceAlongTrip": 100.0,
            "serviceDate": 1000000000,
            "situationIds": [],
            "status": "default",
            "totalDistanceAlongTrip": 1000.0,
            "vehicleId": "ref_vehicle"
        ]

        let status = try Fixtures.dictionaryToModel(type: TripStatus.self, dictionary: statusData)

        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        status.loadReferences(references, regionIdentifier: nil)

        #expect(status.activeTrip == nil)
        #expect(status.closestStop == nil)
        #expect(status.nextStop == nil)
    }

}
