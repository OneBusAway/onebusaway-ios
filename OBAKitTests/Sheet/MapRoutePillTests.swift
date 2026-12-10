//
//  MapRoutePillTests.swift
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

@Suite(.serialized)
@MainActor
final class MapRoutePillTests: OBATestCase {

    // MARK: - Font Capping & Caching

    @Test func `font(for:) caps growth at maximumDynamicTypeSize`() {
        let xLargeFont = MapRoutePill.font(for: .xLarge)
        let xxLargeFont = MapRoutePill.font(for: .xxLarge)
        let xxxLargeFont = MapRoutePill.font(for: .xxxLarge)
        let accessibilityFont = MapRoutePill.font(for: .accessibility3)

        #expect(xxLargeFont.pointSize == xLargeFont.pointSize)
        #expect(xxxLargeFont.pointSize == xLargeFont.pointSize)
        #expect(accessibilityFont.pointSize == xLargeFont.pointSize)
    }

    @Test func `font(for:) scales monotonically below maximumDynamicTypeSize`() {
        let smallFont = MapRoutePill.font(for: .small)
        let largeFont = MapRoutePill.font(for: .large)
        let xLargeFont = MapRoutePill.font(for: .xLarge)

        #expect(smallFont.pointSize < largeFont.pointSize)
        #expect(largeFont.pointSize <= xLargeFont.pointSize)
    }

    @Test func `font(for:) returns cached instance for repeated queries`() {
        let first = MapRoutePill.font(for: .medium)
        let second = MapRoutePill.font(for: .medium)
        #expect(first === second)
    }

    // MARK: - Size Estimation

    @Test func `estimatedSize(for:dynamicTypeSize:) increases with segment count and overflow`() {
        let single = MapRouteLabel(routeNames: ["40"], overflowCount: 0)
        let multi = MapRouteLabel(routeNames: ["40", "65", "372"], overflowCount: 0)
        let withOverflow = MapRouteLabel(routeNames: ["40", "65", "372"], overflowCount: 2)

        let singleSize = MapRoutePill.estimatedSize(for: single, dynamicTypeSize: .large)
        let multiSize = MapRoutePill.estimatedSize(for: multi, dynamicTypeSize: .large)
        let overflowSize = MapRoutePill.estimatedSize(for: withOverflow, dynamicTypeSize: .large)

        #expect(singleSize.width > 0)
        #expect(singleSize.height > 0)
        #expect(multiSize.width > singleSize.width)
        #expect(overflowSize.width > multiSize.width)
        #expect(singleSize.height == multiSize.height)
        #expect(multiSize.height == overflowSize.height)
    }

    @Test func `estimatedSize(for:dynamicTypeSize:) caps height and width above xLarge`() {
        let label = MapRouteLabel(routeNames: ["65", "75"], overflowCount: 1)
        let xLargeSize = MapRoutePill.estimatedSize(for: label, dynamicTypeSize: .xLarge)
        let accessibilitySize = MapRoutePill.estimatedSize(for: label, dynamicTypeSize: .accessibility5)

        #expect(accessibilitySize == xLargeSize)
    }

    @Test func `estimatedSize(for:dynamicTypeSize:) accounts for horizontal and vertical padding`() {
        let label = MapRouteLabel(routeNames: ["8"], overflowCount: 0)
        let font = MapRoutePill.font(for: .large)
        let size = MapRoutePill.estimatedSize(for: label, dynamicTypeSize: .large)

        #expect(size.width > MapRoutePill.horizontalPadding * 2)
        #expect(size.height == ceil(font.lineHeight) + MapRoutePill.verticalPadding * 2)
    }

    // MARK: - Hosted Rendering & mapPinLabel

    @Test(arguments: [
        ColorSchemeContrast.standard,
        ColorSchemeContrast.increased,
    ])
    func `MapRoutePill renders hosted view across contrast modes`(contrast: ColorSchemeContrast) {
        let label = MapRouteLabel(routeNames: ["65", "75", "372"], overflowCount: 2)
        let view = MapRoutePill(label: label)
            .environment(\.colorSchemeContrast, contrast)
            .environment(\.displayScale, 3.0)
            .environment(\.dynamicTypeSize, .large)

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 100)
        host.view.layoutIfNeeded()

        let fitted = host.sizeThatFits(in: CGSize(width: 320, height: 100))
        #expect(fitted.width > 0)
        #expect(fitted.height > 0)
    }

    @Test(arguments: [
        MapStopLabelPlacement.below,
        MapStopLabelPlacement.above,
        MapStopLabelPlacement.left,
        MapStopLabelPlacement.right,
        MapStopLabelPlacement.hidden,
    ])
    func `mapPinLabel attaches without expanding pin frame across all placements`(placement: MapStopLabelPlacement) {
        let label = MapRouteLabel(routeNames: ["40"], overflowCount: 0)
        let pin = Circle()
            .frame(width: 24, height: 24)
            .mapPinLabel(
                placement: placement,
                gap: 6,
                contentLayoutDirection: .rightToLeft
            ) {
                MapRoutePill(label: label)
            }

        let host = UIHostingController(rootView: pin)
        host.view.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        host.view.layoutIfNeeded()

        let fitted = host.sizeThatFits(in: CGSize(width: 200, height: 200))
        #expect(fitted.width == 24)
        #expect(fitted.height == 24)
    }
}
