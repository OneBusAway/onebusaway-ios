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

    private var staleText: String {
        OBALoc("nearby.stale", value: "This data may be out of date.", comment: "Shown when nearby routes could not be refreshed")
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
            }
            .onAppear {
                isVisible = true
                model.startPolling()
            }
            .onDisappear {
                isVisible = false
                model.stopPolling()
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
                if phase == .active {
                    if isVisible { model.startPolling() }
                } else {
                    model.stopPolling()
                }
            }
            .onChange(of: host.currentRegion) { _, _ in
                // The restarted poll's first fetch sees the new region: the
                // rows stay, marked out of date, and fetching stops.
                if isVisible && scenePhase == .active {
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
                MessageView(
                    text: OBALoc("trip.unavailable", value: "Stops for this trip aren't available.", comment: "Trip screen: the server has no stop list for this trip"),
                    systemImage: "bus"
                )
            case .loaded(let stops, let updatedAt, let stale):
                List {
                    Section {
                        header(progress: stops.progress, stale: stale)
                    }
                    Section {
                        ForEach(items) { item in
                            switch item {
                            case .stop(let row):
                                WatchTripStopRow(row: row, routeColor: routeColor, routeTextColor: routeTextColor, formatters: host.formatters)
                                    .watchCrownRow(id: item.id, scrollState: scrollState)
                            case .group(let group, let isExpanded):
                                WatchTripRunRow(group: group, isExpanded: isExpanded) {
                                    toggle(group)
                                }
                                .watchCrownRow(id: item.id, scrollState: scrollState)
                            }
                        }
                    } footer: {
                        updatedFooter(updatedAt: updatedAt, stale: stale)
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

    /// The stale line sits here as well as in the footer: the footer can be
    /// twenty stops down, under a vehicle row that would otherwise look live.
    private func header(progress: WatchTripStops.Progress, stale: Bool) -> some View {
        let metrics = WatchRowLayoutMetrics(
            screenWidth: WatchScreenMetrics.width,
            dynamicTypeSize: dynamicTypeSize,
            cardBadge: true
        )
        let status = statusLine(for: progress)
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
            if stale {
                Text(staleText)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(RouteDirectionBadge.accessibilityLabel(routeShortName: routeName, headsign: headsign))
        .accessibilityValue([status, stale ? staleText : nil].compactMap { $0 }.joined(separator: ", "))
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
    private func statusLine(for progress: WatchTripStops.Progress) -> String? {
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

    private func updatedFooter(updatedAt: Date, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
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
}
