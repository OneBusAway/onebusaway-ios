//
//  DestinationArrivalTests.swift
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

/// `DestinationArrival.estimate` turns a departure from a bookmark's origin
/// plus its trip's schedule into an arrival at the bookmark's destination (#1080).
struct DestinationArrivalTests {

    /// Service date for every schedule below. `Fixtures.arrivalDeparture` takes
    /// seconds since the 2001 reference date, so times are built the same way.
    private let serviceDate = Date(timeIntervalSinceReferenceDate: 1_700_000_000)

    /// Builds a trip's stop times, one stop every 10 minutes from the service date.
    private func stopTimes(_ stopIDs: [String]) throws -> [TripStopTime] {
        try stopIDs.enumerated().map { index, stopID in
            let seconds = index * 600
            let stopTime = try Fixtures.dictionaryToModel(
                type: TripStopTime.self,
                dictionary: ["stopId": stopID, "arrivalTime": seconds, "departureTime": seconds]
            )
            stopTime.serviceDate = serviceDate
            return stopTime
        }
    }

    /// Seconds-since-reference-date for the stop at `index` in `stopTimes(_:)`.
    private func scheduledTime(atIndex index: Int) -> Int {
        Int(serviceDate.timeIntervalSinceReferenceDate) + index * 600
    }

    private func origin(stopID: String, stopSequence: Int, delay: Int?) throws -> ArrivalDeparture {
        let scheduled = scheduledTime(atIndex: stopSequence)
        return try Fixtures.arrivalDeparture(
            predicted: delay != nil,
            scheduledArrival: scheduled,
            predictedArrival: delay.map { scheduled + $0 },
            scheduledDeparture: scheduled,
            predictedDeparture: delay.map { scheduled + $0 },
            stopSequence: stopSequence,
            stopID: stopID
        )
    }

    @Test func `Trip schedules are keyed by region as well as trip and date`() throws {
        let firstRegion = try Fixtures.arrivalDeparture()
        let secondRegion = try Fixtures.arrivalDeparture()
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        firstRegion.loadReferences(references, regionIdentifier: 1)
        secondRegion.loadReferences(references, regionIdentifier: 2)

        let firstKey = TripScheduleKey(arrivalDeparture: firstRegion)
        let secondKey = TripScheduleKey(arrivalDeparture: secondRegion)
        let schedules = [firstKey: try stopTimes(["origin", "home"])]

        #expect(firstRegion.tripID == secondRegion.tripID)
        #expect(firstRegion.serviceDate == secondRegion.serviceDate)
        #expect(schedules[secondKey] == nil)
    }

    @Test func `A late trip arrives late at the destination by the same amount`() throws {
        let schedule = try stopTimes(["a", "b", "origin", "d", "home"])
        let departure = try origin(stopID: "origin", stopSequence: 2, delay: 300)

        let arrival = try #require(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home"))

        let scheduledArrival = Date(timeIntervalSinceReferenceDate: TimeInterval(scheduledTime(atIndex: 4)))
        #expect(arrival.scheduledArrivalDate == scheduledArrival)
        #expect(arrival.arrivalDate == scheduledArrival.addingTimeInterval(300))
        #expect(arrival.isRealTime)
    }

    @Test func `Destination estimates use departure delay after a layover`() throws {
        let schedule = try stopTimes(["start", "origin", "home"])
        let arrival = scheduledTime(atIndex: 1)
        let departure = try Fixtures.arrivalDeparture(
            predicted: true, scheduledArrival: arrival, predictedArrival: arrival + 240,
            scheduledDeparture: arrival + 300, predictedDeparture: arrival + 300,
            stopSequence: 1, stopID: "origin"
        )
        let result = try #require(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home"))
        #expect(result.isRealTime)
        #expect(result.arrivalDate == result.scheduledArrivalDate)
    }

    @Test(arguments: [true, false])
    func `An origin with no departure timestamp uses available arrival data`(hasArrivalPrediction: Bool) throws {
        let schedule = try stopTimes(["origin", "home"])
        let arrival = scheduledTime(atIndex: 0)
        let departure = try Fixtures.arrivalDeparture(
            predicted: true, scheduledArrival: arrival, predictedArrival: hasArrivalPrediction ? arrival + 180 : nil,
            scheduledDeparture: arrival, stopSequence: 0, stopID: "origin"
        )
        let result = try #require(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home"))
        #expect(result.isRealTime == hasArrivalPrediction)
        #expect(result.arrivalDate == result.scheduledArrivalDate.addingTimeInterval(hasArrivalPrediction ? 180 : 0))
    }

    @Test func `An early trip arrives early at the destination`() throws {
        let schedule = try stopTimes(["a", "b", "origin", "d", "home"])
        let departure = try origin(stopID: "origin", stopSequence: 2, delay: -120)

        let arrival = try #require(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home"))

        #expect(arrival.arrivalDate == arrival.scheduledArrivalDate.addingTimeInterval(-120))
    }

    @Test func `Without real-time data the scheduled arrival is used`() throws {
        let schedule = try stopTimes(["a", "b", "origin", "d", "home"])
        let departure = try origin(stopID: "origin", stopSequence: 2, delay: nil)

        let arrival = try #require(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home"))

        #expect(arrival.arrivalDate == arrival.scheduledArrivalDate)
        #expect(arrival.isRealTime == false)
    }

    @Test func `A trip that never visits the destination has no arrival`() throws {
        let schedule = try stopTimes(["a", "b", "origin", "d"])
        let departure = try origin(stopID: "origin", stopSequence: 2, delay: 0)

        #expect(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home") == nil)
    }

    /// The destination must be downstream: a stop the bus has already passed
    /// is not somewhere this departure can take the rider.
    @Test func `A destination before the origin has no arrival`() throws {
        let schedule = try stopTimes(["home", "b", "origin", "d"])
        let departure = try origin(stopID: "origin", stopSequence: 2, delay: 0)

        #expect(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home") == nil)
    }

    /// On a loop trip that visits the destination both before and after the
    /// origin, only the later visit is reachable.
    @Test func `A loop trip uses the visit to the destination after the origin`() throws {
        let schedule = try stopTimes(["a", "home", "origin", "d", "home"])
        let departure = try origin(stopID: "origin", stopSequence: 2, delay: 0)

        let arrival = try #require(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home"))

        #expect(arrival.scheduledArrivalDate == Date(timeIntervalSinceReferenceDate: TimeInterval(scheduledTime(atIndex: 4))))
    }

    /// The origin is found by `stopSequence`, so a loop trip that visits the
    /// origin twice measures from the visit the rider is actually boarding.
    @Test func `A loop trip that revisits the origin measures from the boarding visit`() throws {
        let schedule = try stopTimes(["origin", "home", "b", "origin", "c"])
        let departure = try origin(stopID: "origin", stopSequence: 3, delay: 0)

        #expect(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home") == nil)
    }

    /// A stop ID alone can still identify an origin that the trip visits once.
    @Test func `A stop sequence that disagrees with the schedule falls back to the origin's stop ID`() throws {
        let schedule = try stopTimes(["a", "origin", "home"])
        let departure = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: scheduledTime(atIndex: 1),
            scheduledDeparture: scheduledTime(atIndex: 1),
            stopSequence: 7,
            stopID: "origin"
        )

        let arrival = try #require(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home"))

        #expect(arrival.scheduledArrivalDate == Date(timeIntervalSinceReferenceDate: TimeInterval(scheduledTime(atIndex: 2))))
    }

    @Test func `A mismatched sequence uses the timed boarding visit on a loop`() throws {
        let schedule = try stopTimes(["origin", "home", "b", "origin", "c"])
        let departure = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: scheduledTime(atIndex: 3),
            scheduledDeparture: scheduledTime(atIndex: 3),
            stopSequence: 7,
            stopID: "origin"
        )

        #expect(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home") == nil)
        let arrival = try #require(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "c"))
        #expect(arrival.scheduledArrivalDate == Date(timeIntervalSinceReferenceDate: TimeInterval(scheduledTime(atIndex: 4))))
    }

    @Test func `An origin stop not found anywhere in stop times returns nil arrival`() throws {
        let schedule = try stopTimes(["a", "b", "c", "home"])
        let departure = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: scheduledTime(atIndex: 0),
            scheduledDeparture: scheduledTime(atIndex: 0),
            stopSequence: 10,
            stopID: "completely_unrelated_origin"
        )

        #expect(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home") == nil)
    }

    @Test func `Destination arrival estimate when origin is last stop returns nil`() throws {
        let schedule = try stopTimes(["home", "b", "origin"])
        let departure = try origin(stopID: "origin", stopSequence: 2, delay: 0)

        #expect(DestinationArrival.estimate(origin: departure, stopTimes: schedule, destinationStopID: "home") == nil)
    }
}
