//
//  ArrivalRow.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

struct ArrivalRow: View {
    let arrival: ArrivalDeparture
    let formatters: Formatters
    let hasFreshArrivals: Bool

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var layoutMetrics: WatchRowLayoutMetrics {
        WatchRowLayoutMetrics(screenWidth: WatchScreenMetrics.width, dynamicTypeSize: dynamicTypeSize)
    }

    private var headsign: String {
        arrival.tripHeadsign ?? arrival.routeShortName
    }

    private var routeColor: Color {
        Color(uiColor: arrival.route?.color ?? ThemeColors.shared.brand)
    }

    private var routeTextColor: Color? {
        arrival.route?.textColor.map { Color(uiColor: $0) }
    }

    private var countdownColor: Color {
        Color(uiColor: formatters.colorForScheduleStatus(arrival.scheduleStatus))
    }

    var body: some View {
        let metrics = layoutMetrics
        let occupancy = WatchDepartureCrowding.occupancy(for: arrival, hasFreshArrivals: hasFreshArrivals)
        VStack(alignment: .leading, spacing: metrics.verticalSpacing) {
            if metrics.usesStackedLayout {
                stacked(metrics: metrics)
            } else {
                // Side by side while the time and the countdown each fit on
                // one line, stacked otherwise. On a 40mm watch, or at the
                // largest text sizes, the column beside the badge was
                // narrower than "10:06 PM" and split it into "10:06 P" and "M".
                ViewThatFits(in: .horizontal) {
                    sideBySide(metrics: metrics)
                    stacked(metrics: metrics)
                }
            }
            if let occupancy {
                OccupancyBadge(occupancy: occupancy, font: .caption2)
            }
        }
        .padding(.vertical, metrics.rowVerticalPadding)
        .obaWristDownAdapted()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            String(
                format: OBALoc("arrivals.row.a11y_fmt", value: "%1$@ to %2$@, %3$@", comment: "VoiceOver: route, headsign, time until departure"),
                arrival.routeShortName, headsign, formatters.formattedTime(until: arrival)
            )
        )
        // The countdown's color is the row's only visual adherence cue unless
        // Differentiate Without Color adds a glyph, and color is inaudible: say it ("2 min late", "Scheduled/not real-time").
        .accessibilityValue(
            [formatters.deviationLabel(for: arrival), occupancy.map(OccupancyBadge.localizedDescription)]
                .compactMap { $0 }
                .formatted(.list(type: .and, width: .narrow))
        )
        // A focused row re-speaks as its countdown ticks.
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func sideBySide(metrics: WatchRowLayoutMetrics) -> some View {
        HStack(alignment: .center, spacing: metrics.horizontalSpacing) {
            badgeView(metrics: metrics)
            headsignAndTime(metrics: metrics)
            Spacer(minLength: 4)
            countdownCluster
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func stacked(metrics: WatchRowLayoutMetrics) -> some View {
        VStack(alignment: .leading, spacing: metrics.verticalSpacing) {
            HStack(alignment: .center, spacing: metrics.horizontalSpacing) {
                badgeView(metrics: metrics)
                Spacer(minLength: 4)
                countdownCluster
            }
            headsignAndTime(metrics: metrics)
        }
    }

    private func badgeView(metrics: WatchRowLayoutMetrics) -> some View {
        WatchAmbientRouteBadge(
            routeShortName: arrival.routeShortName,
            routeColor: routeColor,
            routeTextColor: routeTextColor,
            size: metrics.routeBadgeSize,
            maxScale: metrics.badgeMaxScale
        )
    }

    private func headsignAndTime(metrics: WatchRowLayoutMetrics) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(headsign)
                .font(.caption)
                .lineLimit(metrics.headsignLineLimit)
                .fixedSize(horizontal: false, vertical: metrics.usesStackedLayout)
                // Wraps to whatever width is left, so only the time and the
                // countdown decide whether the row fits side by side.
                .frame(idealWidth: 0)
            Text(formatters.timeFormatter.string(from: arrival.arrivalDepartureDate))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var countdownCluster: some View {
        // A single-child stack lays out exactly as the bare countdown, so
        // the row is unchanged unless the glyph is drawn.
        HStack(spacing: 2) {
            // Schedule-only countdowns already carry a clock glyph.
            if differentiateWithoutColor, arrival.predicted {
                Image(systemName: arrival.scheduleStatus.differentiateWithoutColorGlyphName(isRealTime: true))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(countdownColor)
                    .accessibilityHidden(true)
            }
            CountdownView(departure: arrival.arrivalDepartureDate, isRealTime: arrival.predicted, color: countdownColor, emphasized: false)
        }
    }
}
