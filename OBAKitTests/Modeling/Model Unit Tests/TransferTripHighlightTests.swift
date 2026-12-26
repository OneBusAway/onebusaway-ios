//
//  TransferTripHighlightTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct TransferTripHighlightTests {

    @Test func `Trip ID from nil context is nil`() {
        #expect(TransferTripHighlight.tripID(from: nil) == nil)
    }

    @Test func `Trip ID from context without trip ID is nil`() {
        let context = TransferContext(
            arrivalTime: Date(),
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill"
        )
        #expect(TransferTripHighlight.tripID(from: context) == nil)
    }

    @Test func `Trip ID from context with trip ID returns that ID`() {
        let context = TransferContext(
            arrivalTime: Date(),
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: "trip_42"
        )
        #expect(TransferTripHighlight.tripID(from: context) == "trip_42")
    }

    @Test func `Should highlight matching trip ID`() {
        let context = TransferContext(
            arrivalTime: Date(),
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: "trip_42"
        )
        #expect(TransferTripHighlight.shouldHighlight(tripID: "trip_42", context: context))
        #expect(!TransferTripHighlight.shouldHighlight(tripID: "other", context: context))
        #expect(!TransferTripHighlight.shouldHighlight(tripID: "trip_42", context: nil))
    }

    // MARK: - departureID(in:context:)

    /// `Fixtures.arrivalDeparture` times are seconds since the reference date.
    private func context(arrivingAt seconds: Int, tripID: String?) -> TransferContext {
        TransferContext(
            arrivalTime: Date(timeIntervalSinceReferenceDate: TimeInterval(seconds)),
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: tripID
        )
    }

    @Test func `A loop trip serving the stop twice highlights only the visit closest to the arrival time`() throws {
        let first = try Fixtures.arrivalDeparture(scheduledArrival: 1_700_000_000, stopSequence: 3, tripID: "loop_trip")
        let other = try Fixtures.arrivalDeparture(scheduledArrival: 1_700_001_790, stopSequence: 4, tripID: "other_trip")
        let second = try Fixtures.arrivalDeparture(scheduledArrival: 1_700_001_800, stopSequence: 17, tripID: "loop_trip")
        let secondID = second.id

        // Predictions have moved the second visit two minutes since the
        // context was made, so no departure matches its time exactly.
        let highlighted = TransferTripHighlight.departureID(
            in: [first, other, second],
            context: context(arrivingAt: 1_700_001_680, tripID: "loop_trip")
        )

        #expect(highlighted == secondID)
    }

    @Test func `A trip serving the stop once is highlighted however far its time has moved`() throws {
        let departure = try Fixtures.arrivalDeparture(scheduledArrival: 1_700_000_000, tripID: "trip_42")
        let other = try Fixtures.arrivalDeparture(scheduledArrival: 1_700_000_000, tripID: "other_trip")
        let departureID = departure.id

        let highlighted = TransferTripHighlight.departureID(
            in: [other, departure],
            context: context(arrivingAt: 1_700_000_600, tripID: "trip_42")
        )

        #expect(highlighted == departureID)
    }

    @Test func `Without a transfer trip on the list nothing is highlighted`() throws {
        let departures = [try Fixtures.arrivalDeparture(tripID: "trip_42")]

        #expect(TransferTripHighlight.departureID(in: departures, context: nil) == nil)
        #expect(TransferTripHighlight.departureID(in: departures, context: context(arrivingAt: 1_700_000_000, tripID: nil)) == nil)
        #expect(TransferTripHighlight.departureID(in: departures, context: context(arrivingAt: 1_700_000_000, tripID: "other_trip")) == nil)
    }

    @Test func `A different service day's run cannot stand in for the transfer trip`() throws {
        let origin = try Fixtures.arrivalDeparture(tripID: "night", serviceDate: 1_700_000_000)
        let sameRun = try Fixtures.arrivalDeparture(scheduledArrival: 1_700_090_300, tripID: "night", serviceDate: 1_700_000_000)
        let nextRun = try Fixtures.arrivalDeparture(scheduledArrival: 1_700_090_000, tripID: "night", serviceDate: 1_700_086_400)
        let transfer = TransferContext.from(arrivalDeparture: origin, arrivalDate: nextRun.arrivalDepartureDate)

        #expect(TransferTripHighlight.departureID(in: [nextRun], context: transfer) == nil)
        #expect(TransferTripHighlight.departureID(in: [nextRun, sameRun], context: transfer) == sameRun.id)
    }
}
