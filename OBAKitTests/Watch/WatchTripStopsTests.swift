//
//  WatchTripStopsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// The watch trip screen's rules, on real responses. The captured trip is
/// King County Metro route 49 (23 stops): its vehicle is live on the trip at
/// stop 17, and the departure is for the last stop, sequence 22.
@Suite(.serialized)
struct WatchTripStopsTests {

    private func capturedDetails() throws -> TripDetails {
        try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_801199401.json")
    }

    private func capturedDeparture() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(type: ArrivalDeparture.self, fileName: "arrival-and-departure-for-stop-1_1120.json")
    }

    private func capturedStatus() throws -> TripStatus {
        try #require(try capturedDetails().status)
    }

    /// The bus on this departure is still finishing the previous trip of its
    /// block (status block sequence 7, departure 8).
    private func departureBehindAnEarlierTrip() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(type: ArrivalDeparture.self, fileName: "arrival-and-departure-for-stop-1_11420.json")
    }

    // MARK: - Where the status comes from

    @Test func `trip details without a status show no vehicle, whatever the departure says`() throws {
        // The departure's status is from the moment of the tap. Here it is
        // live on this very trip, so falling back to it would put a vehicle
        // at stop 17 that the server no longer reports.
        let departure = try capturedDeparture()
        let departureIsLiveOnTrip = departure.tripStatus?.isRealTime == true && departure.tripStatus?.activeTripID == departure.tripID
        try #require(departureIsLiveOnTrip)
        let details = try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_801199401.json") { entry in
            entry.removeValue(forKey: "status")
        }
        let detailsHasStatus = details.status != nil
        try #require(!detailsHasStatus)

        let stops = try #require(WatchTripStops(details: details, departure: departure, serverTime: nil))

        let vehicleIndex = stops.stopList.vehicleIndex
        #expect(vehicleIndex == nil)
        #expect(stops.progress == .scheduled)
    }

    // MARK: - The vehicle gate

    @Test func `live status on this trip places the vehicle at its closest stop`() throws {
        let stops = try #require(WatchTripStops(details: try capturedDetails(), departure: try capturedDeparture(), serverTime: nil))

        let vehicleIndex = stops.stopList.vehicleIndex
        #expect(vehicleIndex == 17)
        let vehicleStopID = stops.stopList.rows[17].stopID
        #expect(vehicleStopID == "1_11080")
        let isVehicleHere = stops.stopList.rows[17].isVehicleHere
        #expect(isVehicleHere)
        #expect(stops.progress == .live)
    }

    @Test func `live status on this trip gives the map its fix, progress, shape and server time`() throws {
        let serverTime = Date(timeIntervalSince1970: 1_797_581_044.177)
        let stops = try #require(WatchTripStops(details: try capturedDetails(), departure: try capturedDeparture(), serverTime: serverTime))

        let fix = try #require(stops.vehicleFix)
        #expect(fix.coordinate.latitude == 47.61555099487305)
        #expect(fix.coordinate.longitude == -122.32080078125)
        #expect(fix.fixTime == Date(timeIntervalSince1970: 1_797_581_001))
        let lineProgress = try #require(stops.lineProgress)
        #expect(abs(lineProgress - 5907.920912734822 / 7352.6495479418745) < 1e-9)
        #expect(stops.shapeID == "1_20049008")
        #expect(stops.serverTime == serverTime)
    }

    @Test func `status for an earlier trip of the block gives the map no fix or progress`() throws {
        // Its distances are along the earlier trip's shape, not this one's.
        let details = try capturedDetails()
        let stops = try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: try capturedStatus(),
            tripID: "1_next_trip_of_block",
            blockTripSequence: 6,
            userStopID: "1_1120",
            userStopSequence: 22,
            shapeID: "1_20049008",
            serverTime: nil
        ))

        let hasFix = stops.vehicleFix != nil
        #expect(!hasFix)
        let hasLineProgress = stops.lineProgress != nil
        #expect(!hasLineProgress)
    }

    @Test func `status for an earlier trip of the block shows no vehicle yet`() throws {
        let departure = try departureBehindAnEarlierTrip()
        let state = WatchTripStops.vehicleState(
            status: departure.tripStatus,
            tripID: departure.tripID,
            blockTripSequence: departure.blockTripSequence
        )
        #expect(state == .notStarted)

        // A live status whose closest stop is on this trip's list still places
        // nothing when it is for the block's previous trip.
        let details = try capturedDetails()
        let stops = try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: try capturedStatus(),
            tripID: "1_next_trip_of_block",
            blockTripSequence: 6,
            userStopID: "1_1120",
            userStopSequence: 22,
            shapeID: nil,
            serverTime: nil
        ))
        let vehicleIndex = stops.stopList.vehicleIndex
        #expect(vehicleIndex == nil)
        #expect(stops.progress == .scheduled)
    }

    @Test func `status for a later trip of the block means the trip has ended`() throws {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals_and_departures_for_stop_hart_6497.json")
        let departure = try #require(arrivals.arrivalsAndDepartures.first { $0.tripID.hasSuffix("_99283") })
        let state = WatchTripStops.vehicleState(
            status: departure.tripStatus,
            tripID: departure.tripID,
            blockTripSequence: departure.blockTripSequence
        )
        #expect(state == .ended)

        let details = try capturedDetails()
        let stops = try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: try capturedStatus(),
            tripID: "1_previous_trip_of_block",
            blockTripSequence: 4,
            userStopID: "1_1120",
            userStopSequence: 22,
            shapeID: nil,
            serverTime: nil
        ))
        let vehicleIndex = stops.stopList.vehicleIndex
        #expect(vehicleIndex == nil)
        #expect(stops.progress == .ended)
    }

    @Test func `schedule-only status shows no vehicle`() throws {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals_and_departures_for_stop_1_10020_no_realtime.json")
        let departure = try #require(arrivals.arrivalsAndDepartures.first)
        let state = WatchTripStops.vehicleState(
            status: departure.tripStatus,
            tripID: departure.tripID,
            blockTripSequence: departure.blockTripSequence
        )
        #expect(state == .noRealTime)

        let details = try capturedDetails()
        let stops = try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: try capturedStatus().updating(isRealTime: false),
            tripID: details.tripID,
            blockTripSequence: 5,
            userStopID: "1_1120",
            userStopSequence: 22,
            shapeID: nil,
            serverTime: nil
        ))
        let vehicleIndex = stops.stopList.vehicleIndex
        #expect(vehicleIndex == nil)
        #expect(stops.progress == .scheduled)
    }

    @Test func `canceled status shows no vehicle`() throws {
        let details = try capturedDetails()
        let canceled = try capturedStatus().updating(statusModifier: .canceled)

        let state = WatchTripStops.vehicleState(status: canceled, tripID: details.tripID, blockTripSequence: 5)
        #expect(state == .noRealTime)

        let stops = try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: canceled,
            tripID: details.tripID,
            blockTripSequence: 5,
            userStopID: "1_1120",
            userStopSequence: 22,
            shapeID: nil,
            serverTime: nil
        ))
        let vehicleIndex = stops.stopList.vehicleIndex
        #expect(vehicleIndex == nil)
    }

    // MARK: - The list and the status line

    @Test func `captured trip folds the passed stops and the stops before the rider's`() throws {
        let stops = try #require(WatchTripStops(details: try capturedDetails(), departure: try capturedDeparture(), serverTime: nil))

        let items = stops.stopList.items(expanded: [])
        let ids = items.map(\.id)
        #expect(ids == ["group-passed", "17-1_11080", "group-approaching", "22-1_1120"])

        let runSizes: [Int] = items.compactMap {
            if case .group(let group, _) = $0 { return group.rows.count }
            return nil
        }
        #expect(runSizes == [17, 4])

        let riderRow = stops.stopList.rows[22]
        let riderRowIsMarked = riderRow.isUserStop && riderRow.isTerminal && !riderRow.isPassed
        #expect(riderRowIsMarked)
    }

    @Test func `a vehicle beyond the rider's stop is past it and the stop stays marked`() throws {
        let details = try capturedDetails()
        let riderStop = details.stopTimes[10]

        let stops = try #require(WatchTripStops(
            stopTimes: details.stopTimes,
            status: try capturedStatus(),
            tripID: details.tripID,
            blockTripSequence: 5,
            userStopID: riderStop.stopID,
            userStopSequence: 10,
            shapeID: nil,
            serverTime: nil
        ))

        #expect(stops.progress == .pastYourStop)
        let riderRow = stops.stopList.rows[10]
        let riderRowIsMarkedAndPassed = riderRow.isUserStop && riderRow.isPassed
        #expect(riderRowIsMarkedAndPassed)
    }

    @Test func `trip details without stop times are unavailable`() {
        let stops = WatchTripStops(
            stopTimes: [],
            status: nil,
            tripID: "1_801199401",
            blockTripSequence: 5,
            userStopID: "1_1120",
            userStopSequence: 22,
            shapeID: nil,
            serverTime: nil
        )
        let isUnavailable = stops == nil
        #expect(isUnavailable)
    }
}
