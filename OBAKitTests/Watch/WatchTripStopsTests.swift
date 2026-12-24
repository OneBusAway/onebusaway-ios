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

    // MARK: - Opening a stop

    /// The captured trip with some of its calls moved to other stop IDs, by
    /// row: a loop, or a stop the references leave out.
    private func details(callingAt stopIDs: [Int: StopID]) throws -> TripDetails {
        try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_801199401.json") { entry in
            var schedule = entry["schedule"] as? [String: Any] ?? [:]
            var stopTimes = schedule["stopTimes"] as? [[String: Any]] ?? []
            for (index, stopID) in stopIDs {
                stopTimes[index]["stopId"] = stopID
            }
            schedule["stopTimes"] = stopTimes
            entry["schedule"] = schedule
        }
    }

    @Test func `every stop but the rider's opens its own departures`() throws {
        // Passed stops (0 to 16) and the vehicle's (17) included.
        let stops = try #require(WatchTripStops(details: try capturedDetails(), departure: try capturedDeparture(), serverTime: nil))
        let rows = stops.stopList.rows
        try #require(rows.count == 23)

        let opened: [StopID?] = rows.map { stops.stopOpened(by: $0)?.id }
        let expected: [StopID?] = rows.map { $0.stopID == "1_1120" ? nil : $0.stopID }
        #expect(opened == expected)
    }

    @Test func `the opened stop is the one the references resolved`() throws {
        let stops = try #require(WatchTripStops(details: try capturedDetails(), departure: try capturedDeparture(), serverTime: nil))
        let row = stops.stopList.rows[6]

        let stop = try #require(stops.stopOpened(by: row))
        let stopID = stop.id
        #expect(stopID == "1_10920")
        let name = stop.name
        #expect(name == row.name)
    }

    @Test func `a loop opens a stop at every visit, and the rider's stop at none`() throws {
        // Row 5 calls at the rider's stop before row 22 does, and row 10 at
        // row 1's stop again.
        let details = try details(callingAt: [5: "1_1120", 10: "1_10912"])
        let stops = try #require(WatchTripStops(details: details, departure: try capturedDeparture(), serverTime: nil))
        let rows = stops.stopList.rows
        let riderRowIsTheLastVisit = rows[22].isUserStop && !rows[5].isUserStop
        try #require(riderRowIsTheLastVisit)

        let earlierVisitToRiderStop = stops.stopOpened(by: rows[5])?.id
        #expect(earlierVisitToRiderStop == nil)
        let riderStop = stops.stopOpened(by: rows[22])?.id
        #expect(riderStop == nil)
        let firstVisit = stops.stopOpened(by: rows[1])?.id
        #expect(firstVisit == "1_10912")
        let secondVisit = stops.stopOpened(by: rows[10])?.id
        #expect(secondVisit == "1_10912")
    }

    @Test func `a stop missing from the references opens nothing`() throws {
        let details = try details(callingAt: [6: "1_not_in_references"])
        let stops = try #require(WatchTripStops(details: details, departure: try capturedDeparture(), serverTime: nil))
        let rows = stops.stopList.rows
        let rowStopID = rows[6].stopID
        try #require(rowStopID == "1_not_in_references")

        let missing = stops.stopOpened(by: rows[6])?.id
        #expect(missing == nil)
        // Its neighbors still open.
        let before = stops.stopOpened(by: rows[5])?.id
        #expect(before == "1_10916")
        let after = stops.stopOpened(by: rows[7])?.id
        #expect(after == "1_10940")
    }
}
