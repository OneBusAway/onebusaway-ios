//
//  WatchTripStopRow.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Width of the marker column, shared by stop rows and run rows so their text
/// lines up.
private let markerColumnWidth: CGFloat = 18

/// One stop on the trip: a marker for the vehicle, the rider's stop or a
/// passed stop, then the name and the scheduled time.
///
/// Only the vehicle marker takes the route's color, and it is drawn the way
/// `RouteBadgeView` draws a badge, so any route color stays legible on the
/// watch's black background. The other markers are neutral.
struct WatchTripStopRow: View {
    let row: TripStopListModel.Row
    let routeColor: Color
    let routeTextColor: Color?
    let formatters: Formatters

    @ScaledMetric(relativeTo: .footnote) private var columnWidth = markerColumnWidth
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 6) {
            marker
                .frame(width: columnWidth)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                    .font(.footnote.weight(row.isUserStop ? .semibold : .regular))
                    .foregroundStyle(row.isPassed ? .secondary : .primary)
                    .lineLimit(2)
                // Side by side when both fit, else stacked: a squeezed time
                // breaks inside itself on the smallest watches.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        timeAndYourStop
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        timeAndYourStop
                    }
                }
                .font(.caption2)
            }
        }
        // VoiceOver can't see the marker or the dimming, so every distinction
        // the row draws is said, in the phone's order.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    @ViewBuilder
    private var timeAndYourStop: some View {
        if let date = row.date {
            Text(formatters.timeFormatter.string(from: date))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        if row.isUserStop {
            Text(Self.yourStop)
                .fontWeight(.semibold)
        }
    }

    @ViewBuilder
    private var marker: some View {
        if row.isVehicleHere {
            Circle()
                .fill(RouteBadgeStyle.backgroundStyle(routeColor: routeColor, contrast: contrast))
                .frame(width: columnWidth, height: columnWidth)
                .overlay {
                    Image(systemName: "bus.fill")
                        .font(.system(size: columnWidth * 0.55))
                        .foregroundStyle(RouteBadgeStyle.textColor(routeColor: routeColor, routeTextColor: routeTextColor, contrast: contrast))
                }
        } else if row.isUserStop {
            Circle()
                .fill(.primary)
                .frame(width: columnWidth * 0.6, height: columnWidth * 0.6)
        } else if row.isPassed {
            Circle()
                .fill(.gray)
                .frame(width: columnWidth * 0.4, height: columnWidth * 0.4)
        } else {
            Circle()
                .strokeBorder(.secondary, lineWidth: 2)
                .frame(width: columnWidth * 0.5, height: columnWidth * 0.5)
        }
    }

    private static let yourStop = OBALoc("trip.your_stop", value: "Your stop", comment: "Trip screen: marks the rider's own stop, on screen and to VoiceOver")

    private var accessibilityLabel: String {
        var clauses = [row.name]
        if let date = row.date {
            clauses.append(formatters.timeFormatter.string(from: date))
        }
        if row.isVehicleHere {
            clauses.append(OBALoc("trip.a11y_vehicle_here", value: "vehicle is here", comment: "VoiceOver clause on the stop the vehicle is currently at"))
        } else if row.isPassed {
            clauses.append(OBALoc("trip.a11y_passed", value: "already passed", comment: "VoiceOver clause on a stop the vehicle has already served"))
        }
        if row.isUserStop {
            clauses.append(Self.yourStop)
        }
        if row.isTerminal {
            clauses.append(OBALoc("trip.a11y_last_stop", value: "last stop", comment: "VoiceOver clause on the final stop of the trip"))
        }
        return clauses.joined(separator: ", ")
    }
}

/// The row standing in for a folded run of stops: the ones the vehicle has
/// passed, or the ones between it and the rider's stop. A tap opens or closes
/// it.
struct WatchTripRunRow: View {
    let group: TripStopListModel.CollapsedGroup
    let isExpanded: Bool
    let onToggle: () -> Void

    @ScaledMetric(relativeTo: .footnote) private var columnWidth = markerColumnWidth

    var body: some View {
        // The accessibility modifiers sit on the button itself, so VoiceOver
        // hears one control with its state.
        Button(action: onToggle) {
            label
        }
        .accessibilityLabel(title)
        // SwiftUI has no expanded-state trait, so the state is the value, as
        // on the phone.
        .accessibilityValue(isExpanded
            ? OBALoc("trip.a11y_expanded", value: "expanded", comment: "VoiceOver value of a folded run of stops whose stops are showing")
            : OBALoc("trip.a11y_collapsed", value: "collapsed", comment: "VoiceOver value of a folded run of stops whose stops are hidden"))
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: "ellipsis")
                .rotationEffect(.degrees(90))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: columnWidth)
            Text(title)
                .font(.footnote)
                .foregroundStyle(group.isPassed ? .secondary : .primary)
            Spacer(minLength: 4)
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    /// "1 passed stop" / "12 passed stops" via `Localizable.stringsdict`.
    private var title: String {
        let format = switch group.kind {
        case .passed:
            OBALoc("trip.run_passed_fmt", value: "Passed stops: %d", comment: "A folded run of stops the vehicle has passed. %d is how many. Plural forms live in Localizable.stringsdict.")
        case .approaching:
            OBALoc("trip.run_approaching_fmt", value: "Stops before yours: %d", comment: "A folded run of stops between the vehicle and the rider's stop. %d is how many. Plural forms live in Localizable.stringsdict.")
        }
        return CountPlural.format(format, count: group.rows.count)
    }
}
