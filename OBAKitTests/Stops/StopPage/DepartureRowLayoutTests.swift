//
//  DepartureRowLayoutTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
import UIKit
import OBAKitCore
@testable import OBAKit

/// How tall a chronological departure row is, measured.
///
/// The stop sheet's vertical budget is its scarce resource: at half height it
/// showed two departures where three or four fit. The row used to stack the
/// alarm bell under the countdown, which made the trailing column the tallest
/// thing in the row, so every row paid for the bell whether or not its text
/// needed the room. These tests hold the row to its text's height.
@MainActor
@Suite(.serialized)
final class DepartureRowLayoutTests {

    /// A row's content width in the stop sheet on a 402pt-wide phone: the
    /// floating sheet's 386pt, less the row's 16pt side insets.
    private static let rowWidth: CGFloat = 354

    private let formatters = Formatters(
        locale: Locale(identifier: "en_US"),
        calendar: Calendar(identifier: .gregorian),
        themeColors: ThemeColors()
    )

    private func makeDeparture(
        headsign: String,
        minutesAway: Int = 7,
        predicted: Bool = true,
        minutesLate: Int = 0,
        occupancy: ArrivalDeparture.OccupancyStatus? = nil
    ) throws -> ArrivalDeparture {
        // `Fixtures.dictionaryToModel` decodes dates as seconds since the 2001 reference date.
        let scheduled = Int64(Date().timeIntervalSinceReferenceDate) + Int64(minutesAway * 60)
        let expected = scheduled + Int64(minutesLate * 60)
        var dictionary: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": scheduled,
            "numberOfStopsAway": 1,
            "predicted": predicted,
            "routeId": "1_100",
            "routeShortName": "C Line",
            "scheduledArrivalTime": scheduled,
            "scheduledDepartureTime": scheduled,
            "serviceDate": scheduled,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "1_999",
            "stopSequence": 1,
            "tripHeadsign": headsign,
            "tripId": "1_1000",
            "vehicleId": "vehicle_1"
        ]
        if predicted {
            dictionary["predictedArrivalTime"] = expected
            dictionary["predictedDepartureTime"] = expected
        }
        if let occupancy {
            dictionary["occupancyStatus"] = occupancy.rawValue
        }
        return try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: dictionary)
    }

    private func row(_ departure: ArrivalDeparture, canAlarm: Bool) -> some View {
        DepartureRowView(
            departure: departure,
            status: DepartureStatus(arrivalDeparture: departure),
            hasAlarm: false,
            canAlarm: canAlarm,
            onAlarmToggle: {},
            onTap: {}
        )
        .frame(width: Self.rowWidth)
        .environment(\.obaFormatters, formatters)
        .environment(\.dynamicTypeSize, .large)
    }

    /// The row's height when laid out at the sheet's content width.
    private func height(_ departure: ArrivalDeparture, canAlarm: Bool = true) -> CGFloat {
        let host = UIHostingController(rootView: row(departure, canAlarm: canAlarm))
        return host.sizeThatFits(in: CGSize(width: Self.rowWidth, height: .greatestFiniteMagnitude)).height
    }

    @Test func `The alarm bell does not make a row taller`() throws {
        let oneLine = try makeDeparture(headsign: "Downtown Seattle")
        #expect(height(oneLine, canAlarm: true) == height(oneLine, canAlarm: false))

        let twoLines = try makeDeparture(headsign: "South Lake Union Downtown Seattle")
        #expect(height(twoLines, canAlarm: true) == height(twoLines, canAlarm: false))
    }

    @Test func `A one-line row is as tall as its headsign and status line`() throws {
        let departure = try makeDeparture(headsign: "Downtown Seattle")
        // Headline (22) + stack spacing (3) + footnote (18) at the default text size.
        #expect(height(departure) <= 46, "A one-line departure row grew past its two lines of text.")
    }

    @Test func `A two-line headsign costs one more line and no more`() throws {
        let oneLine = try makeDeparture(headsign: "Downtown Seattle")
        let twoLines = try makeDeparture(headsign: "South Lake Union Downtown Seattle")
        let extra = height(twoLines) - height(oneLine)
        #expect(extra > 0, "The long headsign no longer wraps at the sheet's width; pick a longer one.")
        #expect(extra <= 24, "A second headsign line added more than a line of headline text.")
    }

    @Test func `Occupancy shares the status line when it fits`() throws {
        let plain = try makeDeparture(headsign: "Downtown Seattle")
        let withOccupancy = try makeDeparture(headsign: "Downtown Seattle", occupancy: .empty)
        // No bell: the status line has the width for "· Empty" beside it.
        #expect(height(withOccupancy, canAlarm: false) == height(plain, canAlarm: false))
    }

    @Test func `Occupancy takes its own line rather than truncating`() throws {
        // A struck-through scheduled time, the corrected time and the delay
        // leave no room beside them for the longest occupancy label.
        let plain = try makeDeparture(headsign: "Downtown Seattle", minutesLate: 12)
        let withOccupancy = try makeDeparture(headsign: "Downtown Seattle", minutesLate: 12, occupancy: .standingRoomOnly)
        #expect(height(withOccupancy) > height(plain), "Occupancy was squeezed onto a line with no room for it.")
    }

    @Test func `Compact mode tightens the row's list insets`() {
        #expect(StopTripSpacing.departureRowVertical(true) < StopTripSpacing.departureRowVertical(false))
        // The row is its own tap target: a one-line row plus its insets has to
        // clear the 44pt the HIG asks of a control, in either mode.
        #expect(43 + StopTripSpacing.departureRowVertical(true) * 2 >= 44)
    }
}
