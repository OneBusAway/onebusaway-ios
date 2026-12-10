//
//  DepartureRowViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class DepartureRowViewTests: OBATestCase {

    private var formatters: Formatters!

    override init() async throws {
        try await super.init()
        formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        formatters.timeFormatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
    }

    private func makeDeparture(
        tripID: String = "trip_1",
        minutesFromNow: Double = 8,
        isRealTime: Bool = true
    ) throws -> ArrivalDeparture {
        let scheduled = Date().addingTimeInterval(minutesFromNow * 60)
        let timestamp = Int(scheduled.timeIntervalSinceReferenceDate)
        return try Fixtures.arrivalDeparture(
            tripID: tripID,
            scheduledArrival: timestamp,
            predictedArrival: isRealTime ? timestamp : 0,
            scheduledDeparture: timestamp,
            predictedDeparture: isRealTime ? timestamp : 0,
            predicted: isRealTime
        )
    }

    private func hostRow(
        departure: ArrivalDeparture,
        status: DepartureStatus = DepartureStatus(isRealTime: true, scheduleStatus: .onTime, deviationMinutes: 0),
        hasAlarm: Bool = false,
        canAlarm: Bool = true,
        style: DepartureRowView.Style = .normal,
        isTransferHighlight: Bool = false,
        dynamicTypeSize: DynamicTypeSize = .large,
        contrast: ColorSchemeContrast = .standard,
        layoutDirection: LayoutDirection = .leftToRight,
        onAlarmToggle: @escaping () -> Void = {},
        onTap: @escaping () -> Void = {}
    ) -> UIHostingController<some View> {
        let view = DepartureRowView(
            departure: departure,
            status: status,
            hasAlarm: hasAlarm,
            canAlarm: canAlarm,
            onAlarmToggle: onAlarmToggle,
            style: style,
            isTransferHighlight: isTransferHighlight,
            onTap: onTap
        )
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, formatters)
        .environment(\.dynamicTypeSize, dynamicTypeSize)
        .environment(\.colorSchemeContrast, contrast)
        .environment(\.layoutDirection, layoutDirection)

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 140)
        host.view.layoutIfNeeded()
        return host
    }

    @Test(arguments: [
        DepartureRowView.Style.normal,
        DepartureRowView.Style.missed,
        DepartureRowView.Style.past,
    ])
    func `DepartureRowView renders across all temporal styles`(style: DepartureRowView.Style) throws {
        let departure = try makeDeparture()
        let host = hostRow(departure: departure, style: style)
        let fitted = host.sizeThatFits(in: CGSize(width: 390, height: 300))
        #expect(fitted.width > 0)
        #expect(fitted.height > 0)
    }

    @Test(arguments: [
        (true, ScheduleStatus.onTime, 0),
        (false, ScheduleStatus.unknown, 0),
        (true, ScheduleStatus.delayed, 5),
    ])
    func `DepartureRowView renders across all departure statuses`(
        isRealTime: Bool,
        scheduleStatus: ScheduleStatus,
        deviationMinutes: Int
    ) throws {
        let status = DepartureStatus(
            isRealTime: isRealTime,
            scheduleStatus: scheduleStatus,
            deviationMinutes: deviationMinutes
        )
        let departure = try makeDeparture(isRealTime: status.isRealTime)
        let host = hostRow(departure: departure, status: status)
        let fitted = host.sizeThatFits(in: CGSize(width: 390, height: 300))
        #expect(fitted.width > 0)
        #expect(fitted.height > 0)
    }

    @Test(arguments: [
        (false, false),
        (false, true),
        (true, false),
        (true, true),
    ])
    func `DepartureRowView renders across alarm affordance states`(hasAlarm: Bool, canAlarm: Bool) throws {
        let departure = try makeDeparture()
        let host = hostRow(departure: departure, hasAlarm: hasAlarm, canAlarm: canAlarm)
        let fitted = host.sizeThatFits(in: CGSize(width: 390, height: 300))
        #expect(fitted.width > 0)
        #expect(fitted.height > 0)
    }

    @Test func `DepartureRowView renders at accessibility Dynamic Type, increased contrast, and RTL`() throws {
        let departure = try makeDeparture()
        let host = hostRow(
            departure: departure,
            isTransferHighlight: true,
            dynamicTypeSize: .accessibility3,
            contrast: .increased,
            layoutDirection: .rightToLeft
        )
        let fitted = host.sizeThatFits(in: CGSize(width: 390, height: 600))
        #expect(fitted.width > 0)
        #expect(fitted.height > 0)
    }

    @Test func `DepartureRowView respects reducedColors and compactMode user defaults`() throws {
        userDefaults.set(true, forKey: UserDefaultsStore.stopUIReducedColorsKey)
        userDefaults.set(true, forKey: UserDefaultsStore.stopTripCompactModeKey)

        let departure = try makeDeparture()
        let host = hostRow(departure: departure)
        let fitted = host.sizeThatFits(in: CGSize(width: 390, height: 300))
        #expect(fitted.width > 0)
        #expect(fitted.height > 0)
    }
}
