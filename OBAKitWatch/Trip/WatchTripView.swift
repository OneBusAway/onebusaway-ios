//
//  WatchTripView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// One trip's stops in order: where the vehicle is, which stop is the rider's,
/// and when the trip reaches each one. The stops the vehicle has passed, and
/// those between it and the rider's stop, fold into one row each, as on the
/// phone's trip page.
struct WatchTripView: View {
    let model: WatchTripModel
    @Environment(WatchAppHost.self) private var host
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isVisible = false
    /// The map is this screen too, as far as polling goes: it shares the model.
    @State private var isMapVisible = false
    @State private var isShowingMap = false
    @State private var haptics = WatchHapticController()
    /// Runs the rider has opened. Every run starts collapsed, as on the phone.
    @State private var expandedGroups: Set<TripStopListModel.CollapsedGroup.ID> = []

    private var departure: ArrivalDeparture { model.departure }

    /// Never blank: a ferry, say, can have no short name.
    private var routeName: String {
        departure.routeDisplayName
    }

    private var headsign: String {
        departure.tripHeadsign ?? routeName
    }

    private var routeColor: Color {
        Color(uiColor: departure.route?.color ?? ThemeColors.shared.brand)
    }

    private var routeTextColor: Color? {
        departure.route?.textColor.map { Color(uiColor: $0) }
    }

    static let staleText = OBALoc("nearby.stale", value: "This data may be out of date.", comment: "Shown when nearby routes could not be refreshed")

    static let unavailableText = OBALoc("trip.unavailable", value: "Stops for this trip aren't available.", comment: "Trip screen: the server has no stop list for this trip")

    private var staleText: String { Self.staleText }

    /// Something to place on the map: a vehicle fix or the rider's stop.
    private var mapStops: WatchTripStops? {
        guard case .loaded(let stops, _, _) = model.phase,
              WatchTripMap(stops: stops, shape: nil).hasContent
        else { return nil }
        return stops
    }

    var body: some View {
        content
            .navigationTitle(routeName)
            .watchSensoryHaptics(trigger: haptics.lastTrigger)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refresh()
                    } label: {
                        Label(Strings.refresh, systemImage: "arrow.clockwise")
                    }
                }
                if mapStops != nil {
                    ToolbarItem(placement: .bottomBar) {
                        Button {
                            isShowingMap = true
                        } label: {
                            Label(WatchTripMapView.title, systemImage: "map")
                        }
                    }
                }
            }
            .navigationDestination(isPresented: $isShowingMap) {
                WatchTripMapView(model: model, routeColor: routeColor, routeTextColor: routeTextColor, isVisible: $isMapVisible)
            }
            .onAppear {
                isVisible = true
                updatePolling(scenePhase)
            }
            .onDisappear {
                isVisible = false
                updatePolling(scenePhase)
            }
            .onChange(of: isMapVisible) { _, _ in
                updatePolling(scenePhase)
            }
            .onChange(of: model.lastRefreshOutcome) { _, outcome in
                // Only a refresh the rider asked for is felt; polls are silent.
                if let outcome {
                    haptics.completeManualRefresh(succeeded: outcome.succeeded, scenePhase: scenePhase)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // As on the route screen: a wrist raise makes every view in the
                // stack active again, and only the one on screen should poll.
                updatePolling(phase)
            }
            .onChange(of: host.currentRegion) { _, _ in
                // The restarted poll's first fetch sees the new region: the
                // rows stay, marked out of date, and fetching stops.
                if isOnScreen(scenePhase) {
                    model.stopPolling()
                    model.startPolling()
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        let loadedStops: WatchTripStops? = {
            if case .loaded(let stops, _, _) = model.phase {
                return stops
            }
            return nil
        }()
        let items = loadedStops?.stopList.items(expanded: expandedGroups) ?? []

        WatchCrownScrollContainer(
            itemIDs: items.map(\.id),
            isLoaded: loadedStops != nil
        ) { isListFocused, scrollState in
            switch model.phase {
            case .loading:
                ProgressView(Strings.loading)
            case .offline:
                MessageView(
                    text: Strings.offlineTitle,
                    secondaryText: Strings.offlineSummary,
                    systemImage: "wifi.slash",
                    actionTitle: Strings.retry,
                    action: { refresh() }
                )
            case .failed(let message):
                MessageView(
                    text: message,
                    systemImage: "exclamationmark.triangle",
                    actionTitle: Strings.retry,
                    action: { refresh() }
                )
            case .unavailable:
                MessageView(text: Self.unavailableText, systemImage: "bus")
            case .loaded(let stops, let updatedAt, let stale):
                List {
                    Section {
                        header(stops: stops, updatedAt: updatedAt, stale: stale)
                    }
                    Section {
                        ForEach(items) { item in
                            switch item {
                            case .stop(let row):
                                stopRow(row, opening: stops.stopOpened(by: row))
                                    .watchCrownRow(id: item.id, scrollState: scrollState)
                            case .group(let group, let isExpanded):
                                WatchTripRunRow(group: group, isExpanded: isExpanded) {
                                    toggle(group)
                                }
                                .watchCrownRow(id: item.id, scrollState: scrollState)
                            }
                        }
                    } footer: {
                        updatedFooter(vehicle: stops.vehicleStatus, updatedAt: updatedAt, stale: stale)
                    }
                }
                .watchCrownList(
                    isFocused: isListFocused,
                    scrollState: scrollState,
                    isLoaded: {
                        if case .loaded = model.phase { return true }
                        return false
                    },
                    onRefresh: {
                        haptics.beginManualRefresh()
                        await model.refresh()
                    }
                )
            }
        }
    }

    // MARK: - Header

    private var metrics: WatchRowLayoutMetrics {
        WatchRowLayoutMetrics(
            screenWidth: WatchScreenMetrics.width,
            dynamicTypeSize: dynamicTypeSize,
            cardBadge: true
        )
    }

    /// The vehicle line wraps to three lines on a 40 mm watch, and to more at
    /// accessibility sizes. In the header that would leave no room for a stop
    /// on the first screen, so there it moves to the footer.
    private var showsVehicleLineInFooter: Bool {
        metrics.displaySize == .compact || metrics.usesStackedLayout
    }

    /// The route, then where the trip stands for the rider: the distance left
    /// or the status line, never both. How full the vehicle is and which one
    /// it is come after.
    ///
    /// The stale line sits here as well as in the footer: the footer can be
    /// twenty stops down, under a vehicle row that would otherwise look live.
    private func header(stops: WatchTripStops, updatedAt: Date, stale: Bool) -> some View {
        let metrics = self.metrics
        let status = Self.statusLine(for: stops.progress)
        let vehicle = stops.vehicleStatus
        let distance = vehicle?.distance(formatter: host.formatters.distanceFormatter)
        let vehicleInHeader = vehicle.flatMap { $0.hasProvenance && !showsVehicleLineInFooter ? $0 : nil }
        return VStack(alignment: .leading, spacing: metrics.verticalSpacing) {
            if metrics.usesStackedLayout {
                badge(metrics: metrics)
                headsignText
            } else {
                HStack(spacing: metrics.horizontalSpacing) {
                    badge(metrics: metrics)
                    headsignText
                }
            }
            if let status {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let distance {
                Text(distance.text)
                    .font(.caption2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let occupancy = vehicle?.occupancy {
                OccupancyBadge(occupancy: occupancy, font: .caption2)
            }
            if let vehicleInHeader {
                WatchVehicleLine(vehicle: vehicleInHeader, receivedAt: updatedAt, formatters: host.formatters)
                    .foregroundStyle(.secondary)
            }
            if stale {
                Text(staleText)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(RouteDirectionBadge.accessibilityLabel(routeShortName: routeName, headsign: headsign))
        .accessibilityValue([
            status,
            vehicle?.distance(formatter: Formatters.spokenDistanceFormatter)?.accessibilityText,
            vehicle?.occupancy.map(OccupancyBadge.localizedDescription),
            vehicleInHeader.map { WatchVehicleLine.spokenText(for: $0, formatters: host.formatters) },
            stale ? staleText : nil
        ].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isHeader)
    }

    /// The short name, as `ArrivalRow`'s badge has it, so the two screens agree.
    private func badge(metrics: WatchRowLayoutMetrics) -> some View {
        RouteBadgeView(
            routeShortName: departure.routeShortName,
            routeColor: routeColor,
            routeTextColor: routeTextColor,
            size: metrics.routeBadgeSize,
            maxScale: metrics.badgeMaxScale
        )
    }

    private var headsignText: some View {
        Text(headsign)
            .font(.headline)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Nothing while the vehicle is live and still on its way to the rider's
    /// stop: the rows say where it is.
    static func statusLine(for progress: WatchTripStops.Progress) -> String? {
        switch progress {
        case .live:
            nil
        case .pastYourStop:
            OBALoc("trip.passed_your_stop", value: "Already past your stop", comment: "Trip screen status: the vehicle is live on this trip and has gone beyond the rider's stop")
        case .ended:
            OBALoc("trip.ended", value: "This trip has ended.", comment: "Trip screen status: the vehicle has moved on to its next trip")
        case .scheduled:
            Strings.scheduledNotRealTime
        }
    }

    // MARK: - Footer

    private func updatedFooter(vehicle: WatchVehicleStatus?, updatedAt: Date, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if showsVehicleLineInFooter, let vehicle, vehicle.hasProvenance {
                WatchVehicleLine(vehicle: vehicle, receivedAt: updatedAt, formatters: host.formatters)
            }
            Text(String(
                format: OBALoc("arrivals.updated_at_fmt", value: "Updated at %@", comment: "%@ is a short time, e.g. 3:42 PM"),
                host.formatters.timeFormatter.string(from: updatedAt)
            ))
            .font(.caption2)
            if stale {
                Text(staleText)
                    .font(.caption2)
            }
        }
        .foregroundStyle(stale ? .orange : .secondary)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Polling

    /// This screen or its map is showing, and the watch is in use.
    private func isOnScreen(_ phase: ScenePhase) -> Bool {
        (isVisible || isMapVisible) && phase == .active
    }

    private func updatePolling(_ phase: ScenePhase) {
        if isOnScreen(phase) {
            model.startPolling()
        } else {
            model.stopPolling()
        }
    }

    // MARK: - Actions

    private func refresh() {
        haptics.beginManualRefresh()
        Task {
            await model.refresh()
        }
    }

    private func toggle(_ group: TripStopListModel.CollapsedGroup) {
        withAnimation(.snappy) {
            if expandedGroups.remove(group.id) == nil {
                expandedGroups.insert(group.id)
            }
        }
    }

    /// A stop opens its departures, as a departure on the stop screen opens
    /// its trip; `WatchTripStops.stopOpened(by:)` says which rows don't.
    @ViewBuilder
    private func stopRow(_ row: TripStopListModel.Row, opening stop: Stop?) -> some View {
        let label = WatchTripStopRow(row: row, routeColor: routeColor, routeTextColor: routeTextColor, formatters: host.formatters)
        if let stop {
            NavigationLink(value: stop) {
                label
            }
        } else {
            label
        }
    }
}
