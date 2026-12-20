//
//  RTLLayoutStressTests.swift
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

/// Stress-tests RTL (`ar_SA`) layout direction, bidirectional Latin+Arabic strings,
/// and expanded pseudolocalized text across core SwiftUI components.
@MainActor
@Suite(.serialized)
struct RTLLayoutStressTests {
    private let arabicLocale = Locale(identifier: "ar_SA")

    private func fittingSize<V: View>(for view: V, width: CGFloat) -> CGSize {
        let host = UIHostingController(rootView: view)
        return host.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
    }

    @Test func `Formatters isolate mixed bidirectional transit strings cleanly`() {
        let mixed = "44E · محطة القطار"
        let isolated = Formatters.isolateRTLString(mixed, locale: arabicLocale)
        #expect(isolated.contains(mixed))
        #expect(isolated.unicodeScalars.count >= mixed.unicodeScalars.count)
    }

    @Test func `OBAKit RouteBadgeView renders non-collapsed in both standard and reducedColors RTL modes`() throws {
        for reducedColors in [false, true] {
            let badge = OBAKit.RouteBadgeView(
                routeShortName: "554X",
                routeColor: .blue,
                routeTextColor: .white,
                size: 44,
                reducedColors: reducedColors
            )
            .padding(16)
            .environment(\.layoutDirection, .rightToLeft)
            .environment(\.locale, arabicLocale)

            let size = fittingSize(for: badge, width: 120)
            #expect(size.width >= 44 && size.height >= 44)

            let render = try HostedRender(badge, size: CGSize(width: 120, height: 90))
            #expect(render.width >= 120 && render.height >= 90)
        }
    }

    @Test func `CountdownView and DepartureTimeText remain non-collapsed under RTL Arabic and expanded labels`() throws {
        let formatters = Formatters(
            locale: arabicLocale,
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        let scheduled = Date(timeIntervalSinceReferenceDate: 699_999_960)
        let display = DepartureTimeDisplay(
            scheduledDate: scheduled,
            expectedDate: scheduled.addingTimeInterval(420),
            isRealTime: true,
            formatters: formatters
        )
        let row = HStack(spacing: 8) {
            OBAKitCore.RouteBadgeView(routeShortName: "C Line", routeColor: .teal)
            VStack(alignment: .leading, spacing: 2) {
                Text("محطة وسط المدينة · Express Downtown Transit Corridor")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                DepartureTimeText(display: display)
                    .font(.caption)
            }
            Spacer(minLength: 4)
            CountdownView(minutes: 7, isRealTime: true, color: .green)
        }
        .padding(12)
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.locale, arabicLocale)

        let size = fittingSize(for: row, width: 340)
        #expect(size.width <= 341)
        #expect(size.height >= 44 && size.height <= 140)

        let render = try HostedRender(row, size: CGSize(width: 340, height: ceil(size.height)))
        #expect(render.width >= 340)
    }

    @Test func `TripLiveActivityCardView renders under Arabic RTL and expanded pseudolocalization`() throws {
        let staticData = TripAttributes.StaticData(
            routeShortName: "X44",
            routeHeadsign: "[XA-140%] محطة الجامعة · Central Link Station & Waterfront Terminal",
            stopID: "1_75403",
            routeColorHex: "0D47A1",
            regionID: 1,
            tripID: "trip_rtl"
        )
        let nowEpoch = Int(Date().timeIntervalSince1970)
        let state = TripAttributes.ContentState(arrivals: [
            .init(departureTime: nowEpoch + 300, scheduleStatus: .onTime, scheduleDeviation: 0, isArrival: false),
            .init(departureTime: nowEpoch + 900, scheduleStatus: .delayed, scheduleDeviation: 120, isArrival: false)
        ])

        let card = TripLiveActivityCardView(
            staticData: staticData,
            contentState: state,
            isStale: false,
            showsDismissHint: true
        )
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.locale, arabicLocale)

        let size = fittingSize(for: card, width: 360)
        #expect(size.height > 50 && size.height <= 200)

        let render = try HostedRender(card, size: CGSize(width: 360, height: ceil(size.height)))
        #expect(render.width >= 360 && render.height >= Int(ceil(size.height)))
    }
}
