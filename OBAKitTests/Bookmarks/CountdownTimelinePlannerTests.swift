//
//  CountdownTimelinePlannerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite struct CountdownTimelinePlannerTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private func seconds(_ value: TimeInterval) -> Date { now.addingTimeInterval(value) }

    /// The minutes a countdown at `date` reads for the next departure after it,
    /// rounded down as `ArrivalDeparture.arrivalDepartureMinutes` rounds them.
    private func countdown(at date: Date, departures: [Date]) -> Int? {
        departures.filter { $0 > date }.min().map { Int(floor($0.timeIntervalSince(date) / 60)) }
    }

    @Test func `No departures is one entry and a sixty minute reload`() {
        let plan = CountdownTimelinePlanner().plan(departureDates: [], now: now)

        #expect(plan.entryDates == [now])
        #expect(plan.reloadDate == seconds(3600))
    }

    @Test func `One bus 25 minutes out gets an entry each time its countdown changes, and one as it leaves`() {
        let departure = seconds(25 * 60)
        let plan = CountdownTimelinePlanner().plan(departureDates: [departure], now: now)

        // 24m from one second in, then a minute apart down to NOW 59 seconds before it leaves.
        let changes = (0...24).map { seconds(1 + 60 * TimeInterval($0)) }
        #expect(plan.entryDates == [now] + changes + [departure])
        #expect(changes.last == departure.addingTimeInterval(-59))
        #expect(plan.reloadDate == seconds(30 * 60))
    }

    /// The rule the dimmed screen depends on: it draws the countdown as it read at
    /// the latest entry, so that has to match what a ticking countdown reads.
    @Test func `The countdown drawn at the latest entry matches the live one at every second`() {
        let departures = [seconds(90), seconds(100), seconds(400), seconds(1500), seconds(2000)]
        let plan = CountdownTimelinePlanner().plan(departureDates: departures, now: now)

        var mismatches = [TimeInterval]()
        for offset in stride(from: 0.0, to: plan.reloadDate.timeIntervalSince(now), by: 1) {
            let date = seconds(offset)
            let entry = plan.entryDates.last { $0 <= date } ?? now
            if countdown(at: entry, departures: departures) != countdown(at: date, departures: departures) {
                mismatches.append(offset)
            }
        }
        #expect(mismatches.isEmpty)
    }

    @Test func `A bus beyond the reload still counts down until the reload`() {
        let plan = CountdownTimelinePlanner().plan(departureDates: [seconds(45 * 60)], now: now)

        #expect(plan.reloadDate == seconds(30 * 60))
        #expect(plan.entryDates.count == 31)
        #expect(plan.entryDates.allSatisfy { $0 < plan.reloadDate })
    }

    @Test func `Past and repeated departures add nothing`() {
        let departure = seconds(10 * 60)
        let plan = CountdownTimelinePlanner().plan(departureDates: [seconds(-60), now, departure, departure], now: now)

        #expect(plan == CountdownTimelinePlanner().plan(departureDates: [departure], now: now))
    }

    /// At a busy stop the entries would run out before the reload, and the widget
    /// would keep showing buses that had left.
    @Test func `More entries than the cap reloads at the last one kept`() {
        let departures = stride(from: 20.0, to: 30 * 60, by: 20).map { seconds($0) }
        let plan = CountdownTimelinePlanner().plan(departureDates: departures, now: now)

        #expect(plan.entryDates.count == CountdownTimelinePlanner.defaultMaximumEntries)
        #expect(plan.reloadDate == plan.entryDates.last)
        #expect(plan.reloadDate < seconds(30 * 60))
    }

    @Test func `A cap of one never reloads straight away`() {
        let plan = CountdownTimelinePlanner(maximumEntries: 1).plan(departureDates: [seconds(300)], now: now)

        #expect(plan.entryDates == [now])
        #expect(plan.reloadDate == seconds(30 * 60))
    }
}
