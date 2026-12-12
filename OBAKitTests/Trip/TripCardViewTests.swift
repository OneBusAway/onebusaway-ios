//
//  TripCardViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
import OBAKitCore
@testable import OBAKit

@MainActor
@Suite(.serialized)
final class TripCardViewTests {

    @Test func testRouteToHeadsignFormatting() {
        let fmt = OBALoc(
            "trip_page.card.a11y_no_arrival_fmt",
            value: "Route %@ to %@",
            comment: ""
        )

        let title1 = TripCardView.routeToHeadsign("10", "Capitol Hill")
        #expect(title1 == String(format: fmt, "10", "Capitol Hill"))

        let title2 = TripCardView.routeToHeadsign("RapidRide E Line", "Downtown Seattle")
        #expect(title2 == String(format: fmt, "RapidRide E Line", "Downtown Seattle"))

        let title3 = TripCardView.routeToHeadsign("", "Downtown")
        #expect(title3 == String(format: fmt, "", "Downtown"))
    }

    /// Reached from vehicle search there's no stop, so no arrival to count down
    /// to: the card says the route and headsign, then the provenance if any.
    @Test func `Without a departure the card reads its route, headsign and provenance`() {
        func card(provenance: String?) -> TripCardView {
            TripCardView(
                departure: nil,
                routeShortName: "10",
                headsign: "Capitol Hill",
                routeColor: .blue,
                routeTextColor: nil,
                provenance: provenance
            )
        }
        let routeToHeadsign = TripCardView.routeToHeadsign("10", "Capitol Hill")

        #expect(card(provenance: nil).accessibilityText == routeToHeadsign)
        #expect(card(provenance: "Shared trip").accessibilityText == "\(routeToHeadsign), Shared trip")
    }
}
