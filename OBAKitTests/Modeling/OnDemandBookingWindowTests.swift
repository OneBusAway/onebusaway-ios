//
//  OnDemandBookingWindowTests.swift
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
struct OnDemandBookingWindowTests {

    @Test func `upcomingServiceWindows enumerates active advance service dates in order`() throws {
        let seattle = TimeZone(identifier: "America/Los_Angeles")!
        let start = ServiceDate(year: 2027, month: 3, day: 1)
        let end = ServiceDate(year: 2027, month: 3, day: 31)
        let calendar = OnDemandCalendar(
            id: "cal-1",
            days: [.mon, .wed, .fri],
            startDate: start,
            endDate: end,
            exceptedDates: []
        )
        let evaluator = BookingDeadlineEvaluator(timeZone: seattle, calendars: [calendar])
        let rule = AvailabilityRule(
            fromIDs: ["zone-1"],
            toIDs: ["zone-1"],
            startPickupTime: GTFSTimeOfDay(seconds: 7 * 3600),
            endPickupTime: GTFSTimeOfDay(seconds: 19 * 3600),
            endDropOffTime: nil,
            calendarIDs: ["cal-1"],
            pickupType: 2,
            dropOffType: 2,
            pickupBookingRuleID: "book-1",
            dropOffBookingRuleID: "book-1",
            safeDurationFactor: nil,
            safeDurationOffset: nil
        )
        let bookingRuleJSON = Data("""
        {
          "id": "book-1",
          "bookingType": 2,
          "priorNoticeLastDay": 1,
          "priorNoticeLastTime": "17:00:00"
        }
        """.utf8)
        let bookingRule = try JSONDecoder().decode(OnDemandBookingRule.self, from: bookingRuleJSON)

        let mondayMorning = evaluator.instant(start, GTFSTimeOfDay(seconds: 9 * 3600))
        let windows = evaluator.upcomingServiceWindows(rule: rule, bookingRule: bookingRule, from: mondayMorning, limit: 4)
        #expect(windows.count == 4)
        #expect(windows[0].date == start)
        #expect(windows[0].evaluation.state == .closedForDate)
        #expect(windows[1].date == ServiceDate(year: 2027, month: 3, day: 3))
        #expect(windows[1].evaluation.state == .open)
    }

    @Test func `No-notice rule after today's last pickup marks today closed and advances nextBookableServiceDate`() {
        let seattle = TimeZone(identifier: "America/Los_Angeles")!
        let start = ServiceDate(year: 2027, month: 3, day: 1)
        let end = ServiceDate(year: 2027, month: 3, day: 31)
        let calendar = OnDemandCalendar(
            id: "cal-1",
            days: [.mon, .wed, .fri],
            startDate: start,
            endDate: end,
            exceptedDates: []
        )
        let evaluator = BookingDeadlineEvaluator(timeZone: seattle, calendars: [calendar])
        let rule = AvailabilityRule(
            fromIDs: ["zone-1"],
            toIDs: ["zone-1"],
            startPickupTime: GTFSTimeOfDay(seconds: 7 * 3600),
            endPickupTime: GTFSTimeOfDay(seconds: 19 * 3600),
            endDropOffTime: nil,
            calendarIDs: ["cal-1"],
            pickupType: 2,
            dropOffType: 2,
            pickupBookingRuleID: nil,
            dropOffBookingRuleID: nil,
            safeDurationFactor: nil,
            safeDurationOffset: nil
        )

        let mondayLate = evaluator.instant(start, GTFSTimeOfDay(seconds: 23 * 3600))
        let wednesday = ServiceDate(year: 2027, month: 3, day: 3)
        #expect(evaluator.nextBookableServiceDate(rule: rule, bookingRule: nil, now: mondayLate) == wednesday)

        let windows = evaluator.upcomingServiceWindows(rule: rule, bookingRule: nil, from: mondayLate, limit: 3)
        #expect(windows.count == 3)
        #expect(windows[0].date == start)
        #expect(windows[0].evaluation.state == .closedForDate)
        #expect(windows[0].evaluation.cutoffInstant == evaluator.instant(start, GTFSTimeOfDay(seconds: 19 * 3600)))
        #expect(windows[1].date == wednesday)
        #expect(windows[1].evaluation.state == .open)
    }
}
