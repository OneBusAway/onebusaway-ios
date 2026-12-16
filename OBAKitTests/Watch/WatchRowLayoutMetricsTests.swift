//
//  WatchRowLayoutMetricsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import Testing
@testable import OBAKitCore

@Suite
struct WatchRowLayoutMetricsTests {

    @Test(arguments: [
        (width: CGFloat(162), expected: WatchDisplayCaseSize.compact),
        (width: CGFloat(176), expected: WatchDisplayCaseSize.compact),
        (width: CGFloat(184), expected: WatchDisplayCaseSize.regular),
        (width: CGFloat(198), expected: WatchDisplayCaseSize.regular),
        (width: CGFloat(205), expected: WatchDisplayCaseSize.large),
        (width: CGFloat(211), expected: WatchDisplayCaseSize.large)
    ])
    func `display case size classifies compact regular and large widths`(width: CGFloat, expected: WatchDisplayCaseSize) {
        #expect(WatchDisplayCaseSize(screenWidth: width) == expected)
    }

    @Test(arguments: [
        CGFloat(162), // 40mm
        CGFloat(198), // 45mm
        CGFloat(205)  // 49mm Ultra
    ])
    func `horizontal layout used at default text size and stacked at AXMedium and AX_XXL`(width: CGFloat) {
        let defaultMetrics = WatchRowLayoutMetrics(screenWidth: width, dynamicTypeSize: .large)
        #expect(!defaultMetrics.usesStackedLayout)
        #expect(defaultMetrics.headsignLineLimit != nil)
        #expect(defaultMetrics.stopNameLineLimit != nil)

        for axSize in [DynamicTypeSize.accessibility1, .accessibility2, .accessibility4] {
            let axMetrics = WatchRowLayoutMetrics(screenWidth: width, dynamicTypeSize: axSize)
            #expect(axMetrics.usesStackedLayout)
            #expect(axMetrics.headsignLineLimit == nil)
            #expect(axMetrics.stopNameLineLimit == nil)
            // Capped scale prevents the badge from clipping on narrow 40mm displays.
            #expect(axMetrics.routeBadgeSize * axMetrics.badgeMaxScale < width * 0.45)
        }
    }

    @Test func `49mm Ultra expands badge spacing and line limits compared to 40mm and 45mm`() {
        let compact = WatchRowLayoutMetrics(screenWidth: 162, dynamicTypeSize: .large)
        let standard = WatchRowLayoutMetrics(screenWidth: 198, dynamicTypeSize: .large)
        let ultra = WatchRowLayoutMetrics(screenWidth: 205, dynamicTypeSize: .large)

        #expect(ultra.routeBadgeSize > standard.routeBadgeSize)
        #expect(standard.routeBadgeSize > compact.routeBadgeSize)
        #expect(ultra.horizontalSpacing > standard.horizontalSpacing)
        #expect(ultra.rowVerticalPadding > standard.rowVerticalPadding)
        #expect((ultra.headsignLineLimit ?? 0) > (standard.headsignLineLimit ?? 0))
        #expect((ultra.stopNameLineLimit ?? 0) > (standard.stopNameLineLimit ?? 0))
    }

    @MainActor
    @Test(arguments: [
        (width: CGFloat(162), size: DynamicTypeSize.large),
        (width: CGFloat(162), size: DynamicTypeSize.accessibility1),
        (width: CGFloat(162), size: DynamicTypeSize.accessibility4),
        (width: CGFloat(198), size: DynamicTypeSize.large),
        (width: CGFloat(198), size: DynamicTypeSize.accessibility1),
        (width: CGFloat(198), size: DynamicTypeSize.accessibility4),
        (width: CGFloat(205), size: DynamicTypeSize.large),
        (width: CGFloat(205), size: DynamicTypeSize.accessibility1),
        (width: CGFloat(205), size: DynamicTypeSize.accessibility4)
    ])
    func `RouteBadgeView fits within watch screen bounds across display sizes and dynamic type`(width: CGFloat, size: DynamicTypeSize) {
        let metrics = WatchRowLayoutMetrics(screenWidth: width, dynamicTypeSize: size)
        let view = RouteBadgeView(
            routeShortName: "554",
            routeColor: .blue,
            size: metrics.routeBadgeSize,
            maxScale: metrics.badgeMaxScale
        )
        .environment(\.dynamicTypeSize, size)

        let renderer = ImageRenderer(content: view)
        let image = renderer.uiImage
        #expect(image != nil)
        if let image {
            #expect(image.size.width > 0)
            #expect(image.size.width <= width * 0.45)
        }
    }
}
