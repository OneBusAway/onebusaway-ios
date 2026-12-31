//
//  RouteListRow.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

/// A route as one list row: a badge in the route's colours, its name, and a line
/// saying where it goes. Picking it shows only that route on the map.
///
/// Shared by Routes on Map, an agency's route list and the saved routes.
struct RouteListRow: View {

    static let badgeSize: CGFloat = 36

    let route: Route
    let subtitle: String?
    /// A saved route's next departures, whose lines replace the subtitle.
    var departures: SavedRouteContent?
    let action: () -> Void

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            HStack(alignment: hasLines ? .top : .center, spacing: 12) {
                badge
                VStack(alignment: .leading, spacing: 2) {
                    Text(route.displayName)
                        .font(.body)
                        .foregroundStyle(.primary)
                    if let subtitle, !hasLines {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let departures {
                        // Read as the row's value, in words.
                        SavedRouteLines(content: departures)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        // A List row's Button colours its label with the accent, and `.primary`
        // and `.secondary` above resolve against it — faint green text.
        .tint(.primary)
        .accessibilityElement(children: .combine)
        .accessibilityValue([Self.spokenMode(for: route), departures?.spokenText].compactMap { $0 }.joined(separator: ". "))
        .accessibilityHint(Strings.routesOnMapRowHint)
    }

    private var hasLines: Bool { departures?.lines.isEmpty == false }

    // MARK: - Badge

    private var routeColor: Color {
        Color(uiColor: route.color ?? ThemeColors.shared.brand)
    }

    @ViewBuilder
    private var badge: some View {
        if Self.showsModeImage(for: route) {
            modeBadge
        } else {
            RouteBadgeView(
                routeShortName: route.shortName,
                routeColor: routeColor,
                routeTextColor: route.textColor.map { Color(uiColor: $0) },
                size: Self.badgeSize
            )
        }
    }

    /// Same size, shape and colours as `RouteBadgeView`, with the mode's image where
    /// the short name would be.
    private var modeBadge: some View {
        let side = Self.badgeSize * scale
        return Image(uiImage: Icons.transportIcon(from: route.routeType))
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .padding(side * 0.22)
            .frame(width: side, height: side)
            .foregroundStyle(RouteBadgeStyle.textColor(
                routeColor: routeColor,
                routeTextColor: route.textColor.map { Color(uiColor: $0) },
                contrast: contrast
            ))
            .background(
                RouteBadgeStyle.backgroundStyle(routeColor: routeColor, contrast: contrast),
                in: RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)
            )
            .accessibilityHidden(true)
    }

    // MARK: - Content rules

    /// A route with no short name gets its mode's image, not an empty coloured box.
    /// Every Washington State Ferries route is like this.
    static func showsModeImage(for route: Route) -> Bool {
        route.shortName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What VoiceOver adds after the name: the mode, only where the row shows the
    /// mode's image. Elsewhere the badge is the route's name, which is already read.
    static func spokenMode(for route: Route) -> String? {
        showsModeImage(for: route) ? Formatters.routeTypeToString(route.routeType) : nil
    }

    /// The values in `parts` that are not blank and not already the row's title,
    /// joined with " · ". Nil when nothing is left.
    static func subtitle(for route: Route, joining parts: [String?]) -> String? {
        let title = route.displayName
        let kept = parts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != title }
        return kept.isEmpty ? nil : kept.joined(separator: " · ")
    }
}
