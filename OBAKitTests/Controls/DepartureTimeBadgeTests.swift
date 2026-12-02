//
//  DepartureTimeBadgeTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite
struct DepartureTimeBadgeTests {

    private static func makeFormatters(themeColors: ThemeColors = ThemeColors()) -> Formatters {
        var calendar = Calendar(identifier: .gregorian)
        let locale = Locale(identifier: "en_US")
        calendar.locale = locale
        return Formatters(locale: locale, calendar: calendar, themeColors: themeColors)
    }

    // MARK: - Direct Configuration & UIView Behavior

    @Test func testConfigurationInitialization() {
        let expectedLabel = "Accessibility Label"
        let expectedText = "5m"
        let expectedColor = UIColor.blue.cgColor

        let config = DepartureTimeBadge.Configuration(
            accessibilityLabel: expectedLabel,
            displayText: expectedText,
            backgroundColor: expectedColor
        )

        #expect(config.accessibilityLabel == expectedLabel)
        #expect(config.displayText == expectedText)
        #expect(config.backgroundColor == expectedColor)
    }

    @Test func testBadgeInitialization() {
        let badge = DepartureTimeBadge(frame: .zero)

        #expect(badge.textColor == ThemeColors.shared.lightText)
        #expect(badge.textAlignment == .center)
        #expect(badge.adjustsFontSizeToFitWidth == true)
        #expect(badge.layer.masksToBounds == true)
        #expect(badge.layer.cornerRadius == 8)
    }

    @Test func testIntrinsicContentSize() {
        let badge = DepartureTimeBadge(frame: .zero)
        badge.text = "NOW"
        badge.font = UIFont.systemFont(ofSize: 15)

        badge.contentMargin = .zero
        let sizeWithoutMargins = badge.intrinsicContentSize

        let margins = UIEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
        badge.contentMargin = margins
        let sizeWithMargins = badge.intrinsicContentSize

        #expect(sizeWithMargins.width == sizeWithoutMargins.width + margins.left + margins.right)
        #expect(sizeWithMargins.height == sizeWithoutMargins.height + margins.top + margins.bottom)
    }

    @Test func testPrepareForReuse() {
        let badge = DepartureTimeBadge(frame: .zero)
        badge.accessibilityLabel = "Departing soon"
        badge.text = "10m"
        badge.layer.backgroundColor = UIColor.red.cgColor

        badge.prepareForReuse()

        #expect(badge.accessibilityLabel == nil)
        #expect(badge.text == nil)
        #expect(badge.layer.backgroundColor == nil)
    }

    @Test func testConfigureWithNilClearsProperties() {
        let badge = DepartureTimeBadge(frame: .zero)
        let config = DepartureTimeBadge.Configuration(
            accessibilityLabel: "Departing soon",
            displayText: "10m",
            backgroundColor: UIColor.red.cgColor
        )
        badge.configure(config)
        #expect(badge.text == "10m")

        badge.configure(nil)
        #expect(badge.accessibilityLabel == nil)
        #expect(badge.text == nil)
        #expect(badge.layer.backgroundColor == nil)
    }

    @Test func testConfigurationEquality() {
        let config1 = DepartureTimeBadge.Configuration(
            accessibilityLabel: "Departing",
            displayText: "5m",
            backgroundColor: UIColor.green.cgColor
        )
        let config2 = DepartureTimeBadge.Configuration(
            accessibilityLabel: "Departing",
            displayText: "5m",
            backgroundColor: UIColor.green.cgColor
        )
        let configDiff = DepartureTimeBadge.Configuration(
            accessibilityLabel: "Arriving",
            displayText: "5m",
            backgroundColor: UIColor.green.cgColor
        )

        #expect(config1 == config2)
        #expect(config1 != configDiff)
    }

    // MARK: - Parameterized Status x Temporal x Schedule Matrix

    private nonisolated struct TemporalSpec {
        let state: TemporalState
        let minutes: Int
        let displayText: String
    }

    nonisolated struct BadgeStatusMatrixCase: @unchecked Sendable, CustomTestStringConvertible {
        let arrivalDepartureMinutes: Int
        let arrivalDepartureStatus: ArrivalDepartureStatus
        let temporalState: TemporalState
        let scheduleStatus: ScheduleStatus
        let scheduleDeviation: Int
        let expectedDisplayText: String
        let expectedAccessibilityLabel: String

        var testDescription: String {
            "\(statusName(arrivalDepartureStatus))/\(temporalName(temporalState))/\(scheduleName(scheduleStatus)) (\(arrivalDepartureMinutes)m, dev \(scheduleDeviation))"
        }

        func expectedBackgroundColor(in themeColors: ThemeColors) -> CGColor {
            switch scheduleStatus {
            case .unknown: return themeColors.departureUnknownBackground.cgColor
            case .early: return themeColors.departureEarlyBackground.cgColor
            case .onTime: return themeColors.departureOnTimeBackground.cgColor
            case .delayed: return themeColors.departureLateBackground.cgColor
            }
        }

        private func statusName(_ status: ArrivalDepartureStatus) -> String {
            switch status {
            case .arriving: return "arriving"
            case .departing: return "departing"
            }
        }

        private func temporalName(_ state: TemporalState) -> String {
            switch state {
            case .past: return "past"
            case .present: return "present"
            case .future: return "future"
            }
        }

        private func scheduleName(_ status: ScheduleStatus) -> String {
            switch status {
            case .unknown: return "scheduled"
            case .early: return "early"
            case .onTime: return "onTime"
            case .delayed: return "delayed"
            }
        }

        static let allCases: [BadgeStatusMatrixCase] = {
            let temporalSpecs: [TemporalSpec] = [
                TemporalSpec(state: .past, minutes: -4, displayText: "-4m"),
                TemporalSpec(state: .present, minutes: 0, displayText: "NOW"),
                TemporalSpec(state: .future, minutes: 5, displayText: "5m")
            ]
            let scheduleSpecs: [(ScheduleStatus, Int)] = [
                (.unknown, 0),
                (.onTime, 0),
                (.early, -3),
                (.delayed, 4)
            ]

            return [ArrivalDepartureStatus.arriving, .departing].flatMap { arrivalStatus in
                temporalSpecs.flatMap { spec in
                    let temporalState = spec.state
                    let minutes = spec.minutes
                    let expectedDisplay = spec.displayText
                    return scheduleSpecs.map { scheduleStatus, deviation in
                        let explanation: String = switch (temporalState, arrivalStatus) {
                        case (.past, .arriving): "Arrived 4 min ago"
                        case (.past, .departing): "Departed 4 min ago"
                        case (.present, .arriving): "Arriving now"
                        case (.present, .departing): "Departing now"
                        case (.future, .arriving): "Arrives in 5 min"
                        case (.future, .departing): "Departs in 5 min"
                        }

                        let deviationPhrase: String
                        switch scheduleStatus {
                        case .unknown:
                            deviationPhrase = Strings.scheduledNotRealTime
                        case .onTime:
                            switch (temporalState, arrivalStatus) {
                            case (.past, .arriving): deviationPhrase = "arrived on time"
                            case (.past, .departing): deviationPhrase = "departed on time"
                            case (_, .arriving): deviationPhrase = "arrives on time"
                            case (_, .departing): deviationPhrase = "departs on time"
                            }
                        case .early:
                            switch (temporalState, arrivalStatus) {
                            case (.past, .arriving): deviationPhrase = "arrived 3 min early"
                            case (.past, .departing): deviationPhrase = "departed 3 min early"
                            case (_, .arriving): deviationPhrase = "arrives 3 min early"
                            case (_, .departing): deviationPhrase = "departs 3 min early"
                            }
                        case .delayed:
                            switch (temporalState, arrivalStatus) {
                            case (.past, .arriving): deviationPhrase = "arrived 4 min late"
                            case (.past, .departing): deviationPhrase = "departed 4 min late"
                            case (_, .arriving): deviationPhrase = "arrives 4 min late"
                            case (_, .departing): deviationPhrase = "departs 4 min late"
                            }
                        }

                        return BadgeStatusMatrixCase(
                            arrivalDepartureMinutes: minutes,
                            arrivalDepartureStatus: arrivalStatus,
                            temporalState: temporalState,
                            scheduleStatus: scheduleStatus,
                            scheduleDeviation: deviation,
                            expectedDisplayText: expectedDisplay,
                            expectedAccessibilityLabel: "\(explanation), \(deviationPhrase)"
                        )
                    }
                }
            }
        }()
    }

    /// Covers every combination of arriving/departing, past/present/future, and scheduled vs estimated schedule statuses,
    /// including applying the configuration to a `DepartureTimeBadge` instance.
    @Test(arguments: BadgeStatusMatrixCase.allCases)
    func `Configuration and badge apply status, temporal state, and schedule adherence`(testCase: BadgeStatusMatrixCase) {
        let themeColors = ThemeColors()
        let formatters = Self.makeFormatters(themeColors: themeColors)
        let expectedColor = testCase.expectedBackgroundColor(in: themeColors)

        let config = DepartureTimeBadge.Configuration(
            arrivalDepartureMinutes: testCase.arrivalDepartureMinutes,
            arrivalDepartureStatus: testCase.arrivalDepartureStatus,
            temporalState: testCase.temporalState,
            scheduleStatus: testCase.scheduleStatus,
            scheduleDeviation: testCase.scheduleDeviation,
            formatters: formatters
        )

        #expect(config.displayText == testCase.expectedDisplayText)
        #expect(config.accessibilityLabel == testCase.expectedAccessibilityLabel)
        #expect(config.backgroundColor == expectedColor)

        let badge = DepartureTimeBadge(frame: .zero)
        badge.configure(config)

        #expect(badge.text == testCase.expectedDisplayText)
        #expect(badge.accessibilityLabel == testCase.expectedAccessibilityLabel)
        #expect(badge.layer.backgroundColor == expectedColor)
    }

    // MARK: - Parameterized Extreme Delay / Early Deltas

    nonisolated struct ExtremeDeltaBadgeCase: @unchecked Sendable, CustomTestStringConvertible {
        let label: String
        let arrivalDepartureMinutes: Int
        let arrivalDepartureStatus: ArrivalDepartureStatus
        let temporalState: TemporalState
        let scheduleStatus: ScheduleStatus
        let scheduleDeviation: Int
        let expectedDisplayText: String
        let expectedAccessibilityLabel: String

        var testDescription: String { label }

        static let allCases: [ExtremeDeltaBadgeCase] = [
            ExtremeDeltaBadgeCase(
                label: "arriving past -60m extreme early (-60m)",
                arrivalDepartureMinutes: -60,
                arrivalDepartureStatus: .arriving,
                temporalState: .past,
                scheduleStatus: .early,
                scheduleDeviation: -60,
                expectedDisplayText: "-60m",
                expectedAccessibilityLabel: "Arrived 60 min ago, arrived 60 min early"
            ),
            ExtremeDeltaBadgeCase(
                label: "departing past -10m delayed (+10m)",
                arrivalDepartureMinutes: -10,
                arrivalDepartureStatus: .departing,
                temporalState: .past,
                scheduleStatus: .delayed,
                scheduleDeviation: 10,
                expectedDisplayText: "-10m",
                expectedAccessibilityLabel: "Departed 10 min ago, departed 10 min late"
            ),
            ExtremeDeltaBadgeCase(
                label: "arriving past -1m early (-1m)",
                arrivalDepartureMinutes: -1,
                arrivalDepartureStatus: .arriving,
                temporalState: .past,
                scheduleStatus: .early,
                scheduleDeviation: -1,
                expectedDisplayText: "-1m",
                expectedAccessibilityLabel: "Arrived 1 min ago, arrived 1 min early"
            ),
            ExtremeDeltaBadgeCase(
                label: "arriving present 0m onTime (0m)",
                arrivalDepartureMinutes: 0,
                arrivalDepartureStatus: .arriving,
                temporalState: .present,
                scheduleStatus: .onTime,
                scheduleDeviation: 0,
                expectedDisplayText: "NOW",
                expectedAccessibilityLabel: "Arriving now, arrives on time"
            ),
            ExtremeDeltaBadgeCase(
                label: "departing future +1m delayed (+1m)",
                arrivalDepartureMinutes: 1,
                arrivalDepartureStatus: .departing,
                temporalState: .future,
                scheduleStatus: .delayed,
                scheduleDeviation: 1,
                expectedDisplayText: "1m",
                expectedAccessibilityLabel: "Departs in 1 min, departs 1 min late"
            ),
            ExtremeDeltaBadgeCase(
                label: "arriving future +15m delayed (+15m)",
                arrivalDepartureMinutes: 15,
                arrivalDepartureStatus: .arriving,
                temporalState: .future,
                scheduleStatus: .delayed,
                scheduleDeviation: 15,
                expectedDisplayText: "15m",
                expectedAccessibilityLabel: "Arrives in 15 min, arrives 15 min late"
            ),
            ExtremeDeltaBadgeCase(
                label: "departing future +60m extreme delayed (+60m)",
                arrivalDepartureMinutes: 60,
                arrivalDepartureStatus: .departing,
                temporalState: .future,
                scheduleStatus: .delayed,
                scheduleDeviation: 60,
                expectedDisplayText: "60m",
                expectedAccessibilityLabel: "Departs in 60 min, departs 60 min late"
            ),
            ExtremeDeltaBadgeCase(
                label: "arriving future +120m extreme delayed (+120m)",
                arrivalDepartureMinutes: 120,
                arrivalDepartureStatus: .arriving,
                temporalState: .future,
                scheduleStatus: .delayed,
                scheduleDeviation: 120,
                expectedDisplayText: "120m",
                expectedAccessibilityLabel: "Arrives in 120 min, arrives 120 min late"
            ),
            ExtremeDeltaBadgeCase(
                label: "departing future +120m scheduled",
                arrivalDepartureMinutes: 120,
                arrivalDepartureStatus: .departing,
                temporalState: .future,
                scheduleStatus: .unknown,
                scheduleDeviation: 0,
                expectedDisplayText: "120m",
                expectedAccessibilityLabel: "Departs in 120 min, \(Strings.scheduledNotRealTime)"
            ),
            ExtremeDeltaBadgeCase(
                label: "departing past -60m scheduled",
                arrivalDepartureMinutes: -60,
                arrivalDepartureStatus: .departing,
                temporalState: .past,
                scheduleStatus: .unknown,
                scheduleDeviation: 0,
                expectedDisplayText: "-60m",
                expectedAccessibilityLabel: "Departed 60 min ago, \(Strings.scheduledNotRealTime)"
            )
        ]
    }

    @Test(arguments: ExtremeDeltaBadgeCase.allCases)
    func `Configuration handles extreme countdowns and schedule deviations`(testCase: ExtremeDeltaBadgeCase) {
        let themeColors = ThemeColors()
        let formatters = Self.makeFormatters(themeColors: themeColors)

        let config = DepartureTimeBadge.Configuration(
            arrivalDepartureMinutes: testCase.arrivalDepartureMinutes,
            arrivalDepartureStatus: testCase.arrivalDepartureStatus,
            temporalState: testCase.temporalState,
            scheduleStatus: testCase.scheduleStatus,
            scheduleDeviation: testCase.scheduleDeviation,
            formatters: formatters
        )

        #expect(config.displayText == testCase.expectedDisplayText)
        #expect(config.accessibilityLabel == testCase.expectedAccessibilityLabel)
        #expect(config.backgroundColor == formatters.backgroundColorForScheduleStatus(testCase.scheduleStatus).cgColor)
    }

    // MARK: - Parameterized ArrivalDeparture Model-Backed Badge Matrix

    nonisolated struct ModelBackedBadgeCase: Sendable, CustomTestStringConvertible {
        let label: String
        let predicted: Bool
        let status: String
        let stopSequence: Int
        let offsetSecondsFromNow: TimeInterval
        let deviationSeconds: TimeInterval
        let expectedDisplayText: String
        let expectedScheduleStatus: ScheduleStatus
        let expectedAccessibilityLabel: String

        var testDescription: String { label }

        static let allCases: [ModelBackedBadgeCase] = [
            ModelBackedBadgeCase(
                label: "model scheduled arriving future 5m",
                predicted: false,
                status: "SCHEDULED",
                stopSequence: 5,
                offsetSecondsFromNow: 5 * 60 + 30,
                deviationSeconds: 0,
                expectedDisplayText: "5m",
                expectedScheduleStatus: .unknown,
                expectedAccessibilityLabel: "Arrives in 5 min, \(Strings.scheduledNotRealTime)"
            ),
            ModelBackedBadgeCase(
                label: "model scheduled departing past -5m",
                predicted: false,
                status: "SCHEDULED",
                stopSequence: 0,
                offsetSecondsFromNow: -5 * 60 + 30,
                deviationSeconds: 0,
                expectedDisplayText: "-5m",
                expectedScheduleStatus: .unknown,
                expectedAccessibilityLabel: "Departed 5 min ago, \(Strings.scheduledNotRealTime)"
            ),
            ModelBackedBadgeCase(
                label: "model predicted onTime arriving now",
                predicted: true,
                status: "default",
                stopSequence: 3,
                offsetSecondsFromNow: 30,
                deviationSeconds: 0,
                expectedDisplayText: "NOW",
                expectedScheduleStatus: .onTime,
                expectedAccessibilityLabel: "Arriving now, arrives on time"
            ),
            ModelBackedBadgeCase(
                label: "model predicted early (-10m) departing future 15m",
                predicted: true,
                status: "default",
                stopSequence: 0,
                offsetSecondsFromNow: 15 * 60 + 30,
                deviationSeconds: -10 * 60,
                expectedDisplayText: "15m",
                expectedScheduleStatus: .early,
                expectedAccessibilityLabel: "Departs in 15 min, departs 10 min early"
            ),
            ModelBackedBadgeCase(
                label: "model predicted delayed (+15m) arriving future 15m",
                predicted: true,
                status: "default",
                stopSequence: 5,
                offsetSecondsFromNow: 15 * 60 + 30,
                deviationSeconds: 15 * 60,
                expectedDisplayText: "15m",
                expectedScheduleStatus: .delayed,
                expectedAccessibilityLabel: "Arrives in 15 min, arrives 15 min late"
            ),
            ModelBackedBadgeCase(
                label: "model predicted extreme delayed (+120m) departing future 120m",
                predicted: true,
                status: "default",
                stopSequence: 0,
                offsetSecondsFromNow: 120 * 60 + 30,
                deviationSeconds: 120 * 60,
                expectedDisplayText: "120m",
                expectedScheduleStatus: .delayed,
                expectedAccessibilityLabel: "Departs in 120 min, departs 120 min late"
            ),
            ModelBackedBadgeCase(
                label: "model predicted extreme early (-60m) arriving past -5m",
                predicted: true,
                status: "default",
                stopSequence: 2,
                offsetSecondsFromNow: -5 * 60 + 30,
                deviationSeconds: -60 * 60,
                expectedDisplayText: "-5m",
                expectedScheduleStatus: .early,
                expectedAccessibilityLabel: "Arrived 5 min ago, arrived 60 min early"
            ),
            ModelBackedBadgeCase(
                label: "model CANCELED unpredicted arriving future 5m falls back to scheduled status",
                predicted: false,
                status: "CANCELED",
                stopSequence: 5,
                offsetSecondsFromNow: 5 * 60 + 30,
                deviationSeconds: 0,
                expectedDisplayText: "5m",
                expectedScheduleStatus: .unknown,
                expectedAccessibilityLabel: "Arrives in 5 min, \(Strings.scheduledNotRealTime)"
            ),
            ModelBackedBadgeCase(
                label: "model canceled unpredicted departing present NOW falls back to scheduled status",
                predicted: false,
                status: "canceled",
                stopSequence: 0,
                offsetSecondsFromNow: 30,
                deviationSeconds: 0,
                expectedDisplayText: "NOW",
                expectedScheduleStatus: .unknown,
                expectedAccessibilityLabel: "Departing now, \(Strings.scheduledNotRealTime)"
            ),
            ModelBackedBadgeCase(
                label: "model CANCELED with predicted=true still derives scheduleStatus from predicted flag",
                predicted: true,
                status: "CANCELED",
                stopSequence: 5,
                offsetSecondsFromNow: 5 * 60 + 30,
                deviationSeconds: 5 * 60,
                expectedDisplayText: "5m",
                expectedScheduleStatus: .delayed,
                expectedAccessibilityLabel: "Arrives in 5 min, arrives 5 min late"
            )
        ]
    }

    @Test(arguments: ModelBackedBadgeCase.allCases)
    func `Badge configures from ArrivalDeparture models across scheduled, estimated, and canceled states`(testCase: ModelBackedBadgeCase) {
        let themeColors = ThemeColors()
        let formatters = Self.makeFormatters(themeColors: themeColors)

        let referenceDate = Date()
        let effectiveDate = referenceDate.addingTimeInterval(testCase.offsetSecondsFromNow)
        let scheduledDate = effectiveDate.addingTimeInterval(-testCase.deviationSeconds)
        let predictedDate: Date? = testCase.predicted ? effectiveDate : nil

        let arrivalDeparture = ArrivalDeparture(
            arrivalEnabled: testCase.status.uppercased() != "CANCELED",
            departureEnabled: testCase.status.uppercased() != "CANCELED",
            predicted: testCase.predicted,
            predictedArrival: predictedDate,
            predictedDeparture: predictedDate,
            routeID: "route_1",
            scheduledArrival: scheduledDate,
            scheduledDeparture: scheduledDate,
            serviceDate: scheduledDate,
            status: testCase.status,
            stopID: "stop_1",
            stopSequence: testCase.stopSequence,
            tripID: "trip_1"
        )

        #expect(arrivalDeparture.scheduleStatus == testCase.expectedScheduleStatus)

        let expectedMinutes = arrivalDeparture.arrivalDepartureMinutes(from: referenceDate)
        let expectedTemporalState = arrivalDeparture.temporalState(at: referenceDate)
        let config = DepartureTimeBadge.Configuration(
            arrivalDepartureMinutes: expectedMinutes,
            arrivalDepartureStatus: arrivalDeparture.arrivalDepartureStatus,
            temporalState: expectedTemporalState,
            scheduleStatus: arrivalDeparture.scheduleStatus,
            scheduleDeviation: arrivalDeparture.deviationFromScheduleInMinutes,
            formatters: formatters
        )
        let expectedColor = formatters.backgroundColorForScheduleStatus(testCase.expectedScheduleStatus).cgColor

        #expect(config.displayText == testCase.expectedDisplayText)
        #expect(config.accessibilityLabel == testCase.expectedAccessibilityLabel)
        #expect(config.backgroundColor == expectedColor)

        let badge = DepartureTimeBadge(frame: .zero)
        badge.configure(config)

        #expect(badge.text == testCase.expectedDisplayText)
        #expect(badge.accessibilityLabel == testCase.expectedAccessibilityLabel)
        #expect(badge.layer.backgroundColor == expectedColor)
    }
}
