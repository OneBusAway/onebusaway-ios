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

    /// Compact mode is read from `@AppStorage`; an empty private suite keeps a
    /// stray value in the host's standard defaults out of the measurements.
    private let defaults = UserDefaults(suiteName: "DepartureRowLayoutTests-\(UUID().uuidString)")!

    private func row(
        _ departure: ArrivalDeparture,
        canAlarm: Bool,
        clampsHeadsign: Bool,
        width: CGFloat,
        dynamicTypeSize: DynamicTypeSize,
        style: DepartureRowView.Style = .normal,
        isCondensed: Bool = false
    ) -> some View {
        DepartureRowView(
            departure: departure,
            status: DepartureStatus(arrivalDeparture: departure),
            hasAlarm: false,
            canAlarm: canAlarm,
            onAlarmToggle: {},
            style: style,
            clampsHeadsign: clampsHeadsign,
            isCondensed: isCondensed,
            missedTravel: style == .missed ? .init(pill: .walk, minutes: 12) : nil,
            onTap: {}
        )
        .frame(width: width)
        .defaultAppStorage(defaults)
        .environment(\.obaFormatters, formatters)
        .environment(\.dynamicTypeSize, dynamicTypeSize)
    }

    /// The row's height when laid out at the sheet's content width.
    private func height(
        _ departure: ArrivalDeparture,
        canAlarm: Bool = true,
        clampsHeadsign: Bool = true,
        width: CGFloat = rowWidth,
        dynamicTypeSize: DynamicTypeSize = .large,
        style: DepartureRowView.Style = .normal,
        isCondensed: Bool = false
    ) -> CGFloat {
        let host = UIHostingController(rootView: row(
            departure,
            canAlarm: canAlarm,
            clampsHeadsign: clampsHeadsign,
            width: width,
            dynamicTypeSize: dynamicTypeSize,
            style: style,
            isCondensed: isCondensed
        ))
        return host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    /// The bell adds no height of its own. It does take width from the
    /// headsign's line, so a headsign within a bell's width of wrapping wraps
    /// a line sooner with it; these two are clear of that band.
    @Test func `The alarm bell adds no height of its own`() throws {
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

    /// Two lines at an accessibility size hold a word or two, so every long
    /// destination would end the same way: the clamp gives way there, and
    /// holds below them.
    @Test func `The headsign clamp holds below the accessibility sizes and gives way at them`() throws {
        let departure = try makeDeparture(headsign: "Lynnwood City Center Station via Northgate, Shoreline South and Mountlake Terrace")

        let clamped = height(departure)
        let unclamped = height(departure, clampsHeadsign: false)
        #expect(clamped < unclamped, "The headsign fits in two lines at the default size; pick a longer one.")

        let clampedAX = height(departure, dynamicTypeSize: .accessibility3)
        let unclampedAX = height(departure, clampsHeadsign: false, dynamicTypeSize: .accessibility3)
        #expect(clampedAX == unclampedAX, "The headsign was cut to two lines at an accessibility size.")
    }

    @Test func `Occupancy shares the status line when it fits`() throws {
        let plain = try makeDeparture(headsign: "Downtown Seattle")
        let withOccupancy = try makeDeparture(headsign: "Downtown Seattle", occupancy: .empty)
        // A wide row, so the result doesn't turn on how wide the clock text
        // is at the hour the test happens to run.
        #expect(height(withOccupancy, canAlarm: false, width: 500) == height(plain, canAlarm: false, width: 500))
    }

    @Test func `Occupancy takes its own line rather than truncating`() throws {
        // A struck-through scheduled time, the corrected time and the delay
        // leave no room beside them for the longest occupancy label.
        let plain = try makeDeparture(headsign: "Downtown Seattle", minutesLate: 12)
        let withOccupancy = try makeDeparture(headsign: "Downtown Seattle", minutesLate: 12, occupancy: .standingRoomOnly)
        #expect(height(withOccupancy, width: 320) > height(plain, width: 320), "Occupancy was squeezed onto a line with no room for it.")
    }

    // MARK: - Condensed rows (the map's stop sheet)

    /// The row that took three lines: a corrected time, a delay and occupancy.
    @Test func `A condensed late row with occupancy takes two lines`() throws {
        let departure = try makeDeparture(headsign: "Downtown Seattle", minutesLate: 5, occupancy: .empty)
        #expect(height(departure, isCondensed: true) <= 46)
        #expect(height(departure) > height(departure, isCondensed: true))
    }

    @Test func `The walk time on a condensed missed row adds no height`() throws {
        let departure = try makeDeparture(headsign: "Downtown Seattle", minutesLate: 5, occupancy: .empty)
        #expect(height(departure, style: .missed, isCondensed: true) == height(departure, isCondensed: true))
    }

    /// At the accessibility sizes the walk time is a line of its own, so it is
    /// drawn there rather than dropped.
    @Test func `A condensed missed row still says why at accessibility sizes`() throws {
        let departure = try makeDeparture(headsign: "Downtown Seattle")
        for size in [DynamicTypeSize.accessibility1, .accessibility5] {
            #expect(height(departure, dynamicTypeSize: size, style: .missed, isCondensed: true)
                > height(departure, dynamicTypeSize: size, isCondensed: true))
        }
    }

    /// A 375pt phone at the largest size: badge, bell and countdown don't fit on
    /// one line, and the countdown was cut to dots. The bell takes its own line.
    @Test func `The countdown keeps its room on a narrow phone at the largest size`() throws {
        let departure = try makeDeparture(headsign: "A")
        #expect(height(departure, width: 300, dynamicTypeSize: .accessibility5, isCondensed: true)
            > height(departure, width: 700, dynamicTypeSize: .accessibility5, isCondensed: true) + 44)
    }

    /// Occupancy's longest label has to wrap to its own line, never truncate.
    @Test func `A condensed row grows rather than truncating`() throws {
        let plain = try makeDeparture(headsign: "Downtown Seattle", minutesLate: 12)
        let crowded = try makeDeparture(headsign: "Downtown Seattle", minutesLate: 12, occupancy: .standingRoomOnly)
        #expect(height(crowded, width: 288, dynamicTypeSize: .xxxLarge, isCondensed: true)
            > height(plain, width: 288, dynamicTypeSize: .xxxLarge, isCondensed: true))
    }

    /// #447: at a terminal the countdown is to when the vehicle leaves, and the
    /// caption is the only thing on the row that says so.
    @Test func `A condensed row keeps the Departs caption and drops Arrives`() {
        #expect(DepartureRowView.showsCaption(isCondensed: true, style: .normal, status: .departing))
        #expect(!DepartureRowView.showsCaption(isCondensed: true, style: .normal, status: .arriving))
        #expect(DepartureRowView.showsCaption(isCondensed: true, style: .past, status: .arriving))
        #expect(DepartureRowView.showsCaption(isCondensed: false, style: .normal, status: .arriving))
    }

    @Test func `Compact mode tightens the row's list insets`() {
        #expect(StopTripSpacing.departureRowVertical(true) < StopTripSpacing.departureRowVertical(false))
    }
}
