//
//  WatchRowLayoutMetrics.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI

/// Apple Watch screen width buckets (in points) used to tune row density and
/// spacing across compact (< 184 pt), regular (184–204 pt), and large (≥ 205 pt) displays.
public enum WatchDisplayCaseSize: Equatable, Sendable {
    case compact
    case regular
    case large

    public init(screenWidth: CGFloat) {
        if screenWidth >= 205 {
            self = .large
        } else if screenWidth >= 184 {
            self = .regular
        } else {
            self = .compact
        }
    }
}

/// Adaptive layout parameters for watch list rows across watch sizes and Dynamic Type settings.
public struct WatchRowLayoutMetrics: Equatable, Sendable {
    public let displaySize: WatchDisplayCaseSize
    public let usesStackedLayout: Bool
    public let routeBadgeSize: CGFloat
    public let badgeMaxScale: CGFloat
    public let horizontalSpacing: CGFloat
    public let verticalSpacing: CGFloat
    public let rowVerticalPadding: CGFloat
    public let headsignLineLimit: Int?
    public let stopNameLineLimit: Int?

    public init(
        screenWidth: CGFloat,
        dynamicTypeSize: DynamicTypeSize,
        cardBadge: Bool = false
    ) {
        let displaySize = WatchDisplayCaseSize(screenWidth: screenWidth)
        let usesStackedLayout = dynamicTypeSize.isAccessibilitySize

        self.displaySize = displaySize
        self.usesStackedLayout = usesStackedLayout
        self.badgeMaxScale = 1.5

        switch displaySize {
        case .compact:
            self.routeBadgeSize = cardBadge ? 34 : 30
            self.horizontalSpacing = 6
            self.verticalSpacing = usesStackedLayout ? 6 : 2
            self.rowVerticalPadding = usesStackedLayout ? 5 : 3
            self.headsignLineLimit = usesStackedLayout ? nil : 2
            self.stopNameLineLimit = usesStackedLayout ? nil : 1
        case .regular:
            self.routeBadgeSize = cardBadge ? 36 : 32
            self.horizontalSpacing = 8
            self.verticalSpacing = usesStackedLayout ? 6 : 2
            self.rowVerticalPadding = usesStackedLayout ? 6 : 4
            self.headsignLineLimit = usesStackedLayout ? nil : 2
            self.stopNameLineLimit = usesStackedLayout ? nil : 1
        case .large:
            self.routeBadgeSize = cardBadge ? 40 : 36
            self.horizontalSpacing = 10
            self.verticalSpacing = usesStackedLayout ? 8 : 3
            self.rowVerticalPadding = usesStackedLayout ? 8 : 6
            self.headsignLineLimit = usesStackedLayout ? nil : 3
            self.stopNameLineLimit = usesStackedLayout ? nil : 2
        }
    }
}
