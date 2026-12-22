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
        let loadedBookmarkIDs: [UUID] = {
            if case .loaded(let sections, _) = model.phase {
                return sections.flatMap(\.bookmarks).map(\.id)
            }
            return []
        }()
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
            case .loaded(let sections, let stale):
                List {
                    if stale {
                        Section {
                            offlineRecoveryBanner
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
            WatchBookmarkRow(bookmarkArrival: bookmarkArrival, formatters: host.formatters)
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

struct WatchBookmarkRow: View {
    let bookmarkArrival: WatchBookmarkArrival
    let formatters: Formatters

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
                    if !routeShortName.isEmpty || arrival != nil || scheduledDeparture != nil {
                        HStack(alignment: .center, spacing: metrics.horizontalSpacing) {
                            badgeView(metrics: metrics)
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
        // The countdown's color is its only adherence cue; say it. With no
        // arrival there is no countdown, so no value either.
        .accessibilityValue(arrival.map { formatters.deviationLabel(for: $0) } ?? "")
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
        if let savedText {
            clauses.append(savedText)
        }
        return clauses.joined(separator: ", ")
    }
}
