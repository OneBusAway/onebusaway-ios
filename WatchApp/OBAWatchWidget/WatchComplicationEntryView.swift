//
//  WatchComplicationEntryView.swift
//  OBAWatchWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import WidgetKit

struct WatchComplicationEntryView: View {
    let entry: WatchNextDepartureEntry
    let formatters: Formatters

    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.locale) private var locale

    var body: some View {
        switch widgetFamily {
        case .accessoryRectangular:
            rectangularView
        case .accessoryCircular:
            circularView
        case .accessoryInline:
            inlineView
        case .accessoryCorner:
            cornerView
        default:
            rectangularView
        }
    }

    private var item: WatchComplicationTimelineItem { entry.item }

    private var routeLabel: String {
        item.routeShortName ?? item.displayTitle ?? Strings.bookmark
    }

    private var staticCountdownText: String {
        if let minutes = item.minutesUntilDeparture() {
            return minutes == 0
                ? formatters.shortFormattedTime(untilMinutes: 0, temporalState: .present)
                : formatters.shortFormattedTime(untilMinutes: minutes, temporalState: .future)
        }
        if let departureDate = item.nextDepartureDate {
            return formatters.timeFormatter.string(from: departureDate)
        }
        return "--"
    }

    @ViewBuilder
    private func countdownView(font: Font) -> some View {
        if let departureDate = item.nextDepartureDate, departureDate > entry.date {
            TickingCountdownText(
                departure: departureDate,
                font: font,
                color: .primary
            )
        } else {
            Text(verbatim: staticCountdownText)
                .font(font.monospacedDigit())
        }
    }

    private var inlineCountdownText: Text {
        if let departureDate = item.nextDepartureDate, departureDate > entry.date {
            if isLuminanceReduced {
                return Text(verbatim: TickingCountdownText.snapshot(departure: departureDate, now: entry.date, locale: locale))
            }
            return Text(.currentDate, format: TickingCountdownText.tickingFormat(departure: departureDate, locale: locale))
        }
        return Text(verbatim: staticCountdownText)
    }

    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let bookmark = item.bookmark {
                HStack(spacing: 4) {
                    Text(verbatim: item.routeShortName ?? bookmark.name)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.tint.opacity(0.25)))
                        .widgetAccentable()

                    Spacer(minLength: 2)

                    countdownView(font: .headline)
                        .lineLimit(1)
                        .widgetAccentable()
                }

                if let headsign = item.tripHeadsign {
                    Text(verbatim: headsign)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(verbatim: bookmark.stopName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            } else {
                Label {
                    Text(Strings.emptyBookmarkTitle)
                } icon: {
                    Image(systemName: "bus.fill")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var circularView: some View {
        VStack(spacing: 1) {
            if item.bookmark != nil {
                Text(verbatim: routeLabel)
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .widgetAccentable()

                countdownView(font: .caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            } else {
                Image(systemName: "bus.fill")
                    .font(.title3)
                    .widgetAccentable()
            }
        }
    }

    private var inlineView: some View {
        Label {
            if let departureDate = item.nextDepartureDate {
                let clockText = formatters.timeFormatter.string(from: departureDate)
                let combined = Text(verbatim: "\(routeLabel) · ") + inlineCountdownText + Text(verbatim: " (\(clockText))")
                if departureDate > entry.date {
                    combined.accessibilityLabel(
                        Text(verbatim: "\(routeLabel), ")
                            + TickingCountdownText.spokenText(departure: departureDate, isLuminanceReduced: isLuminanceReduced, locale: locale)
                    )
                } else {
                    combined
                }
            } else if item.bookmark != nil {
                Text(verbatim: routeLabel)
            } else {
                Text(Strings.emptyBookmarkTitle)
            }
        } icon: {
            Image(systemName: "bus.fill")
        }
    }

    private var cornerView: some View {
        Group {
            if item.bookmark != nil {
                inlineCountdownText
                    .font(.headline.monospacedDigit())
            } else {
                Text(verbatim: "--")
                    .font(.headline.monospacedDigit())
            }
        }
        .widgetCurvesContent()
        .widgetAccentable()
        .widgetLabel {
            Text(verbatim: item.bookmark != nil ? routeLabel : Strings.emptyBookmarkTitle)
        }
    }
}
