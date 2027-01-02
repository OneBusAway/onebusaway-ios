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

    private func fittedSize(_ view: some View, width: CGFloat = 360) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 400))
    }

    /// Each segment's button takes in the toggle's rim above and below its pill,
    /// so the toggle's height is the segment's target height.
    @Test func `The Time and Route segments are 44pt targets`() {
        let size = fittedSize(StopPageModeToggle(mode: .time, onChange: { _ in }))
        #expect(size.height >= GlassCircleMetrics.minimumTouchTarget)
    }

    /// Too narrow for the two controls side by side, so the row stacks them and
    /// is as tall as both: the Past button's 44pt frame, the 8pt gap, the toggle,
    /// and the row's 2pt padding above and below.
    @Test func `The Past button is a 44pt target`() {
        let row = StopPageListHeaderRow(
            mode: .time,
            pastCount: 3,
            showPast: false,
            onTogglePast: {},
            onChangeMode: { _ in }
        )
        let size = fittedSize(row, width: 120)
        #expect(size.height >= 2 * GlassCircleMetrics.minimumTouchTarget + 8 + 4)
    }

    /// The stop sheet's sort menu, drawn 28pt tall, and growing with text size.
    @Test func `The stop sheet's sort control is a 44pt target`() {
        let control = StopSheetSortControl(mode: .time, pastCount: 0, showPast: false, onChangeMode: { _ in }, onTogglePast: {})
        for size in [DynamicTypeSize.xSmall, .large, .accessibility5] {
            let fitted = fittedSize(control.environment(\.dynamicTypeSize, size))
            #expect(fitted.width >= GlassCircleMetrics.minimumTouchTarget)
            #expect(fitted.height >= GlassCircleMetrics.minimumTouchTarget)
        }
    }

    @Test func `A one-line stop page card row is a 44pt target`() {
        let row = StopPageCardRow {} label: {
            Text(verbatim: "Detour on route 8").font(.subheadline)
        }
        #expect(fittedSize(row).height >= GlassCircleMetrics.minimumTouchTarget)
    }
}
