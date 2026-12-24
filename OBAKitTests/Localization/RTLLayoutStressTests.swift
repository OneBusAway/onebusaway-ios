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
    private let englishLocale = Locale(identifier: "en_US")

    /// Deterministic pseudolocale expansion simulating ~140% longer strings with accented vowels.
    private static func pseudolocalize(_ input: String) -> String {
        let map: [Character: String] = [
            "a": "åå", "e": "éé", "i": "îî", "o": "öö", "u": "üü",
            "A": "ÅÅ", "E": "ÉÉ", "I": "ÎÎ", "O": "ÖÖ", "U": "ÜÜ"
        ]
        let expanded = input.map { map[$0] ?? String($0) }.joined()
        return "[\(expanded)]"
    }

    private func fittingSize<V: View>(for view: V, width: CGFloat) -> CGSize {
        let host = UIHostingController(rootView: view)
        return host.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
    }

    @Test func `Formatters isolate mixed bidirectional transit strings cleanly`() {
        let mixed = "44E · محطة القطار"
        let isolated = Formatters.isolateRTLString(mixed, locale: arabicLocale)
        #expect(isolated == "\u{2067}\(mixed)\u{2069}")
        #expect(Formatters.isolateRTLString(isolated, locale: arabicLocale) == isolated)
        #expect(Formatters.isolateRTLString(mixed, locale: englishLocale) == mixed)
    }

    @Test func `OBAKit RouteBadgeView mirrors reducedColors bar outward on leading edge in RTL mode`() throws {
        @ViewBuilder
        func makeBadge(direction: LayoutDirection, reducedColors: Bool) -> some View {
            OBAKit.RouteBadgeView(
                routeShortName: "554X",
                routeColor: .blue,
                routeTextColor: .white,
                size: 44,
                reducedColors: reducedColors
            )
            .padding(20)
            .environment(\.layoutDirection, direction)
            .environment(\.locale, direction == .rightToLeft ? arabicLocale : englishLocale)
        }

        let canvasSize = CGSize(width: 120, height: 90)
        let isBlue: (Int, Int, Int) -> Bool = { r, g, b in b > r + 40 && b > g }

        let standardBadge = makeBadge(direction: .rightToLeft, reducedColors: false)
        let standardSize = fittingSize(for: standardBadge, width: canvasSize.width)
        #expect(standardSize.width >= 44 && standardSize.height >= 44)

        let standardRender = try HostedRender(standardBadge, size: canvasSize)
        #expect(abs(Double(standardRender.width) / Double(standardRender.scale) - Double(canvasSize.width)) <= 1.0)
        let standardBadgeBox = try #require(standardRender.boundingBox(where: isBlue))
        #expect(standardBadgeBox.width > 20 && standardBadgeBox.height > 20)

        let rtlReducedRender = try HostedRender(makeBadge(direction: .rightToLeft, reducedColors: true), size: canvasSize)
        let ltrReducedRender = try HostedRender(makeBadge(direction: .leftToRight, reducedColors: true), size: canvasSize)

        let rtlBarBox = try #require(rtlReducedRender.boundingBox(where: isBlue))
        let ltrBarBox = try #require(ltrReducedRender.boundingBox(where: isBlue))

        // Measure the dark route label pixels from the same reduced-color renders so
        // an inward-shifted bar overlapping the label would fail even without standardBadgeBox.
        let isDarkText: (Int, Int, Int) -> Bool = { r, g, b in r < 80 && g < 80 && b < 80 }
        let rtlTextBox = try #require(rtlReducedRender.boundingBox(where: isDarkText))
        let ltrTextBox = try #require(ltrReducedRender.boundingBox(where: isDarkText))

        // In reducedColors mode the 5pt bar must clear the badge's outer edge:
        // right of the label/badge in RTL, left of the label/badge in LTR.
        #expect(rtlBarBox.height > 20 && rtlBarBox.width >= 4)
        #expect(
            rtlBarBox.minX >= rtlTextBox.maxX && rtlBarBox.minX >= standardBadgeBox.maxX,
            "rtlBarBox=\(rtlBarBox) rtlTextBox=\(rtlTextBox) standardBadgeBox=\(standardBadgeBox)"
        )
        #expect(
            ltrBarBox.maxX <= ltrTextBox.minX && ltrBarBox.maxX <= standardBadgeBox.minX,
            "ltrBarBox=\(ltrBarBox) ltrTextBox=\(ltrTextBox) standardBadgeBox=\(standardBadgeBox)"
        )
    }

    @Test func `CountdownView and DepartureTimeText mirror correctly between LTR and RTL`() throws {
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
        let expandedHeadsign = Self.pseudolocalize("Express Downtown Transit Corridor")
        @ViewBuilder
        func makeRow(_ direction: LayoutDirection) -> some View {
            HStack(spacing: 8) {
                OBAKitCore.RouteBadgeView(routeShortName: "C Line", routeColor: .blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("محطة وسط المدينة · \(expandedHeadsign)")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    DepartureTimeText(display: display)
                        .font(.caption)
                }
                Spacer(minLength: 4)
                CountdownView(minutes: 7, isRealTime: true, color: .green)
            }
            .padding(12)
            .environment(\.layoutDirection, direction)
            .environment(\.locale, direction == .rightToLeft ? arabicLocale : englishLocale)
        }

        let rtlRow = makeRow(.rightToLeft)
        let size = fittingSize(for: rtlRow, width: 340)
        #expect(size.width <= 341)
        #expect(size.height >= 44 && size.height <= 160)

        let canvasSize = CGSize(width: 340, height: ceil(size.height))
        let ltrRender = try HostedRender(makeRow(.leftToRight), size: canvasSize)
        let rtlRender = try HostedRender(rtlRow, size: canvasSize)

        let isBlue: (Int, Int, Int) -> Bool = { r, g, b in b > r + 40 && b > g + 15 }
        let isGreen: (Int, Int, Int) -> Bool = { r, g, b in g > r + 35 && g > b + 20 }

        let ltrBadge = try #require(ltrRender.boundingBox(where: isBlue))
        let ltrCountdown = try #require(ltrRender.boundingBox(where: isGreen))
        let rtlBadge = try #require(rtlRender.boundingBox(where: isBlue))
        let rtlCountdown = try #require(rtlRender.boundingBox(where: isGreen))

        #expect(ltrBadge.midX < ltrCountdown.midX)
        #expect(rtlBadge.midX > rtlCountdown.midX)
    }

    @Test func `TripLiveActivityCardView mirrors route badge to trailing edge under Arabic RTL and expanded pseudolocalization`() throws {
        let pseudoHeadsign = Self.pseudolocalize("Central Link Station & Waterfront Terminal")
        let staticData = TripAttributes.StaticData(
            routeShortName: "X44",
            routeHeadsign: "محطة الجامعة · \(pseudoHeadsign)",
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

        @ViewBuilder
        func makeCard(_ direction: LayoutDirection) -> some View {
            TripLiveActivityCardView(
                staticData: staticData,
                contentState: state,
                isStale: false,
                showsDismissHint: true
            )
            .environment(\.layoutDirection, direction)
            .environment(\.locale, direction == .rightToLeft ? arabicLocale : englishLocale)
        }

        let rtlCard = makeCard(.rightToLeft)
        let size = fittingSize(for: rtlCard, width: 360)
        #expect(size.height > 50 && size.height <= 220)

        let canvasSize = CGSize(width: 360, height: ceil(size.height))
        let ltrRender = try HostedRender(makeCard(.leftToRight), size: canvasSize)
        let rtlRender = try HostedRender(rtlCard, size: canvasSize)

        let isBadgeBlue: (Int, Int, Int) -> Bool = { r, g, b in b > r + 50 && b > g + 30 }
        let ltrBadge = try #require(ltrRender.boundingBox(where: isBadgeBlue))
        let rtlBadge = try #require(rtlRender.boundingBox(where: isBadgeBlue))

        #expect(ltrBadge.midX < Double(ltrRender.width) / 2.0)
        #expect(rtlBadge.midX > Double(rtlRender.width) / 2.0)
    }
}
