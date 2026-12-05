//
//  StopArrivalAccessibilityClockTests.swift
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

/// `StopArrivalView` fills one `accessibilityTimeLabel` from two places — the
/// `arrivalDeparture` didSet and this content configuration — and at accessibility
/// text sizes that label is the only clock on screen. Both therefore have to carry
/// the timezone badge, which the configuration path did not until #1438.
///
/// Both zones are fixed here, the region's on `formatters` and the rider's on the
/// configuration. This suite is a plain struct, so it never runs `OBATestCase`'s
/// GMT pin, and `formattedClockTime` would otherwise default the device zone to
/// `.current` and decide the outcome from the machine the tests run on.
///
/// The schedule deviation VoiceOver reads beside that clock is checked here too.
@MainActor
@Suite(.serialized)
struct StopArrivalAccessibilityClockTests {

    private func makeFormatters(timeZone: TimeZone) -> Formatters {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        formatters.timeZone = timeZone
        return formatters
    }

    /// Carries `routeShortName` deliberately. `ArrivalDepartureItem.init` reads
    /// `routeAndHeadsign`, which falls through to `route.shortName` — an
    /// implicitly-unwrapped `Route` that only `loadReferences()` populates — when
    /// the denormalized name is absent. A fixture without it doesn't fail this
    /// test, it traps and takes the whole test runner with it.
    ///
    /// `deviationMinutes` moves the predicted time off the schedule; `predicted`
    /// false makes it a scheduled-only departure.
    private func makeArrivalDeparture(predicted: Bool = true, deviationMinutes: Int = 0) throws -> ArrivalDeparture {
        let epoch = 1_700_000_480
        let predictedTime = epoch + deviationMinutes * 60
        return try Fixtures.dictionaryToModel(
            type: ArrivalDeparture.self,
            dictionary: [
                "arrivalEnabled": true,
                "blockTripSequence": 1,
                "departureEnabled": true,
                "distanceFromStop": 100.0,
                "lastUpdateTime": epoch,
                "numberOfStopsAway": 1,
                "predicted": predicted,
                "predictedArrivalTime": predictedTime,
                "predictedDepartureTime": predictedTime,
                "routeId": "40_100479",
                "routeShortName": "1 Line",
                "scheduledArrivalTime": epoch,
                "scheduledDepartureTime": epoch,
                "serviceDate": epoch,
                "situationIds": [] as [String],
                "status": "default",
                "stopId": "stop_1",
                "stopSequence": 10,
                "totalStopsInTrip": 20,
                "tripHeadsign": "Lynnwood City Center",
                "tripId": "trip_north",
                "vehicleId": "vehicle_1"
            ]
        )
    }

    private func makeConfiguration(
        formatters: Formatters,
        deviceTimeZone: TimeZone,
        arrivalDeparture: ArrivalDeparture? = nil
    ) throws -> ArrivalDepartureContentConfiguration {
        let item = ArrivalDepartureItem(arrivalDeparture: try arrivalDeparture ?? makeArrivalDeparture())
        return ArrivalDepartureContentConfiguration(
            viewModel: item,
            formatters: formatters,
            deviceTimeZone: deviceTimeZone
        )
    }

    @Test func `Accessibility clock carries the badge when the region zone differs`() throws {
        let deviceTimeZone = try #require(TimeZone(identifier: "GMT"))
        let formatters = makeFormatters(timeZone: try #require(TimeZone(identifier: "America/Los_Angeles")))
        let config = try makeConfiguration(formatters: formatters, deviceTimeZone: deviceTimeZone)

        let label = try #require(config.accessibilityTimeLabelText)

        // The defect: `timeFormatter.string(from:)` renders a Pacific clock with
        // nothing saying so, and a GMT rider reads it as their own time.
        #expect(label != formatters.timeFormatter.string(from: config.viewModel.arrivalDepartureDate))
        #expect(label.contains("("))
        #expect(label == formatters.formattedClockTime(
            config.viewModel.arrivalDepartureDate,
            deviceTimeZone: deviceTimeZone
        ))
    }

    @Test func `Accessibility clock stays bare when the rider shares the region zone`() throws {
        let deviceTimeZone = try #require(TimeZone(identifier: "GMT"))
        let formatters = makeFormatters(timeZone: deviceTimeZone)
        let config = try makeConfiguration(formatters: formatters, deviceTimeZone: deviceTimeZone)

        let label = try #require(config.accessibilityTimeLabelText)

        // Same offset, so #332's badge would be noise — and this is the assertion
        // that stops the fix being "append a badge always".
        #expect(!label.contains("("))
        #expect(label == formatters.timeFormatter.string(from: config.viewModel.arrivalDepartureDate))
    }

    // MARK: - Schedule deviation

    /// The row hands the formatter its own copy of the departure's status,
    /// timing and deviation. VoiceOver must hear what the formatter says for the
    /// departure itself (FormattersTests pins that wording), and each case must
    /// read differently from the others.
    @Test func `Accessibility deviation reads early, on time, late and scheduled only like the departure`() throws {
        let timeZone = try #require(TimeZone(identifier: "GMT"))
        let formatters = makeFormatters(timeZone: timeZone)
        let cases: [(predicted: Bool, deviationMinutes: Int)] = [(true, -3), (true, 0), (true, 4), (false, 4)]

        var texts: [String] = []
        for (predicted, deviationMinutes) in cases {
            let departure = try makeArrivalDeparture(predicted: predicted, deviationMinutes: deviationMinutes)
            let config = try makeConfiguration(formatters: formatters, deviceTimeZone: timeZone, arrivalDeparture: departure)
            let text = try #require(config.accessibilityScheduleDeviationText)
            #expect(text == formatters.deviationLabel(for: departure))
            texts.append(text)
        }

        #expect(Set(texts).count == cases.count, "Each case must read differently: \(texts)")
        #expect(texts.last == Strings.scheduledNotRealTime)
    }

    // MARK: - Multiline headsign layout at accessibility sizes

    @Test func `routeHeadsignLabel wraps multiline text without clipping across AX1 to AX5`() throws {
        let longHeadsign = "550 Express - Bellevue Transit Center via Downtown Seattle Tunnel & Mercer Island Park and Ride"
        let departure = try Fixtures.dictionaryToModel(
            type: ArrivalDeparture.self,
            dictionary: [
                "arrivalEnabled": true,
                "blockTripSequence": 1,
                "departureEnabled": true,
                "distanceFromStop": 100.0,
                "lastUpdateTime": 1_700_000_480,
                "numberOfStopsAway": 1,
                "predicted": true,
                "predictedArrivalTime": 1_700_000_480,
                "predictedDepartureTime": 1_700_000_480,
                "routeId": "40_100235",
                "routeShortName": "550",
                "scheduledArrivalTime": 1_700_000_480,
                "scheduledDepartureTime": 1_700_000_480,
                "serviceDate": 1_700_000_480,
                "situationIds": [] as [String],
                "status": "default",
                "stopId": "stop_1",
                "stopSequence": 10,
                "totalStopsInTrip": 20,
                "tripHeadsign": longHeadsign,
                "tripId": "trip_long",
                "vehicleId": "vehicle_1"
            ]
        )

        let timeZone = try #require(TimeZone(identifier: "GMT"))
        let formatters = makeFormatters(timeZone: timeZone)
        let config = try makeConfiguration(formatters: formatters, deviceTimeZone: timeZone, arrivalDeparture: departure)

        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 800)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let view = StopArrivalView.autolayoutNew()
        window.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: window.leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: window.trailingAnchor, constant: -16),
            view.topAnchor.constraint(equalTo: window.topAnchor, constant: 16)
        ])

        view.configureView(for: config)
        view.traitOverrides.preferredContentSizeCategory = .large
        view.updateTraitsIfNeeded()
        window.layoutIfNeeded()

        #expect(view.routeHeadsignLabel.numberOfLines == 2)
        let standardHeight = view.bounds.height

        let accessibilitySizes: [UIContentSizeCategory] = [
            .accessibilityMedium,
            .accessibilityLarge,
            .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge,
            .accessibilityExtraExtraExtraLarge
        ]

        for category in accessibilitySizes {
            view.traitOverrides.preferredContentSizeCategory = category
            view.updateTraitsIfNeeded()
            window.layoutIfNeeded()

            #expect(view.routeHeadsignLabel.numberOfLines == 0, "\(category)")
            #expect(view.routeHeadsignLabel.lineBreakMode == .byWordWrapping, "\(category)")

            let labelWidth = view.routeHeadsignLabel.bounds.width
            #expect(labelWidth > 0, "\(category)")

            let fullText = try #require(view.routeHeadsignLabel.text)
            let font = try #require(view.routeHeadsignLabel.font)
            let fullBounds = (fullText as NSString).boundingRect(
                with: CGSize(width: labelWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font],
                context: nil
            )

            // Confirm the text genuinely spans 3+ lines and is not truncated or clipped.
            #expect(fullBounds.height > font.lineHeight * 2.5, "\(category)")
            #expect(view.routeHeadsignLabel.bounds.height + 1.0 >= ceil(fullBounds.height), "\(category)")

            let fitted = view.systemLayoutSizeFitting(
                CGSize(width: view.bounds.width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            #expect(abs(fitted.height - view.bounds.height) <= 1.0, "\(category)")
            #expect(view.bounds.height > standardHeight, "\(category)")
            #expect(view.bounds.height >= view.routeHeadsignLabel.bounds.height, "\(category)")
        }
    }
}
