//
//  TripAttributesContentStateTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// Contract test: decodes the exact fixture that obacloud's
/// LiveActivityContentState builder emits (the same JSON file exists in both
/// repos). Uses a default-configuration JSONDecoder because Apple decodes
/// pushed content-state with default strategies — no convertFromSnakeCase.
@MainActor
@Suite(.serialized)
final class TripAttributesContentStateTests {
    @Test func `Decodes server fixture with default decoder`() throws {
        let url = Bundle(for: type(of: self)).url(forResource: "live_activity_content_state", withExtension: "json")!
        let data = try Data(contentsOf: url)

        let state = try JSONDecoder().decode(TripAttributes.ContentState.self, from: data)

        #expect(state.arrivals.count == 3)

        let first = state.arrivals[0]
        #expect(first.departureTime == 1767980460)
        #expect(first.scheduleStatus == .onTime)
        #expect(first.scheduleDeviation == 60)
        #expect(!first.isArrival)
        #expect(first.departureDate == Date(timeIntervalSince1970: 1767980460))

        #expect(state.arrivals[1].scheduleStatus == .delayed)
        #expect(state.arrivals[2].scheduleStatus == .unknown)
    }

    @Test func `Schedule status bridges to existing enum`() {
        #expect(TripAttributes.ContentState.ScheduleStatusValue.onTime.scheduleStatus == ScheduleStatus.onTime)
        #expect(TripAttributes.ContentState.ScheduleStatusValue.early.scheduleStatus == ScheduleStatus.early)
        #expect(TripAttributes.ContentState.ScheduleStatusValue.delayed.scheduleStatus == ScheduleStatus.delayed)
        #expect(TripAttributes.ContentState.ScheduleStatusValue.unknown.scheduleStatus == ScheduleStatus.unknown)
    }

    @Test func `upcomingArrivals returns unsorted arrivals soonest first and filters elapsed ones`() {
        let base = 1_767_980_000
        let now = Date(timeIntervalSince1970: TimeInterval(base))

        let departed = TripAttributes.ContentState.ArrivalInfo(
            departureTime: base - 60,
            scheduleStatus: .onTime,
            scheduleDeviation: 0,
            isArrival: false
        )
        let later = TripAttributes.ContentState.ArrivalInfo(
            departureTime: base + 900,
            scheduleStatus: .delayed,
            scheduleDeviation: 120,
            isArrival: false
        )
        let soonest = TripAttributes.ContentState.ArrivalInfo(
            departureTime: base + 120,
            scheduleStatus: .early,
            scheduleDeviation: -60,
            isArrival: false
        )
        let middle = TripAttributes.ContentState.ArrivalInfo(
            departureTime: base + 420,
            scheduleStatus: .onTime,
            scheduleDeviation: 0,
            isArrival: true
        )

        let state = TripAttributes.ContentState(arrivals: [later, departed, middle, soonest])
        let upcoming = state.upcomingArrivals(now: now)

        #expect(upcoming == [soonest, middle, later])
    }

    @Test func `Decoded out-of-order push payload returns soonest upcoming arrival first`() throws {
        let json = """
        {
          "arrivals": [
            { "departure_time": 1767980900, "schedule_status": "delayed", "schedule_deviation": 180, "is_arrival": false },
            { "departure_time": 1767980180, "schedule_status": "on_time", "schedule_deviation": 0, "is_arrival": false },
            { "departure_time": 1767979900, "schedule_status": "on_time", "schedule_deviation": 0, "is_arrival": false }
          ]
        }
        """
        let state = try JSONDecoder().decode(TripAttributes.ContentState.self, from: Data(json.utf8))
        let now = Date(timeIntervalSince1970: 1_767_980_000)

        #expect(state.upcomingArrivals(now: now).map(\.departureTime) == [1_767_980_180, 1_767_980_900])
    }
}
