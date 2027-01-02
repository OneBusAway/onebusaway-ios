//
//  TripStopListView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Every stop on the trip, as a line-and-dot timeline with arrival times.
///
/// Shares its visual language with `ApproachTimelineView` — gray behind the
/// vehicle, route color ahead, a filled dot carrying the transport glyph at the
/// vehicle's position — but not its code: that view windows to five stops,
/// where this one keeps every stop reachable and folds the passed stops and a
/// long approach into rows the rider can expand (`TripStopRunRow`, #1576).
///
/// When the vehicle runs another trip before or after this one, a row for it
/// sits above the first stop or below the last, and the line runs on into it.
struct TripStopListView: View {
    let model: TripStopListModel
    let adjacentTrips: TripAdjacentTrips
    /// Which of `adjacentTrips` is loading, for its row's spinner.
    let loadingAdjacentTrip: TripAdjacentTrips.Order?
    let routeColor: Color
    let routeType: Route.RouteType
    let onSelect: (TripStopListModel.Row) -> Void
    let onSelectAdjacentTrip: (TripAdjacentTrips.Order) -> Void

    @AppStorage(UserDefaultsStore.stopTripCompactModeKey) private var compactMode = false

    /// Runs the rider has opened. Every run starts collapsed (#1576).
    @State private var expandedGroups: Set<TripStopListModel.CollapsedGroup.ID> = []

    static func transferWindowBadgeTitle(for feasibility: TransferContext.Feasibility) -> String {
        switch feasibility {
        case .comfortable(let minutes):
            return String.localizedStringWithFormat(
                OBALoc("trip.transfer.comfortable_fmt", value: "%d min transfer", comment: "Transfer window label when connection has comfortable slack."),
                minutes
            )
        case .tight(let minutes):
            return String.localizedStringWithFormat(
                OBALoc("trip.transfer.tight_fmt", value: "%d min tight transfer", comment: "Transfer window label when connection has tight slack."),
                minutes
            )
        case .missed:
            return OBALoc("trip.transfer.missed", value: "Missed connection", comment: "Transfer window label when connecting bus departs before arrival.")
        }
    }

    static func transferWindowSymbolName(for feasibility: TransferContext.Feasibility) -> String {
        switch feasibility {
        case .comfortable: "checkmark.circle.fill"
        case .tight: "exclamationmark.triangle.fill"
        case .missed: "xmark.octagon.fill"
        }
    }

    static func transferWindowColor(for feasibility: TransferContext.Feasibility) -> Color {
        switch feasibility {
        case .comfortable: Color(uiColor: .systemGreen)
        case .tight: Color(uiColor: .systemOrange)
        case .missed: Color(uiColor: .systemRed)
        }
    }

    var body: some View {
        let items = model.items(expanded: expandedGroups)
        // The line from the trip before into the first stop is behind the vehicle
        // once the vehicle is anywhere on this trip.
        let previousTripIsSpent = model.vehicleIndex != nil

        // Lazy because a long trip runs to sixty-odd stops and only a handful
        // are ever on screen.
        LazyVStack(spacing: 0) {
            if let previous = adjacentTrips.previous {
                TripAdjacentTripRow(
                    row: previous,
                    isLoading: loadingAdjacentTrip == .previous,
                    lineIsSpent: previousTripIsSpent,
                    routeColor: routeColor,
                    compactMode: compactMode,
                    onSelect: { onSelectAdjacentTrip(.previous) }
                )
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                // The connector into a line takes its color from the line above.
                let segmentAboveIsSpent = index > 0 ? items[index - 1].isPassed : previousTripIsSpent
                let isFirst = index == 0 && adjacentTrips.previous == nil
                let isLast = index == items.count - 1 && adjacentTrips.next == nil
                switch item {
                case .stop(let row):
                    TripStopRow(
                        row: row,
                        isFirst: isFirst,
                        isLast: isLast,
                        segmentAboveIsSpent: segmentAboveIsSpent,
                        routeColor: routeColor,
                        routeType: routeType,
                        compactMode: compactMode,
                        onSelect: { onSelect(row) }
                    )
                case .group(let group, let isExpanded):
                    TripStopRunRow(
                        group: group,
                        isExpanded: isExpanded,
                        isFirst: isFirst,
                        segmentAboveIsSpent: segmentAboveIsSpent,
                        routeColor: routeColor,
                        compactMode: compactMode,
                        onToggle: { toggle(group) }
                    )
                }
            }
            if let next = adjacentTrips.next {
                TripAdjacentTripRow(
                    row: next,
                    isLoading: loadingAdjacentTrip == .next,
                    // Like every segment, the color of the stop above it: the last.
                    lineIsSpent: items.last?.isPassed ?? false,
                    routeColor: routeColor,
                    compactMode: compactMode,
                    onSelect: { onSelectAdjacentTrip(.next) }
                )
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private func toggle(_ group: TripStopListModel.CollapsedGroup) {
        withAnimation(.snappy) {
            if expandedGroups.remove(group.id) == nil {
                expandedGroups.insert(group.id)
            }
        }
    }
}

/// One stop. Its own `View` type so SwiftUI can skip rows whose values haven't
/// changed when the vehicle advances — on a sixty-stop trip a refresh moves two
/// rows, not all of them.
struct TripStopRow: View {
    let row: TripStopListModel.Row
    let isFirst: Bool
    let isLast: Bool
    /// Whether the connector coming down into this row is behind the vehicle.
    /// A row can't work this out alone: the segment's color belongs to the stop
    /// above it, not to this one.
    let segmentAboveIsSpent: Bool
    let routeColor: Color
    let routeType: Route.RouteType
    let compactMode: Bool
    let onSelect: () -> Void

    @Environment(\.obaFormatters) private var formatters
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .body) private var stopDotSize: CGFloat = 10
    @ScaledMetric(relativeTo: .body) private var userDotSize: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var vehicleDotSize = TripStopRailMetrics.width
    @ScaledMetric(relativeTo: .body) private var lineWidth = TripStopRailMetrics.lineWidth

    /// Dimmed once the bus is past or outside the shared ride. The vehicle's own
    /// stop stays active — it is where the rider's attention belongs.
    private var isBehind: Bool {
        (row.isPassed && !row.isVehicleHere) || (row.isOutsideRide && !row.isVehicleHere)
    }

    var body: some View {
        HStack(spacing: 12) {
            connector
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        name
                        Spacer(minLength: 8)
                        time
                    }
                    if let feasibility = row.transferFeasibility {
                        // Only the symbol takes the status colour: as text,
                        // systemGreen and systemOrange are about 2.2:1 on a
                        // light row, and the symbol's shape already differs.
                        Label {
                            Text(TripStopListView.transferWindowBadgeTitle(for: feasibility))
                                .foregroundStyle(.primary)
                        } icon: {
                            Image(systemName: TripStopListView.transferWindowSymbolName(for: feasibility))
                                .foregroundStyle(TripStopListView.transferWindowColor(for: feasibility))
                        }
                        .font(.caption.weight(.medium))
                    }
                }
                .padding(.vertical, StopTripSpacing.stopRowVertical(compactMode))
                // The rule stops short of the connector so the line reads as
                // continuous through the whole list.
                if !isLast {
                    Divider()
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        // `.onTapGesture` is invisible to assistive tech; without this the row
        // announces "button" and activating it does nothing.
        .accessibilityAction { onSelect() }
    }

    /// The stop's name, with the time under it at accessibility sizes. Beside the
    /// name, the time's fixed width left the name two letters a line at AX5.
    private var name: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.name)
                .font(.subheadline.weight((row.isUserStop || row.isBoardingStop) ? .heavy : .regular))
                .foregroundStyle(isBehind ? Color(uiColor: .tertiaryLabel) : .primary)
                // No limit at accessibility sizes, where the name has the row's width.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            if dynamicTypeSize.isAccessibilitySize {
                timeText
            }
        }
    }

    /// The time beside the name, below the accessibility sizes; see `name`.
    @ViewBuilder
    private var time: some View {
        if !dynamicTypeSize.isAccessibilitySize {
            timeText
        }
    }

    @ViewBuilder
    private var timeText: some View {
        if let date = row.date {
            Text(formatters.timeFormatter.string(from: date))
                .font(.subheadline)
                .foregroundStyle(isBehind ? Color(uiColor: .tertiaryLabel) : .secondary)
                .monospacedDigit()
                // When the row runs out of width the HStack was breaking this
                // column mid-token: "6:04 PM" set as "6:04 P" over "M". A clock
                // time is one indivisible glyph run, so it takes its intrinsic
                // width and the stop name (which wraps on word boundaries) absorbs
                // the shortfall instead.
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    // MARK: - Connector

    private var connector: some View {
        TripStopRail(
            isFirst: isFirst,
            isLast: isLast,
            aboveIsSpent: segmentAboveIsSpent,
            belowIsSpent: row.isPassed,
            routeColor: routeColor
        ) {
            dot
        }
    }

    @ViewBuilder
    private var dot: some View {
        if row.isVehicleHere {
            Circle()
                .fill(routeColor)
                .frame(width: vehicleDotSize, height: vehicleDotSize)
                .overlay {
                    Image(uiImage: Icons.transportIcon(from: routeType))
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.white)
                        .frame(width: vehicleDotSize * 0.55, height: vehicleDotSize * 0.55)
                }
        } else if row.isUserStop {
            Circle()
                .fill(routeColor)
                .frame(width: userDotSize, height: userDotSize)
        } else if row.isBoardingStop {
            Circle()
                .strokeBorder(routeColor, lineWidth: lineWidth * 1.5)
                .background(Circle().fill(Color(uiColor: .secondarySystemGroupedBackground)))
                .frame(width: userDotSize, height: userDotSize)
        } else if isBehind {
            Circle()
                .fill(Color(uiColor: .systemGray3))
                .frame(width: stopDotSize, height: stopDotSize)
        } else {
            // Opaque interior so the connector doesn't show through the ring.
            Circle()
                .strokeBorder(routeColor, lineWidth: lineWidth)
                .background(Circle().fill(Color(uiColor: .secondarySystemGroupedBackground)))
                .frame(width: stopDotSize, height: stopDotSize)
        }
    }

    // MARK: - Accessibility

    /// VoiceOver can't perceive dot size or dimming, so every distinction the
    /// timeline draws has to be said.
    var accessibilityLabel: String {
        Self.accessibilityLabel(for: row, formattedTime: row.date.map { formatters.timeFormatter.string(from: $0) })
    }

    static func accessibilityLabel(for row: TripStopListModel.Row, formattedTime: String?) -> String {
        var clauses = [row.name]

        if let formattedTime {
            clauses.append(formattedTime)
        }
        if row.isVehicleHere {
            clauses.append(OBALoc("trip_page.stop_list.a11y_vehicle_here", value: "vehicle is here", comment: "VoiceOver clause on the stop the vehicle is currently at."))
        } else if row.isPassed {
            clauses.append(OBALoc("trip_page.stop_list.a11y_passed", value: "already passed", comment: "VoiceOver clause on a stop the vehicle has already served."))
        }
        if row.isUserStop {
            clauses.append(OBALoc("trip_page.stop_list.a11y_your_stop", value: "your stop", comment: "VoiceOver clause on the rider's own stop."))
        }
        if row.isBoardingStop {
            clauses.append(OBALoc("trip_stop.boarding_stop.accessibility_label", value: "Boarding stop", comment: "Voiceover text explaining that this stop is where the rider boarded the vehicle"))
        }
        if row.isOutsideRide {
            clauses.append(OBALoc("trip_stop.outside_ride.accessibility_label", value: "Not part of the shared ride", comment: "VoiceOver text for a stop outside the part of a trip that someone shared with you by link (before they board or after they get off)"))
        }
        if row.isTerminal {
            clauses.append(OBALoc("trip_page.stop_list.a11y_terminal", value: "last stop", comment: "VoiceOver clause on the final stop of the trip."))
        }
        if let feasibility = row.transferFeasibility {
            clauses.append(TripStopListView.transferWindowBadgeTitle(for: feasibility))
        }

        return clauses.joined(separator: ", ")
    }
}

/// "Starts as …" above the first stop, or "Continues as …" below the last: the
/// trip the vehicle runs before or after this one, which a tap opens.
///
/// The line runs solid between this row and the stop beside it, and dotted on
/// the far side, where the vehicle's run goes on past this trip.
private struct TripAdjacentTripRow: View {
    let row: TripAdjacentTrips.Row
    let isLoading: Bool
    /// Whether the solid line, between this row and its stop, is behind the vehicle.
    let lineIsSpent: Bool
    let routeColor: Color
    let compactMode: Bool
    let onSelect: () -> Void

    @ScaledMetric(relativeTo: .body) private var lineWidth = TripStopRailMetrics.lineWidth

    var body: some View {
        HStack(spacing: 12) {
            TripStopRail(
                isFirst: row.order == .previous,
                isLast: row.order == .next,
                aboveIsSpent: lineIsSpent,
                belowIsSpent: lineIsSpent,
                routeColor: routeColor
            ) {
                continuation
            }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(row.title)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    accessory
                }
                .padding(.vertical, StopTripSpacing.stopRowVertical(compactMode))
                // Stop rows draw the rule below themselves, so the row above the
                // first stop needs one of its own.
                if row.order == .previous {
                    Divider()
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.title)
        .accessibilityValue(isLoading ? Strings.loading : "")
        .accessibilityAddTraits(.isButton)
        // `.onTapGesture` is invisible to assistive tech; see `TripStopRow`.
        .accessibilityAction { onSelect() }
    }

    /// The dotted half of the rail, in the half `TripStopRail` leaves empty.
    private var continuation: some View {
        VStack(spacing: 0) {
            if row.order == .next {
                Color.clear
            }
            VerticalLine()
                .stroke(Color(uiColor: .systemGray3), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: [0, lineWidth * 2]))
            if row.order == .previous {
                Color.clear
            }
        }
    }

    @ViewBuilder
    private var accessory: some View {
        if isLoading {
            ProgressView()
        } else {
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
    }
}

/// A vertical line through the middle of its frame, for a dashed stroke.
nonisolated private struct VerticalLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}

/// Unscaled sizes for `TripStopRail`, which the rows' markers size themselves against.
enum TripStopRailMetrics {
    /// The column is as wide as the largest marker, the vehicle's dot.
    static let width: CGFloat = 22
    static let lineWidth: CGFloat = 2.5
}

/// The timeline's line through one row of the list, with the row's marker on it.
///
/// Shared by stop rows and run rows (`TripStopRunRow`): the line only reads as
/// continuous if every row draws it at the same width, in the same column, in
/// the same colors.
struct TripStopRail<Marker: View>: View {
    let isFirst: Bool
    let isLast: Bool
    /// Whether the segment coming down into this row is behind the vehicle.
    let aboveIsSpent: Bool
    /// Whether the segment leaving this row is.
    let belowIsSpent: Bool
    let routeColor: Color
    @ViewBuilder let marker: Marker

    @ScaledMetric(relativeTo: .body) private var width = TripStopRailMetrics.width
    @ScaledMetric(relativeTo: .body) private var lineWidth = TripStopRailMetrics.lineWidth

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                segment(isHidden: isFirst, isSpent: aboveIsSpent)
                segment(isHidden: isLast, isSpent: belowIsSpent)
            }
            marker
        }
        .frame(width: width)
    }

    private func segment(isHidden: Bool, isSpent: Bool) -> some View {
        (isHidden ? Color.clear : (isSpent ? Color(uiColor: .systemGray4) : routeColor))
            .frame(width: lineWidth)
            .frame(maxHeight: .infinity)
    }
}
