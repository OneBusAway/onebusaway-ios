//
//  TripSuggestionViewsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class TripSuggestionViewsTests: OBATestCase {

    private func makeCandidate(
        tripID: String = "t1",
        routeShortName: String = "40",
        routeType: Route.RouteType = .bus,
        headsign: String = "Downtown"
    ) -> TripSuggestionCandidate {
        TripSuggestionCandidate(
            id: "v_\(tripID)",
            tripID: tripID,
            vehicleID: "v_\(tripID)",
            routeShortName: routeShortName,
            headsign: headsign,
            routeType: routeType,
            agencyName: "Metro Transit",
            routeColor: nil,
            routeTextColor: nil,
            serviceDate: nil,
            sighting: VehicleSighting(
                coordinate: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321),
                fixTime: Date(timeIntervalSinceReferenceDate: 1_700_000_000),
                heading: 0
            ),
            arrivalDeparture: nil
        )
    }

    // MARK: - TripSuggestionCopy

    @Test func `allBuses returns true only when every candidate is a bus`() {
        let bus1 = makeCandidate(tripID: "t1", routeType: .bus)
        let bus2 = makeCandidate(tripID: "t2", routeType: .bus)
        let rail = makeCandidate(tripID: "t3", routeShortName: "1 Line", routeType: .lightRail)

        #expect(TripSuggestionCopy.allBuses([bus1, bus2]))
        #expect(!TripSuggestionCopy.allBuses([bus1, rail]))
        #expect(!TripSuggestionCopy.allBuses([rail]))
    }

    @Test func `title(for:) formats single bus, single non-bus line, multiple buses, and mixed vehicles`() {
        let bus1 = makeCandidate(tripID: "t1", routeShortName: "40", routeType: .bus)
        let bus2 = makeCandidate(tripID: "t2", routeShortName: "65", routeType: .bus)
        let rail = makeCandidate(tripID: "t3", routeShortName: "1 Line", routeType: .lightRail)

        #expect(TripSuggestionCopy.title(for: [bus1]) == "On Route 40?")
        #expect(TripSuggestionCopy.title(for: [rail]) == "On the 1 Line?")
        #expect(TripSuggestionCopy.title(for: [bus1, bus2]) == "On a bus?")
        #expect(TripSuggestionCopy.title(for: [bus1, rail]) == "On a vehicle?")
    }

    @Test func `destination(_:) and chooseButton(for:) format expected copy`() {
        let bus1 = makeCandidate(tripID: "t1", routeType: .bus)
        let bus2 = makeCandidate(tripID: "t2", routeType: .bus)
        let ferry = makeCandidate(tripID: "t3", routeShortName: "Ferry", routeType: .ferry)

        #expect(TripSuggestionCopy.destination("Capitol Hill") == "To Capitol Hill")
        #expect(TripSuggestionCopy.chooseButton(for: [bus1, bus2]) == "Choose Bus")
        #expect(TripSuggestionCopy.chooseButton(for: [bus1, ferry]) == "Choose Vehicle")
    }

    // MARK: - Hosted Rendering

    @Test func `TripSuggestionCard grows height at accessibility Dynamic Type and renders single vs multiple candidates`() {
        let single = [makeCandidate(tripID: "t1", routeShortName: "40", headsign: "Northgate")]
        let multiple = [
            makeCandidate(tripID: "t1", routeShortName: "40", headsign: "Northgate"),
            makeCandidate(tripID: "t2", routeShortName: "65", headsign: "University District"),
        ]

        let singleCard = TripSuggestionCard(
            candidates: single,
            onTrack: { _ in },
            onChoose: {},
            onDismiss: {}
        )
        let largeHost = UIHostingController(rootView: singleCard.environment(\.dynamicTypeSize, .large))
        let largeFitted = largeHost.sizeThatFits(in: CGSize(width: 390, height: 600))

        let a11yHost = UIHostingController(rootView: singleCard.environment(\.dynamicTypeSize, .accessibility3))
        let a11yFitted = a11yHost.sizeThatFits(in: CGSize(width: 390, height: 600))

        #expect(a11yFitted.height > largeFitted.height)

        let multiCard = TripSuggestionCard(
            candidates: multiple,
            onTrack: { _ in },
            onChoose: {},
            onDismiss: {}
        )
        let multiHost = UIHostingController(rootView: multiCard)
        let multiFitted = multiHost.sizeThatFits(in: CGSize(width: 390, height: 600))
        #expect(multiFitted.height > 0)
    }

    @Test func `ChooseTripSuggestionView renders candidates without crashing`() {
        let candidates = [
            makeCandidate(tripID: "t1", routeShortName: "40", headsign: "Northgate"),
            makeCandidate(tripID: "t2", routeShortName: "1 Line", routeType: .lightRail, headsign: "Angle Lake"),
        ]
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        let sheet = ChooseTripSuggestionView(
            candidates: candidates,
            formatters: formatters,
            onSelect: { _ in },
            onClose: {}
        )
        let host = UIHostingController(rootView: sheet)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        host.view.layoutIfNeeded()
    }
}
