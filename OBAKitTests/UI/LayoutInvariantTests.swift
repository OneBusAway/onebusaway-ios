//
//  LayoutInvariantTests.swift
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

private struct InvariantRGB {
    let r: Int
    let g: Int
    let b: Int
}

/// Programmatic layout and rendering invariants across Light, Dark, High-Contrast,
/// and AX3 trait configurations using hosted UIWindow pixel inspection.
@MainActor
@Suite(.serialized)
struct LayoutInvariantTests {

    private struct RenderedView {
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
            host.safeAreaRegions = []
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

        func rgb(x: Int, y: Int) -> InvariantRGB {
            let i = (y * width + x) * 4
            return InvariantRGB(r: Int(bytes[i]), g: Int(bytes[i + 1]), b: Int(bytes[i + 2]))
        }

        func luminance(x: Int, y: Int) -> Int {
            let c = rgb(x: x, y: y)
            return (c.r + c.g + c.b) / 3
        }

        func hasContent(differingFrom bg: InvariantRGB, tolerance: Int = 18) -> Bool {
            for y in stride(from: 0, to: height, by: 2) {
                for x in stride(from: 0, to: width, by: 2) {
                    let c = rgb(x: x, y: y)
                    if abs(c.r - bg.r) > tolerance || abs(c.g - bg.g) > tolerance || abs(c.b - bg.b) > tolerance {
                        return true
                    }
                }
            }
            return false
        }

        func hasContentOutside(_ region: CGRect, differingFrom bg: InvariantRGB, tolerance: Int = 18) -> Bool {
            for y in 0..<height {
                for x in 0..<width {
                    guard !region.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) else { continue }
                    let c = rgb(x: x, y: y)
                    if abs(c.r - bg.r) > tolerance || abs(c.g - bg.g) > tolerance || abs(c.b - bg.b) > tolerance {
                        return true
                    }
                }
            }
            return false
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

        func diffPixelCount(against other: RenderedView, tolerance: Int = 4) -> Int {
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

    private func renderInOversizedCanvas<V: View>(
        _ view: V,
        proposedWidth: CGFloat,
        proposedHeight: CGFloat,
        gutter: CGFloat = 40,
        style: UIUserInterfaceStyle = .light,
        contrast: UIAccessibilityContrast = .normal
    ) throws -> (render: RenderedView, innerPixelRect: CGRect) {
        let canvasSize = CGSize(width: proposedWidth + gutter * 2, height: proposedHeight + gutter * 2)
        let framed = view
            .frame(width: proposedWidth, height: proposedHeight, alignment: .topLeading)
            .frame(width: canvasSize.width, height: canvasSize.height)
            .background(Color(uiColor: .systemBackground))
        let render = try RenderedView(framed, size: canvasSize, style: style, contrast: contrast)
        let gutterPx = gutter * render.scale
        let innerRect = CGRect(
            x: gutterPx - 2,
            y: gutterPx - 2,
            width: proposedWidth * render.scale + 4,
            height: proposedHeight * render.scale + 4
        )
        return (render, innerRect)
    }

    @discardableResult
    private func assertInvariant<V: View>(
        _ view: V,
        proposedWidth: CGFloat,
        minHeight: CGFloat = 16,
        maxHeight: CGFloat = 240,
        style: UIUserInterfaceStyle = .light,
        contrast: UIAccessibilityContrast = .normal,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> RenderedView {
        let host = UIHostingController(rootView: view)
        host.safeAreaRegions = []
        host.traitOverrides.accessibilityContrast = contrast
        let size = host.sizeThatFits(in: CGSize(width: proposedWidth, height: CGFloat.greatestFiniteMagnitude))

        #expect(size.width > 0 && size.width <= proposedWidth + 1, sourceLocation: sourceLocation)
        #expect(size.height >= minHeight && size.height <= maxHeight, sourceLocation: sourceLocation)

        let fittedHeight = max(ceil(size.height), minHeight)
        let (render, innerRect) = try renderInOversizedCanvas(
            view,
            proposedWidth: proposedWidth,
            proposedHeight: fittedHeight,
            style: style,
            contrast: contrast
        )

        let cornerLuminance = render.luminance(x: 2, y: 2)
        if style == .light {
            #expect(cornerLuminance > 200, sourceLocation: sourceLocation)
        } else {
            #expect(cornerLuminance < 55, sourceLocation: sourceLocation)
        }

        let bg = render.rgb(x: 2, y: 2)
        #expect(render.hasContent(differingFrom: bg), sourceLocation: sourceLocation)
        // Verifies no ink spills into the 40pt outer gutter beyond the proposed frame.
        #expect(!render.hasContentOutside(innerRect, differingFrom: bg), sourceLocation: sourceLocation)

        return render
    }

    @Test(arguments: [UIUserInterfaceStyle.light, UIUserInterfaceStyle.dark])
    func `Shared route badges and countdowns satisfy bounds in light and dark mode`(style: UIUserInterfaceStyle) throws {
        let row = HStack(spacing: 10) {
            OBAKitCore.RouteBadgeView(routeShortName: "44", routeColor: .blue)
            Text("Ballard / UW Station")
                .font(.headline)
                .lineLimit(2)
            Spacer(minLength: 4)
            CountdownView(minutes: 4, isRealTime: true, color: .green)
        }
        .padding(12)

        let render = try assertInvariant(row, proposedWidth: 340, minHeight: 44, maxHeight: 120, style: style)
        let blueBadge = render.boundingBox { r, g, b in b > r + 40 && b > g + 10 }
        #expect(blueBadge != nil)

        let oppositeStyle: UIUserInterfaceStyle = style == .light ? .dark : .light
        let oppositeRender = try assertInvariant(row, proposedWidth: 340, minHeight: 44, maxHeight: 120, style: oppositeStyle)
        #expect(render.diffPixelCount(against: oppositeRender) > 100)
    }

    @Test func `RouteBadgeView, ScheduleStatusGlyph, and DepartureTimeText satisfy AX3 bounds and High Contrast invariants`() throws {
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        let scheduled = Date(timeIntervalSinceReferenceDate: 699_999_960)
        let display = DepartureTimeDisplay(
            scheduledDate: scheduled,
            expectedDate: scheduled.addingTimeInterval(540),
            isRealTime: true,
            formatters: formatters
        )

        // Static view (omits animated RealtimeGlyph) so normal-vs-high contrast diff cannot depend on animation phase.
        let contrastView = VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                OBAKitCore.RouteBadgeView(routeShortName: "554X", routeColor: .yellow, routeTextColor: .white)
                Image(systemName: ScheduleStatus.delayed.differentiateWithoutColorGlyphName(isRealTime: true))
                    .foregroundStyle(.red)
            }
            DepartureTimeText(display: display)
                .font(.body)
        }
        .padding(12)
        .environment(\.dynamicTypeSize, .accessibility3)

        for style in [UIUserInterfaceStyle.light, UIUserInterfaceStyle.dark] {
            let normalRender = try assertInvariant(contrastView, proposedWidth: 340, minHeight: 50, maxHeight: 260, style: style, contrast: .normal)
            let highRender = try assertInvariant(contrastView, proposedWidth: 340, minHeight: 50, maxHeight: 260, style: style, contrast: .high)

            // High Contrast changes RouteBadgeStyle fill (gradient -> flat) and text contrast tier (AA -> AAA).
            #expect(highRender.diffPixelCount(against: normalRender) > 20)

            let yellowBadge = highRender.boundingBox { r, g, b in r > 180 && g > 150 && b < 100 }
            #expect(yellowBadge != nil)
        }

        // Also check RealtimeGlyph stays within AX3 bounds.
        let glyphRow = HStack(spacing: 8) {
            OBAKitCore.RealtimeGlyph(isRealTime: true, color: .green, size: 12)
            DepartureTimeText(display: display).font(.body)
        }
        .padding(12)
        .environment(\.dynamicTypeSize, .accessibility3)
        try assertInvariant(glyphRow, proposedWidth: 340, minHeight: 24, maxHeight: 160, style: .light, contrast: .high)
    }

    @Test func `Oversized canvas bounds check catches AX3 text overflowing a narrower fixed frame`() throws {
        let overflowing = Text("Express Waterfront Terminal Departure")
            .font(.body)
            .fixedSize(horizontal: true, vertical: false)
            .environment(\.dynamicTypeSize, .accessibility3)

        let (render, innerRect) = try renderInOversizedCanvas(
            overflowing,
            proposedWidth: 120,
            proposedHeight: 60,
            style: .light
        )
        let bg = render.rgb(x: 2, y: 2)
        #expect(render.hasContentOutside(innerRect, differingFrom: bg))
    }
}
