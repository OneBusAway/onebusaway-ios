//
//  SurfaceContrastTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
struct SurfaceContrastTests {

    @Test func `Adaptive surface tokens preserve WCAG label contrast across light, dark, and high-contrast modes`() {
        let theme = ThemeColors.shared

        for isDark in [false, true] {
            let traits = UITraitCollection(mutations: { mutable in
                mutable.userInterfaceStyle = isDark ? .dark : .light
            })
            let rowColor = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traits)
            let highContrastTraits = UITraitCollection(mutations: { mutable in
                mutable.userInterfaceStyle = isDark ? .dark : .light
                mutable.accessibilityContrast = .high
            })
            let highContrastRowColor = UIColor.secondarySystemGroupedBackground.resolvedColor(with: highContrastTraits)

            for increaseContrast in [false, true] {
                for reduceTransparency in [false, true] {
                    let isHighContrast = increaseContrast || reduceTransparency
                    let effectiveTraits = isHighContrast ? highContrastTraits : traits
                    let effectiveRow = isHighContrast ? highContrastRowColor : rowColor

                    let groupedFill = theme.adaptiveSurfaceFill(
                        isDark: isDark,
                        increaseContrast: increaseContrast,
                        reduceTransparency: reduceTransparency,
                        isGrouped: true
                    ).resolvedColor(with: effectiveTraits)
                    let plainFill = theme.adaptiveSurfaceFill(
                        isDark: isDark,
                        increaseContrast: increaseContrast,
                        reduceTransparency: reduceTransparency,
                        isGrouped: false
                    ).resolvedColor(with: effectiveTraits)

                    let textCandidate: UIColor = isDark ? .white : .black
                    #expect(textCandidate.wcagContrastRatio(against: groupedFill) >= 7.0)
                    #expect(textCandidate.wcagContrastRatio(against: plainFill) >= 7.0)

                    // Grouped sheet surfaces must stay visually distinct from their rows
                    // in every appearance, including light mode under Reduce Transparency / Increase Contrast.
                    let rowSeparation = groupedFill.wcagContrastRatio(against: effectiveRow)
                    #expect(rowSeparation > 1.05)

                    if !isDark && isHighContrast {
                        let normalGrouped = theme.adaptiveSurfaceFill(
                            isDark: false,
                            increaseContrast: false,
                            reduceTransparency: false,
                            isGrouped: true
                        ).resolvedColor(with: traits)
                        #expect(rowSeparation >= normalGrouped.wcagContrastRatio(against: rowColor))
                    }

                    let border = theme.adaptiveSurfaceBorderColor(
                        isDark: isDark,
                        increaseContrast: increaseContrast,
                        reduceTransparency: reduceTransparency
                    )
                    var alpha: CGFloat = 0
                    border.getRed(nil, green: nil, blue: nil, alpha: &alpha)
                    if increaseContrast {
                        #expect(alpha >= 0.44)
                    } else if reduceTransparency {
                        #expect(alpha >= 0.29)
                    } else {
                        #expect(alpha >= 0.13)
                    }
                }
            }
        }
    }

    @Test func `Home tab page fallback background matches SheetBackground grouped across all appearances and accessibility settings`() {
        for colorScheme in [ColorScheme.light, .dark] {
            let uiStyle: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
            for contrast in [ColorSchemeContrast.standard, .increased] {
                for reduceTransparency in [false, true] {
                    let tabColor = HomeTabs.preIOS26TabPageBackgroundColor(
                        colorScheme: colorScheme,
                        contrast: contrast,
                        reduceTransparency: reduceTransparency
                    )
                    let sheetColor = SheetBackground.grouped.adaptiveOpaqueColor(
                        colorScheme: colorScheme,
                        contrast: contrast,
                        reduceTransparency: reduceTransparency
                    )
                    #expect(tabColor == sheetColor)

                    if let sheetColor {
                        let traits = UITraitCollection(mutations: { mutable in
                            mutable.userInterfaceStyle = uiStyle
                            mutable.accessibilityContrast = contrast == .increased ? .high : .normal
                        })
                        let resolvedTab = UIColor(tabColor).resolvedColor(with: traits)
                        let resolvedSheet = UIColor(sheetColor).resolvedColor(with: traits)
                        #expect(resolvedTab == resolvedSheet)
                    }
                }
            }
        }
    }

    @Test func `HomeTabBar hairline draws only when Increase Contrast or Reduce Transparency is enabled`() throws {
        #expect(HomeTabs.surfaceHairlineWidth(increaseContrast: false, reduceTransparency: false) == 0)
        #expect(HomeTabs.surfaceHairlineWidth(increaseContrast: false, reduceTransparency: true) == 0.5)
        #expect(HomeTabs.surfaceHairlineWidth(increaseContrast: true, reduceTransparency: false) == 1.5)
        #expect(HomeTabs.surfaceHairlineWidth(increaseContrast: true, reduceTransparency: true) == 1.5)

        func bottomRowDarkPixelCount(increaseContrast: Bool, reduceTransparency: Bool) throws -> Int {
            let bar = HomeTabBar(
                selection: .home,
                onSelect: { _ in },
                reduceTransparencyOverride: reduceTransparency
            )
                .frame(width: 360)
                .background(Color.white)

            let contrast: UIAccessibilityContrast = increaseContrast ? .high : .normal
            let host = UIHostingController(rootView: bar)
            host.safeAreaRegions = []
            host.traitOverrides.accessibilityContrast = contrast
            let fitted = host.sizeThatFits(in: CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
            let size = CGSize(width: 360, height: ceil(fitted.height))
            let window = UIWindow(windowScene: try testWindowScene())
            window.overrideUserInterfaceStyle = .light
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
            let uiImage = UIGraphicsImageRenderer(bounds: host.view.bounds, format: format).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let cgImage = try #require(uiImage.cgImage)
            var buffer = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
            let context = try #require(CGContext(
                data: &buffer,
                width: cgImage.width,
                height: cgImage.height,
                bitsPerComponent: 8,
                bytesPerRow: cgImage.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))

            // Inspect the bottom-most 2pt of the tab bar for the divider stroke.
            let yStart = max(0, cgImage.height - Int(ceil(2.0 * format.scale)))
            var nonWhitePixels = 0
            for y in yStart..<cgImage.height {
                for x in 0..<cgImage.width {
                    let i = (y * cgImage.width + x) * 4
                    let r = Int(buffer[i])
                    let g = Int(buffer[i + 1])
                    let b = Int(buffer[i + 2])
                    if (r + g + b) / 3 < 245 { nonWhitePixels += 1 }
                }
            }
            return nonWhitePixels
        }

        let defaultPixels = try bottomRowDarkPixelCount(increaseContrast: false, reduceTransparency: false)
        let reduceTransparencyPixels = try bottomRowDarkPixelCount(increaseContrast: false, reduceTransparency: true)
        let increaseContrastPixels = try bottomRowDarkPixelCount(increaseContrast: true, reduceTransparency: false)

        #expect(defaultPixels == 0)
        #expect(reduceTransparencyPixels > 100)
        #expect(increaseContrastPixels > reduceTransparencyPixels)
    }
}
