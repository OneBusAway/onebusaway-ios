//
//  WatchTripMapTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import Testing
@testable import OBAKitCore

/// The watch trip map's rules, on the captured route 49 trip and its shape.
/// The vehicle is live at stop 17, 5,908 m along the 7,353 m shape, with a fix
/// 43 s old when the server answered; the rider's stop is the last, Pine St
/// & 4th Ave.
@Suite(.serialized)
struct WatchTripMapTests {

    /// The fix's time, from the status's `lastLocationUpdateTime`.
    private let fixTime = Date(timeIntervalSince1970: 1_797_581_001)
    /// The response's `currentTime`.
    private let serverTime = Date(timeIntervalSince1970: 1_797_581_044.177)
    private let riderStop = CLLocationCoordinate2D(latitude: 47.611103, longitude: -122.338028)

    private func capturedDetails() throws -> TripDetails {
        try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_801199401.json")
    }

    private func capturedDeparture() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(type: ArrivalDeparture.self, fileName: "arrival-and-departure-for-stop-1_1120.json")
    }

    private func capturedShape() throws -> [CLLocationCoordinate2D] {
        let entity = try Fixtures.loadRESTAPIPayload(type: PolylineEntity.self, fileName: "shape_1_20049008.json")
        return try #require(Polyline(encodedPolyline: entity.points).coordinates)
    }

    private func liveStops(serverTime: Date?) throws -> WatchTripStops {
        try #require(WatchTripStops(details: try capturedDetails(), departure: try capturedDeparture(), serverTime: serverTime))
    }

    /// The captured status on another trip of the block: `blockTripSequence`
    /// 4 puts the status's trip after this one, 6 before it.
    private func stops(onTripBlockSequence blockTripSequence: Int) throws -> WatchTripStops {
        let details = try capturedDetails()
        return try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: details.status,
            tripID: "1_other_trip_of_block",
            blockTripSequence: blockTripSequence,
            userStopID: "1_1120",
            userStopSequence: 22,
            shapeID: "1_20049008",
            serverTime: serverTime
        ))
    }

    private func metres(_ line: [CLLocationCoordinate2D]) -> Double {
        zip(line, line.dropFirst()).reduce(0) { total, pair in
            total + CLLocation(latitude: pair.0.latitude, longitude: pair.0.longitude)
                .distance(from: CLLocation(latitude: pair.1.latitude, longitude: pair.1.longitude))
        }
    }

    /// How far in from the rect's nearest edge a point sits, as a share of the
    /// rect's size on that axis.
    private func inset(of coordinate: CLLocationCoordinate2D, in rect: MKMapRect) -> Double {
        let point = MKMapPoint(coordinate)
        let horizontal = min(point.x - rect.minX, rect.maxX - point.x) / rect.width
        let vertical = min(point.y - rect.minY, rect.maxY - point.y) / rect.height
        return min(horizontal, vertical)
    }

    /// A framed size grown by the padding on both sides.
    private let padded = 1 + 2 * WatchTripMap.cameraPadding

    private func isSame(_ lhs: CLLocationCoordinate2D?, _ rhs: CLLocationCoordinate2D) -> Bool {
        guard let lhs else { return false }
        return abs(lhs.latitude - rhs.latitude) < 1e-9 && abs(lhs.longitude - rhs.longitude) < 1e-9
    }

    // MARK: - A live trip

    @Test func `a live trip places the vehicle at its fix and the rider's stop by name`() throws {
        let map = WatchTripMap(stops: try liveStops(serverTime: serverTime), shape: try capturedShape())

        let vehicle = try #require(map.vehicle)
        let vehicleAtFix = isSame(vehicle.coordinate, CLLocationCoordinate2D(latitude: 47.61555099487305, longitude: -122.32080078125))
        #expect(vehicleAtFix)
        #expect(!vehicle.isOld)
        let stop = try #require(map.userStop)
        #expect(stop.name == "Pine St & 4th Ave")
        let stopAtRiderStop = isSame(stop.coordinate, riderStop)
        #expect(stopAtRiderStop)
        #expect(map.caption == nil)
        #expect(map.hasContent)
    }

    @Test func `a live trip splits the line where the vehicle is along it`() throws {
        let shape = try capturedShape()
        let map = WatchTripMap(stops: try liveStops(serverTime: serverTime), shape: shape)

        // 5,908 of 7,353 m: the share of the shape behind the vehicle.
        let spentShare = metres(map.spentLine) / metres(shape)
        #expect(abs(spentShare - 5907.92 / 7352.65) < 0.005)
        // The two halves meet at the cut.
        let halvesMeet = isSame(map.spentLine.last, try #require(map.aheadLine.first))
        #expect(halvesMeet)
    }

    @Test func `the camera holds the vehicle and the rider's stop clear of its edges`() throws {
        let map = WatchTripMap(stops: try liveStops(serverTime: serverTime), shape: try capturedShape())

        let rect = try #require(map.cameraRect)
        let vehicle = try #require(map.vehicle)
        // Each a sixth of the way in at least: the padding's share of the rect.
        #expect(inset(of: vehicle.coordinate, in: rect) >= 0.15)
        #expect(inset(of: riderStop, in: rect) >= 0.15)
        // The two are 1.4 km apart, so a rect much bigger than the pair means
        // the whole shape was framed.
        let pair = TripCameraFraming.boundingRect(of: [vehicle.coordinate, riderStop])
        let largest = TripCameraFraming.maximumCorridorExpansion * padded
        let fitsThePair = rect.width <= pair.width * largest && rect.height <= pair.height * largest
        #expect(fitsThePair)
        let shapeRect = TripCameraFraming.boundingRect(of: try capturedShape())
        let shapeIsTaller = shapeRect.height > pair.height * largest
        try #require(shapeIsTaller)
    }

    @Test func `no shape draws no line but still places the vehicle and the stop`() throws {
        let map = WatchTripMap(stops: try liveStops(serverTime: serverTime), shape: nil)

        #expect(map.spentLine.isEmpty)
        #expect(map.aheadLine.isEmpty)
        let placesBoth = map.vehicle != nil && map.userStop != nil && map.cameraRect != nil
        #expect(placesBoth)
    }

    // MARK: - The fix's age

    @Test func `a fix as old as the horizon is not yet old`() throws {
        let stops = try liveStops(serverTime: fixTime.addingTimeInterval(120))
        let map = WatchTripMap(stops: stops, shape: nil, horizon: 120)

        let vehicle = try #require(map.vehicle)
        #expect(!vehicle.isOld)
        #expect(map.caption == nil)
    }

    @Test func `a fix older than the horizon is faded and says when it last reported`() throws {
        let stops = try liveStops(serverTime: fixTime.addingTimeInterval(121))
        let map = WatchTripMap(stops: stops, shape: nil, horizon: 120)

        let vehicle = try #require(map.vehicle)
        #expect(vehicle.isOld)
        #expect(map.caption == .lastReported(fixTime))
    }

    @Test func `the age is measured against the server's clock, not the device's`() throws {
        // The fix was captured on 2026-12-18: hours old or more by the clock
        // of any test run, and 43 s old by the server's.
        let map = WatchTripMap(stops: try liveStops(serverTime: serverTime), shape: nil)

        let isOld = try #require(map.vehicle).isOld
        #expect(!isOld)
    }

    @Test func `a response without a server time never counts the fix as old`() throws {
        let map = WatchTripMap(stops: try liveStops(serverTime: nil), shape: nil)

        let isOld = try #require(map.vehicle).isOld
        #expect(!isOld)
    }

    // MARK: - No live vehicle on this trip

    @Test func `a scheduled trip draws the whole line ahead and frames the rider's stop`() throws {
        let details = try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_801199401.json") { entry in
            entry.removeValue(forKey: "status")
        }
        let stops = try #require(WatchTripStops(details: details, departure: try capturedDeparture(), serverTime: serverTime))
        let shape = try capturedShape()
        let map = WatchTripMap(stops: stops, shape: shape)

        let hasVehicle = map.vehicle != nil
        #expect(!hasVehicle)
        #expect(map.spentLine.isEmpty)
        #expect(map.aheadLine.count == shape.count)
        #expect(map.caption == .scheduled)
        // The stop in the middle of the minimum span, padded; not the whole
        // 7 km shape.
        let rect = try #require(map.cameraRect)
        #expect(inset(of: riderStop, in: rect) > 0.49)
        let span = rect.width / MKMapPointsPerMeterAtLatitude(riderStop.latitude)
        #expect(abs(span - TripCameraFraming.minimumSpan * padded) < 1)
    }

    @Test func `a vehicle still on an earlier trip of its block draws no vehicle and the whole line ahead`() throws {
        let map = WatchTripMap(stops: try stops(onTripBlockSequence: 6), shape: try capturedShape())

        let hasVehicle = map.vehicle != nil
        #expect(!hasVehicle)
        #expect(map.spentLine.isEmpty)
        #expect(map.caption == .scheduled)
    }

    @Test func `an ended trip draws no vehicle and the whole line behind`() throws {
        let shape = try capturedShape()
        let map = WatchTripMap(stops: try stops(onTripBlockSequence: 4), shape: shape)

        let hasVehicle = map.vehicle != nil
        #expect(!hasVehicle)
        #expect(map.spentLine.count == shape.count)
        #expect(map.aheadLine.isEmpty)
        #expect(map.caption == .ended)
    }

    // MARK: - Past the rider's stop

    @Test func `a vehicle past the rider's stop is still drawn and the caption says so`() throws {
        let details = try capturedDetails()
        let earlierStop = details.stopTimes[10]
        let stops = try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: details.status,
            tripID: details.tripID,
            blockTripSequence: 5,
            userStopID: earlierStop.stopID,
            userStopSequence: 10,
            shapeID: "1_20049008",
            serverTime: serverTime
        ))
        let map = WatchTripMap(stops: stops, shape: try capturedShape())

        let hasVehicle = map.vehicle != nil
        #expect(hasVehicle)
        #expect(map.userStop?.name == earlierStop.stop?.name)
        #expect(map.caption == .pastYourStop)
    }
}
