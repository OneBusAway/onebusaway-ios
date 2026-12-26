//
//  WatchBookmarksView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

public struct WatchBookmarksView: View {
    let model: WatchBookmarksModel
    private let onSelectRegion: () -> Void
    @Environment(WatchAppHost.self) private var host
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var haptics = WatchHapticController()
    @State private var isVisible = false
    @State private var isAlertsSheetPresented = false
    @AppStorage("OBAWatchBookmarksSoonestDepartureFirst") private var sortsByDeparture = false

    /// The phase the haptics are judged by: inactive while another tab or a stop
    /// covers this screen. The model refreshes on there, and a cue would be felt
    /// on the wrong screen, or twice for one bus (#2546).
    private var hapticPhase: ScenePhase { isVisible ? scenePhase : .inactive }

    public init(model: WatchBookmarksModel, onSelectRegion: @escaping () -> Void = {}) {
        self.model = model
        self.onSelectRegion = onSelectRegion
    }

    public var body: some View {
        content
            .obaWristDownAdapted()
            .navigationTitle(OBALoc("bookmarks.title", value: "Bookmarks", comment: "Bookmarks navigation title"))
            .watchSensoryHaptics(trigger: haptics.lastTrigger)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        onSelectRegion()
                    } label: {
                        Label(
                            OBALoc("region.picker.change", value: "Region", comment: "Toolbar button label to switch transit region"),
                            systemImage: "map"
                        )
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        haptics.beginManualRefresh()
                        model.refresh()
                    } label: {
                        Label(Strings.refresh, systemImage: "arrow.clockwise")
                    }
                }
            }
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .sheet(isPresented: $isAlertsSheetPresented) {
                WatchAlertDetailView(alerts: visibleAlerts)
                    .environment(host)
            }
            .onChange(of: model.phase) { _, phase in
                if case .loaded(let sections, _) = phase {
                    evaluateThresholdHaptics(sections)
                }
            }
            .onChange(of: model.lastRefreshOutcome) { _, outcome in
                if let outcome {
                    haptics.completeManualRefresh(succeeded: outcome.succeeded, scenePhase: hapticPhase)
                }
            }
            .task(id: WatchAmbientStyle.shouldRunLiveUpdates(isVisible: isVisible, isActiveScene: scenePhase == .active, isLuminanceReduced: isLuminanceReduced)) {
                guard WatchAmbientStyle.shouldRunLiveUpdates(isVisible: isVisible, isActiveScene: scenePhase == .active, isLuminanceReduced: isLuminanceReduced) else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled else { break }
                    if case .loaded(let sections, _) = model.phase {
                        evaluateThresholdHaptics(sections)
                    }
                }
            }
    }

    private func evaluateThresholdHaptics(_ sections: [WatchBookmarkSection]) {
        let snapshots = sections
            .flatMap(\.bookmarks)
            .compactMap { item -> WatchArrivalSnapshot? in
                guard let arrival = item.nextArrival else { return nil }
                return WatchArrivalSnapshot(id: "\(item.id.uuidString):\(arrival.id)", departureDate: arrival.arrivalDepartureDate)
            }
        haptics.evaluateArrivals(snapshots, scenePhase: hapticPhase)
    }

    @ViewBuilder
    private var content: some View {
        let sections = displayedSections
        let loadedBookmarkIDs = sections.flatMap(\.bookmarks).map(\.id)
        let isLoaded: Bool = {
            if case .loaded = model.phase { return true }
            return false
        }()

        WatchCrownScrollContainer(
            itemIDs: loadedBookmarkIDs,
            isLoaded: isLoaded,
            scrollTargetID: host.selectedBookmarkID,
            scrollTargetRevision: host.selectedBookmarkScrollRevision
        ) { isListFocused, scrollState in
            switch model.phase {
            case .loading:
                ProgressView(OBALoc("bookmarks.loading", value: "Loading bookmarks…", comment: "Loading state while bookmark arrivals fetch"))
            case .empty:
                MessageView(
                    text: OBALoc("bookmarks.empty", value: "No bookmarks yet. Add bookmarks on your iPhone to see them here.", comment: "Empty state when no bookmarks exist"),
                    systemImage: "bookmark"
                )
            case .noRegion:
                MessageView(
                    text: Strings.noTransitRegion,
                    systemImage: "map",
                    actionTitle: OBALoc("region.picker.select_button", value: "Select Region", comment: "Button title opening the manual region picker"),
                    action: onSelectRegion
                )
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
            case .loaded(_, let stale):
                List {
                    if sections.contains(where: { $0.bookmarks.count > 1 }) {
                        Toggle(isOn: $sortsByDeparture) {
                            Label(
                                OBALoc("bookmarks.sort.soonest_departure", value: "Soonest departure first", comment: "Watch bookmark sort option that puts the soonest departure at the top of each group"),
                                systemImage: "arrow.up.arrow.down"
                            )
                            .font(.footnote)
                        }
                    }
                    if stale {
                        Section {
                            offlineRecoveryBanner
                        }
                    }
                    if !visibleAlerts.isEmpty {
                        Section {
                            WatchAlertBannerButton(alerts: visibleAlerts) {
                                isAlertsSheetPresented = true
                            }
                        }
                    }
                    ForEach(sections) { section in
                        if section.title.isEmpty {
                            ForEach(section.bookmarks) { bookmarkArrival in
                                bookmarkRowLink(bookmarkArrival, scrollState: scrollState)
                            }
                        } else {
                            Section(section.title) {
                                ForEach(section.bookmarks) { bookmarkArrival in
                                    bookmarkRowLink(bookmarkArrival, scrollState: scrollState)
                                }
                            }
                        }
                    }
                    if let lastUpdatedAt = model.lastUpdatedAt {
                        Section {
                            EmptyView()
                        } footer: {
                            Text(String(
                                format: OBALoc("arrivals.updated_at_fmt", value: "Updated at %@", comment: "%@ is a short time, e.g. 3:42 PM"),
                                host.formatters.timeFormatter.string(from: lastUpdatedAt)
                            ))
                            .font(.caption2)
                            .foregroundStyle(stale ? .orange : .secondary)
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
        }
    }

    private var displayedSections: [WatchBookmarkSection] {
        guard case .loaded(let sections, _) = model.phase else { return [] }
        guard sortsByDeparture else { return sections }
        let now = Date()
        return sections.map { $0.orderedByDeparture(at: now) }
    }

    /// Active synced alerts matching the bookmarks currently displayed in the active watch region.
    private var visibleAlerts: [WatchServiceAlert] {
        guard case .loaded(let sections, _) = model.phase else { return [] }
        let displayedBookmarks = sections.flatMap(\.bookmarks).map(\.bookmark)
        guard !displayedBookmarks.isEmpty else { return [] }
        return host.alerts.filter { alert in
            displayedBookmarks.contains { alert.matches(bookmark: $0) }
        }
    }

    private var offlineRecoveryBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(OBALoc("bookmarks.offline_banner_title", value: "Connection unavailable", comment: "Banner title shown on watch bookmarks when showing stale cached arrivals offline"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Text(OBALoc("bookmarks.offline_banner_subtitle", value: "Showing saved departures.", comment: "Banner subtitle explaining that cached departures are shown while offline"))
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

    @ViewBuilder
    private func bookmarkRowLink(
        _ bookmarkArrival: WatchBookmarkArrival,
        scrollState: Binding<WatchListScrollState<UUID>>
    ) -> some View {
        bookmarkLink(bookmarkArrival) {
            WatchBookmarkRow(
                bookmarkArrival: bookmarkArrival,
                formatters: host.formatters,
                alerts: host.alerts(for: bookmarkArrival.bookmark)
            )
        }
        .watchCrownRow(id: bookmarkArrival.id, scrollState: scrollState)
        .listRowBackground(
            host.selectedBookmarkID == bookmarkArrival.id
                ? Color.accentColor.opacity(0.18)
                : nil
        )
    }

    /// A trip bookmark opens its own route's departures, the next of which its
    /// row shows; a stop bookmark opens the stop.
    @ViewBuilder
    private func bookmarkLink<Label: View>(
        _ bookmarkArrival: WatchBookmarkArrival,
        @ViewBuilder label: () -> Label
    ) -> some View {
        if TripBookmarkKey(watchBookmark: bookmarkArrival.bookmark) != nil {
            NavigationLink(value: bookmarkArrival.bookmark, label: label)
        } else {
            NavigationLink(value: bookmarkArrival.bookmark.stop, label: label)
        }
    }
}
