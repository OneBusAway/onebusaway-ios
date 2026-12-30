//
//  BookmarkServiceAlerts.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

extension BookmarkRowViewModel {
    /// What the row's alert line says: the alert's title, or with more than
    /// one, how many there are.
    var serviceAlertsTitle: String? {
        guard let first = serviceAlerts.first else { return nil }
        return serviceAlerts.count == 1 ? first.displayTitle : ServiceAlertsSection.summaryTitle(count: serviceAlerts.count)
    }

    /// `base` with the row's alerts after it: "Service Alert, Stop closed", or
    /// "2 service alerts, Stop closed", their count and the first one's title.
    /// Said once, after the departures, as the row shows them. The row's alert
    /// line is inside the row's single element, so it adds nothing of its own.
    func accessibilityValue(base: String?) -> String {
        guard let first = serviceAlerts.first else { return base ?? "" }
        let count = serviceAlerts.count == 1 ? Strings.serviceAlert : ServiceAlertsSection.summaryTitle(count: serviceAlerts.count)
        let sentence = Self.endingSentence("\(count), \(first.displayTitle)")
        guard let base, !base.isEmpty else { return sentence }
        return base.hasSuffix(".") ? "\(base) \(sentence)" : "\(base). \(sentence)"
    }

    /// `text` with a full stop, unless an alert's title already ends with one.
    private static func endingSentence(_ text: String) -> String {
        guard let last = text.last, !".!?…。！？".contains(last) else { return text }
        return text + "."
    }
}

/// A Bookmarks row's alert line, under its departures: the alert mark and the
/// alert's title, or how many alerts there are. A tap opens the alert, or with
/// several, a menu of them, and never the stop the rest of the row opens.
struct BookmarkAlertLine: View {
    let row: BookmarkRowViewModel
    let onSelect: (AgencyAlert) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if let title = row.serviceAlertsTitle {
            ServiceAlertPicker(alerts: row.serviceAlerts, onSelect: onSelect) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    ServiceAlertGlyph()
                    Text(title)
                        // Not `.primary`, which in a List button is the tint.
                        .foregroundStyle(Color(uiColor: .label))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .multilineTextAlignment(.leading)
                }
                .font(.footnote)
                .frame(maxWidth: .infinity, minHeight: GlassCircleMetrics.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            // Borderless, so a List takes only this line's taps for it, not
            // the whole row's.
            .buttonStyle(.borderless)
            .menuStyle(.button)
        }
    }
}

/// A home bookmark card's alert mark, beside its badge. The card is itself a
/// button, so the mark's target is a control of its own laid over the glyph:
/// 44 points square, in the space above the card's name, which it never covers,
/// and taking only its own taps from the card.
struct BookmarkAlertMark: View {
    let alerts: [AgencyAlert]

    /// The height of the row the mark sits in: the card's badge.
    let rowHeight: CGFloat

    /// The space between that row and the name under it.
    let spacingBelow: CGFloat

    let onSelect: (AgencyAlert) -> Void

    /// How far the target moves up so its bottom stays out of the name, with a
    /// badge too short to centre 44 points on.
    static func targetLift(rowHeight: CGFloat, spacingBelow: CGFloat) -> CGFloat {
        max(0, (GlassCircleMetrics.minimumTouchTarget - rowHeight) / 2 - spacingBelow)
    }

    var body: some View {
        ServiceAlertGlyph()
            .font(.subheadline)
            .frame(height: rowHeight)
            .overlay {
                ServiceAlertPicker(alerts: alerts, onSelect: onSelect) {
                    Color.clear
                        .frame(minWidth: GlassCircleMetrics.minimumTouchTarget, minHeight: GlassCircleMetrics.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(y: -Self.targetLift(rowHeight: rowHeight, spacingBelow: spacingBelow))
            }
    }
}
