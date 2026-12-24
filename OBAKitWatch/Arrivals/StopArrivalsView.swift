//
//  StopArrivalsView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

struct StopArrivalsView: View {
    let model: StopArrivalsModel
    /// A trip bookmark's route and headsign, e.g. "44 to Ballard", over its
    /// departures.
    var tripTitle: String?
    @Environment(WatchAppHost.self) private var host
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var isVisible = false
    @State private var haptics = WatchHapticController()
    @State private var isAlertsSheetPresented = false

    private var activeAlerts: [WatchServiceAlert] {
        let loadedArrivals: [ArrivalDeparture]
        if case .loaded(let arrivals, _, _) = model.phase {
            loadedArrivals = arrivals
        } else {
            loadedArrivals = []
        }

        let now = Date()
        let syncedAlerts = host.alerts(for: model.stop, arrivals: loadedArrivals)
        let arrivalAlerts = loadedArrivals
            .flatMap(\.serviceAlerts)
            .compactMap { WatchServiceAlert(serviceAlert: $0, now: now) }
            .filter { $0.isActive(at: now) }

        var seenIDs = Set<String>()
        return (syncedAlerts + arrivalAlerts)
            .filter { seenIDs.insert($0.id).inserted }
            .sorted { lhs, rhs in
                if lhs.severity != rhs.severity {
                    return lhs.severity > rhs.severity
                }
                return lhs.id < rhs.id
            }
    }

    var body: some View {
        content
            .obaWristDownAdapted()
            .navigationTitle(model.stop.nameWithLocalizedDirectionAbbreviation)
            .watchSensoryHaptics(trigger: haptics.lastTrigger)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        haptics.beginManualRefresh()
                        model.triggerRefresh()
                    } label: {
                        Label(Strings.refresh, systemImage: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                isVisible = true
                model.startPolling()
            }
            .sheet(isPresented: $isAlertsSheetPresented) {
                WatchAlertDetailView(alerts: activeAlerts)
                    .environment(host)
            }
            .onDisappear {
                isVisible = false
                model.stopPolling()
            }
            .onChange(of: model.phase) { _, phase in
                if case .loaded(let arrivals, _, _) = phase {
                    evaluateThresholdHaptics(arrivals)
                }
            }
            .onChange(of: model.lastRefreshOutcome) { _, outcome in
                if let outcome {
                    haptics.completeManualRefresh(succeeded: outcome.succeeded, scenePhase: scenePhase)
                }
            }
            .task(id: WatchAmbientStyle.shouldRunLiveUpdates(isVisible: isVisible, isActiveScene: scenePhase == .active, isLuminanceReduced: isLuminanceReduced)) {
                guard WatchAmbientStyle.shouldRunLiveUpdates(isVisible: isVisible, isActiveScene: scenePhase == .active, isLuminanceReduced: isLuminanceReduced) else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled else { break }
                    if case .loaded(let arrivals, _, _) = model.phase {
                        evaluateThresholdHaptics(arrivals)
                    }
                }
            }
            .onChange(of: isLuminanceReduced) { _, reduced in
                let effectivePhase: PollerScenePhase = reduced ? .inactive : PollerScenePhase(scenePhase)
                model.setScenePhase(effectivePhase)
                if !reduced, scenePhase == .active, isVisible {
                    model.startPolling()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // Forward the phase so the poller pauses in the background and
                // resumes with an immediate fetch on foregrounding, instead of
                // cancelling and restarting the poll. A wrist raise makes every
                // view in the stack active again, including this one when a
                // pushed screen is covering it. Only the one on screen should
                // poll, so a covered screen still never starts polling.
                let effectivePhase: PollerScenePhase = isLuminanceReduced ? .inactive : PollerScenePhase(phase)
                model.setScenePhase(effectivePhase)
                if phase == .active, isVisible, !isLuminanceReduced {
                    model.startPolling()
                }
            }
            .onChange(of: host.currentRegion) { _, _ in
                // Unlike RouteDirectionView, StopArrivalsView keeps its poll
                // alive across non-active scene phases (pausing via
                // setScenePhase(_:)). On wrist-down `.inactive` or while
                // backgrounded, a region payload arriving from the phone must
                // still restart the poll so the new region's provider is picked
                // up; `startPolling()` replays `currentPhase` so a backgrounded
                // restart stays paused until foregrounding (#2374).
                guard isVisible else { return }
                model.stopPolling()
                model.startPolling()
            }
    }

    @ViewBuilder
    private var content: some View {
        let scrollItemIDs: [String] = {
            if case .loaded(let arrivals, _, _) = model.phase {
                if !arrivals.isEmpty {
                    return arrivals.map(\.id)
                }
                return model.scheduledDepartures
                    .prefix(StopArrivalsModel.maxScheduledDepartures)
                    .map { "\($0.tripID)-\($0.date.timeIntervalSince1970)" }
            }
            return []
        }()
        let isLoaded: Bool = {
            if case .loaded = model.phase { return true }
            return false
        }()

        WatchCrownScrollContainer(
            itemIDs: scrollItemIDs,
            isLoaded: isLoaded
        ) { isListFocused, scrollState in
            switch model.phase {
            case .loading:
                ProgressView(OBALoc("arrivals.loading", value: "Loading departures…", comment: "Progress text"))
            case .empty(let updatedAt):
                // Scrolls so Retry, the time and the link stay reachable with
                // the Crown on a 40 mm watch at large text sizes.
                ScrollView {
                    VStack(spacing: 8) {
                        if !activeAlerts.isEmpty {
                            WatchAlertBannerButton(alerts: activeAlerts) {
                                isAlertsSheetPresented = true
                            }
                        }
                        if let tripTitle {
                            // Names the route, so the message isn't read as
                            // the whole stop having no service.
                            Text(tripTitle)
                                .font(.headline)
                                .multilineTextAlignment(.center)
                        }
                        MessageView(
                            text: OBALoc("arrivals.empty", value: "No departures in the next 60 minutes.", comment: "Empty state"),
                            systemImage: "bus",
                            actionTitle: Strings.retry,
                            action: { model.retry() }
                        )
                        updatedAtText(updatedAt)
                        if model.tripKey != nil {
                            // Other routes may still run here.
                            allArrivalsLink
                        }
                    }
                }
            case .offline:
                MessageView(
                    text: Strings.offlineTitle,
                    secondaryText: Strings.offlineSummary,
                    systemImage: "wifi.slash",
                    actionTitle: Strings.retry,
                    action: {
                        haptics.beginManualRefresh()
                        model.retry()
                    }
                )
            case .failed(let message):
                MessageView(
                    text: message,
                    systemImage: "exclamationmark.triangle",
                    actionTitle: Strings.retry,
                    action: {
                        haptics.beginManualRefresh()
                        model.retry()
                    }
                )
            case .loaded(let arrivals, let updatedAt, let stale):
                loadedListView(
                    arrivals: arrivals,
                    updatedAt: updatedAt,
                    stale: stale,
                    isListFocused: isListFocused,
                    scrollState: scrollState
                )
            }
        }
    }

    @ViewBuilder
    private func loadedListView(
        arrivals: [ArrivalDeparture],
        updatedAt: Date,
        stale: Bool,
        isListFocused: FocusState<Bool>.Binding,
        scrollState: Binding<WatchListScrollState<String>>
    ) -> some View {
        List {
            if !activeAlerts.isEmpty {
                Section {
                    WatchAlertBannerButton(alerts: activeAlerts) {
                        isAlertsSheetPresented = true
                    }
                }
            }
            if model.showsOfflineBanner {
                Section {
                    offlineFallbackBanner(arrivalsEmpty: arrivals.isEmpty, savedAt: model.offlineSavedAt ?? updatedAt)
                }
            }
            if !arrivals.isEmpty {
                Section {
                    ForEach(arrivals) { arrival in
                        NavigationLink(value: arrival) {
                            ArrivalRow(arrival: arrival, formatters: host.formatters)
                        }
                        .watchCrownRow(id: arrival.id, scrollState: scrollState)
                    }
                } header: {
                    if let tripTitle {
                        Text(tripTitle)
                            .textCase(nil)
                    }
                }
            }
            if arrivals.isEmpty {
                scheduledDeparturesSection(scrollState: scrollState)
            }
            Section {
                EmptyView()
            } footer: {
                updatedAtText(updatedAt)
                    .foregroundStyle(stale ? .orange : .secondary)
            }
            if model.tripKey != nil {
                Section {
                    allArrivalsLink
                }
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
                await model.refreshAndWait()
            }
        )
    }

    @ViewBuilder
    private func scheduledDeparturesSection(scrollState: Binding<WatchListScrollState<String>>) -> some View {
        let scheduledDepartures = Array(model.scheduledDepartures.prefix(StopArrivalsModel.maxScheduledDepartures))
        if !scheduledDepartures.isEmpty {
            Section {
                ForEach(scheduledDepartures, id: \.self) { departure in
                    let rowID = "\(departure.tripID)-\(departure.date.timeIntervalSince1970)"
                    WatchScheduledDepartureRow(departure: departure, formatters: host.formatters)
                        .watchCrownRow(id: rowID, scrollState: scrollState, allowsTapSelection: true)
                }
            } header: {
                Label(
                    OBALoc("bookmarks.offline_timetable", value: "Offline, scheduled times", comment: "The saved departures have left; the time is from the saved timetable"),
                    systemImage: "clock"
                )
                .font(.caption2)
            }
        }
    }

    private func offlineFallbackBanner(arrivalsEmpty: Bool, savedAt: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(OBALoc("bookmarks.offline_banner_title", value: "Connection unavailable", comment: "Banner title shown on watch bookmarks when showing stale cached arrivals offline"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Text(
                arrivalsEmpty
                    ? OBALoc("bookmarks.offline_timetable", value: "Offline, scheduled times", comment: "The saved departures have left; the time is from the saved timetable")
                    : String(
                        format: OBALoc("bookmarks.offline_saved_fmt", value: "Offline, saved %@", comment: "%@ is the time the departure was saved, e.g. 8:42 AM"),
                        host.formatters.timeFormatter.string(from: savedAt)
                    )
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
            Button(Strings.retry) {
                haptics.beginManualRefresh()
                model.retry()
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 2)
    }

    /// On a trip bookmark's screen, opens every route's departures at the stop.
    private var allArrivalsLink: some View {
        NavigationLink(value: model.stop) {
            Text(OBALoc("route.all_arrivals", value: "All arrivals at this stop", comment: "Opens every route's departures at the nearest stop"))
                .font(.footnote)
        }
    }
    private func updatedAtText(_ date: Date) -> Text {
        Text(String(
            format: OBALoc("arrivals.updated_at_fmt", value: "Updated at %@", comment: "%@ is a short time, e.g. 3:42 PM"),
            host.formatters.timeFormatter.string(from: date)
        ))
        .font(.caption2)
    }

    private func evaluateThresholdHaptics(_ arrivals: [ArrivalDeparture]) {
        let snapshots = arrivals.map {
            WatchArrivalSnapshot(id: $0.id, departureDate: $0.arrivalDepartureDate)
        }
        haptics.evaluateArrivals(snapshots, scenePhase: scenePhase)
    }
}

struct WatchScheduledDepartureRow: View {
    let departure: ScheduledDeparture
    let formatters: Formatters

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var layoutMetrics: WatchRowLayoutMetrics {
        WatchRowLayoutMetrics(screenWidth: WatchScreenMetrics.width, dynamicTypeSize: dynamicTypeSize)
    }

    var routeName: String {
        let shortName = departure.route?.shortName ?? ""
        return shortName.isEmpty ? departure.routeID : shortName
    }

    var accessibilityLabel: String {
        String(
            format: OBALoc("arrivals.row.a11y_fmt", value: "%1$@ to %2$@, %3$@", comment: "VoiceOver: route, headsign, time until departure"),
            routeName,
            departure.tripHeadsign,
            formatters.timeFormatter.string(from: departure.date)
        )
    }

    private var routeColor: Color {
        Color(uiColor: departure.route?.color ?? ThemeColors.shared.brand)
    }

    private var routeTextColor: Color? {
        departure.route?.textColor.map { Color(uiColor: $0) }
    }

    var body: some View {
        let metrics = layoutMetrics
        HStack(alignment: .center, spacing: metrics.horizontalSpacing) {
            RouteBadgeView(
                routeShortName: routeName,
                routeColor: routeColor,
                routeTextColor: routeTextColor,
                size: metrics.routeBadgeSize,
                maxScale: metrics.badgeMaxScale
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(departure.tripHeadsign)
                    .font(.caption)
                    .lineLimit(metrics.headsignLineLimit)
                Text(formatters.timeFormatter.string(from: departure.date))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            CountdownView(departure: departure.date, isRealTime: false, color: .secondary, emphasized: false)
        }
        .padding(.vertical, metrics.rowVerticalPadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(Strings.scheduledNotRealTime)
    }
}

extension PollerScenePhase {
    /// Maps SwiftUI's scene phase onto the poller's own phase, which has the
    /// same three cases.
    init(_ scenePhase: ScenePhase) {
        switch scenePhase {
        case .active: self = .active
        case .inactive: self = .inactive
        case .background: self = .background
        @unknown default: self = .inactive
        }
    }
}
