//
//  FormattersTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import SwiftUI
import Testing
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_try

enum ModelDecodingError: Error {
    case invalidData
    case invalidReferences
    case invalidModelList
}

@Suite(.serialized)
final class FormattersTests: OBATestCase {
    let usLocale = Locale(identifier: "en_US")
    let calendar = Calendar(identifier: .gregorian)

    @Test func `SwiftUI formatter environment has a usable default`() {
        let formatters = EnvironmentValues().obaFormatters

        #expect(formatters.formattedClockTime(Date(timeIntervalSince1970: 0)).isEmpty == false)
    }

    @Test func `SwiftUI formatter environment preserves injected formatter`() {
        var environment = EnvironmentValues()
        let injected = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())

        environment.obaFormatters = injected

        #expect(environment.obaFormatters === injected)
    }

    @Test func example() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let stopArrivals = try! Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures-for-stop-1_75414.json")
        let arrDep = stopArrivals.arrivalsAndDepartures.first!

        let str = formatters.explanation(from: arrDep)

        // Deliberately stricter than what it replaced. Nimble's `match` was
        // `range(of:options:.regularExpression)` -- an UNANCHORED substring
        // search -- whereas `SELF MATCHES` anchors to the whole string, so this
        // also asserts nothing surrounds the phrase. That's the intent here.
        #expect(NSPredicate(format: "SELF MATCHES %@", "Arrived \\d+ min ago").evaluate(with: str))
    }

    // MARK: - Stop accessibility label

    /// VoiceOver reads "mi" letter by letter; the spoken formatter says "miles".
    @Test @MainActor func `The spoken distance formatter spells the unit out`() {
        let spoken = Formatters.spokenDistanceFormatter
        let abbreviated = MKDistanceFormatter()
        abbreviated.unitStyle = .abbreviated
        abbreviated.locale = spoken.locale
        abbreviated.units = spoken.units

        #expect(spoken.unitStyle == .full)
        #expect(spoken.string(fromDistance: 5470) != abbreviated.string(fromDistance: 5470))
        #expect(spoken.string(fromDistance: 5470).count > abbreviated.string(fromDistance: 5470).count)
    }

    @Test func `Formatted accessibility label omits the bookmark name by default`() throws {
        let stop = try #require(Fixtures.loadSomeStops().first)
        let label = Formatters.formattedAccessibilityLabel(stop: stop)

        #expect(label.hasPrefix(stop.name))
    }

    /// A bookmark pin shows the user's chosen name visually, so VoiceOver has to
    /// announce it too — otherwise the pin reads identically to a regular stop.
    @Test func `Formatted accessibility label leads with the bookmark name`() throws {
        let stop = try #require(Fixtures.loadSomeStops().first)
        let label = Formatters.formattedAccessibilityLabel(stop: stop, bookmarkName: "Home")

        #expect(label.hasPrefix("Home; "))
        // The stop's own details still follow, so nothing is lost by bookmarking.
        #expect(label.contains(stop.name))
        #expect(label.contains(stop.code))
    }

    /// Bookmarks default to the stop's own name, and hearing it twice in a row
    /// is noise rather than information.
    @Test func `Formatted accessibility label does not repeat a bookmark name matching the stop`() throws {
        let stop = try #require(Fixtures.loadSomeStops().first)
        let label = Formatters.formattedAccessibilityLabel(stop: stop, bookmarkName: stop.name)

        #expect(label == Formatters.formattedAccessibilityLabel(stop: stop))
    }

    // MARK: - Wheelchair boarding

    /// A Seattle fixture stop, with its routes, carrying `wheelchairBoarding` as the
    /// server spells it.
    private func seattleStop(wheelchairBoarding: String) throws -> Stop {
        let stop = try #require(Fixtures.loadSomeStops().first)
        var dictionary = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(stop)) as? [String: Any])
        dictionary["wheelchairBoarding"] = wheelchairBoarding
        return try Fixtures.dictionaryToModel(type: Stop.self, dictionary: dictionary)
    }

    @Test func `Wheelchair boarding is said in words, and unknown is not said`() {
        #expect(Formatters.wheelchairBoardingText(.accessible) == "Wheelchair accessible")
        #expect(Formatters.wheelchairBoardingText(.notAccessible) == "Not wheelchair accessible")
        #expect(Formatters.wheelchairBoardingText(.unknown) == nil)
    }

    /// After the routes, so the stop's identity comes first, and before the stop ID,
    /// which ends every stop's label.
    @Test func `The stop label says whether a wheelchair can board, after the routes`() throws {
        let accessible = try seattleStop(wheelchairBoarding: "ACCESSIBLE")
        let routes = try #require(Formatters.formattedRoutes(accessible.routes))
        #expect(Formatters.formattedAccessibilityLabel(stop: accessible).hasSuffix("; \(routes); Wheelchair accessible; Stop ID: \(accessible.code)"))

        let notAccessible = try seattleStop(wheelchairBoarding: "NOT_ACCESSIBLE")
        #expect(Formatters.formattedAccessibilityLabel(stop: notAccessible).hasSuffix("; \(routes); Not wheelchair accessible; Stop ID: \(notAccessible.code)"))
    }

    @Test func `The stop label says nothing about a wheelchair when the agency doesn't`() throws {
        let unknown = try seattleStop(wheelchairBoarding: "UNKNOWN")
        let label = Formatters.formattedAccessibilityLabel(stop: unknown)
        #expect(!label.localizedCaseInsensitiveContains("wheelchair"))
        let routes = try #require(Formatters.formattedRoutes(unknown.routes))
        #expect(label.hasSuffix("; \(routes); Stop ID: \(unknown.code)"))
    }

    @Test func `A bookmark's name still leads a label that mentions a wheelchair`() throws {
        let stop = try seattleStop(wheelchairBoarding: "NOT_ACCESSIBLE")
        let label = Formatters.formattedAccessibilityLabel(stop: stop, bookmarkName: "Home")
        #expect(label.hasPrefix("Home; \(stop.name)"))
        #expect(label.contains("Not wheelchair accessible"))
    }

    // MARK: - Deviation Label

    /// With a real-time prediction, the label is the plain deviation phrase.
    ///
    /// `Fixtures.dictionaryToModel` decodes with a plain `JSONDecoder`, whose
    /// default date strategy reads these numbers as seconds since the 2001
    /// reference date — so the instants land in Nov 2054, temporal state
    /// `.future`, and the default stop sequence means `.arriving`. A +120 s
    /// prediction therefore reads "arrives 2 min late" on any machine until
    /// that date passes; pinning the phrase to the wall clock outright would
    /// require injecting a clock into `ArrivalDeparture.temporalState`, which
    /// reads `Date()` directly.
    @Test func `Deviation label uses the deviation phrase for predicted trips`() throws {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let arrivalDeparture = try Fixtures.arrivalDeparture(
            predictedArrival: 1_700_000_120,
            predictedDeparture: 1_700_000_120
        )

        #expect(formatters.deviationLabel(for: arrivalDeparture) == "arrives 2 min late")
    }

    /// The inverse direction: an early prediction formats with the magnitude
    /// of the deviation, not its sign.
    @Test func `Deviation label uses the early phrase for predicted-early trips`() throws {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let arrivalDeparture = try Fixtures.arrivalDeparture(
            predictedArrival: 1_699_999_880,
            predictedDeparture: 1_699_999_880
        )

        #expect(formatters.deviationLabel(for: arrivalDeparture) == "arrives 2 min early")
    }

    /// A schedule-only trip has a deviation of zero by definition, so the
    /// deviation phrase would falsely claim "on time". The label must say the
    /// trip is schedule data instead — the widget pairs it with a concrete
    /// clock time, which makes a false real-time claim louder.
    @Test func `Deviation label says scheduled for unpredicted trips`() throws {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let arrivalDeparture = try Fixtures.arrivalDeparture(predicted: false)

        #expect(formatters.deviationLabel(for: arrivalDeparture) == Strings.scheduledNotRealTime)
    }

    /// The component overload exists for callers holding a view model rather than
    /// the `ArrivalDeparture` it came from. `DepartureTimeBadge.Configuration` takes
    /// these four values into its initializer and stores only the derived label,
    /// display text, and background color. Same gate, so `.unknown` must produce the
    /// same string the model form does.
    @Test func `Deviation label component form says scheduled for unknown status`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())

        let label = formatters.deviationLabel(
            scheduleStatus: .unknown,
            temporalState: .future,
            arrivalDepartureStatus: .arriving,
            scheduleDeviation: 0)

        #expect(label == Strings.scheduledNotRealTime)
    }

    /// And with a real prediction it must fall through to the deviation phrase
    /// rather than short-circuiting — otherwise the gate would swallow every case.
    @Test func `Deviation label component form uses the deviation phrase when predicted`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())

        let label = formatters.deviationLabel(
            scheduleStatus: .delayed,
            temporalState: .future,
            arrivalDepartureStatus: .arriving,
            scheduleDeviation: 2)

        #expect(label == "arrives 2 min late")
    }

    /// The two forms are one implementation, so they must agree on the same trip.
    /// A drift here is exactly what the third hand-rolled copy in
    /// `StopArrivalItem` used to allow.
    @Test func `Deviation label forms agree on the same trip`() throws {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let arrivalDeparture = try Fixtures.arrivalDeparture(
            predictedArrival: 1_700_000_120,
            predictedDeparture: 1_700_000_120
        )

        let fromModel = formatters.deviationLabel(for: arrivalDeparture)
        let fromComponents = formatters.deviationLabel(
            scheduleStatus: arrivalDeparture.scheduleStatus,
            temporalState: arrivalDeparture.temporalState,
            arrivalDepartureStatus: arrivalDeparture.arrivalDepartureStatus,
            scheduleDeviation: arrivalDeparture.deviationFromScheduleInMinutes)

        #expect(fromModel == fromComponents)
        #expect(fromModel == "arrives 2 min late")
    }

    /// A payload can carry predicted timestamps while declaring
    /// `predicted: false`; the gate is the flag, not the fields — the same rule
    /// `DepartureTimeDisplay` applies before striking through a time.
    @Test func `Deviation label ignores stale predicted times when feed says not predicted`() throws {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let arrivalDeparture = try Fixtures.arrivalDeparture(
            predicted: false,
            predictedArrival: 1_700_000_120,
            predictedDeparture: 1_700_000_120
        )

        #expect(formatters.deviationLabel(for: arrivalDeparture) == Strings.scheduledNotRealTime)
    }

    // MARK: - Arrival vs departure caption (#447)

    @Test func `Caption is Arrives for a vehicle arriving at this stop`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        #expect(formatters.arrivalDepartureCaption(for: .arriving, temporalState: .future) == "Arrives")
    }

    @Test func `Caption is Departs for a vehicle leaving this stop`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        #expect(formatters.arrivalDepartureCaption(for: .departing, temporalState: .future) == "Departs")
    }

    @Test func `Past caption uses arrived or departed`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        #expect(formatters.arrivalDepartureCaption(for: .arriving, temporalState: .past) == "Arrived")
        #expect(formatters.arrivalDepartureCaption(for: .departing, temporalState: .past) == "Departed")
    }

    // MARK: - Map route labels (#132)

    @Test func `Formatted map routes within the limit lists every route`() throws {
        let routes = try makeRoutes(shortNames: ["10", "20", "30"])
        let label = try #require(Formatters.formattedMapRoutes(routes, limit: 3))
        #expect(label == "10, 20, 30")
        #expect(!label.contains("..."))
        #expect(!label.hasPrefix("Routes:"))
    }

    /// U+2026, not three ASCII periods: `StopAnnotationView.titleLabel` truncates
    /// with UIKit's own `…`, and mixing the two glyphs is the inconsistency #514
    /// is about. The marker lives in `OBALoc` so translators can substitute
    /// locale-conventional overflow marks (zh-Hans `……`).
    @Test func `Formatted map routes over the limit appends ellipsis`() throws {
        let routes = try makeRoutes(shortNames: ["10", "20", "30", "40", "62"])
        let label = try #require(Formatters.formattedMapRoutes(routes, limit: 3))
        #expect(label == "10, 20, 30…")
        #expect(label.contains("\u{2026}"))
        #expect(!label.contains("..."))
        #expect(!label.hasPrefix("Routes:"))
    }

    // MARK: - Map route pill (panel map)

    @Test func `Map route label sorts numerically like the stop page`() throws {
        let routes = try makeRoutes(shortNames: ["372", "75", "65"])
        let label = try #require(Formatters.mapRouteLabel(routes))
        #expect(label.routeNames == ["65", "75", "372"])
        #expect(label.overflowCount == 0)
        #expect(label.overflowText == nil)
        #expect(label.segments == ["65", "75", "372"])
    }

    @Test func `Map route label counts the routes past the limit`() throws {
        let routes = try makeRoutes(shortNames: ["372", "65", "75", "10", "20"])
        let label = try #require(Formatters.mapRouteLabel(routes, limit: 3))
        #expect(label.routeNames == ["10", "20", "65"])
        #expect(label.overflowCount == 2)
        #expect(label.overflowText == "+2")
        #expect(label.segments == ["10", "20", "65", "+2"])
    }

    @Test func `Map route label is nil without routes`() throws {
        #expect(Formatters.mapRouteLabel([]) == nil)
        let routes = try makeRoutes(shortNames: ["10"])
        #expect(Formatters.mapRouteLabel(routes, limit: 0) == nil)
    }

    /// Home/Recent use `Stop.subtitle` (`"Routes: …"` with every route), not
    /// the map's truncated route list.
    @Test func `Stop subtitle lists every route without truncating`() throws {
        let stop = try #require(Fixtures.loadSomeStops().first)
        stop.routes = try makeRoutes(shortNames: ["10", "20", "30", "40", "62"])

        let subtitle = try #require(stop.subtitle)
        #expect(subtitle.hasPrefix("#\(stop.code)"))
        #expect(subtitle.contains("Routes:"))
        #expect(subtitle.contains("62"))
        #expect(!subtitle.contains("\u{2026}"))
    }

    private func makeRoutes(shortNames: [String]) throws -> [Route] {
        try shortNames.enumerated().map { index, shortName in
            try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
                "agencyId": "test_agency",
                "id": "route_\(index)",
                "shortName": shortName,
                "type": 3
            ])
        }
    }

    // MARK: - Time and Accessibility Formatting (Added)

    @Test func `Time formatting outputs correct time`() {
        let date = Date(timeIntervalSince1970: 1672531200) // 2023-01-01 00:00:00 UTC
        let formatters = Formatters(locale: Locale(identifier: "en_US"), calendar: calendar, themeColors: ThemeColors())
        formatters.timeFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        
        let timeString = formatters.timeFormatter.string(from: date)
        let normalizedString = timeString.replacingOccurrences(of: "\u{202F}", with: " ")
        #expect(normalizedString == "12:00 AM")
    }

    @Test func `Contextual date time string for today returns just time`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let date = Date()
        let contextualString = formatters.contextualDateTimeString(date)
        let timeString = formatters.timeFormatter.string(from: date)
        #expect(contextualString == timeString)
    }

    @Test func `Contextual date time string for other day returns date and time`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let otherDate = calendar.date(byAdding: .day, value: -2, to: Date())!
        let contextualString = formatters.contextualDateTimeString(otherDate)
        let expectedString = formatters.shortDateTimeFormatter.string(from: otherDate)
        #expect(contextualString == expectedString)
    }

    @Test func `Contextual date time string evaluates today against Formatters timeZone rather than device timeZone`() {
        let gmt = TimeZone(secondsFromGMT: 0)!
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
        var deviceCalendar = Calendar(identifier: .gregorian)
        deviceCalendar.timeZone = gmt

        let formatters = Formatters(locale: usLocale, calendar: deviceCalendar, themeColors: ThemeColors())
        formatters.timeZone = losAngeles

        // 2024-01-16 01:00 UTC (Jan 15 17:00 PST in LA)
        let now = Date(timeIntervalSince1970: 1_705_366_800)
        // 2024-01-15 22:00 UTC (Jan 15 14:00 PST in LA): same day in LA, different day in GMT
        let sameDayInLA = Date(timeIntervalSince1970: 1_705_356_000)
        // 2024-01-16 10:00 UTC (Jan 16 02:00 PST in LA): next day in LA, same day in GMT
        let nextDayInLA = Date(timeIntervalSince1970: 1_705_399_200)

        let sameDayText = formatters.contextualDateTimeString(sameDayInLA, now: now, deviceTimeZone: gmt)
        #expect(sameDayText == formatters.formattedClockTime(sameDayInLA, deviceTimeZone: gmt))
        #expect(sameDayText != formatters.appendingScheduleBadge(
            to: formatters.shortDateTimeFormatter.string(from: sameDayInLA),
            at: sameDayInLA,
            deviceTimeZone: gmt
        ))

        let nextDayText = formatters.contextualDateTimeString(nextDayInLA, now: now, deviceTimeZone: gmt)
        #expect(nextDayText == formatters.appendingScheduleBadge(
            to: formatters.shortDateTimeFormatter.string(from: nextDayInLA),
            at: nextDayInLA,
            deviceTimeZone: gmt
        ))
        #expect(nextDayText != formatters.formattedClockTime(nextDayInLA, deviceTimeZone: gmt))

        // Resetting timeZone back to GMT flips which instant matches `now`'s day.
        formatters.timeZone = gmt
        #expect(formatters.contextualDateTimeString(nextDayInLA, now: now, deviceTimeZone: gmt) == formatters.formattedClockTime(nextDayInLA, deviceTimeZone: gmt))
        #expect(formatters.contextualDateTimeString(sameDayInLA, now: now, deviceTimeZone: gmt) == formatters.appendingScheduleBadge(
            to: formatters.shortDateTimeFormatter.string(from: sameDayInLA),
            at: sameDayInLA,
            deviceTimeZone: gmt
        ))
    }

    @Test func `Accessibility value for future arrival on time`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        formatters.timeFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1672531200) // 12:00 AM
        let result = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: date, 
            arrivalDepartureMinutes: 5, 
            arrivalDepartureStatus: .arriving, 
            temporalState: .future, 
            scheduleStatus: .onTime
        )
        let timeStr = formatters.timeFormatter.string(from: date)
        #expect(result == "arriving in 5 minutes at \(timeStr).")
    }

    /// VoiceOver said "arriving in 1 minutes" before these keys had stringsdict entries.
    @Test func `Accessibility value uses the singular for one minute`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        formatters.timeFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1672531200)
        let timeStr = formatters.timeFormatter.string(from: date)

        func spoken(_ status: ArrivalDepartureStatus, _ temporalState: TemporalState, _ schedule: ScheduleStatus) -> String {
            formatters.accessibilityValueForArrivalDeparture(
                arrivalDepartureDate: date, arrivalDepartureMinutes: temporalState == .past ? -1 : 1,
                arrivalDepartureStatus: status, temporalState: temporalState, scheduleStatus: schedule
            )
        }

        #expect(spoken(.arriving, .future, .onTime) == "arriving in 1 minute at \(timeStr).")
        #expect(spoken(.departing, .future, .onTime) == "departing in 1 minute at \(timeStr).")
        #expect(spoken(.departing, .future, .unknown) == "scheduled to depart in 1 minute at \(timeStr).")
        #expect(spoken(.arriving, .past, .onTime) == "arrived 1 minute ago at \(timeStr).")
    }

    @Test func `Accessibility value for present departure`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let date = Date()
        let result = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: date, 
            arrivalDepartureMinutes: 0, 
            arrivalDepartureStatus: .departing, 
            temporalState: .present, 
            scheduleStatus: .onTime
        )
        #expect(result == "departing now!")
    }

    @Test func `Accessibility value for past arrival`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        formatters.timeFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1672531200)
        let result = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: date, 
            arrivalDepartureMinutes: -3, 
            arrivalDepartureStatus: .arriving, 
            temporalState: .past, 
            scheduleStatus: .delayed
        )
        let timeStr = formatters.timeFormatter.string(from: date)
        #expect(result == "arrived 3 minutes ago at \(timeStr).")
    }

    @Test func `Accessibility value for past departure`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        formatters.timeFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1672531200)
        let result = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: date,
            arrivalDepartureMinutes: -5,
            arrivalDepartureStatus: .departing,
            temporalState: .past,
            scheduleStatus: .onTime
        )
        let timeStr = formatters.timeFormatter.string(from: date)
        #expect(result == "departed 5 minutes ago at \(timeStr).")
    }

    @Test func `Accessibility value for present arrival`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let date = Date()
        let result = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: date,
            arrivalDepartureMinutes: 0,
            arrivalDepartureStatus: .arriving,
            temporalState: .present,
            scheduleStatus: .onTime
        )
        #expect(result == "arriving now!")
    }

    @Test func `Accessibility value for future departure`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        formatters.timeFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1672531200)
        let result = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: date,
            arrivalDepartureMinutes: 10,
            arrivalDepartureStatus: .departing,
            temporalState: .future,
            scheduleStatus: .onTime
        )
        let timeStr = formatters.timeFormatter.string(from: date)
        #expect(result == "departing in 10 minutes at \(timeStr).")
    }

    @Test func `Accessibility value for scheduled future arrival`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        formatters.timeFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1672531200)
        let result = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: date,
            arrivalDepartureMinutes: 15,
            arrivalDepartureStatus: .arriving,
            temporalState: .future,
            scheduleStatus: .unknown
        )
        let timeStr = formatters.timeFormatter.string(from: date)
        #expect(result == "scheduled to arrive in 15 minutes at \(timeStr).")
    }

    @Test func `Accessibility value for scheduled future departure`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        formatters.timeFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 1672531200)
        let result = formatters.accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: date,
            arrivalDepartureMinutes: 20,
            arrivalDepartureStatus: .departing,
            temporalState: .future,
            scheduleStatus: .unknown
        )
        let timeStr = formatters.timeFormatter.string(from: date)
        #expect(result == "scheduled to depart in 20 minutes at \(timeStr).")
    }

    // MARK: - Stop and Route Formatting Helpers

    private func makeRoute(id: String, shortName: String, type: Int, agencyID: String = "1") throws -> Route {
        let dict: [String: Any] = [
            "id": id,
            "shortName": shortName,
            "longName": "Route \(shortName)",
            "type": type,
            "agencyId": agencyID
        ]
        return try Fixtures.dictionaryToModel(type: Route.self, dictionary: dict)
    }

    private func makeStop(id: String, code: String, name: String, direction: String?) throws -> Stop {
        var dict: [String: Any] = [
            "id": id,
            "code": code,
            "name": name,
            "lat": 47.6062,
            "lon": -122.3321,
            "locationType": 0,
            "routeIds": ["1_100"]
        ]
        if let direction = direction {
            dict["direction"] = direction
        }
        return try Fixtures.dictionaryToModel(type: Stop.self, dictionary: dict)
    }

    @Test func `Formatted stop code and direction`() throws {
        let stopWithDir = try makeStop(id: "1_10020", code: "10020", name: "3rd & Pike", direction: "N")
        #expect(Formatters.formattedCodeAndDirection(stop: stopWithDir).contains("10020"))
        let expectedNorth = NSLocalizedString("formatters.cardinal_adjective.north", bundle: Bundle.obaKitCore, comment: "")
        #expect(Formatters.formattedCodeAndDirection(stop: stopWithDir).contains(expectedNorth))

        let stopWithoutDir = try makeStop(id: "1_10020", code: "10020", name: "3rd & Pike", direction: nil)
        let numericFmt = NSLocalizedString("formatters.stop.stop_code_numeric", bundle: Bundle.obaKitCore, comment: "")
        let expectedNumeric = String(format: numericFmt, "10020")
        #expect(Formatters.formattedCodeAndDirection(stop: stopWithoutDir) == expectedNumeric)
    }

    @Test func `Formatted stop code formats non-empty and empty codes`() throws {
        let stopWithCode = try makeStop(id: "1_10020", code: "10020", name: "3rd & Pike", direction: nil)
        let numericFmt = NSLocalizedString("formatters.stop.stop_code_numeric", bundle: Bundle.obaKitCore, comment: "")
        #expect(Formatters.formattedStopCode(stop: stopWithCode) == String(format: numericFmt, "10020"))

        let stopEmptyCode = try makeStop(id: "1_10020", code: "", name: "3rd & Pike", direction: nil)
        let nonNumericFmt = NSLocalizedString("formatters.stop.stop_code_non_numeric", bundle: Bundle.obaKitCore, comment: "")
        #expect(Formatters.formattedStopCode(stop: stopEmptyCode) == String(format: nonNumericFmt, ""))
    }

    @Test func `Formatted routes lists routes with custom limits`() throws {
        let routes = [
            try makeRoute(id: "1", shortName: "7", type: 3),
            try makeRoute(id: "2", shortName: "10", type: 3),
            try makeRoute(id: "3", shortName: "49", type: 3),
            try makeRoute(id: "4", shortName: "70", type: 3)
        ]

        let fullList = Formatters.formattedRoutes(routes, limit: 10)
        #expect(fullList == "Routes: 7, 10, 49, 70")

        let truncated = Formatters.formattedRoutes(routes, limit: 2)
        #expect(truncated == "Routes: 7, 10, + 2 more")

        let mapTruncated = Formatters.formattedMapRoutes(routes, limit: 2)
        #expect(mapTruncated == "7, 10…", "Map routes use ellipsis on overflow")

        let empty = Formatters.formattedRoutes([])
        #expect(empty == nil)
    }

    @Test func `Route type to string converts standard GTFS types`() {
        let bundle = Bundle.obaKitCore
        #expect(Formatters.routeTypeToString(.lightRail) == NSLocalizedString("route_type.light_rail", bundle: bundle, comment: ""))
        #expect(Formatters.routeTypeToString(.subway) == NSLocalizedString("route_type.subway", bundle: bundle, comment: ""))
        #expect(Formatters.routeTypeToString(.rail) == NSLocalizedString("route_type.rail", bundle: bundle, comment: ""))
        #expect(Formatters.routeTypeToString(.bus) == NSLocalizedString("route_type.bus", bundle: bundle, comment: ""))
        #expect(Formatters.routeTypeToString(.ferry) == NSLocalizedString("route_type.ferry", bundle: bundle, comment: ""))
    }

    @Test func `Adjective form of cardinal direction returns localized strings`() {
        let bundle = Bundle.obaKitCore
        #expect(Formatters.adjectiveFormOfCardinalDirection(.n) == NSLocalizedString("formatters.cardinal_adjective.north", bundle: bundle, comment: ""))
        #expect(Formatters.adjectiveFormOfCardinalDirection(.s) == NSLocalizedString("formatters.cardinal_adjective.south", bundle: bundle, comment: ""))
        #expect(Formatters.adjectiveFormOfCardinalDirection(.e) == NSLocalizedString("formatters.cardinal_adjective.east", bundle: bundle, comment: ""))
        #expect(Formatters.adjectiveFormOfCardinalDirection(.w) == NSLocalizedString("formatters.cardinal_adjective.west", bundle: bundle, comment: ""))
        #expect(Formatters.adjectiveFormOfCardinalDirection(.ne) == NSLocalizedString("formatters.cardinal_adjective.northeast", bundle: bundle, comment: ""))
        #expect(Formatters.adjectiveFormOfCardinalDirection(.nw) == NSLocalizedString("formatters.cardinal_adjective.northwest", bundle: bundle, comment: ""))
        #expect(Formatters.adjectiveFormOfCardinalDirection(.se) == NSLocalizedString("formatters.cardinal_adjective.southeast", bundle: bundle, comment: ""))
        #expect(Formatters.adjectiveFormOfCardinalDirection(.sw) == NSLocalizedString("formatters.cardinal_adjective.southwest", bundle: bundle, comment: ""))
        #expect(Formatters.adjectiveFormOfCardinalDirection(.unknown) == nil)
    }

    @Test func `Short minutes text formatting`() {
        #expect(Formatters.shortMinutesText(0) == "0m")
        #expect(Formatters.shortMinutesText(1) == "1m")
        #expect(Formatters.shortMinutesText(45) == "45m")
        #expect(Formatters.shortMinutesText(-5) == "-5m")
    }

    @Test func `Formatted date range from start to end date`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        let startDate = Date(timeIntervalSince1970: 1672531200)
        let endDate = Date(timeIntervalSince1970: 1672534800)

        let rangeStr = formatters.formattedDateRange(from: startDate, to: endDate)
        let expectedRange = formatters.dateIntervalFormatter.string(from: startDate, to: endDate)
        #expect(rangeStr == expectedRange)

        let interval = DateInterval(start: startDate, end: endDate)
        #expect(formatters.formattedDateRange(interval) == expectedRange)
    }

    @Test func `DateIntervalFormatter uses injected locale`() {
        let gmt = TimeZone(secondsFromGMT: 0)!
        let enLocale = Locale(identifier: "en_US")
        let deLocale = Locale(identifier: "de_DE")

        let enFormatters = Formatters(locale: enLocale, calendar: calendar, themeColors: ThemeColors())
        enFormatters.timeZone = gmt

        let deFormatters = Formatters(locale: deLocale, calendar: calendar, themeColors: ThemeColors())
        deFormatters.timeZone = gmt

        #expect(enFormatters.dateIntervalFormatter.locale == enLocale)
        #expect(deFormatters.dateIntervalFormatter.locale == deLocale)

        let startDate = Date(timeIntervalSince1970: 1_672_531_200)
        let endDate = Date(timeIntervalSince1970: 1_672_534_800)
        #expect(enFormatters.formattedDateRange(from: startDate, to: endDate) != deFormatters.formattedDateRange(from: startDate, to: endDate))
    }

    @Test func `Cardinal directionString and directionAbbreviation formatting`() {
        let bundle = Bundle.obaKitCore
        #expect(Formatters.directionString(.n) == NSLocalizedString("formatters.cardinal_direction.north", bundle: bundle, comment: ""))
        #expect(Formatters.directionString(.s) == NSLocalizedString("formatters.cardinal_direction.south", bundle: bundle, comment: ""))
        #expect(Formatters.directionString(.unknown) == nil)

        #expect(Formatters.directionAbbreviation(.n) == NSLocalizedString("formatters.cardinal_direction_abbrev.north", bundle: bundle, comment: ""))
        #expect(Formatters.directionAbbreviation(.sw) == NSLocalizedString("formatters.cardinal_direction_abbrev.southwest", bundle: bundle, comment: ""))
        #expect(Formatters.directionAbbreviation(.unknown) == nil)
    }

    @Test func `Formatted time until arrival departure handles present, single minute, and plural minutes`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())

        // Present state always returns NOW
        #expect(formatters.formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: 0, temporalState: .present) == "NOW")
        #expect(formatters.formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: 5, temporalState: .present) == "NOW")

        // Single minute past vs future
        #expect(formatters.formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: -1, temporalState: .past) == "One minute ago")
        #expect(formatters.formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: 1, temporalState: .future) == "One minute")

        // Multiple minutes past vs future
        #expect(formatters.formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: -7, temporalState: .past) == "-7 minutes")
        #expect(formatters.formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: 12, temporalState: .future) == "12 minutes")
    }

    @Test func `Formatted schedule deviation explanations for past and future arrivals and departures`() {
        let formatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())

        // Past arrivals
        #expect(formatters.formattedScheduleDeviation(temporalState: .past, arrivalDepartureStatus: .arriving, scheduleDeviation: 0) == "arrived on time")
        #expect(formatters.formattedScheduleDeviation(temporalState: .past, arrivalDepartureStatus: .arriving, scheduleDeviation: 3) == "arrived 3 min late")
        #expect(formatters.formattedScheduleDeviation(temporalState: .past, arrivalDepartureStatus: .arriving, scheduleDeviation: -2) == "arrived 2 min early")

        // Past departures
        #expect(formatters.formattedScheduleDeviation(temporalState: .past, arrivalDepartureStatus: .departing, scheduleDeviation: 0) == "departed on time")
        #expect(formatters.formattedScheduleDeviation(temporalState: .past, arrivalDepartureStatus: .departing, scheduleDeviation: 4) == "departed 4 min late")
        #expect(formatters.formattedScheduleDeviation(temporalState: .past, arrivalDepartureStatus: .departing, scheduleDeviation: -1) == "departed 1 min early")

        // Future arrivals
        #expect(formatters.formattedScheduleDeviation(temporalState: .future, arrivalDepartureStatus: .arriving, scheduleDeviation: 0) == "arrives on time")
        #expect(formatters.formattedScheduleDeviation(temporalState: .future, arrivalDepartureStatus: .arriving, scheduleDeviation: 5) == "arrives 5 min late")
        #expect(formatters.formattedScheduleDeviation(temporalState: .future, arrivalDepartureStatus: .arriving, scheduleDeviation: -3) == "arrives 3 min early")

        // Future departures
        #expect(formatters.formattedScheduleDeviation(temporalState: .future, arrivalDepartureStatus: .departing, scheduleDeviation: 0) == "departs on time")
        #expect(formatters.formattedScheduleDeviation(temporalState: .future, arrivalDepartureStatus: .departing, scheduleDeviation: 2) == "departs 2 min late")
        #expect(formatters.formattedScheduleDeviation(temporalState: .future, arrivalDepartureStatus: .departing, scheduleDeviation: -4) == "departs 4 min early")
    }

    private func makeAgency(id: String, name: String) throws -> Agency {
        let dict: [String: Any] = [
            "id": id,
            "name": name,
            "lang": "en",
            "phone": "555-0100",
            "timezone": "America/Los_Angeles",
            "url": "https://agency.example.com",
            "privateService": false
        ]
        return try Fixtures.dictionaryToModel(type: Agency.self, dictionary: dict)
    }

    @Test func `Formatted agencies for routes dedupes, sorts alphabetically, and formats cleanly`() throws {
        #expect(Formatters.formattedAgenciesForRoutes([]) == "")

        let soundTransit = try makeAgency(id: "40", name: "Sound Transit")
        let metroTransit = try makeAgency(id: "1", name: "Metro Transit")

        let route1 = try makeRoute(id: "1_10", shortName: "10", type: 3)
        route1.agency = soundTransit

        let route2 = try makeRoute(id: "1_11", shortName: "11", type: 3)
        route2.agency = metroTransit

        let route3 = try makeRoute(id: "1_12", shortName: "12", type: 3)
        route3.agency = soundTransit

        // Dedupes multiple routes from the same agency
        #expect(Formatters.formattedAgenciesForRoutes([route1, route3]) == "Sound Transit")

        // Alphabetical sorting of multiple unique agencies
        #expect(Formatters.formattedAgenciesForRoutes([route1, route2, route3]) == "Metro Transit, Sound Transit")
    }

    /// `Route.agency` is an implicitly-unwrapped optional populated by
    /// `HasReferences`. A route whose agency never resolved must be skipped rather
    /// than trapping while formatting its neighbour's agency.
    @Test func `Formatted agencies for routes skips routes without a resolved agency`() throws {
        let soundTransit = try makeAgency(id: "40", name: "Sound Transit")

        let resolved = try makeRoute(id: "1_10", shortName: "10", type: 3)
        resolved.agency = soundTransit

        let unresolved = try makeRoute(id: "1_99", shortName: "99", type: 3)
        #expect(unresolved.agency == nil)

        #expect(Formatters.formattedAgenciesForRoutes([resolved, unresolved]) == "Sound Transit")
    }

    @Test func `Formatted accessibility label omits empty bookmark name`() throws {
        let stop = try #require(Fixtures.loadSomeStops().first)
        let defaultLabel = Formatters.formattedAccessibilityLabel(stop: stop)
        let emptyBookmarkLabel = Formatters.formattedAccessibilityLabel(stop: stop, bookmarkName: "")
        #expect(emptyBookmarkLabel == defaultLabel)
    }

    // MARK: - Cardinal Direction Adjectives & Short Minutes

    @Test func `Adjective form of cardinal direction maps all known directions and returns nil for unknown`() {
        #expect(Formatters.adjectiveFormOfCardinalDirection(.n) == "Northbound")
        #expect(Formatters.adjectiveFormOfCardinalDirection(.ne) == "NE bound")
        #expect(Formatters.adjectiveFormOfCardinalDirection(.e) == "Eastbound")
        #expect(Formatters.adjectiveFormOfCardinalDirection(.se) == "SE bound")
        #expect(Formatters.adjectiveFormOfCardinalDirection(.s) == "Southbound")
        #expect(Formatters.adjectiveFormOfCardinalDirection(.sw) == "SW bound")
        #expect(Formatters.adjectiveFormOfCardinalDirection(.w) == "Westbound")
        #expect(Formatters.adjectiveFormOfCardinalDirection(.nw) == "NW bound")
        #expect(Formatters.adjectiveFormOfCardinalDirection(.unknown) == nil)
    }

    @Test func `Short minutes text formats positive, zero, and negative values`() {
        #expect(Formatters.shortMinutesText(5) == "5m")
        #expect(Formatters.shortMinutesText(0) == "0m")
        #expect(Formatters.shortMinutesText(-3) == "-3m")
    }

    // MARK: - Arabic (ar_SA) RTL & Bidirectional Formatting

    private func makeArabicFormatters() -> Formatters {
        let arLocale = Locale(identifier: "ar_SA")
        var arCalendar = Calendar(identifier: .gregorian)
        arCalendar.locale = arLocale
        let formatters = Formatters(locale: arLocale, calendar: arCalendar, themeColors: ThemeColors())
        formatters.timeZone = TimeZone(secondsFromGMT: 0)!
        return formatters
    }

    @Test func `Arabic locale reports right-to-left direction and isolates bidirectional segments`() {
        let arLocale = Locale(identifier: "ar_SA")
        #expect(Formatters.isRightToLeft(locale: arLocale) == true)
        #expect(Formatters.isRightToLeft(locale: usLocale) == false)
        #expect(makeArabicFormatters().isRightToLeft == true)

        let isolated = Formatters.isolateBidirectionalSegment("49X", locale: arLocale)
        #expect(isolated == "\u{2068}49X\u{2069}")
        #expect(Formatters.isolateBidirectionalSegment(isolated, locale: arLocale) == isolated)
        #expect(Formatters.isolateBidirectionalSegment("49X", locale: usLocale) == "49X")
        #expect(Formatters.isolateBidirectionalSegment("", locale: arLocale) == "")

        let rtlString = Formatters.isolateRTLString("5", locale: arLocale)
        #expect(rtlString == "\u{2067}5\u{2069}")
        #expect(Formatters.isolateRTLString(rtlString, locale: arLocale) == rtlString)
        #expect(Formatters.isolateRTLString("5", locale: usLocale) == "5")
    }

    @Test func `Arabic formatters shape numerals and isolate clock and schedule badges`() {
        let arFormatters = makeArabicFormatters()
        let usFormatters = Formatters(locale: usLocale, calendar: calendar, themeColors: ThemeColors())
        usFormatters.timeZone = TimeZone(secondsFromGMT: 0)!

        let sampleDate = Date(timeIntervalSince1970: 1_672_531_200)
        let arClock = arFormatters.formattedClockTime(sampleDate, deviceTimeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(arClock.hasPrefix("\u{2067}"))
        #expect(arClock.hasSuffix("\u{2069}"))
        #expect(arClock.contains("\u{0661}\u{0662}"))
        #expect(arClock != usFormatters.formattedClockTime(sampleDate, deviceTimeZone: TimeZone(secondsFromGMT: 0)!))

        // Mixed RTL clock + LTR timezone badge embeds FSI/PDI around both tokens inside RLI/PDI.
        arFormatters.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let badgedClock = arFormatters.formattedClockTime(sampleDate, deviceTimeZone: TimeZone(identifier: "Asia/Riyadh")!)
        #expect(badgedClock.hasPrefix("\u{2067}"))
        #expect(badgedClock.hasSuffix("\u{2069}"))
        #expect(badgedClock.contains("\u{2068}"))
        #expect(badgedClock.contains("PST") || badgedClock.contains("GMT"))

        // Distance, date range, and short minutes shape digits in Arabic.
        let distance = arFormatters.distanceFormatter.string(fromDistance: 1000)
        #expect(distance.range(of: "[٠-٩]", options: .regularExpression) != nil)

        let range = arFormatters.formattedDateRange(from: sampleDate, to: sampleDate.addingTimeInterval(3600))
        #expect(range.range(of: "[٠-٩]", options: .regularExpression) != nil)

        let shortFive = arFormatters.shortFormattedTime(untilMinutes: 5, temporalState: .future)
        #expect(shortFive.hasPrefix("\u{2067}"))
        #expect(shortFive.hasSuffix("\u{2069}"))
        #expect(shortFive.contains("٥"))
        #expect(!shortFive.contains("5"))

        let now = arFormatters.shortFormattedTime(untilMinutes: 0, temporalState: .present)
        #expect(now == "\u{2067}الآن\u{2069}" || now == "\u{2067}NOW\u{2069}")

        let shortNegFour = Formatters.shortMinutesText(-4, locale: Locale(identifier: "ar_SA"))
        #expect(shortNegFour.contains("٤"))
        #expect(!shortNegFour.contains("4"))

        let spokenMinutes = arFormatters.formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: 12, temporalState: .future)
        #expect(spokenMinutes.hasPrefix("\u{2067}"))
        #expect(spokenMinutes.hasSuffix("\u{2069}"))
        #expect(spokenMinutes.contains("١٢"))

        let deviation = arFormatters.deviationLabel(
            scheduleStatus: .delayed,
            temporalState: .future,
            arrivalDepartureStatus: .departing,
            scheduleDeviation: 3
        )
        #expect(deviation.hasPrefix("\u{2067}"))
        #expect(deviation.hasSuffix("\u{2069}"))
        #expect(deviation.contains("٣"))
    }

    @Test func `Arabic formatters use localized strings and shape Eastern Arabic numerals`() {
        let arFormatters = makeArabicFormatters()

        let formattedShort = arFormatters.shortFormattedTime(untilMinutes: 7, temporalState: .future)
        #expect(formattedShort.hasPrefix("\u{2067}"))
        #expect(formattedShort.hasSuffix("\u{2069}"))
        #expect(formattedShort.contains("٧"))

        let formattedArrives = arFormatters.explanationForArrivalDeparture(
            tempuraState: .future,
            arrivalDepartureStatus: .arriving,
            arrivalDepartureMinutes: 4
        )
        #expect(formattedArrives.hasPrefix("\u{2067}"))
        #expect(formattedArrives.hasSuffix("\u{2069}"))
        #expect(formattedArrives.contains("٤"))
    }

    @Test func `Formatted routes isolates route numbers under Arabic locale`() throws {
        let routes = try makeRoutes(shortNames: ["49", "10", "372", "65"])
        let arRoutes = try #require(Formatters.formattedRoutes(routes, limit: 2, locale: Locale(identifier: "ar_SA")))
        #expect(arRoutes.hasPrefix("\u{2067}"))
        #expect(arRoutes.hasSuffix("\u{2069}"))
        #expect(arRoutes.contains("\u{2068}10, 49\u{2069}"))
        #expect(arRoutes.contains("٢"))
    }

    @Test func `DepartureTimeBadge formats Arabic numbers and isolates bidirectional tokens`() {
        let arFormatters = makeArabicFormatters()

        let futureConfig = DepartureTimeBadge.Configuration(
            arrivalDepartureMinutes: 5,
            arrivalDepartureStatus: .departing,
            temporalState: .future,
            scheduleStatus: .delayed,
            scheduleDeviation: 3,
            formatters: arFormatters
        )
        #expect(futureConfig.displayText.hasPrefix("\u{2067}"))
        #expect(futureConfig.displayText.hasSuffix("\u{2069}"))
        #expect(futureConfig.displayText.contains("٥"))
        #expect(futureConfig.accessibilityLabel.contains("٥"))
        #expect(futureConfig.accessibilityLabel.contains("٣"))

        let pastConfig = DepartureTimeBadge.Configuration(
            arrivalDepartureMinutes: -4,
            arrivalDepartureStatus: .arriving,
            temporalState: .past,
            scheduleStatus: .early,
            scheduleDeviation: -2,
            formatters: arFormatters
        )
        #expect(pastConfig.displayText.contains("٤"))
        #expect(pastConfig.accessibilityLabel.contains("٤"))
        #expect(pastConfig.accessibilityLabel.contains("٢"))

        let badge = DepartureTimeBadge(frame: .zero)
        badge.configure(futureConfig)

        #expect(badge.text == futureConfig.displayText)
        #expect(badge.accessibilityLabel == futureConfig.accessibilityLabel)
    }
}
