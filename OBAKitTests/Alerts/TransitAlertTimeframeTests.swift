//
//  TransitAlertTimeframeTests.swift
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

/// Tests for `TransitAlertTimeframe`, which says when an alert applies, and for
/// the periods each kind of alert hands it.
///
/// The dates are Puget Sound's Christmas alert 40_21696: in effect from Thu, Dec 24,
/// 3:00 AM to Sat, Dec 26, 3:00 AM Pacific, seen on Tue, Dec 22.
@Suite(.serialized)
struct TransitAlertTimeframeTests {

    private let christmasStart = Date(timeIntervalSince1970: 1_798_110_000)  // Thu, Dec 24, 3:00 AM PST
    private let christmasEnd = Date(timeIntervalSince1970: 1_798_282_800)    // Sat, Dec 26, 3:00 AM PST
    private let weatherStart = Date(timeIntervalSince1970: 1_797_822_060)    // Sun, Dec 20, 7:01 PM PST
    private let tuesday = Date(timeIntervalSince1970: 1_797_973_500)         // Tue, Dec 22, 1:05 PM PST
    private let christmasDay = Date(timeIntervalSince1970: 1_798_221_600)    // Fri, Dec 25, 10:00 AM PST
    private let monday = Date(timeIntervalSince1970: 1_798_480_800)          // Mon, Dec 28, 10:00 AM PST

    private let pacific = TimeZone(identifier: "America/Los_Angeles")!
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    private func period(_ start: Date?, _ end: Date?) throws -> TransitAlertActivePeriod {
        try #require(TransitAlertActivePeriod(start: start, end: end))
    }

    /// ICU's narrow and thin spaces, made plain so the expectations can be typed.
    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{2009}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// A date as the presenter writes one, from the same template. ICU joins
    /// the day and the time with a comma or with "at", depending on its
    /// version, so the expectations are built from it rather than typed.
    private func stamp(_ date: Date, in zone: TimeZone? = nil) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = zone ?? pacific
        formatter.setLocalizedDateFormatFromTemplate("MMMEdjmm")
        return plain(formatter.string(from: date))
    }

    /// Lines in Pacific time on a Pacific phone.
    private func lines(
        _ periods: [TransitAlertActivePeriod],
        now: Date,
        timeZone: TimeZone? = nil,
        deviceTimeZone: TimeZone? = nil
    ) -> [String] {
        let zone = timeZone ?? pacific
        let timeframe = TransitAlertTimeframe(
            timeZone: zone,
            locale: Locale(identifier: "en_US"),
            deviceTimeZone: deviceTimeZone ?? zone
        )
        return timeframe.lines(for: periods, now: now).map(plain)
    }

    /// The stamps the expectations are built from read as the comments above
    /// say, so a wrong zone or day can't pass for a right one.
    @Test func `The dates are the ones the comments name`() {
        let end = stamp(christmasEnd)
        let tokyoStart = stamp(christmasStart, in: tokyo)
        #expect(end.hasPrefix("Sat, Dec 26") && end.hasSuffix("3:00 AM"), "\(end)")
        #expect(tokyoStart.hasPrefix("Thu, Dec 24") && tokyoStart.hasSuffix("8:00 PM"), "\(tokyoStart)")
    }

    // MARK: - One period

    @Test func `An upcoming period reads as its date range`() throws {
        let result = lines([try period(christmasStart, christmasEnd)], now: tuesday)

        let line = try #require(result.first)
        #expect(result.count == 1)
        #expect(line.hasPrefix(stamp(christmasStart)))
        #expect(line.hasSuffix(stamp(christmasEnd)))
        #expect(!line.contains("2026"), "The current year goes without saying")
    }

    @Test func `A period in effect now reads until its end`() throws {
        let christmas = try period(christmasStart, christmasEnd)
        #expect(lines([christmas], now: christmasDay) == ["In effect until \(stamp(christmasEnd))"])
    }

    @Test func `A period with no start that hasn't ended is in effect until its end`() throws {
        let untilChristmas = try period(nil, christmasEnd)
        #expect(lines([untilChristmas], now: tuesday) == ["In effect until \(stamp(christmasEnd))"])
    }

    @Test func `A period in effect with no end reads since its start`() throws {
        let weather = try period(weatherStart, nil)
        #expect(lines([weather], now: tuesday) == ["In effect since \(stamp(weatherStart))"])
    }

    @Test func `An upcoming period with no end reads when it starts`() throws {
        let fromChristmas = try period(christmasStart, nil)
        #expect(lines([fromChristmas], now: tuesday) == ["Starts \(stamp(christmasStart))"])
    }

    @Test func `A period that is over reads when it ended`() throws {
        let christmas = try period(christmasStart, christmasEnd)
        #expect(lines([christmas], now: monday) == ["Ended \(stamp(christmasEnd))"])
    }

    @Test func `A period takes effect at its start and is over at its end`() throws {
        let christmas = try period(christmasStart, christmasEnd)
        #expect(lines([christmas], now: christmasStart) == ["In effect until \(stamp(christmasEnd))"])
        #expect(lines([christmas], now: christmasEnd) == ["Ended \(stamp(christmasEnd))"])
    }

    @Test func `A date outside the current year shows its year`() throws {
        let newYearsEve = Date(timeIntervalSince1970: 1_798_747_200)    // Thu, Dec 31, 2026, 12:00 PM PST
        let afterNewYear = Date(timeIntervalSince1970: 1_799_146_800)   // Tue, Jan 5, 2027, 3:00 AM PST

        let range = try #require(lines([try period(newYearsEve, afterNewYear)], now: monday).first)
        // A single date, which `DateIntervalFormatter` doesn't year on its own.
        let starts = try #require(lines([try period(afterNewYear, nil)], now: monday).first)

        #expect(range.contains("2027"))
        #expect(starts.contains("2027"), "\(starts)")
    }

    // MARK: - Nothing to say

    @Test func `No periods, or only one open at both ends, says nothing`() throws {
        #expect(lines([], now: tuesday).isEmpty)
        #expect(lines([try period(nil, nil)], now: tuesday).isEmpty)
    }

    @Test func `A period that ends before it starts is not a period`() {
        #expect(TransitAlertActivePeriod(start: christmasEnd, end: christmasStart) == nil)
    }

    // MARK: - Several periods

    @Test func `Several periods list the current one and the ones to come, in order`() throws {
        let overnightEnded = try period(Date(timeIntervalSince1970: 1_797_742_800), Date(timeIntervalSince1970: 1_797_858_000))
        let current = try period(weatherStart, christmasStart)
        let weekendStart = Date(timeIntervalSince1970: 1_798_347_600)  // Sat, Dec 26, 9:00 PM PST
        let weekendEnd = Date(timeIntervalSince1970: 1_798_462_800)    // Mon, Dec 28, 5:00 AM PST
        let weekend = try period(weekendStart, weekendEnd)
        let newYearsEve = Date(timeIntervalSince1970: 1_798_747_200)  // Thu, Dec 31, 12:00 PM PST
        let newYear = try period(newYearsEve, nil)

        let result = lines([newYear, weekend, overnightEnded, current], now: tuesday)

        #expect(result.count == 3, "The period that is over is left out")
        let middle = result.dropFirst().first ?? ""
        #expect(result.first == "In effect until \(stamp(christmasStart))")
        #expect(middle.hasPrefix(stamp(weekendStart)))
        #expect(middle.hasSuffix(stamp(weekendEnd)))
        #expect(result.last == "Starts \(stamp(newYearsEve))")
    }

    @Test func `When every period is over, the latest end is the one shown`() throws {
        let earlier = try period(Date(timeIntervalSince1970: 1_797_742_800), Date(timeIntervalSince1970: 1_797_858_000))
        let later = try period(christmasStart, christmasEnd)

        #expect(lines([later, earlier], now: monday) == ["Ended \(stamp(christmasEnd))"])
    }

    // MARK: - Time zone

    @Test func `An alert across the repeated hour shows both offsets`() throws {
        let start = Date(timeIntervalSince1970: 1_793_520_900) // Nov 1, 2026, 1:15 AM PDT
        let end = start.addingTimeInterval(3600)             // Nov 1, 2026, 1:15 AM PST
        let hour = try period(start, end)
        let line = try #require(lines([hour], now: start.addingTimeInterval(-3600)).first)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.timeZone = pacific
        formatter.setLocalizedDateFormatFromTemplate("MMMEdjmmO")

        let first = plain(formatter.string(from: start))
        let last = plain(formatter.string(from: end))
        #expect(first != last)
        #expect(line.hasPrefix(first))
        #expect(line.hasSuffix(last))
    }

    @Test func `Times are in the region's zone, not the phone's`() throws {
        let christmas = [try period(christmasStart, nil)]

        #expect(lines(christmas, now: tuesday, timeZone: pacific) == ["Starts \(stamp(christmasStart))"])
        #expect(lines(christmas, now: tuesday, timeZone: tokyo) == ["Starts \(stamp(christmasStart, in: tokyo))"])
        #expect(stamp(christmasStart) != stamp(christmasStart, in: tokyo))
    }

    @Test func `A phone in another zone gets the region's zone badge`() throws {
        let christmas = [try period(christmasStart, christmasEnd)]

        let fromChristmas = [try period(christmasStart, nil)]
        // `abbreviation(for:)` follows the host locale: `PST` in en_US, `GMT-8` in others.
        let badge = try #require(pacific.scheduleBadge(at: christmasStart, versus: tokyo))
        #expect(["PST", "GMT-8"].contains(badge))

        #expect(lines(christmas, now: christmasDay, timeZone: pacific, deviceTimeZone: tokyo) == ["In effect until \(stamp(christmasEnd)) (\(badge))"])
        #expect(lines(fromChristmas, now: tuesday, timeZone: pacific, deviceTimeZone: tokyo) == ["Starts \(stamp(christmasStart)) (\(badge))"])

        let range = try #require(lines(christmas, now: tuesday, timeZone: pacific, deviceTimeZone: tokyo).first)
        #expect(range.hasSuffix("\(stamp(christmasEnd)) (\(badge))"))
    }

    // MARK: - ServiceAlert

    private func serviceAlert(activeWindows: [[String: Any]], allAffects: [[String: Any]] = []) throws -> ServiceAlert {
        try Fixtures.dictionaryToModel(type: ServiceAlert.self, dictionary: [
            "id": "40_21696",
            "creationTime": 1_797_800_000,
            "reason": "HOLIDAY",
            "severity": "noImpact",
            "summary": ["lang": "en", "value": "Sound Transit services will operate on a modified schedule"],
            "activeWindows": activeWindows,
            "publicationWindows": [],
            "allAffects": allAffects,
            "consequences": []
        ])
    }

    @Test func `A service alert's windows become periods, with missing bounds open`() throws {
        let alert = try serviceAlert(activeWindows: [
            ["from": 1_798_110_000_000, "to": 1_798_282_800_000],
            ["from": 1_797_822_060_000],
            ["from": 0, "to": 1_798_282_800]
        ])

        #expect(Set(alert.activePeriods) == [
            try period(christmasStart, christmasEnd),
            try period(weatherStart, nil),
            try period(nil, christmasEnd)
        ])
    }

    @Test func `A service alert names every route it affects, by full ID`() throws {
        let alert = try serviceAlert(activeWindows: [], allAffects: [
            ["agencyId": "40", "routeId": "40_2LINE"],
            ["agencyId": "40", "routeId": "40_TLINE"],
            ["agencyId": "40", "routeId": "", "stopId": "40_99603"]
        ])

        #expect(alert.informedRouteIDs == ["40_2LINE", "40_TLINE"])
    }

    // MARK: - AgencyAlert

    private func agencyAlert(
        periods: [TransitRealtime_TimeRange] = [],
        entities: [TransitRealtime_EntitySelector]
    ) throws -> AgencyAlert {
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let soundTransit = try #require(agencies.first { $0.agencyID == "40" })

        var alert = TransitRealtime_Alert()
        alert.activePeriod = periods
        alert.informedEntity = entities

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = "40_21696"
        feedEntity.alert = alert
        return try AgencyAlert(feedEntity: feedEntity, agency: soundTransit)
    }

    private func entity(agencyID: String? = nil, routeID: String? = nil, stopID: String? = nil) -> TransitRealtime_EntitySelector {
        var selector = TransitRealtime_EntitySelector()
        if let agencyID { selector.agencyID = agencyID }
        if let routeID { selector.routeID = routeID }
        if let stopID { selector.stopID = stopID }
        return selector
    }

    private func timeRange(start: UInt64?, end: UInt64?) -> TransitRealtime_TimeRange {
        var range = TransitRealtime_TimeRange()
        if let start { range.start = start }
        if let end { range.end = end }
        return range
    }

    @Test func `A feed alert's periods read open ends and drop inverted ones`() throws {
        let alert = try agencyAlert(
            periods: [
                timeRange(start: 1_798_110_000, end: 1_798_282_800),
                timeRange(start: 1_797_822_060, end: nil),
                timeRange(start: 1_797_822_060, end: 0),
                timeRange(start: nil, end: 1_798_282_800),
                timeRange(start: 1_798_282_800, end: 1_798_110_000)
            ],
            entities: [entity(agencyID: "40")]
        )

        #expect(alert.activePeriods == [
            try period(christmasStart, christmasEnd),
            try period(weatherStart, nil),
            try period(weatherStart, nil),
            try period(nil, christmasEnd)
        ])
    }

    @Test func `A feed alert's route IDs get their agency back`() throws {
        let alert = try agencyAlert(entities: [
            entity(agencyID: "40"),
            entity(agencyID: "40", routeID: "TLINE"),
            entity(agencyID: "40", routeID: "100479"),
            entity(routeID: "2LINE"),
            entity(agencyID: "40", stopID: "S05-T2")
        ])

        #expect(alert.informedRouteIDs == ["40_TLINE", "40_100479", "40_2LINE"])
    }

    @Test func `Duplicate active periods emit a single detail line while distinct periods stay separate`() throws {
        let futurePeriod = try period(christmasStart, christmasEnd)
        let laterStart = christmasStart.addingTimeInterval(7 * 24 * 3_600)
        let laterEnd = christmasEnd.addingTimeInterval(7 * 24 * 3_600)
        let laterPeriod = try period(laterStart, laterEnd)

        let deduplicated = lines([futurePeriod, futurePeriod], now: tuesday)
        #expect(deduplicated.count == 1)
        #expect(deduplicated == lines([futurePeriod], now: tuesday))

        let mixed = lines([laterPeriod, futurePeriod, futurePeriod, laterPeriod], now: tuesday)
        #expect(mixed.count == 2)
        #expect(mixed == lines([futurePeriod, laterPeriod], now: tuesday))

        let alert = try agencyAlert(
            periods: [
                timeRange(start: 1_798_110_000, end: 1_798_282_800),
                timeRange(start: 1_798_110_000, end: 1_798_282_800)
            ],
            entities: [entity(agencyID: "40")]
        )
        #expect(lines(alert.activePeriods, now: tuesday) == lines([futurePeriod], now: tuesday))
    }

    @Test func `An unbounded period mixed with an ended period does not claim the alert ended`() throws {
        let ended = try period(christmasStart, christmasEnd)
        let unbounded = try period(nil, nil)

        #expect(lines([unbounded, ended], now: monday).isEmpty)

        let alert = try agencyAlert(
            periods: [
                timeRange(start: nil, end: nil),
                timeRange(start: 1_798_110_000, end: 1_798_282_800)
            ],
            entities: [entity(agencyID: "40")]
        )
        #expect(alert.isActive(at: monday))
        #expect(lines(alert.activePeriods, now: monday).isEmpty)
    }

    @Test func `An unbounded period mixed with a current bounded period still shows the bounded timeframe`() throws {
        let current = try period(christmasStart, christmasEnd)
        let unbounded = try period(nil, nil)

        #expect(lines([unbounded, current], now: christmasDay) == ["In effect until \(stamp(christmasEnd))"])
    }
}
