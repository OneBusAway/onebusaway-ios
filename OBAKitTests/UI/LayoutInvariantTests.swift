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

        func contentBounds(differingFrom bg: InvariantRGB, tolerance: Int = 18) -> CGRect? {
            var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
            for y in 0..<height {
                for x in 0..<width {
                    let c = rgb(x: x, y: y)
                    guard abs(c.r - bg.r) > tolerance || abs(c.g - bg.g) > tolerance || abs(c.b - bg.b) > tolerance else {
                        continue
                    }
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
            guard minX <= maxX else { return nil }
            return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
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
        host.traitOverrides.accessibilityContrast = contrast
        let size = host.sizeThatFits(in: CGSize(width: proposedWidth, height: CGFloat.greatestFiniteMagnitude))

        #expect(size.width > 0 && size.width <= proposedWidth + 1, sourceLocation: sourceLocation)
        #expect(size.height >= minHeight && size.height <= maxHeight, sourceLocation: sourceLocation)

        let canvasSize = CGSize(width: proposedWidth, height: max(ceil(size.height), minHeight))
        let render = try RenderedView(view, size: canvasSize, style: style, contrast: contrast)
        #expect(abs(Double(render.width) / Double(render.scale) - Double(proposedWidth)) <= 1.0, sourceLocation: sourceLocation)
        #expect(abs(Double(render.height) / Double(render.scale) - Double(canvasSize.height)) <= 1.0, sourceLocation: sourceLocation)

        let cornerLuminance = render.luminance(x: 2, y: 2)
        if style == .light {
            #expect(cornerLuminance > 200, sourceLocation: sourceLocation)
        } else {
            #expect(cornerLuminance < 55, sourceLocation: sourceLocation)
        }

        let bounds = try #require(render.contentBounds(differingFrom: render.rgb(x: 2, y: 2)), sourceLocation: sourceLocation)
        #expect(bounds.minX >= 0 && bounds.maxX <= Double(render.width), sourceLocation: sourceLocation)
        #expect(bounds.minY >= 0 && bounds.maxY <= Double(render.height), sourceLocation: sourceLocation)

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

    @Test func `RouteBadgeView and ScheduleStatusGlyph satisfy AX3 and High Contrast invariants`() throws {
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
        let view = VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                OBAKitCore.RouteBadgeView(routeShortName: "554X", routeColor: .yellow, routeTextColor: .white)
                Image(systemName: ScheduleStatus.delayed.differentiateWithoutColorGlyphName(isRealTime: true))
                    .foregroundStyle(.red)
                OBAKitCore.RealtimeGlyph(isRealTime: true, color: .green, size: 12)
            }
            DepartureTimeText(display: display)
                .font(.body)
        }
        .padding(12)
        .environment(\.dynamicTypeSize, .accessibility3)

        for style in [UIUserInterfaceStyle.light, UIUserInterfaceStyle.dark] {
            let normalRender = try assertInvariant(view, proposedWidth: 340, minHeight: 50, maxHeight: 260, style: style, contrast: .normal)
            let highRender = try assertInvariant(view, proposedWidth: 340, minHeight: 50, maxHeight: 260, style: style, contrast: .high)

            // High Contrast changes RouteBadgeStyle fill (gradient -> flat) and text contrast tier (AA -> AAA).
            #expect(highRender.diffPixelCount(against: normalRender) > 0)

            let yellowBadge = highRender.boundingBox { r, g, b in r > 180 && g > 150 && b < 100 }
            #expect(yellowBadge != nil)
        }
    }
}
