//
//  WatchAmbientModifier.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Adapts a watch screen or row for Always-On Display (`isLuminanceReduced`).
struct WatchAmbientModifier: ViewModifier {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let dimContent: Bool

    func body(content: Content) -> some View {
        let style = WatchAmbientStyle(isLuminanceReduced: isLuminanceReduced)
        content
            .opacity(dimContent ? style.contentOpacity : 1.0)
            .transaction { transaction in
                if style.pausesLiveUpdates {
                    transaction.animation = nil
                }
            }
    }
}

extension View {
    /// Applies wrist-down luminance adaptation (dimmed opacity and suppressed animations)
    /// when `@Environment(\.isLuminanceReduced)` is `true`.
    func obaWristDownAdapted(dimContent: Bool = true) -> some View {
        modifier(WatchAmbientModifier(dimContent: dimContent))
    }
}

/// Route badge that renders full-color solid fill on wrist-up and switches to a
/// dimmed outlined badge on Always-On Display wrist-down (`isLuminanceReduced`).
struct WatchAmbientRouteBadge: View {
    let routeShortName: String
    let routeColor: Color
    var routeTextColor: Color?
    var size: CGFloat = 44
    var maxScale: CGFloat?

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private var effectiveScale: CGFloat {
        if let maxScale {
            return min(scale, maxScale)
        }
        return scale
    }

    var body: some View {
        if isLuminanceReduced {
            let style = WatchAmbientStyle(isLuminanceReduced: true)
            let clampedScale = effectiveScale
            let cornerRadius = size * clampedScale * 0.28
            Text(routeShortName)
                .font(.system(size: (routeShortName.count <= 2 ? 18 : 13) * clampedScale, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(style.contentOpacity))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .frame(width: size * clampedScale, height: size * clampedScale)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(routeColor.opacity(style.badgeFillOpacity))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(routeColor.opacity(style.badgeBorderOpacity), lineWidth: style.badgeBorderLineWidth)
                )
                .accessibilityHidden(true)
        } else {
            RouteBadgeView(
                routeShortName: routeShortName,
                routeColor: routeColor,
                routeTextColor: routeTextColor,
                size: size,
                maxScale: maxScale
            )
        }
    }
}
