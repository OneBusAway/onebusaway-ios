//
//  SmallBookmarkWidgetContentTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite struct SmallBookmarkWidgetContentTests {
    /// Years from the clock the tests run on, so a countdown worked out from
    /// `Date()` rather than the entry's date can't pass by coincidence.
    private let entryDate = Date(timeIntervalSinceReferenceDate: 900_000_000)

    private let formatters = Formatters(
        locale: Locale(identifier: "en_US"),
        calendar: Calendar(identifier: .gregorian),
        themeColors: ThemeColors()
    )

    /// A real-time arrival `offset` seconds after the entry.
    private func arrival(in offset: Int) throws -> ArrivalDeparture {
        let date = Int(entryDate.timeIntervalSinceReferenceDate) + offset
        return try Fixtures.arrivalDeparture(
            scheduledArrival: date,
            predictedArrival: date,
            scheduledDeparture: date,
            predictedDeparture: date,
            tripID: "trip_\(offset)"
        )
    }

    private func timetable(in offset: TimeInterval) -> ScheduledDeparture {
        ScheduledDeparture(tripID: "scheduled_\(Int(offset))", routeID: "1_44", tripHeadsign: "Ballard", route: nil, date: entryDate.addingTimeInterval(offset))
    }

    private func content(
        _ departures: [ArrivalDeparture]?,
        timetable scheduledDepartures: [ScheduledDeparture]? = nil
    ) -> SmallBookmarkWidgetContent {
        SmallBookmarkWidgetContent(
            title: "Home",
            departures: departures,
            scheduledDepartures: scheduledDepartures,
            at: entryDate,
            formatters: formatters
        )
    }

    private func departures(_ content: SmallBookmarkWidgetContent) -> [SmallBookmarkWidgetContent.Departure] {
        guard case .departures(let departures) = content.body else { return [] }
        return departures
    }

    @Test func `Departures still to come show soonest first, three at most`() throws {
        let shown = try content([arrival(in: -60), arrival(in: 900), arrival(in: 300), arrival(in: 1200), arrival(in: 600)])

        #expect(shown.title == "Home")
        #expect(departures(shown).map(\.date) == [300, 600, 900].map { entryDate.addingTimeInterval($0) })
        #expect(departures(shown).allSatisfy { $0.isRealTime })
    }

    /// The dimmed screen draws this text, so it has to read as it did at the
    /// entry's date, not when WidgetKit happened to render the entry.
    @Test func `The countdown and what VoiceOver reads are worked out at the entry's date`() throws {
        let shown = try departures(content([arrival(in: 510), arrival(in: 30)]))

        #expect(shown.map(\.countdownText) == [
            formatters.shortFormattedTime(untilMinutes: 0, temporalState: .present),
            formatters.shortFormattedTime(untilMinutes: 8, temporalState: .future)
        ])
        #expect(shown.last?.accessibilityLabel.contains("8 min") == true)
    }

    /// Lit, a due departure draws `countdownText` rather than ticking, so the
    /// two screens agree only if it is due exactly while that text reads "NOW".
    @Test func `A departure is due exactly while its countdown reads NOW, live or from the timetable`() throws {
        let nowText = formatters.shortFormattedTime(untilMinutes: 0, temporalState: .present)

        for offset in [1, 30, 59, 60, 61, 119, 120] {
            let live = try #require(departures(content([arrival(in: offset)])).first)
            let scheduled = try #require(departures(content([], timetable: [timetable(in: TimeInterval(offset))])).first)

            for departure in [live, scheduled] {
                let isDue = departure.isDue
                let readsNow = departure.countdownText == nowText
                #expect(isDue == (offset < 60), "\(offset) seconds out")
                #expect(readsNow == isDue, "\(offset) seconds out")
            }
        }
    }

    @Test func `Offline, the timetable takes over once the saved departures have left`() throws {
        let shown = try departures(content([arrival(in: -30)], timetable: [timetable(in: 1000), timetable(in: 400), timetable(in: -10)]))

        #expect(shown.map(\.date) == [400, 1000].map { entryDate.addingTimeInterval($0) })
        #expect(shown.allSatisfy { !$0.isRealTime && $0.scheduleStatus == .unknown })
        #expect(shown.first?.countdownText == formatters.shortFormattedTime(untilMinutes: 6, temporalState: .future))
        #expect(shown.first?.routeAndHeadsign == "Ballard")
        #expect(shown.first?.accessibilityLabel.contains(Strings.scheduledNotRealTime) == true)
    }

    @Test func `A saved departure still to come is shown, not the timetable`() throws {
        let shown = try departures(content([arrival(in: 300)], timetable: [timetable(in: 200)]))

        #expect(shown.map(\.date) == [entryDate.addingTimeInterval(300)])
    }

    @Test func `A fetch that found nothing says nothing is coming`() throws {
        #expect(content([]).body == .message(WidgetStrings.noDepartures(inNextMinutes: 60)))
        let departed = try arrival(in: -5)
        #expect(content([departed]).body == .message(WidgetStrings.noDepartures(inNextMinutes: 60)))
    }

    /// Saved data can't say nothing is coming: it reads as no data.
    @Test func `With no data, or offline with nothing left, it never says nothing is coming`() {
        let noData = SmallBookmarkWidgetContent.Body.message(WidgetStrings.tapForMoreInformation)

        #expect(content(nil).body == noData)
        #expect(content([], timetable: []).body == noData)
        #expect(content([], timetable: [timetable(in: -10)]).body == noData)
    }

    @Test func reviewSavedRouteName() throws {
        let ferryRoute = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "agencyId": "1",
            "id": "1_FERRY",
            "shortName": "",
            "longName": "Lake Ferry",
            "type": 4
        ])
        let whitespaceFerryRoute = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "agencyId": "1",
            "id": "1_FERRY_WS",
            "shortName": "   ",
            "longName": "Lake Ferry",
            "type": 4
        ])

        let noHeadsign = ScheduledDeparture(
            tripID: "ferry_1",
            routeID: ferryRoute.id,
            tripHeadsign: "",
            route: ferryRoute,
            date: entryDate.addingTimeInterval(300)
        )
        let withHeadsign = ScheduledDeparture(
            tripID: "ferry_2",
            routeID: whitespaceFerryRoute.id,
            tripHeadsign: "Pier 2",
            route: whitespaceFerryRoute,
            date: entryDate.addingTimeInterval(600)
        )
        let routeAbsent = ScheduledDeparture(
            tripID: "nil_route",
            routeID: "1_44",
            tripHeadsign: "Ballard",
            route: nil,
            date: entryDate.addingTimeInterval(900)
        )

        #expect(noHeadsign.routeAndHeadsign == "Lake Ferry")
        #expect(withHeadsign.routeAndHeadsign == "Lake Ferry - Pier 2")
        #expect(routeAbsent.routeAndHeadsign == "Ballard")

        let shown = departures(content([], timetable: [noHeadsign, withHeadsign, routeAbsent]))
        #expect(shown.map(\.routeAndHeadsign) == ["Lake Ferry", "Lake Ferry - Pier 2", "Ballard"])
        #expect(shown[0].accessibilityLabel.hasPrefix("Lake Ferry, "))
        #expect(shown[1].accessibilityLabel.hasPrefix("Lake Ferry - Pier 2, "))
    }
}
