//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI

/// Rounded-square route identity badge. Public so the widget extension can use it.
///
/// Text color and fill are decided by `RouteBadgeStyle` (WCAG-aware; see
/// docs/superpowers/specs/2026-07-20-stop-ui-accessibility-design.md).
/// Currently consumed by the trip Live Activity and in-app bookmark cards,
/// neither of which is subject to widget `accented`/`vibrant` tinting; if
/// this badge is ever placed in a timeline widget, the color logic only
/// matters in `fullColor` rendering. Neither current consumer passes
/// `routeTextColor`, so the agency-color path is exercised only by the stop
/// page's separate badge.
public struct RouteBadgeView: View {
    public let routeShortName: String
    public let routeColor: Color
    public var routeTextColor: Color?
    public var size: CGFloat = 44
    public var maxScale: CGFloat?

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.colorSchemeContrast) private var contrast

    public init(routeShortName: String, routeColor: Color, routeTextColor: Color? = nil, size: CGFloat = 44, maxScale: CGFloat? = nil) {
        self.routeShortName = routeShortName
        self.routeColor = routeColor
        self.routeTextColor = routeTextColor
        self.size = size
        self.maxScale = maxScale
    }

    private var effectiveScale: CGFloat {
        if let maxScale {
            return min(scale, maxScale)
        }
        return scale
    }

    private var resolvedTextColor: Color {
        RouteBadgeStyle.textColor(routeColor: routeColor, routeTextColor: routeTextColor, contrast: contrast)
    }

    private var backgroundStyle: AnyShapeStyle {
        RouteBadgeStyle.backgroundStyle(routeColor: routeColor, contrast: contrast)
    }

    private var borderColor: Color? {
        RouteBadgeStyle.borderColor(routeColor: routeColor, contrast: contrast)
    }

    public var body: some View {
        let clampedScale = effectiveScale
        let shape = RoundedRectangle(cornerRadius: size * clampedScale * 0.28, style: .continuous)
        Text(routeShortName)
            .font(.system(size: (routeShortName.count <= 2 ? 18 : 13) * clampedScale, weight: .heavy))
            .monospacedDigit()
            .foregroundStyle(resolvedTextColor)
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .frame(width: size * clampedScale, height: size * clampedScale)
            .background(backgroundStyle, in: shape)
            .overlay {
                if let borderColor {
                    shape.strokeBorder(borderColor, lineWidth: RouteBadgeStyle.borderWidth(for: contrast))
                }
            }
            .accessibilityHidden(true)
    }
}
