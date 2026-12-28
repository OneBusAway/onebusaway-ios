//
//  RouteDirectionView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import MapKit
import OBAKitCore

/// Where to catch one route heading one way, and when: the nearest stop's next
/// three departures, then up to two other nearby stops' next departure.
struct RouteDirectionView: View {
    let model: RouteDirectionModel
    @Environment(WatchAppHost.self) private var host
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isVisible = false
    @State private var cannotOpenMaps = false

    private var headerMetrics: WatchRowLayoutMetrics {
        WatchRowLayoutMetrics(
            screenWidth: WatchScreenMetrics.width,
            dynamicTypeSize: dynamicTypeSize,
            cardBadge: true
        )
    }

    var body: some View {
        // Redraws when the walk changes something between polls, so a row fades
        // as its countdown drops and not up to 30 seconds later.
        TimelineView(.explicit(model.walkChangeDates)) { _ in
            list(at: Date())
        }
        .obaWristDownAdapted()
        .toolbar {
            if model.opposite != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.switchDirection()
                    } label: {
                        Label(OBALoc("route.switch_direction", value: "Switch direction", comment: "Button: show the same route heading the other way"), systemImage: "arrow.left.arrow.right")
                    }
                }
            }
        }
        .alert(
            OBALoc("route.walking_directions.unavailable", value: "Couldn’t open Maps", comment: "Alert when Apple Maps can’t open walking directions from the Watch"),
            isPresented: $cannotOpenMaps
        ) {
            Button(Strings.ok, role: .cancel) {}
        }
        .onAppear {
            isVisible = true
            model.startPolling()
        }
        .onDisappear {
            isVisible = false
            model.stopPolling()
        }
        .onChange(of: scenePhase) { _, phase in
            // A wrist raise makes every view in the stack active again, including
            // this one when a pushed screen is covering it. Only the one on
            // screen should poll.
            if WatchAmbientStyle.shouldRunLiveUpdates(isVisible: isVisible, isActiveScene: phase == .active, isLuminanceReduced: isLuminanceReduced) {
                model.startPolling()
            } else {
                model.stopPolling()
            }
        }
        .onChange(of: isLuminanceReduced) { _, reduced in
            if WatchAmbientStyle.shouldRunLiveUpdates(isVisible: isVisible, isActiveScene: scenePhase == .active, isLuminanceReduced: reduced) {
                model.startPolling()
            } else {
                model.stopPolling()
            }
        }
        .onChange(of: host.currentRegion) { _, _ in
            if WatchAmbientStyle.shouldRunLiveUpdates(isVisible: isVisible, isActiveScene: scenePhase == .active, isLuminanceReduced: isLuminanceReduced) {
                model.stopPolling()
                model.startPolling()
            }
        }
    }

    private func list(at now: Date) -> some View {
        let upcoming = model.stopsWithUpcomingDepartures(at: now)
        return List {
            Section {
                header
            }

            if let nearest = upcoming.first {
                Section {
                    ForEach(model.departureRows(at: now)) { row in
                        NavigationLink(value: row.departure) {
                            DepartureRow(departure: row.departure, isMissed: row.isMissed, route: model.direction.route, headsign: model.direction.headsign, formatters: host.formatters)
                        }
                    }
                } header: {
                    stopHeader(nearest, at: now)
                }
            } else {
                Section {
                    Text(OBALoc("arrivals.empty", value: "No departures in the next 60 minutes.", comment: "Empty state"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    stopHeader(model.direction.nearestStop, at: now)
                }
            }

            alsoNearby(upcoming.dropFirst(), at: now)

            Section {
                let stop = (upcoming.first ?? model.direction.nearestStop).stop
                if let walkingDirections = StopWalkingDirections(stop: stop) {
                    Button {
                        cannotOpenMaps = !walkingDirections.openInMaps()
                    } label: {
                        Label(
                            OBALoc("stops_controller.walking_directions", value: "Walking Directions", comment: "Button that launches a maps app with walking directions to this stop"),
                            systemImage: "figure.walk"
                        )
                        .font(.footnote)
                    }
                }
                NavigationLink(value: stop) {
                    Text(OBALoc("route.all_arrivals", value: "All arrivals at this stop", comment: "Opens every route's departures at the nearest stop"))
                        .font(.footnote)
                }
            } footer: {
                Text(String(
                    format: OBALoc("arrivals.updated_at_fmt", value: "Updated at %@", comment: "%@ is a short time, e.g. 3:42 PM"),
                    host.formatters.timeFormatter.string(from: model.updatedAt)
                ))
                .font(.caption2)
                .foregroundStyle(model.stale ? .orange : .secondary)
            }
        }
    }

    @ViewBuilder
    private func alsoNearby(_ others: ArraySlice<RouteDirectionStop>, at now: Date) -> some View {
        if !others.isEmpty {
            Section {
                ForEach(others) { other in
                    NavigationLink(value: other.stop) {
                        AlsoNearbyRow(
                            stop: other,
                            walk: model.walk(to: other.stop, at: now),
                            isMissed: other.departures.first.map { model.isMissed($0, at: other.stop, now: now) } ?? false,
                            formatters: host.formatters
                        )
                    }
                }
            } header: {
                Text(OBALoc("route.also_nearby", value: "Also nearby", comment: "Section header: other nearby stops served by the same route and direction"))
            }
        }
    }

    private var header: some View {
        let metrics = headerMetrics
        return Group {
            if metrics.usesStackedLayout {
                VStack(alignment: .leading, spacing: metrics.verticalSpacing) {
                    badgeView(metrics: metrics)
                    headsignText
                }
            } else {
                HStack(spacing: metrics.horizontalSpacing) {
                    badgeView(metrics: metrics)
                    headsignText
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(RouteDirectionBadge.accessibilityLabel(route: model.direction.route, headsign: model.direction.headsign))
        .accessibilityAddTraits(.isHeader)
    }

    private func badgeView(metrics: WatchRowLayoutMetrics) -> some View {
        WatchAmbientRouteBadge(
            routeShortName: model.direction.route.shortName,
            routeColor: Color(uiColor: model.direction.route.color ?? ThemeColors.shared.brand),
            routeTextColor: model.direction.route.textColor.map { Color(uiColor: $0) },
            size: metrics.routeBadgeSize,
            maxScale: metrics.badgeMaxScale
        )
    }

    private var headsignText: some View {
        Text(model.direction.headsign)
            .font(.headline)
    }

    private func stopHeader(_ stop: RouteDirectionStop, at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(stop.stop.nameWithLocalizedDirectionAbbreviation)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
            DistanceAndWalk(distance: stop.distance, walk: model.walk(to: stop.stop, at: now), formatters: host.formatters)
                .font(.caption2)
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }
}

/// "0.2 miles · 4 min walk", or the distance alone without a walk time. Breaks
/// at the dot where the line is too short for both.
private struct DistanceAndWalk: View {
    let distance: CLLocationDistance
    let walk: WalkTimeInfo?
    let formatters: Formatters

    var body: some View {
        let distanceText = formatters.distanceFormatter.string(fromDistance: distance)
        Group {
            if let walk {
                let walkText = Strings.minutesWalk(walk.walkMinutes)
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: "\(distanceText) · \(walkText)")
                        .lineLimit(1)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(distanceText)
                        Text(walkText)
                    }
                }
            } else {
                Text(distanceText)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenText(distance: distance, walk: walk))
    }

    static func spokenText(distance: CLLocationDistance, walk: WalkTimeInfo?) -> String {
        [Formatters.spokenDistanceFormatter.string(fromDistance: distance), walk.map { Strings.minutesWalk($0.walkMinutes) }]
            .compactMap { $0 }
            .formatted(.list(type: .and, width: .narrow))
    }
}

/// Fades a departure that leaves before the rider could walk to its stop.
private struct MissedDepartureFade: ViewModifier {
    let isMissed: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private var opacity: Double {
        guard isMissed else { return 1 }
        return WatchAmbientStyle(isLuminanceReduced: isLuminanceReduced)
            .missedDepartureOpacity(increasedContrast: contrast == .increased)
    }

    func body(content: Content) -> some View {
        content.opacity(opacity)
    }
}

/// One departure at the nearest stop: countdown, clock time, and adherence.
private struct DepartureRow: View {
    let departure: ArrivalDeparture
    /// Leaves before the rider could walk to the stop.
    let isMissed: Bool
    let route: Route
    let headsign: String
    let formatters: Formatters

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    /// Gray as well as faded when missed, because with Increase Contrast or the
    /// wrist down there is no fade.
    private var statusColor: Color {
        isMissed ? .secondary : Color(uiColor: formatters.colorForScheduleStatus(departure.scheduleStatus))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline) {
                // A single-child stack lays out exactly as the bare countdown, so
                // the row is unchanged unless the glyph is drawn.
                HStack(spacing: 2) {
                    // Schedule-only countdowns already carry a clock glyph.
                    if differentiateWithoutColor, departure.predicted {
                        Image(systemName: departure.scheduleStatus.differentiateWithoutColorGlyphName(isRealTime: true))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(statusColor)
                            .accessibilityHidden(true)
                    }
                    CountdownView(departure: departure.arrivalDepartureDate, isRealTime: departure.predicted, color: statusColor)
                }
                Spacer(minLength: 4)
                Text(formatters.timeFormatter.string(from: departure.arrivalDepartureDate))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text(formatters.deviationLabel(for: departure))
                .font(.caption2)
                .foregroundStyle(statusColor)
                .lineLimit(1)
        }
        .modifier(MissedDepartureFade(isMissed: isMissed))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            String(
                format: OBALoc("arrivals.row.a11y_fmt", value: "%1$@ to %2$@, %3$@", comment: "VoiceOver: route, headsign, time until departure"),
                route.shortName, headsign, formatters.formattedTime(until: departure)
            )
        )
        .accessibilityValue(
            [formatters.deviationLabel(for: departure), isMissed ? Strings.likelyMissedOnFoot : nil]
                .compactMap { $0 }
                .formatted(.list(type: .and, width: .narrow))
        )
    }
}

/// Another stop for the same direction: where it is and its next departure.
private struct AlsoNearbyRow: View {
    let stop: RouteDirectionStop
    let walk: WalkTimeInfo?
    /// The next departure leaves before the rider could walk to the stop.
    let isMissed: Bool
    let formatters: Formatters

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let next = stop.departures.first
        VStack(alignment: .leading, spacing: 2) {
            Text(stop.stop.nameWithLocalizedDirectionAbbreviation)
                .font(.footnote)
                .lineLimit(2)
            HStack(alignment: .firstTextBaseline) {
                DistanceAndWalk(distance: stop.distance, walk: walk, formatters: formatters)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let next {
                    let countdownColor: Color = isMissed ? .secondary : Color(uiColor: formatters.colorForScheduleStatus(next.scheduleStatus))
                    // A single-child stack lays out exactly as the bare countdown, so
                    // the row is unchanged unless the glyph is drawn.
                    HStack(spacing: 2) {
                        // Schedule-only countdowns already carry a clock glyph.
                        if differentiateWithoutColor, next.predicted {
                            Image(systemName: next.scheduleStatus.differentiateWithoutColorGlyphName(isRealTime: true))
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(countdownColor)
                                .accessibilityHidden(true)
                        }
                        CountdownView(
                            departure: next.arrivalDepartureDate,
                            isRealTime: next.predicted,
                            color: countdownColor,
                            emphasized: false
                        )
                    }
                    .modifier(MissedDepartureFade(isMissed: isMissed))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stop.stop.nameWithLocalizedDirectionAbbreviation)
        .accessibilityValue(
            [
                next.map(formatters.formattedTime(until:)),
                isMissed ? Strings.likelyMissedOnFoot : nil,
                DistanceAndWalk.spokenText(distance: stop.distance, walk: walk)
            ]
            .compactMap { $0 }
            .formatted(.list(type: .and, width: .narrow))
        )
    }
}
