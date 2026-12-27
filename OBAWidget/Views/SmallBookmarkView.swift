//
//  SmallBookmarkView.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import WidgetKit

/// The `.systemSmall` bookmarks widget, which StandBy shows too: the first
/// bookmark, its next departure as a large countdown, and the two after it.
/// Tapping it opens the stop.
///
/// Lit, the countdowns tick by themselves. Dimmed (`isLuminanceReduced`), a
/// ticking `Text` draws as a placeholder, so each countdown is drawn as it
/// reads at the entry's date, and `CountdownTimelinePlanner` adds an entry
/// each time the large one changes. In a bus's final minute the lit screen
/// draws that text too, so both read "NOW".
struct SmallBookmarkView: View {
    let entry: BookmarkEntry
    let formatters: Formatters

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode
    /// The countdown's tint is otherwise its only adherence cue.
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        if let bookmark = entry.bookmarks.first {
            bookmarkView(SmallBookmarkWidgetContent(
                title: bookmark.name,
                departures: entry.departures[bookmark.id],
                scheduledDepartures: entry.scheduledDepartures[bookmark.id],
                at: entry.date,
                formatters: formatters,
                hasVerifiedDepartureWindow: entry.hasVerifiedDepartureWindow
            ))
            // A small widget is one tap target, so it opens the stop, as a row of the larger one does.
            .widgetURL(URLSchemeRouter(scheme: Bundle.main.extensionURLScheme!)
                .encodeViewBookmark(bookmark))
        } else {
            Text(entry.emptyStateMessage)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bookmarkView(_ content: SmallBookmarkWidgetContent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            header(title: content.title)

            Spacer(minLength: 4)

            switch content.body {
            case .departures(let departures):
                departuresView(departures)
            case .message(let message):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(title: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .lineLimit(2)

            Spacer(minLength: 0)

            // The larger widget says this in its header, which this one has no room for.
            if let savedAt = entry.savedAt {
                Image(systemName: "clock")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(WidgetStrings.offlineSaved(at: formatters.timeFormatter.string(from: savedAt)))
            }
        }
    }

    @ViewBuilder
    private func departuresView(_ departures: [SmallBookmarkWidgetContent.Departure]) -> some View {
        if let next = departures.first {
            VStack(alignment: .leading, spacing: 0) {
                Text(next.routeAndHeadsign)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if differentiateWithoutColor {
                        // Decorative: the label already speaks the status.
                        Image(systemName: next.scheduleStatus.differentiateWithoutColorGlyphName(isRealTime: next.isRealTime))
                            .font(.footnote)
                            .foregroundStyle(color(for: next))
                    }
                    countdown(next, font: .system(.title, design: .rounded, weight: .bold))
                }
                .widgetAccentable()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(next.accessibilityLabel)
        }

        ForEach(departures.dropFirst()) { departure in
            HStack(spacing: 4) {
                Text(departure.routeAndHeadsign)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                countdown(departure, font: .caption.weight(.bold))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(departure.accessibilityLabel)
        }
    }

    @ViewBuilder
    private func countdown(_ departure: SmallBookmarkWidgetContent.Departure, font: Font) -> some View {
        if isLuminanceReduced || departure.isDue {
            Text(verbatim: departure.countdownText)
                .font(font)
                .monospacedDigit()
                .foregroundStyle(color(for: departure))
                .lineLimit(1)
        } else {
            TickingCountdownText(departure: departure.date, font: font, color: color(for: departure))
                .minimumScaleFactor(0.75)
        }
    }

    /// The schedule status color in full color. Tinted, accented and vibrant
    /// modes replace colors anyway, and gray on them would only read as dimmed.
    private func color(for departure: SmallBookmarkWidgetContent.Departure) -> Color {
        guard widgetRenderingMode == .fullColor else { return .primary }
        return Color(formatters.colorForScheduleStatus(departure.scheduleStatus))
    }
}
