//
//  TripActivityContentBuilderTests.swift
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

@MainActor
@Suite(.serialized)
final class TripActivityContentBuilderTests: OBATestCase {

    // MARK: - Fixtures

    private let referenceDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeStaticData(
        routeShortName: String = "44",
        routeDisplayName: String = "44",
        routeHeadsign: String = "Ballard",
        stopID: String = "1_10914",
        routeColorHex: String? = "0055AA",
        regionID: Int = 1,
        tripID: String = "",
        routeID: RouteID? = nil
    ) -> TripAttributes.StaticData {
        TripAttributes.StaticData(
            routeShortName: routeShortName,
            routeDisplayName: routeDisplayName,
            routeHeadsign: routeHeadsign,
            stopID: stopID,
            routeColorHex: routeColorHex,
            regionID: regionID,
            tripID: tripID,
            routeID: routeID
        )
    }

    private func makeArrivalDeparture(
        tripID: String = "1_trip_1",
        routeID: String = "1_44",
        routeShortName: String = "44",
        tripHeadsign: String? = "Ballard",
        scheduledDate: Date,
        predictedDate: Date? = nil,
        predicted: Bool = true,
        arrivalEnabled: Bool = false,
        departureEnabled: Bool = true,
        stopSequence: Int = 1
    ) throws -> ArrivalDeparture {
        let scheduledMs = Int64(scheduledDate.timeIntervalSince1970 * 1000)
        let predictedMs = predictedDate.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0

        var dict: [String: Any] = [
            "arrivalEnabled": arrivalEnabled,
            "blockTripSequence": 1,
            "departureEnabled": departureEnabled,
            "distanceFromStop": 100.0,
            "lastUpdateTime": scheduledMs,
            "numberOfStopsAway": 2,
            "predicted": predicted,
            "predictedArrivalTime": predictedMs,
            "predictedDepartureTime": predictedMs,
            "routeId": routeID,
            "routeShortName": routeShortName,
            "scheduledArrivalTime": scheduledMs,
            "scheduledDepartureTime": scheduledMs,
            "serviceDate": scheduledMs,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "1_10914",
            "stopSequence": stopSequence,
            "tripId": tripID,
            "vehicleId": "vehicle_1"
        ]
        if let tripHeadsign {
            dict["tripHeadsign"] = tripHeadsign
        }
        let data = try JSONSerialization.data(withJSONObject: dict)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return try decoder.decode(ArrivalDeparture.self, from: data)
    }

    // MARK: - buildContentState(from:)

    @Test func `buildContentState returns nil for empty array`() {
        let state = TripActivityContentBuilder.buildContentState(from: [])
        #expect(state == nil)
    }

    @Test func `buildContentState caps arrivals at three entries`() throws {
        let arrivals = try (1...5).map { index in
            try makeArrivalDeparture(
                tripID: "trip_\(index)",
                scheduledDate: referenceDate.addingTimeInterval(Double(index) * 300),
                predictedDate: referenceDate.addingTimeInterval(Double(index) * 300),
                predicted: true
            )
        }

        let state = try #require(TripActivityContentBuilder.buildContentState(from: arrivals))
        #expect(state.arrivals.count == 3)
        #expect(state.arrivals.map(\.departureTime) == [
            Int(referenceDate.addingTimeInterval(300).timeIntervalSince1970),
            Int(referenceDate.addingTimeInterval(600).timeIntervalSince1970),
            Int(referenceDate.addingTimeInterval(900).timeIntervalSince1970)
        ])
    }

    @Test func `buildContentState maps scheduleStatus, deviationSeconds, and isArrival`() throws {
        // `isArrival` comes from `stopSequence` alone (0 is a departure); the enabled flags don't drive it.
        let delayedDeparture = try makeArrivalDeparture(
            tripID: "trip_delayed",
            scheduledDate: referenceDate,
            predictedDate: referenceDate.addingTimeInterval(180),
            predicted: true,
            arrivalEnabled: false,
            departureEnabled: true,
            stopSequence: 0
        )
        let earlyArrivalOnly = try makeArrivalDeparture(
            tripID: "trip_early_arrival",
            scheduledDate: referenceDate,
            predictedDate: referenceDate.addingTimeInterval(-120),
            predicted: true,
            arrivalEnabled: true,
            departureEnabled: false,
            stopSequence: 1
        )
        let scheduledOnly = try makeArrivalDeparture(
            tripID: "trip_scheduled",
            scheduledDate: referenceDate,
            predictedDate: nil,
            predicted: false,
            arrivalEnabled: false,
            departureEnabled: true,
            stopSequence: 0
        )

        let state = try #require(
            TripActivityContentBuilder.buildContentState(from: [delayedDeparture, earlyArrivalOnly, scheduledOnly])
        )
        #expect(state.arrivals.count == 3)

        #expect(state.arrivals[0].departureTime == Int(referenceDate.addingTimeInterval(180).timeIntervalSince1970))
        #expect(state.arrivals[0].scheduleStatus == .delayed)
        #expect(state.arrivals[0].scheduleDeviation == 180)
        #expect(!state.arrivals[0].isArrival)

        #expect(state.arrivals[1].departureTime == Int(referenceDate.addingTimeInterval(-120).timeIntervalSince1970))
        #expect(state.arrivals[1].scheduleStatus == .early)
        #expect(state.arrivals[1].scheduleDeviation == -120)
        #expect(state.arrivals[1].isArrival)

        #expect(state.arrivals[2].departureTime == Int(referenceDate.timeIntervalSince1970))
        #expect(state.arrivals[2].scheduleStatus == .unknown)
        #expect(state.arrivals[2].scheduleDeviation == 0)
        #expect(!state.arrivals[2].isArrival)
    }

    // MARK: - primaryArrival(for:in:)

    @Test func `primaryArrival prefers pinned tripID when present`() throws {
        let first = try makeArrivalDeparture(tripID: "trip_first", scheduledDate: referenceDate.addingTimeInterval(60))
        let second = try makeArrivalDeparture(tripID: "trip_pinned", scheduledDate: referenceDate.addingTimeInterval(300))
        let staticData = makeStaticData(tripID: "trip_pinned")

        let primary = TripActivityContentBuilder.primaryArrival(for: staticData, in: [first, second])
        #expect(primary?.tripID == "trip_pinned")
    }

    @Test func `primaryArrival falls back to first arrival when pinned tripID is absent or empty`() throws {
        let first = try makeArrivalDeparture(tripID: "trip_first", scheduledDate: referenceDate.addingTimeInterval(60))
        let second = try makeArrivalDeparture(tripID: "trip_second", scheduledDate: referenceDate.addingTimeInterval(300))

        let missingPinned = makeStaticData(tripID: "trip_gone")
        #expect(TripActivityContentBuilder.primaryArrival(for: missingPinned, in: [first, second])?.tripID == "trip_first")

        let emptyPinned = makeStaticData(tripID: "")
        #expect(TripActivityContentBuilder.primaryArrival(for: emptyPinned, in: [first, second])?.tripID == "trip_first")

        #expect(TripActivityContentBuilder.primaryArrival(for: emptyPinned, in: []) == nil)
    }

    @Test func `Live Activity updates select the tracked route when short names agree`() throws {
        let other = try makeArrivalDeparture(
            tripID: "other", routeID: "2_44", scheduledDate: referenceDate.addingTimeInterval(60)
        )
        let tracked = try makeArrivalDeparture(
            tripID: "tracked", routeID: "1_44", scheduledDate: referenceDate.addingTimeInterval(300)
        )
        let data = makeStaticData(routeID: "1_44")
        let arrivals = [other, tracked]

        #expect(TripActivityContentBuilder.matchingUpcomingArrivals(for: data, from: arrivals, now: referenceDate) == [tracked])
        #expect(TripActivityContentBuilder.primaryArrival(for: data, in: arrivals) == tracked)
        let refreshed = try #require(TripActivityContentBuilder.buildRefreshContentState(for: data, arrivalDepartures: arrivals))
        #expect(refreshed.arrivals.map(\.departureTime) == [Int(tracked.arrivalDepartureDate.timeIntervalSince1970)])
    }

    // MARK: - matchingUpcomingArrivals(for:from:now:)

    @Test func `matchingUpcomingArrivals filters out past arrivals and sorts ascending`() throws {
        let past = try makeArrivalDeparture(tripID: "past", scheduledDate: referenceDate.addingTimeInterval(-1))
        let exactNow = try makeArrivalDeparture(tripID: "exact_now", scheduledDate: referenceDate)
        let later = try makeArrivalDeparture(tripID: "later", scheduledDate: referenceDate.addingTimeInterval(600))
        let sooner = try makeArrivalDeparture(tripID: "sooner", scheduledDate: referenceDate.addingTimeInterval(120))
        let staticData = makeStaticData(routeShortName: "44", routeHeadsign: "Ballard", tripID: "")

        let matched = TripActivityContentBuilder.matchingUpcomingArrivals(
            for: staticData,
            from: [later, past, sooner, exactNow],
            now: referenceDate
        )
        #expect(matched.map(\.tripID) == ["exact_now", "sooner", "later"])
    }

    @Test func `matchingUpcomingArrivals isolates pinned tripID when upcoming`() throws {
        let pinned = try makeArrivalDeparture(
            tripID: "trip_pinned",
            routeShortName: "44",
            tripHeadsign: "Ballard",
            scheduledDate: referenceDate.addingTimeInterval(300)
        )
        let sameRouteOtherTrip = try makeArrivalDeparture(
            tripID: "trip_other",
            routeShortName: "44",
            tripHeadsign: "Ballard",
            scheduledDate: referenceDate.addingTimeInterval(120)
        )
        let staticData = makeStaticData(routeShortName: "44", routeHeadsign: "Ballard", tripID: "trip_pinned")

        let matched = TripActivityContentBuilder.matchingUpcomingArrivals(
            for: staticData,
            from: [sameRouteOtherTrip, pinned],
            now: referenceDate
        )
        #expect(matched.map(\.tripID) == ["trip_pinned"])
    }

    @Test func `matchingUpcomingArrivals falls back to route and headsign when pinned tripID has departed`() throws {
        let departedPinned = try makeArrivalDeparture(
            tripID: "trip_pinned",
            routeShortName: "44",
            tripHeadsign: "Ballard",
            scheduledDate: referenceDate.addingTimeInterval(-60)
        )
        let matchingNext = try makeArrivalDeparture(
            tripID: "trip_next",
            routeShortName: "44",
            tripHeadsign: "Ballard",
            scheduledDate: referenceDate.addingTimeInterval(300)
        )
        let wrongHeadsign = try makeArrivalDeparture(
            tripID: "trip_wrong_headsign",
            routeShortName: "44",
            tripHeadsign: "Montlake",
            scheduledDate: referenceDate.addingTimeInterval(180)
        )
        let wrongRoute = try makeArrivalDeparture(
            tripID: "trip_wrong_route",
            routeShortName: "48",
            tripHeadsign: "Ballard",
            scheduledDate: referenceDate.addingTimeInterval(180)
        )
        let staticData = makeStaticData(routeShortName: "44", routeHeadsign: "Ballard", tripID: "trip_pinned")

        let matched = TripActivityContentBuilder.matchingUpcomingArrivals(
            for: staticData,
            from: [departedPinned, wrongHeadsign, wrongRoute, matchingNext],
            now: referenceDate
        )
        #expect(matched.map(\.tripID) == ["trip_next"])
    }

    @Test func `matchingUpcomingArrivals matches any headsign when staticData routeHeadsign is empty`() throws {
        let headsignA = try makeArrivalDeparture(
            tripID: "trip_a",
            routeShortName: "44",
            tripHeadsign: "Ballard",
            scheduledDate: referenceDate.addingTimeInterval(120)
        )
        let headsignNil = try makeArrivalDeparture(
            tripID: "trip_nil",
            routeShortName: "44",
            tripHeadsign: nil,
            scheduledDate: referenceDate.addingTimeInterval(240)
        )
        let otherRoute = try makeArrivalDeparture(
            tripID: "trip_other_route",
            routeShortName: "70",
            tripHeadsign: "Downtown",
            scheduledDate: referenceDate.addingTimeInterval(60)
        )
        let staticData = makeStaticData(routeShortName: "44", routeHeadsign: "", tripID: "")

        let matched = TripActivityContentBuilder.matchingUpcomingArrivals(
            for: staticData,
            from: [otherRoute, headsignNil, headsignA],
            now: referenceDate
        )
        #expect(matched.map(\.tripID) == ["trip_a", "trip_nil"])
    }

    // MARK: - buildRefreshContentState & refreshContentState

    @Test func `buildRefreshContentState isolates pinned trip and preserves nil on empty input`() throws {
        let staticData = makeStaticData(tripID: "trip_pinned")
        #expect(TripActivityContentBuilder.buildRefreshContentState(for: staticData, arrivalDepartures: []) == nil)

        let pinned = try makeArrivalDeparture(
            tripID: "trip_pinned",
            scheduledDate: referenceDate.addingTimeInterval(300)
        )
        let other = try makeArrivalDeparture(
            tripID: "trip_other",
            scheduledDate: referenceDate.addingTimeInterval(120)
        )
        let state = try #require(
            TripActivityContentBuilder.buildRefreshContentState(for: staticData, arrivalDepartures: [other, pinned])
        )
        #expect(state.arrivals.count == 1)
        #expect(state.arrivals[0].departureTime == Int(referenceDate.addingTimeInterval(300).timeIntervalSince1970))
    }

    @Test func `refreshContentState returns nil when no upcoming arrivals match`() throws {
        let past = try makeArrivalDeparture(tripID: "past", scheduledDate: referenceDate.addingTimeInterval(-30))
        let otherRoute = try makeArrivalDeparture(tripID: "other", routeShortName: "8", scheduledDate: referenceDate.addingTimeInterval(120))
        let staticData = makeStaticData(routeShortName: "44", routeHeadsign: "Ballard")

        let state = TripActivityContentBuilder.refreshContentState(
            for: staticData,
            from: [past, otherRoute],
            now: referenceDate
        )
        #expect(state == nil)
    }

    @Test func `refreshContentState maps matching upcoming arrivals into ContentState`() throws {
        let first = try makeArrivalDeparture(tripID: "t1", routeShortName: "44", tripHeadsign: "Ballard", scheduledDate: referenceDate.addingTimeInterval(120))
        let second = try makeArrivalDeparture(tripID: "t2", routeShortName: "44", tripHeadsign: "Ballard", scheduledDate: referenceDate.addingTimeInterval(420))
        let staticData = makeStaticData(routeShortName: "44", routeHeadsign: "Ballard")

        let state = try #require(
            TripActivityContentBuilder.refreshContentState(for: staticData, from: [second, first], now: referenceDate)
        )
        #expect(state.arrivals.map(\.departureTime) == [
            Int(referenceDate.addingTimeInterval(120).timeIntervalSince1970),
            Int(referenceDate.addingTimeInterval(420).timeIntervalSince1970)
        ])
    }
}
