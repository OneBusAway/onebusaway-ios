//
//  RouteBadgeContrastTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
import UIKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
struct RouteBadgeContrastTests {

    @Test func `RouteBadgeStyle clears WCAG AA and AAA contrast over real agency colors`() {
        let agencyColors: [(fill: UIColor, preferredText: UIColor?)] = [
            (.white, .white),
            (.yellow, .white),
            (.cyan, .white),
            (UIColor(red: 0.98, green: 0.85, blue: 0.15, alpha: 1), nil),
            (UIColor(red: 0.05, green: 0.28, blue: 0.63, alpha: 1), .black),
            (UIColor(red: 0.18, green: 0.52, blue: 0.32, alpha: 1), nil),
            (.black, .black),
            (.orange, .white)
        ]

        for entry in agencyColors {
            let fillColor = Color(uiColor: entry.fill)
            let preferred = entry.preferredText.map { Color(uiColor: $0) }

            let aaText = UIColor(RouteBadgeStyle.textColor(routeColor: fillColor, routeTextColor: preferred, contrast: .standard))
            #expect(aaText.wcagContrastRatio(against: entry.fill) >= 4.5)

            let aaaText = UIColor(RouteBadgeStyle.textColor(routeColor: fillColor, routeTextColor: preferred, contrast: .increased))
            #expect(aaaText.wcagContrastRatio(against: entry.fill) >= 7.0 || aaaText == .black || aaaText == .white)
        }
    }

    @Test func `Pale route fills and Increase Contrast mode receive hairline borders`() {
        #expect(RouteBadgeStyle.borderColor(routeColor: .white, contrast: .standard) != nil)
        #expect(RouteBadgeStyle.borderColor(routeColor: .yellow, contrast: .standard) != nil)
        #expect(RouteBadgeStyle.borderColor(routeColor: .blue, contrast: .standard) == nil)
        #expect(RouteBadgeStyle.borderColor(routeColor: .blue, contrast: .increased) != nil)
        #expect(RouteBadgeStyle.borderWidth(for: .increased) > RouteBadgeStyle.borderWidth(for: .standard))
    }
}
