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

private struct RTLRenderRGB {
    let r: Int
    let g: Int
    let b: Int
}

/// Stress-tests RTL (`ar_SA`) layout direction, bidirectional Latin+Arabic strings,
/// and expanded pseudolocalized text across core SwiftUI components.
@MainActor
@Suite(.serialized)
struct RTLLayoutStressTests {
    private let arabicLocale = Locale(identifier: "ar_SA")
    private let englishLocale = Locale(identifier: "en_US")

    private struct RenderedPixels {
        let width: Int
        let height: Int
        let scale: CGFloat
        private let bytes: [UInt8]

        init<V: View>(_ view: V, size: CGSize, style: UIUserInterfaceStyle = .light) throws {
            let host = UIHostingController(rootView: view)
            let window = UIWindow(windowScene: try testWindowScene())
            window.overrideUserInterfaceStyle = style
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = host
            window.isHidden = false
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date())

            let format = UIGraphicsImageRendererFormat()
            format.preferredRange = .standard
            let scale = format.scale
            let uiImage = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let cgImage = try #require(uiImage.cgImage)

            let width = cgImage.width
            let height = cgImage.height
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            let context = try #require(CGContext(
                data: &buffer,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

            self.width = width
            self.height = height
            self.scale = scale
            self.bytes = buffer
        }

        func rgb(x: Int, y: Int) -> RTLRenderRGB {
            let i = (y * width + x) * 4
            return RTLRenderRGB(r: Int(bytes[i]), g: Int(bytes[i + 1]), b: Int(bytes[i + 2]))
        }

        func boundingBox(where predicate: (Int, Int, Int) -> Bool) -> CGRect? {
            var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
            for y in 0..<height {
                for x in 0..<width {
                    let c = rgb(x: x, y: y)
                    guard predicate(c.r, c.g, c.b) else { continue }
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
            guard minX <= maxX else { return nil }
            return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
    }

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

    @Test func `OBAKit RouteBadgeView mirrors reducedColors bar and renders non-collapsed in RTL mode`() throws {
        for reducedColors in [false, true] {
            @ViewBuilder
            func makeBadge(_ direction: LayoutDirection) -> some View {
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

            let rtlBadge = makeBadge(.rightToLeft)
            let size = fittingSize(for: rtlBadge, width: 120)
            #expect(size.width >= 44 && size.height >= 44)

            let canvasSize = CGSize(width: 120, height: 90)
            let rtlRender = try RenderedPixels(rtlBadge, size: canvasSize)
            #expect(abs(Double(rtlRender.width) / Double(rtlRender.scale) - 120.0) <= 1.0)

            let isBlue: (Int, Int, Int) -> Bool = { r, g, b in b > r + 40 && b > g }
            let rtlBlueBox = try #require(rtlRender.boundingBox(where: isBlue))
            #expect(rtlBlueBox.height > 20)
            #expect(rtlBlueBox.minX >= 0 && rtlBlueBox.maxX <= Double(rtlRender.width))

            if reducedColors {
                // In reducedColors mode the 5pt bar sits outward on the leading edge:
                // right of center in RTL, left of center in LTR.
                #expect(rtlBlueBox.width >= 4)
                let ltrRender = try RenderedPixels(makeBadge(.leftToRight), size: canvasSize)
                let ltrBlueBox = try #require(ltrRender.boundingBox(where: isBlue))
                #expect(rtlBlueBox.midX > Double(rtlRender.width) / 2.0)
                #expect(ltrBlueBox.midX < Double(ltrRender.width) / 2.0)
            } else {
                #expect(rtlBlueBox.width > 20)
            }
        }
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
        let ltrRender = try RenderedPixels(makeRow(.leftToRight), size: canvasSize)
        let rtlRender = try RenderedPixels(rtlRow, size: canvasSize)

        let isBlue: (Int, Int, Int) -> Bool = { r, g, b in b > r + 40 && b > g + 15 }
        let isGreen: (Int, Int, Int) -> Bool = { r, g, b in g > r + 35 && g > b + 20 }

        let ltrBadge = try #require(ltrRender.boundingBox(where: isBlue))
        let ltrCountdown = try #require(ltrRender.boundingBox(where: isGreen))
        let rtlBadge = try #require(rtlRender.boundingBox(where: isBlue))
        let rtlCountdown = try #require(rtlRender.boundingBox(where: isGreen))

        #expect(ltrBadge.midX < ltrCountdown.midX)
        #expect(rtlBadge.midX > rtlCountdown.midX)
        #expect(rtlBadge.maxX <= Double(rtlRender.width))
        #expect(rtlCountdown.minX >= 0)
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
        let ltrRender = try RenderedPixels(makeCard(.leftToRight), size: canvasSize)
        let rtlRender = try RenderedPixels(rtlCard, size: canvasSize)

        let isBadgeBlue: (Int, Int, Int) -> Bool = { r, g, b in b > r + 50 && b > g + 30 }
        let ltrBadge = try #require(ltrRender.boundingBox(where: isBadgeBlue))
        let rtlBadge = try #require(rtlRender.boundingBox(where: isBadgeBlue))

        #expect(ltrBadge.midX < Double(ltrRender.width) / 2.0)
        #expect(rtlBadge.midX > Double(rtlRender.width) / 2.0)
        #expect(rtlBadge.minX >= 0 && rtlBadge.maxX <= Double(rtlRender.width))
    }
}
