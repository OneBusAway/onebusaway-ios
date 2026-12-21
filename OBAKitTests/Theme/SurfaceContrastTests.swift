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

        #expect(HomeTabs.surfaceHairlineWidth(increaseContrast: true) > HomeTabs.surfaceHairlineWidth(increaseContrast: false))
    }
}
