//
//  TripLiveActivityRenderTests.swift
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
@testable import OBAKitCore

/// Deterministic layout and rendering matrix checks for `TripLiveActivityCardView`
/// and `TripLiveActivitySmallCardView` across appearance, contrast, luminance,
/// Dynamic Type, RTL, and long-string configurations.
@MainActor
@Suite(.serialized)
struct TripLiveActivityRenderTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeStaticData(
        routeShortName: String = "49",
        routeHeadsign: String = "University District via Broadway",
        routeColorHex: String? = "1B5E20"
    ) -> TripAttributes.StaticData {
        TripAttributes.StaticData(
            routeShortName: routeShortName,
            routeHeadsign: routeHeadsign,
            stopID: "1_75403",
            routeColorHex: routeColorHex,
            regionID: 1,
            tripID: "trip_49"
        )
    }

    private func makeState(baseDate: Date, upcomingOffsets: [Int] = [180, 720, 1260]) -> TripAttributes.ContentState {
        let base = Int(baseDate.timeIntervalSince1970)
        let arrivals = upcomingOffsets.enumerated().map { idx, offset in
            TripAttributes.ContentState.ArrivalInfo(
                departureTime: base + offset,
                scheduleStatus: idx == 0 ? .delayed : .onTime,
                scheduleDeviation: idx == 0 ? 180 : 0,
                isArrival: false
            )
        }
        return TripAttributes.ContentState(arrivals: arrivals)
    }

    private func measuredSize<V: View>(
        for view: V,
        proposedWidth: CGFloat,
        accessibilityContrast: UIAccessibilityContrast = .normal
    ) -> CGSize {
        let host = UIHostingController(rootView: view)
        host.traitOverrides.accessibilityContrast = accessibilityContrast
        return host.sizeThatFits(in: CGSize(width: proposedWidth, height: CGFloat.greatestFiniteMagnitude))
    }

    @Test(arguments: [
        (UIUserInterfaceStyle.light, false, false),
        (UIUserInterfaceStyle.dark, false, false),
        (UIUserInterfaceStyle.light, true, true),
        (UIUserInterfaceStyle.dark, true, true)
    ])
    func `Lock Screen card renders non-empty within height budget across appearance and stale states`(
        style: UIUserInterfaceStyle,
        isStale: Bool,
        showsDismissHint: Bool
    ) throws {
        let view = TripLiveActivityCardView(
            staticData: makeStaticData(),
            contentState: makeState(baseDate: Date()),
            isStale: isStale,
            showsDismissHint: showsDismissHint
        ) {
            HStack(spacing: 6) {
                Text("Refresh").font(.caption2)
                Text("End").font(.caption2)
            }
        }

        let size = measuredSize(for: view, proposedWidth: 360)
        #expect(size.width > 0 && size.width <= 361)
        #expect(size.height > 40 && size.height <= 180)

        let render = try HostedRender(view, size: CGSize(width: 360, height: max(size.height, 120)), userInterfaceStyle: style)
        #expect(render.width >= 360)
        #expect(render.height >= Int(max(size.height, 120)))
    }

    @Test func `Lock Screen card handles AX3, RTL Arabic, High Contrast, and ultra-long headsigns without collapsing`() throws {
        let arabicLong = makeStaticData(
            routeShortName: "554X",
            routeHeadsign: "Route 554X · محطة القطار المركزية · University of Washington Medical Center",
            routeColorHex: "FFE600"
        )

        let view = TripLiveActivityCardView(
            staticData: arabicLong,
            contentState: makeState(baseDate: Date(), upcomingOffsets: [60, 480]),
            isStale: false,
            showsDismissHint: true
        )
        .environment(\.dynamicTypeSize, .accessibility3)
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.isLuminanceReduced, true)

        let size = measuredSize(for: view, proposedWidth: 360, accessibilityContrast: .high)
        #expect(size.height > 60)
        #expect(size.width <= 361)

        let render = try HostedRender(view, size: CGSize(width: 360, height: ceil(size.height)))
        #expect(render.width >= 360)
        #expect(render.height >= Int(ceil(size.height)))
    }

    @Test(arguments: [
        (false, false, false),
        (true, false, false),
        (false, true, true),
        (true, true, true)
    ])
    func `Watch small card renders cleanly across stale, empty, and AOD luminance states`(
        isStale: Bool,
        emptyArrivals: Bool,
        luminanceReduced: Bool
    ) throws {
        let card = TripLiveActivitySmallCardView(
            staticData: makeStaticData(routeShortName: "C Line", routeHeadsign: "West Seattle Alaska Junction"),
            contentState: makeState(baseDate: fixedNow, upcomingOffsets: emptyArrivals ? [] : [240]),
            isStale: isStale,
            now: fixedNow
        )
        .environment(\.colorScheme, .dark)
        .environment(\.isLuminanceReduced, luminanceReduced)

        let watchSize = CGSize(width: 184, height: 90)
        let fitting = measuredSize(for: card, proposedWidth: watchSize.width)
        #expect(fitting.height > 20 && fitting.height <= 120)

        let render = try HostedRender(
            card.frame(width: watchSize.width, height: watchSize.height).background(Color.black),
            size: watchSize,
            userInterfaceStyle: .dark
        )

        var hasVisibleForeground = false
        for y in stride(from: 0, to: render.height, by: 2) where !hasVisibleForeground {
            for x in stride(from: 0, to: render.width, by: 2) where render.luminance(x: x, y: y) > 20 {
                hasVisibleForeground = true
                break
            }
        }
        #expect(hasVisibleForeground)
    }
}
