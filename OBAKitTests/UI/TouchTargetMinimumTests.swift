//
//  TouchTargetMinimumTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
struct TouchTargetMinimumTests {

    @Test func `Interactive StopTravelPill expands hit frame to at least 44x44pt`() {
        #expect(StopDirectionsPill.minimumHitTargetDimension == 44)

        let info = WalkTimeInfo(walkMinutes: 3, distance: 240)
        let interactivePill = StopTravelPill(
            pill: .walk,
            info: info,
            font: .caption,
            foreground: .primary,
            fill: .secondary.opacity(0.2),
            horizontalPadding: 8,
            verticalPadding: 4,
            directions: StopPillDirections(tripPlannerAvailable: true, perform: { _ in })
        )
        let host = UIHostingController(rootView: interactivePill)
        let size = host.sizeThatFits(in: CGSize(width: 320, height: 200))
        #expect(size.width >= StopDirectionsPill.minimumHitTargetDimension)
        #expect(size.height >= StopDirectionsPill.minimumHitTargetDimension)
    }

    @Test func `StopPageToolbar items satisfy minimum 44pt height`() {
        let toolbar = StopPageToolbar(
            statusText: "Updated: Just Now",
            isRefreshing: false,
            isFilterOn: false,
            canFilter: true,
            isListFiltered: false,
            activeDepartureFilter: .all,
            hasServiceAlerts: false,
            onRefresh: {},
            onSetListFiltered: { _ in },
            onSetDepartureFilter: { _ in },
            onBookmark: {},
            onSchedule: {},
            onServiceAlerts: {},
            onNearbyStops: {},
            onWalkingDirections: {},
            onDirectionsToHere: nil,
            onDirectionsFromHere: nil,
            isProximityAlertActive: false,
            onToggleProximityAlert: {},
            onReportProblem: {}
        )
        let host = UIHostingController(rootView: toolbar)
        let size = host.sizeThatFits(in: CGSize(width: 360, height: 200))
        #expect(size.height >= StopDirectionsPill.minimumHitTargetDimension)
    }
}
