//
//  LastScheduledDepartureSummaryTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
import OBAKitCore

struct LastScheduledDepartureSummaryTests {
    @Test func `Last boardable departure can leave after midnight in the transit zone`() throws {
        let schedule = try makeSchedule()
        let departure = try #require(LastScheduledDepartureSummary.lastDeparture(schedule: schedule, route: nil))
        #expect(departure.routeName == "R2")
        #expect(departure.headsign == "Uptown")
        #expect(departure.date == Date(timeIntervalSince1970: 1_765_095_000))

        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let text = LastScheduledDepartureSummary.text(schedule: schedule, stopName: "Pine", route: nil, timeZone: zone, locale: Locale(identifier: "en_US"))
        #expect(text.contains("Pine"))
        #expect(text.contains("R2 · Uptown"))
        #expect(text.contains("Dec 7"))
        #expect(text.contains("PST"))
    }

    @Test func `Optional route title filters before comparing departures`() throws {
        let schedule = try makeSchedule()
        let departure = try #require(LastScheduledDepartureSummary.lastDeparture(schedule: schedule, route: " r1 "))
        #expect(departure.routeName == "R1")
        #expect(departure.headsign == "Town Center")
        #expect(LastScheduledDepartureSummary.lastDeparture(schedule: schedule, route: "R") == nil)
        #expect(LastScheduledDepartureSummary.lastDeparture(schedule: schedule, route: "R3") == nil)
    }

    @Test func `User-selected date retains its day in the transit zone`() throws {
        let deviceZone = try #require(TimeZone(identifier: "America/New_York"))
        let transitZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = deviceZone
        let chosen = try #require(calendar.date(from: DateComponents(year: 2025, month: 12, day: 7)))
        let now = chosen.addingTimeInterval(-86_400)
        let request = LastScheduledDepartureSummary.requestDate(chosen, now: now, transitTimeZone: transitZone, deviceTimeZone: deviceZone)
        calendar.timeZone = transitZone
        #expect(calendar.component(.day, from: chosen) == 6)
        #expect(calendar.component(.day, from: request) == 7)
        #expect(LastScheduledDepartureSummary.requestDate(nil, now: now, transitTimeZone: transitZone) == now)
    }

    private func makeSchedule() throws -> ScheduleForStop {
        try JSONDecoder().decode(ScheduleForStop.self, from: Data("""
        {"stopId":"pine","date":1765008000000,"stopRouteSchedules":[
            {"routeId":"R1","stopRouteDirectionSchedules":[{"tripHeadsign":"Downtown","scheduleStopTimes":[
                {"tripId":"board1","serviceId":"weekday","arrivalTime":1765093800000,"departureTime":1765093800000,"arrivalEnabled":true,"departureEnabled":false},
                {"tripId":"board2","serviceId":"weekday","arrivalTime":1765090800000,"departureTime":1765090800000,"arrivalEnabled":true,"departureEnabled":true,"stopHeadsign":"Town Center"}
            ]}]},
            {"routeId":"R2","stopRouteDirectionSchedules":[{"tripHeadsign":"Uptown","scheduleStopTimes":[
                {"tripId":"overnight","serviceId":"weekday","arrivalTime":1765095000000,"departureTime":1765095000000,"arrivalEnabled":true,"departureEnabled":true}
            ]}]},
            {"routeId":"R3","stopRouteDirectionSchedules":[{"tripHeadsign":"Terminal","scheduleStopTimes":[
                {"tripId":"arrival","serviceId":"weekday","arrivalTime":1765098000000,"departureTime":1765098000000,"arrivalEnabled":true,"departureEnabled":false}
            ]}]}
        ]}
        """.utf8))
    }
}
