//
//  WatchVehicleStatusTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
@testable import OBAKitCore

/// What the watch's trip header says about the vehicle, on the captured route
/// 49 trip: vehicle 1_4388, 5,908 m along the trip with stop 17 next, `EMPTY`,
/// and a position 43 s old when the server answered.
@MainActor
@Suite(.serialized)
struct WatchVehicleStatusTests {

    /// The fix's time, from the status's `lastLocationUpdateTime`.
    private let fixTime = Date(timeIntervalSince1970: 1_797_581_001)
    /// The response's `currentTime`.
    private let serverTime = Date(timeIntervalSince1970: 1_797_581_044.177)
    /// When the watch got the response, by a clock an hour behind the server's.
    private let receivedAt = Date(timeIntervalSince1970: 1_797_577_444)

    private let formatter: MKDistanceFormatter = {
        let formatter = MKDistanceFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.units = .imperial
        return formatter
    }()

    private func capturedDeparture() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(type: ArrivalDeparture.self, fileName: "arrival-and-departure-for-stop-1_1120.json")
    }

    /// The captured response, with its status's fields replaced; `NSNull`
    /// stands for a field sent as null.
    private func details(status changes: [String: Any] = [:]) throws -> TripDetails {
        try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_801199401.json") { entry in
            var status = entry["status"] as? [String: Any] ?? [:]
            status.merge(changes) { $1 }
            entry["status"] = status
        }
    }

    /// `riderStop` is the row the rider tapped from; the captured departure is
    /// for the last one, 22.
    private func stops(
        _ details: TripDetails,
        riderStop: Int = 22,
        tripID: TripIdentifier? = nil,
        blockTripSequence: Int = 5
    ) throws -> WatchTripStops {
        try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: details.status,
            tripID: tripID ?? details.tripID,
            blockTripSequence: blockTripSequence,
            userStopID: details.stopTimes[riderStop].stopID,
            userStopSequence: riderStop,
            shapeID: nil,
            serverTime: serverTime
        ))
    }

    private func vehicle(status changes: [String: Any] = [:], riderStop: Int = 22) throws -> WatchVehicleStatus {
        try #require(try stops(details(status: changes), riderStop: riderStop).vehicleStatus)
    }

    /// The phone's words for a position this many seconds old.
    private func phoneFreshness(_ age: TimeInterval) -> String? {
        TripProvenanceLine.freshness(lastUpdate: fixTime, isEstimated: false, relativeTo: fixTime + age)
    }

    private func line(age: TimeInterval) -> String? {
        TripProvenanceLine.text(routeName: nil, vehicleLabel: "Vehicle 4388", freshness: phoneFreshness(age))
    }

    // MARK: - Distance

    /// The two fixtures were captured with the vehicle at the same spot, so the
    /// watch's sum has the server's own answer to match.
    @Test func `distance and stop count are the ones the server gives the phone`() throws {
        let departure = try capturedDeparture()
        let detailsDistance = try #require(try details().status).distanceAlongTrip
        try #require(departure.tripStatus?.distanceAlongTrip == detailsDistance)

        let vehicle = try vehicle()

        let approach = try #require(vehicle.approach)
        #expect(abs(approach.meters - departure.distanceFromStop) < 0.001)
        #expect(approach.stops == departure.numberOfStopsAway)
        let phone = try #require(TripETADistance.make(departure: departure, formatter: formatter))
        #expect(vehicle.distance(formatter: formatter) == phone)
        #expect(phone.text.hasSuffix("· 5 stops"))
    }

    @Test func `a vehicle whose next stop is the rider's is arriving`() throws {
        let vehicle = try vehicle(riderStop: 17)

        #expect(vehicle.approach?.stops == 0)
        #expect(vehicle.distance(formatter: formatter)?.text == "Arriving at your stop")
    }

    @Test func `a vehicle past the rider's stop has no distance and keeps the rest`() throws {
        let stops = try stops(details(), riderStop: 10)
        #expect(stops.progress == .pastYourStop)

        let vehicle = try #require(stops.vehicleStatus)
        #expect(vehicle.distance(formatter: formatter) == nil)
        #expect(vehicle.occupancy == .empty)
        #expect(vehicle.vehicleLabel == "Vehicle 4388")
    }

    /// Still closest to the rider's stop, so not yet "past" it for the list,
    /// but the next stop is the one after.
    @Test func `a vehicle just leaving the rider's stop has no distance`() throws {
        let details = try details(status: ["closestStop": "1_11070"])
        let stops = try stops(details, riderStop: 16)
        #expect(stops.progress == .live)

        let vehicle = try #require(stops.vehicleStatus)
        #expect(vehicle.approach?.stops == -1)
        #expect(vehicle.distance(formatter: formatter) == nil)
    }

    /// The loop's first visit to the next stop is behind the vehicle; counting
    /// from there would make 5 stops 19.
    @Test func `a stop the trip visits twice is counted from the vehicle`() throws {
        let looped = try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_801199401.json") { entry in
            var schedule = entry["schedule"] as? [String: Any] ?? [:]
            var stopTimes = schedule["stopTimes"] as? [[String: Any]] ?? []
            stopTimes[3]["stopId"] = stopTimes[17]["stopId"]
            schedule["stopTimes"] = stopTimes
            entry["schedule"] = schedule
        }

        let vehicle = try #require(try stops(looped).vehicleStatus)

        #expect(vehicle.approach?.stops == 5)
    }

    /// A trip that calls at A, B, A, B, C, a kilometer apart, with the rider at C.
    /// B is always the next stop, so only the distances tell the laps apart.
    /// - Parameters:
    ///   - unmeasured: The stops the server sends no distance for.
    ///   - secondA: Where the second A is, in meters.
    private func loopApproach(
        vehicleAt distance: Double,
        unmeasured: Set<Int> = [],
        secondA: Double = 2000
    ) throws -> WatchVehicleStatus.Approach {
        let (a, b, c) = ("1_10911", "1_10912", "1_10914")
        let distances: [Double] = [0, 1000, secondA, 3000, 4000]
        let details = try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_801199401.json") { entry in
            var schedule = entry["schedule"] as? [String: Any] ?? [:]
            let stopTimes = schedule["stopTimes"] as? [[String: Any]] ?? []
            schedule["stopTimes"] = zip(stopTimes, [a, b, a, b, c]).enumerated().map { index, pair in
                var stopTime = pair.0
                stopTime["stopId"] = pair.1
                stopTime["distanceAlongTrip"] = unmeasured.contains(index) ? nil : distances[index]
                return stopTime
            }
            entry["schedule"] = schedule

            var status = entry["status"] as? [String: Any] ?? [:]
            status.merge(["closestStop": a, "nextStop": b, "distanceAlongTrip": distance]) { $1 }
            entry["status"] = status
        }
        return try #require(try stops(details, riderStop: 4).vehicleStatus?.approach)
    }

    /// The stop list puts the vehicle at the last A before the rider's stop,
    /// which is a lap too far on the first one.
    @Test func `on a loop the count is from the lap the vehicle is on`() throws {
        let firstLap = try loopApproach(vehicleAt: 100)
        #expect(firstLap == .init(meters: 3900, stops: 3))

        let secondLap = try loopApproach(vehicleAt: 2100)
        #expect(secondLap == .init(meters: 1900, stops: 1))
    }

    /// The second argument puts it a few meters past the stop, as a long
    /// vehicle or an inexact position does.
    @Test(arguments: [1000, 1020] as [Double])
    func `a vehicle standing at its next stop isn't counted from the next lap`(distance: Double) throws {
        let standing = try loopApproach(vehicleAt: distance)
        #expect(standing == .init(meters: 4000 - distance, stops: 3))
    }

    /// The second A is 10 meters past the B the vehicle stands at, as two bays
    /// can be, so the vehicle is past that A and still at the first B.
    @Test func `a vehicle standing at its next stop is counted from there with another stop just behind it`() throws {
        let standing = try loopApproach(vehicleAt: 1020, secondA: 1010)
        #expect(standing == .init(meters: 2980, stops: 3))
    }

    /// Either visit to B can be the one without a distance. The vehicle's row is
    /// the second A in every case, so it can't tell the laps apart. At 2020 the
    /// vehicle has just left the second A.
    @Test(arguments: [1, 3], [(100, 3), (2020, 1), (2100, 1)] as [(Double, Int)])
    func `on a loop a visit without a distance is placed by the stops around it`(unmeasured: Int, vehicle: (distance: Double, stops: Int)) throws {
        let approach = try loopApproach(vehicleAt: vehicle.distance, unmeasured: [unmeasured])
        #expect(approach == .init(meters: 4000 - vehicle.distance, stops: vehicle.stops))
    }

    /// The rider's own distance is needed in any case.
    @Test func `without the stops' distances the count is from the vehicle's row`() throws {
        let approach = try loopApproach(vehicleAt: 2100, unmeasured: [0, 1, 2, 3])
        #expect(approach == .init(meters: 1900, stops: 1))
    }

    @Test func `no next stop, no distance`() throws {
        let vehicle = try vehicle(status: ["nextStop": NSNull()])
        #expect(vehicle.distance(formatter: formatter) == nil)
    }

    // MARK: - Only a vehicle live on this trip

    @Test func `a schedule-only trip says nothing about a vehicle`() throws {
        let stops = try stops(details(status: ["predicted": false]))

        #expect(stops.progress == .scheduled)
        #expect(stops.vehicleStatus == nil)
    }

    @Test func `a canceled trip says nothing about a vehicle`() throws {
        let stops = try stops(details(status: ["status": "CANCELED"]))
        #expect(stops.vehicleStatus == nil)
    }

    /// `blockTripSequence` 6 puts the vehicle on the trip before this one, 4 on
    /// the one after.
    @Test(arguments: [4, 6])
    func `a vehicle on another trip of the block is not this trip's`(blockTripSequence: Int) throws {
        let stops = try stops(details(), tripID: "1_other_trip_of_block", blockTripSequence: blockTripSequence)
        #expect(stops.vehicleStatus == nil)
    }

    // MARK: - Occupancy

    @Test func `how full the vehicle is comes from the trip's own status`() throws {
        let vehicle = try vehicle(status: ["occupancyStatus": "STANDING_ROOM_ONLY"])
        #expect(vehicle.occupancy == .standingRoomOnly)
    }

    /// The last is a value this version doesn't know: it costs the badge, not
    /// the vehicle.
    @Test(arguments: ["", "NO_DATA_AVAILABLE", "ROOF_RACK_ONLY"])
    func `an occupancy that says nothing shows no badge`(value: String) throws {
        let vehicle = try vehicle(status: ["occupancyStatus": value])

        #expect(vehicle.occupancy == nil)
        #expect(vehicle.vehicleLabel == "Vehicle 4388")
    }

    // MARK: - Which vehicle, and how old its position is

    @Test func `the line names the vehicle and ages its position by the server's clock`() throws {
        let vehicle = try vehicle()

        // 43 s old on arrival, whatever the watch's clock says.
        #expect(vehicle.provenance(at: receivedAt, receivedAt: receivedAt, showsSeconds: true) == line(age: 43))
        #expect(vehicle.provenance(at: receivedAt + 10, receivedAt: receivedAt, showsSeconds: true) == line(age: 53))
        #expect(line(age: 43) != line(age: 53))
    }

    /// Polls that fail leave the same response on screen; its age keeps counting.
    @Test func `an old position reads in minutes`() throws {
        let old = try vehicle().provenance(at: receivedAt + 600, receivedAt: receivedAt, showsSeconds: true)

        #expect(old == line(age: 643))
        #expect(line(age: 643) == line(age: 600))
    }

    /// Redrawn once a minute, "43s ago" would stay up long after it was wrong.
    @Test func `with the wrist down an age shows only from a minute up`() throws {
        let vehicle = try vehicle()

        #expect(vehicle.provenance(at: receivedAt + 16, receivedAt: receivedAt, showsSeconds: false) == "Vehicle 4388")
        #expect(vehicle.provenance(at: receivedAt + 17, receivedAt: receivedAt, showsSeconds: false) == line(age: 60))
    }

    /// A vehicle's clock can run ahead of the server's, and the watch's can be
    /// set back while the screen is up.
    @Test func `an age is never below a second`() throws {
        let ahead = try vehicle(status: ["lastLocationUpdateTime": 1_797_581_050_000])
        #expect(ahead.positionAge(at: receivedAt, receivedAt: receivedAt) == 1)

        let age = try #require(try vehicle().positionAge(at: receivedAt - 3600, receivedAt: receivedAt))
        #expect(abs(age - 43.177) < 0.001)
    }

    /// `lastUpdateTime` moves with any report, the location's time only with a
    /// position. The map uses the second, so the header does too.
    @Test func `the age is of the position the map draws`() throws {
        let stops = try stops(details(status: ["lastUpdateTime": 1_797_581_040_000]))

        #expect(stops.vehicleStatus?.positionTime == fixTime)
        #expect(stops.vehicleFix?.fixTime == fixTime)
    }

    @Test func `a status without a location uses its last update`() throws {
        let vehicle = try vehicle(status: ["lastKnownLocation": NSNull(), "lastLocationUpdateTime": 0])
        #expect(vehicle.positionTime == fixTime)
    }

    @Test(arguments: [nil, ""] as [String?])
    func `a feed that names no vehicle shows the age alone`(vehicleID: String?) throws {
        let vehicle = try vehicle(status: ["vehicleId": vehicleID ?? NSNull()])

        #expect(vehicle.vehicleLabel == nil)
        #expect(vehicle.hasProvenance)
        #expect(vehicle.provenance(at: receivedAt, receivedAt: receivedAt, showsSeconds: true) == phoneFreshness(43))
    }

    @Test func `no last update shows the vehicle alone`() throws {
        let vehicle = try vehicle(status: ["lastUpdateTime": 0, "lastLocationUpdateTime": 0])

        #expect(vehicle.positionTime == nil)
        #expect(vehicle.hasProvenance)
        #expect(vehicle.provenance(at: receivedAt, receivedAt: receivedAt, showsSeconds: true) == "Vehicle 4388")
    }

    @Test func `neither a vehicle nor a last update is no line at all`() throws {
        let vehicle = try vehicle(status: ["vehicleId": "", "lastUpdateTime": 0, "lastLocationUpdateTime": 0])

        #expect(!vehicle.hasProvenance)
        #expect(vehicle.provenance(at: receivedAt, receivedAt: receivedAt, showsSeconds: true) == nil)
    }
}
