//
//  OccupancyStatusViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
import UIKit
import OBAKitCore
@testable import OBAKit

/// The occupancy row in the UIKit arrival rows (`StopArrivalView`), shown on the Report
/// Problem screen. `OccupancyBadgeTests` covers the SwiftUI badge the stop page uses.
@Suite(.serialized)
struct OccupancyStatusViewTests {

    // MARK: - Helpers

    private static let personImage = UIImage(systemName: "person.fill")
    private static let noPassengersImage = UIImage(systemName: "person.crop.circle.fill.badge.xmark")

    private func configured(_ status: ArrivalDeparture.OccupancyStatus, realtime: Bool = true) -> OccupancyStatusView {
        let view = OccupancyStatusView()
        view.configure(occupancyStatus: status, realtimeData: realtime)
        return view
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// Whether `view` and every ancestor up to `root` are shown.
    private func isShown(_ view: UIView, in root: UIView) -> Bool {
        var current: UIView? = view
        while let v = current, v !== root {
            if v.isHidden { return false }
            current = v.superview
        }
        return true
    }

    private func shownImageViews(in view: OccupancyStatusView, showing image: UIImage?) -> [UIImageView] {
        descendants(of: view)
            .compactMap { $0 as? UIImageView }
            .filter { $0.image == image && isShown($0, in: view) }
    }

    private func personCount(_ view: OccupancyStatusView) -> Int {
        shownImageViews(in: view, showing: Self.personImage).count
    }

    private func showsNoPassengersBadge(_ view: OccupancyStatusView) -> Bool {
        !shownImageViews(in: view, showing: Self.noPassengersImage).isEmpty
    }

    private func descriptionText(_ view: OccupancyStatusView) -> String? {
        descendants(of: view).compactMap { $0 as? UILabel }.first?.text
    }

    // MARK: - Status buckets

    @Test func `A fuller vehicle shows more people`() {
        let expected: [(ArrivalDeparture.OccupancyStatus, Int)] = [
            (.empty, 1),
            (.manySeatsAvailable, 1),
            (.fewSeatsAvailable, 2),
            (.standingRoomOnly, 2),
            (.crushedStandingRoomOnly, 3),
            (.full, 3)
        ]

        for (status, people) in expected {
            let view = configured(status)
            #expect(personCount(view) == people, "\(status)")
            #expect(!showsNoPassengersBadge(view), "\(status)")
            #expect(!view.isHidden, "\(status)")
        }
    }

    @Test func `A vehicle not taking passengers shows the no-passengers badge and no people`() {
        for status in [ArrivalDeparture.OccupancyStatus.notAcceptingPassengers, .notBoardable] {
            let view = configured(status)
            #expect(showsNoPassengersBadge(view), "\(status)")
            #expect(personCount(view) == 0, "\(status)")
        }
    }

    @Test func `An unknown occupancy hides the whole row`() {
        #expect(configured(.unknown).isHidden)
        #expect(configured(.noDataAvailable).isHidden)
    }

    // MARK: - Historical data

    @Test func `Historical occupancy is labelled as historical and drawn dimmer than real-time`() throws {
        let realtime = configured(.standingRoomOnly, realtime: true)
        let historical = configured(.standingRoomOnly, realtime: false)

        let realtimeText = try #require(descriptionText(realtime))
        let historicalText = try #require(descriptionText(historical))
        #expect(historicalText != realtimeText)
        #expect(historicalText.contains(realtimeText))

        #expect(realtime.tintColor == .label)
        #expect(historical.tintColor == .secondaryLabel)

        // The people shown don't depend on where the data came from.
        #expect(personCount(historical) == personCount(realtime))
    }

    // MARK: - Reuse

    @Test func `A reused row shows only the people for its new status`() {
        let view = configured(.full)
        #expect(personCount(view) == 3)

        view.prepareForReuse()
        view.configure(occupancyStatus: .manySeatsAvailable, realtimeData: true)

        #expect(personCount(view) == 1)
    }

    @Test func `A reused row drops the no-passengers badge and comes back from hidden`() {
        let notTaking = configured(.notAcceptingPassengers)
        notTaking.prepareForReuse()
        notTaking.configure(occupancyStatus: .fewSeatsAvailable, realtimeData: true)

        #expect(!showsNoPassengersBadge(notTaking))
        #expect(personCount(notTaking) == 2)

        let unknown = configured(.unknown)
        #expect(unknown.isHidden)
        unknown.prepareForReuse()
        unknown.configure(occupancyStatus: .empty, realtimeData: true)

        #expect(!unknown.isHidden)
        #expect(personCount(unknown) == 1)
    }

    // MARK: - VoiceOver Accessibility

    @Test func `Combines person glyphs and status label into a single accessibility element`() throws {
        let view = configured(.manySeatsAvailable, realtime: true)

        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityLabel == "Occupancy: Many seats available, real-time")
        #expect(view.accessibilityTraits.contains(.staticText))

        let children = descendants(of: view)
        #expect(children.allSatisfy { !$0.isAccessibilityElement })
        let outerStack = try #require(view.subviews.first)
        #expect(outerStack.accessibilityElementsHidden)
    }

    @Test func `Composite accessibility label reflects real-time vs historical occupancy`() {
        let cases: [(ArrivalDeparture.OccupancyStatus, String)] = [
            (.empty, "Empty"),
            (.manySeatsAvailable, "Many seats available"),
            (.fewSeatsAvailable, "Few seats available"),
            (.standingRoomOnly, "Standing room only"),
            (.crushedStandingRoomOnly, "Crushed standing room only"),
            (.full, "Full"),
            (.notAcceptingPassengers, "Not accepting passengers"),
            (.notBoardable, "Not accepting passengers")
        ]

        for (status, expectedDescription) in cases {
            let realtimeView = configured(status, realtime: true)
            #expect(realtimeView.accessibilityLabel == "Occupancy: \(expectedDescription), real-time")

            let historicalView = configured(status, realtime: false)
            #expect(historicalView.accessibilityLabel == "Occupancy: \(expectedDescription), historical")
        }
    }

    @Test func `Unknown status and prepareForReuse clear accessibility element state`() {
        let unknown = configured(.unknown)
        #expect(!unknown.isAccessibilityElement)
        #expect(unknown.accessibilityLabel == nil)

        let view = configured(.full, realtime: true)
        #expect(view.isAccessibilityElement)
        #expect(view.accessibilityLabel != nil)

        view.prepareForReuse()
        #expect(!view.isAccessibilityElement)
        #expect(view.accessibilityLabel == nil)
    }

    @Test func `StopArrivalView exposes occupancy composite label in its accessibility value`() throws {
        let epoch = 1_700_000_480
        let departure = try Fixtures.dictionaryToModel(
            type: ArrivalDeparture.self,
            dictionary: [
                "arrivalEnabled": true,
                "blockTripSequence": 1,
                "departureEnabled": true,
                "distanceFromStop": 100.0,
                "lastUpdateTime": epoch,
                "numberOfStopsAway": 1,
                "predicted": true,
                "predictedArrivalTime": epoch,
                "predictedDepartureTime": epoch,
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
                "tripHeadsign": "Downtown",
                "tripId": "trip_1",
                "vehicleId": "vehicle_1",
                "occupancyStatus": "MANY_SEATS_AVAILABLE"
            ]
        )

        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors()
        )
        let config = ArrivalDepartureContentConfiguration(
            viewModel: ArrivalDepartureItem(arrivalDeparture: departure),
            formatters: formatters,
            deviceTimeZone: try #require(TimeZone(identifier: "GMT"))
        )

        let arrivalView = StopArrivalView()
        arrivalView.configureView(for: config)

        let value = try #require(arrivalView.accessibilityValue)
        #expect(value.contains("Occupancy: Many seats available, real-time"))
        #expect(!value.contains(".,"))
    }

    // MARK: - Dynamic Type Scaling

    @Test func `Person glyph stack and no-passengers badge scale under accessibility Dynamic Type categories`() throws {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 360, height: 400)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let view = OccupancyStatusView.autolayoutNew()
        view.configure(occupancyStatus: .full, realtimeData: true)
        window.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: window.leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: window.trailingAnchor, constant: -16),
            view.topAnchor.constraint(equalTo: window.topAnchor, constant: 16)
        ])

        view.traitOverrides.preferredContentSizeCategory = .large
        view.updateTraitsIfNeeded()
        window.layoutIfNeeded()

        let standardIcons = shownImageViews(in: view, showing: Self.personImage)
        #expect(standardIcons.count == 3)
        let standardIconWidth = standardIcons[0].bounds.width
        let standardHeight = view.bounds.height
        #expect(abs(standardIconWidth - 20.0) <= 1.0)

        let accessibilityCategories: [UIContentSizeCategory] = [
            .accessibilityMedium,
            .accessibilityLarge,
            .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge,
            .accessibilityExtraExtraExtraLarge
        ]

        var previousWidth = standardIconWidth
        for category in accessibilityCategories {
            view.traitOverrides.preferredContentSizeCategory = category
            view.updateTraitsIfNeeded()
            window.layoutIfNeeded()

            let scaledIcons = shownImageViews(in: view, showing: Self.personImage)
            #expect(scaledIcons.count == 3)
            let expectedWidth = UIFontMetrics(forTextStyle: .footnote).scaledValue(for: 20.0, compatibleWith: view.traitCollection)
            for icon in scaledIcons {
                #expect(abs(icon.bounds.width - expectedWidth) <= 0.5)
                #expect(icon.bounds.width >= previousWidth)
            }
            #expect(scaledIcons[0].bounds.width > standardIconWidth)
            #expect(view.bounds.height >= standardHeight)

            let label = try #require(descendants(of: view).compactMap { $0 as? UILabel }.first)
            #expect(label.frame.maxX <= view.bounds.width + 0.5)
            previousWidth = scaledIcons[0].bounds.width
        }

        // Also verify the no-passengers badge scales at AX5.
        view.prepareForReuse()
        view.configure(occupancyStatus: .notAcceptingPassengers, realtimeData: true)
        window.layoutIfNeeded()
        let noPassengersIcons = shownImageViews(in: view, showing: Self.noPassengersImage)
        #expect(noPassengersIcons.count == 1)
        #expect(noPassengersIcons[0].bounds.width > 20.0)
    }
}
