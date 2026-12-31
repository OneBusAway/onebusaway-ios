//
//  WatchBookmarkRow.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

struct WatchBookmarkRow: View {
    let bookmarkArrival: WatchBookmarkArrival
    let formatters: Formatters
    var alerts: [WatchServiceAlert] = []

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var layoutMetrics: WatchRowLayoutMetrics {
        WatchRowLayoutMetrics(screenWidth: WatchScreenMetrics.width, dynamicTypeSize: dynamicTypeSize)
    }

    private var bookmark: WatchBookmark {
        bookmarkArrival.bookmark
    }

    private var arrival: ArrivalDeparture? {
        bookmarkArrival.nextArrival
    }

    /// Offline, once the saved departures have left.
    private var scheduledDeparture: ScheduledDeparture? {
        bookmarkArrival.nextScheduledDeparture
    }

    private var route: Route? {
        arrival?.route ?? scheduledDeparture?.route
    }

    private var routeColor: Color {
        Color(uiColor: route?.color ?? ThemeColors.shared.brand)
    }

    private var routeTextColor: Color? {
        route?.textColor.map { Color(uiColor: $0) }
    }

    private var countdownColor: Color {
        guard let arrival else { return Color.secondary }
        return Color(uiColor: formatters.colorForScheduleStatus(arrival.scheduleStatus))
    }

    private var routeShortName: String {
        bookmark.routeShortName ?? ""
    }

    private var titleText: String {
        if bookmark.isTripBookmark {
            return bookmark.tripHeadsign ?? bookmark.name
        } else {
            return bookmark.name
        }
    }

    var body: some View {
        let metrics = layoutMetrics
        Group {
            if metrics.usesStackedLayout {
                VStack(alignment: .leading, spacing: metrics.verticalSpacing) {
                    if !routeShortName.isEmpty || arrival != nil || scheduledDeparture != nil || !alerts.isEmpty {
                        HStack(alignment: .center, spacing: metrics.horizontalSpacing) {
                            badgeView(metrics: metrics)
                            WatchAlertBadge(alerts: alerts)
                            Spacer(minLength: 4)
                            countdownCluster
                        }
                    }
                    textStack(metrics: metrics)
                }
            } else {
                HStack(alignment: .center, spacing: metrics.horizontalSpacing) {
                    badgeView(metrics: metrics)
                    textStack(metrics: metrics)
                    Spacer(minLength: 4)
                    WatchAlertBadge(alerts: alerts)
                    countdownCluster
                }
            }
        }
        .padding(.vertical, metrics.rowVerticalPadding)
        // The route badge and countdown hide themselves from VoiceOver, so the
        // row speaks for them, as `ArrivalRow` does. The enclosing
        // NavigationLink keeps the button trait.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        // The countdown's color is its only adherence cue; say it. A timetable
        // countdown is marked only by its clock glyph, so say that too. With
        // neither there is no countdown, so no value either.
        .accessibilityValue(arrival.map { formatters.deviationLabel(for: $0) }
            ?? (scheduledDeparture != nil ? Strings.scheduledNotRealTime : ""))
        .accessibilityAddTraits(arrival == nil && scheduledDeparture == nil ? [] : .updatesFrequently)
    }

    @ViewBuilder
    private func badgeView(metrics: WatchRowLayoutMetrics) -> some View {
        if !routeShortName.isEmpty {
            WatchAmbientRouteBadge(
                routeShortName: routeShortName,
                routeColor: routeColor,
                routeTextColor: routeTextColor,
                size: metrics.routeBadgeSize,
                maxScale: metrics.badgeMaxScale
            )
        }
    }

    private func textStack(metrics: WatchRowLayoutMetrics) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(titleText)
                .font(.caption)
                .lineLimit(metrics.headsignLineLimit)
                .fixedSize(horizontal: false, vertical: metrics.usesStackedLayout)
            Text(bookmark.stopName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(metrics.stopNameLineLimit)
                .fixedSize(horizontal: false, vertical: metrics.usesStackedLayout)
            if let savedText {
                // Not truncated: the save time is at the end.
                Text(savedText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var countdownCluster: some View {
        if let arrival {
            // A single-child stack lays out exactly as the bare countdown,
            // so the row is unchanged unless the glyph is drawn.
            HStack(spacing: 2) {
                // Schedule-only countdowns already carry a clock glyph.
                if differentiateWithoutColor, arrival.predicted, bookmarkArrival.savedAt == nil {
                    Image(systemName: arrival.scheduleStatus.differentiateWithoutColorGlyphName(isRealTime: true))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(countdownColor)
                        .accessibilityHidden(true)
                }
                CountdownView(
                    departure: arrival.arrivalDepartureDate,
                    // A saved prediction is no longer live.
                    isRealTime: arrival.predicted && bookmarkArrival.savedAt == nil,
                    color: countdownColor,
                    emphasized: false
                )
            }
        } else if let scheduledDeparture {
            // A timetable time has no prediction: grey, with the clock glyph.
            CountdownView(departure: scheduledDeparture.date, isRealTime: false, color: .secondary, emphasized: false)
        }
    }

    /// "Offline, saved 8:47 PM" while the departure shown is a saved one, or
    /// "Offline, scheduled times" once it comes from the saved timetable, as
    /// the phone's bookmark cards say. `nil` while live.
    private var savedText: String? {
        guard let savedAt = bookmarkArrival.savedAt else { return nil }
        if arrival == nil, scheduledDeparture != nil {
            return OBALoc("bookmarks.offline_timetable", value: "Offline, scheduled times", comment: "Shown on a bookmark row when the watch is offline, the departures it saved have all left, and the time shown comes from the stop's saved timetable instead.")
        }
        let format = OBALoc("bookmarks.offline_saved_fmt", value: "Offline, saved %@", comment: "Shown on a bookmark row when the watch is offline and the departure shown is the last one it saved. The placeholder is the time it was saved, e.g. 'Offline, saved 8:42 AM'.")
        return String(format: format, savedAtString(savedAt))
    }

    /// The save time, with the date in front when it wasn't today, so
    /// "8:42 AM" can't be mistaken for this morning.
    private func savedAtString(_ savedAt: Date) -> String {
        var calendar = Calendar.current
        calendar.timeZone = formatters.timeFormatter.timeZone
        if calendar.isDateInToday(savedAt) {
            return formatters.timeFormatter.string(from: savedAt)
        }
        let formatter = DateFormatter()
        formatter.locale = formatters.timeFormatter.locale
        formatter.timeZone = formatters.timeFormatter.timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: savedAt)
    }

    /// Route and title, stop name, then time until the next arrival when there
    /// is one — the same order the row draws them in.
    private var accessibilityLabel: String {
        var clauses: [String] = []
        if !routeShortName.isEmpty, bookmark.isTripBookmark, let headsign = bookmark.tripHeadsign {
            clauses.append(RouteDirectionBadge.accessibilityLabel(routeShortName: routeShortName, headsign: headsign))
        } else {
            clauses.append(contentsOf: [routeShortName, titleText].filter { !$0.isEmpty })
        }
        if !bookmark.stopName.isEmpty {
            clauses.append(bookmark.stopName)
        }
        if let arrival {
            clauses.append(formatters.formattedTime(until: arrival))
        } else if let scheduledDeparture {
            let minutes = scheduledDeparture.minutes
            clauses.append(formatters.formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: minutes, temporalState: minutes == 0 ? .present : .future))
        }
        if let highestSeverity = alerts.map(\.severity).max() {
            let alertClause = alerts.count == 1
                ? highestSeverity.localizedTitle
                : CountPlural.format(
                    OBALoc("alerts.banner_count_fmt", value: "%d Service Alerts", comment: "Banner title showing how many active service alerts affect a stop on Apple Watch"),
                    count: alerts.count
                )
            clauses.append(alertClause)
        }
        if let savedText {
            clauses.append(savedText)
        }
        return clauses.joined(separator: ", ")
    }
}
