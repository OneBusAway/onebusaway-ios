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

private struct RenderRGB {
    let r: Int
    let g: Int
    let b: Int
}

/// Deterministic layout and rendering matrix checks for `TripLiveActivityCardView`
/// and `TripLiveActivitySmallCardView` across appearance, contrast, luminance,
/// Dynamic Type, RTL, and long-string configurations.
@MainActor
@Suite(.serialized)
struct TripLiveActivityRenderTests {
    private let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)

    private struct RenderedCard {
        let width: Int
        let height: Int
        let scale: CGFloat
        private let bytes: [UInt8]

        init<V: View>(
            _ view: V,
            size: CGSize,
            style: UIUserInterfaceStyle = .light,
            contrast: UIAccessibilityContrast = .normal
        ) throws {
            let host = UIHostingController(rootView: view)
            host.traitOverrides.accessibilityContrast = contrast
            let window = UIWindow(windowScene: try testWindowScene())
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.accessibilityContrast = contrast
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

        func rgb(x: Int, y: Int) -> RenderRGB {
            let i = (y * width + x) * 4
            return RenderRGB(r: Int(bytes[i]), g: Int(bytes[i + 1]), b: Int(bytes[i + 2]))
        }

        func luminance(x: Int, y: Int) -> Int {
            let c = rgb(x: x, y: y)
            return (c.r + c.g + c.b) / 3
        }

        func foregroundPixelCount(differingFrom bg: RenderRGB, tolerance: Int = 18) -> Int {
            var count = 0
            for y in stride(from: 0, to: height, by: 2) {
                for x in stride(from: 0, to: width, by: 2) {
                    let c = rgb(x: x, y: y)
                    if abs(c.r - bg.r) > tolerance || abs(c.g - bg.g) > tolerance || abs(c.b - bg.b) > tolerance {
                        count += 1
                    }
                }
            }
            return count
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

        func diffPixelCount(against other: RenderedCard, tolerance: Int = 4) -> Int {
            guard width == other.width, height == other.height else { return width * height }
            var diff = 0
            for y in stride(from: 0, to: height, by: 2) {
                for x in stride(from: 0, to: width, by: 2) {
                    let a = rgb(x: x, y: y)
                    let b = other.rgb(x: x, y: y)
                    if abs(a.r - b.r) > tolerance || abs(a.g - b.g) > tolerance || abs(a.b - b.b) > tolerance {
                        diff += 1
                    }
                }
            }
            return diff
        }
    }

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
        let state = makeState(baseDate: fixedNow)
        @ViewBuilder
        func makeCard(stale: Bool, hint: Bool) -> some View {
            TripLiveActivityCardView(
                staticData: makeStaticData(),
                contentState: state,
                isStale: stale,
                showsDismissHint: hint,
                now: fixedNow
            ) {
                HStack(spacing: 6) {
                    Text("Refresh").font(.caption2)
                    Text("End").font(.caption2)
                }
            }
        }

        let view = makeCard(stale: isStale, hint: showsDismissHint)
        let size = measuredSize(for: view, proposedWidth: 360)
        #expect(size.width > 0 && size.width <= 361)
        #expect(size.height > 40 && size.height <= 180)

        let canvasSize = CGSize(width: 360, height: max(ceil(size.height), 120))
        let render = try RenderedCard(view, size: canvasSize, style: style)
        #expect(abs(Double(render.width) / Double(render.scale) - 360.0) <= 1.0)
        #expect(abs(Double(render.height) / Double(render.scale) - Double(canvasSize.height)) <= 1.0)

        let cornerLuminance = render.luminance(x: 2, y: 2)
        if style == .light {
            #expect(cornerLuminance > 200)
        } else {
            #expect(cornerLuminance < 55)
        }

        let bg = render.rgb(x: 2, y: 2)
        #expect(render.foregroundPixelCount(differingFrom: bg) > 200)

        // Green route badge (#1B5E20) is visible in both fresh and stale cards.
        let greenBadge = render.boundingBox { r, g, b in g > r + 20 && g > b + 20 }
        #expect(greenBadge != nil)

        if isStale {
            let freshRender = try RenderedCard(makeCard(stale: false, hint: showsDismissHint), size: canvasSize, style: style)
            #expect(render.diffPixelCount(against: freshRender) > 100)
            // Stale warning row renders orange warning ink.
            let warningInk = render.boundingBox { r, g, b in r > 180 && g > 70 && b < 80 }
            #expect(warningInk != nil)
        }
    }

    @Test func `Lock Screen card handles AX3, RTL Arabic, High Contrast, reduced luminance, and ultra-long headsigns`() throws {
        let arabicLong = makeStaticData(
            routeShortName: "554X",
            routeHeadsign: "Route 554X · محطة القطار المركزية · University of Washington Medical Center",
            routeColorHex: "FFE600"
        )
        let state = makeState(baseDate: fixedNow, upcomingOffsets: [60, 480])

        @ViewBuilder
        func makeCard(direction: LayoutDirection, luminanceReduced: Bool) -> some View {
            TripLiveActivityCardView(
                staticData: arabicLong,
                contentState: state,
                isStale: false,
                showsDismissHint: true,
                now: fixedNow
            )
            .environment(\.dynamicTypeSize, .accessibility3)
            .environment(\.layoutDirection, direction)
            .environment(\.isLuminanceReduced, luminanceReduced)
        }

        let rtlView = makeCard(direction: .rightToLeft, luminanceReduced: true)
        let ltrView = makeCard(direction: .leftToRight, luminanceReduced: false)
        let size = measuredSize(for: rtlView, proposedWidth: 360, accessibilityContrast: .high)
        #expect(size.height > 60)
        #expect(size.width <= 361)

        let canvasSize = CGSize(width: 360, height: ceil(size.height))
        let normalRender = try RenderedCard(rtlView, size: canvasSize, style: .light, contrast: .normal)
        let highContrastRender = try RenderedCard(rtlView, size: canvasSize, style: .light, contrast: .high)
        let ltrRender = try RenderedCard(ltrView, size: canvasSize, style: .light, contrast: .high)

        // High Contrast flattens the badge gradient and raises contrast ratio vs .normal.
        #expect(highContrastRender.diffPixelCount(against: normalRender) > 0)

        // Yellow route badge (#FFE600) sits on the right side in RTL and left side in LTR.
        let isYellow: (Int, Int, Int) -> Bool = { r, g, b in r > 180 && g > 150 && b < 90 }
        let rtlBadge = try #require(highContrastRender.boundingBox(where: isYellow))
        let ltrBadge = try #require(ltrRender.boundingBox(where: isYellow))
        #expect(rtlBadge.midX > Double(highContrastRender.width) / 2.0)
        #expect(ltrBadge.midX < Double(ltrRender.width) / 2.0)
        #expect(rtlBadge.minX >= 0 && rtlBadge.maxX <= Double(highContrastRender.width))

        // `isLuminanceReduced` selects a static snapshot rather than a live ticking Text.
        let reducedLabel = TripLiveActivityCardView<EmptyView>.accessibilityLabel(
            staticData: arabicLong,
            contentState: state,
            isStale: false,
            isLuminanceReduced: true,
            now: fixedNow
        )
        let liveLabel = TripLiveActivityCardView<EmptyView>.accessibilityLabel(
            staticData: arabicLong,
            contentState: state,
            isStale: false,
            isLuminanceReduced: false,
            now: fixedNow
        )
        #expect(reducedLabel != liveLabel)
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
        @ViewBuilder
        func makeSmallCard(stale: Bool) -> some View {
            TripLiveActivitySmallCardView(
                staticData: makeStaticData(routeShortName: "C Line", routeHeadsign: "West Seattle Alaska Junction"),
                contentState: makeState(baseDate: fixedNow, upcomingOffsets: emptyArrivals ? [] : [240]),
                isStale: stale,
                now: fixedNow
            )
            .environment(\.colorScheme, .dark)
            .environment(\.isLuminanceReduced, luminanceReduced)
        }

        let card = makeSmallCard(stale: isStale)
        let watchSize = CGSize(width: 184, height: 90)
        let fitting = measuredSize(for: card, proposedWidth: watchSize.width)
        #expect(fitting.height > 20 && fitting.height <= 120)

        let render = try RenderedCard(
            card.frame(width: watchSize.width, height: watchSize.height).background(Color.black),
            size: watchSize,
            style: .dark
        )

        #expect(render.foregroundPixelCount(differingFrom: .init(r: 0, g: 0, b: 0), tolerance: 20) > 20)

        if isStale {
            let freshRender = try RenderedCard(
                makeSmallCard(stale: false).frame(width: watchSize.width, height: watchSize.height).background(Color.black),
                size: watchSize,
                style: .dark
            )
            #expect(render.diffPixelCount(against: freshRender) > 10)
        }
    }
}
