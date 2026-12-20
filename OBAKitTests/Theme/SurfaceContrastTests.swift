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
            for increaseContrast in [false, true] {
                for reduceTransparency in [false, true] {
                    let fill = theme.adaptiveSurfaceFill(
                        isDark: isDark,
                        increaseContrast: increaseContrast,
                        reduceTransparency: reduceTransparency
                    )
                    let resolvedFill = fill.resolvedColor(
                        with: UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
                    )
                    let textCandidate: UIColor = isDark ? .white : .black
                    #expect(textCandidate.wcagContrastRatio(against: resolvedFill) >= 7.0)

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
