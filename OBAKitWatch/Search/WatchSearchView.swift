//
//  WatchSearchView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Standalone stop-number and route-name search screen for Apple Watch.
///
/// Tapping the search field invokes watchOS's native Dictation / Scribble /
/// Keyboard input sheet. Submitting queries `WatchSearchService` and navigates
/// directly to `StopArrivalsScreen` for stops or `WatchRouteStopsView` for routes.
struct WatchSearchView: View {
    let service: WatchSearchService
    var onSelectRegion: () -> Void = {}

    @Environment(WatchAppHost.self) private var host
    @State private var queryText = ""

    private var regionID: Int? { host.currentRegion?.regionIdentifier }

    private var recentStops: [WatchRecentStop] {
        host.recentStops.stops(in: regionID, hiding: host.bookmarks)
    }

    var body: some View {
        List {
            Section {
                searchFieldRow
            }

            switch service.phase {
            case .idle:
                idleSections
            case .searching:
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text(OBALoc("search.searching", value: "Searching…", comment: "Progress text while searching stops and routes on Apple Watch"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            case .noRegion:
                Section {
                    MessageView(
                        text: Strings.noTransitRegion,
                        systemImage: "map",
                        actionTitle: OBALoc("region.picker.select_button", value: "Select Region", comment: "Button title opening the manual region picker"),
                        action: onSelectRegion
                    )
                }
            case .offline:
                Section {
                    offlineBanner
                }
                recentStopsSection
                recentSearchesSection
            case .failed(let message):
                Section {
                    MessageView(
                        text: message,
                        systemImage: "exclamationmark.triangle",
                        actionTitle: Strings.retry,
                        action: { submitCurrentQuery() }
                    )
                }
            case .empty(let query):
                Section {
                    MessageView(
                        text: String(
                            format: OBALoc("search.empty_fmt", value: "No stops or routes found for “%@”.", comment: "Empty state when a watch search returns no stops or routes. %@ is the search query."),
                            query
                        ),
                        systemImage: "magnifyingglass"
                    )
                }
            case .loaded(let results):
                resultsSections(results)
            }
        }
        .navigationTitle(OBALoc("search.title", value: "Search", comment: "Watch search screen title"))
        .onChange(of: service.lastQuery) { _, newValue in
            if newValue.isEmpty, !queryText.isEmpty, service.phase == .idle {
                queryText = ""
            }
        }
    }

    private var searchFieldRow: some View {
        HStack(spacing: 6) {
            TextField(
                OBALoc("search.prompt", value: "Stop # or route", comment: "Search field placeholder for stop number or route name on Apple Watch"),
                text: $queryText
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .submitLabel(.search)
            .onSubmit {
                submitCurrentQuery()
            }

            if !queryText.isEmpty {
                Button {
                    queryText = ""
                    service.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(OBALoc("search.clear", value: "Clear", comment: "Button to clear the watch search query"))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var idleSections: some View {
        if service.recentSearches.isEmpty && recentStops.isEmpty {
            Section {
                MessageView(
                    text: OBALoc("search.idle_hint", value: "Search by stop number or route name.", comment: "Hint shown on the watch search screen before any query is entered"),
                    systemImage: "magnifyingglass"
                )
            }
        } else {
            recentStopsSection
            recentSearchesSection
        }
    }

    @ViewBuilder
    private var recentStopsSection: some View {
        let stops = recentStops
        if !stops.isEmpty {
            Section(OBALoc("search.recent_stops", value: "Recent Stops", comment: "Section header for the stops recently opened on Apple Watch, shown on the search screen before a query is entered")) {
                ForEach(stops) { recent in
                    let stop = recent.stop
                    NavigationLink(value: stop) {
                        WatchSearchStopRow(stop: stop, isExactMatch: false)
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        host.recentStops.remove(stopID: stops[index].stopID, regionID: regionID)
                    }
                }

                Button(role: .destructive) {
                    host.recentStops.clear(regionID: regionID)
                } label: {
                    Text(OBALoc("search.clear_recent_stops", value: "Clear Recent Stops", comment: "Button that clears the stops recently opened on Apple Watch"))
                        .font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private var recentSearchesSection: some View {
        if !service.recentSearches.isEmpty {
            Section(Strings.recentSearches) {
                ForEach(service.recentSearches, id: \.self) { recent in
                    Button {
                        queryText = recent
                        service.search(query: recent)
                    } label: {
                        Label(recent, systemImage: "clock.arrow.circlepath")
                            .font(.footnote)
                            .lineLimit(1)
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        let query = service.recentSearches[index]
                        service.removeRecentSearch(query)
                    }
                }

                Button(role: .destructive) {
                    service.clearRecentSearches()
                } label: {
                    Text(Strings.clearRecentSearches)
                        .font(.caption)
                }
            }
        }
    }

    private var offlineBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(Strings.offlineTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Text(Strings.offlineSummary)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button(Strings.retry) {
                submitCurrentQuery()
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func resultsSections(_ results: WatchSearchResults) -> some View {
        if let exactStop = results.exactStopMatch {
            Section(OBALoc("search.exact_stop_section", value: "Exact Stop Match", comment: "Section header for an exact stop-number search match on Apple Watch")) {
                NavigationLink(value: exactStop) {
                    WatchSearchStopRow(stop: exactStop, isExactMatch: true)
                }
            }
        }

        let remainingStops = results.stops.filter { $0.id != results.exactStopMatch?.id }
        if !remainingStops.isEmpty {
            Section(OBALoc("search.stops_section", value: "Stops", comment: "Section header for matching bus/rail stops in watch search")) {
                ForEach(remainingStops) { stop in
                    NavigationLink(value: stop) {
                        WatchSearchStopRow(stop: stop, isExactMatch: false)
                    }
                }
            }
        }

        if !results.routes.isEmpty {
            Section(OBALoc("search.routes_section", value: "Routes", comment: "Section header for matching transit routes in watch search")) {
                ForEach(results.routes) { route in
                    NavigationLink(value: route) {
                        WatchSearchRouteRow(route: route)
                    }
                }
            }
        }
    }

    private func submitCurrentQuery() {
        service.search(query: queryText)
    }
}

private struct WatchSearchStopRow: View {
    let stop: Stop
    let isExactMatch: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(stop.nameWithLocalizedDirectionAbbreviation)
                .font(isExactMatch ? .headline : .footnote.weight(.medium))
                .lineLimit(2)

            if !stop.code.isEmpty {
                Text(String(
                    format: OBALoc("search.stop_code_fmt", value: "Stop #%@", comment: "Subtitle displaying a transit stop's rider-facing stop code. %@ is the stop code."),
                    stop.code
                ))
                .font(.caption2)
                .foregroundStyle(isExactMatch ? Color.accentColor : Color.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct WatchSearchRouteRow: View {
    let route: Route

    var body: some View {
        HStack(spacing: 8) {
            RouteDirectionBadge(route: route, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(route.longName ?? route.shortName)
                    .font(.footnote.weight(.medium))
                    .lineLimit(2)
                if let agencyName = route.agency?.name, !agencyName.isEmpty {
                    Text(agencyName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Lists the stops serving a route found via search, grouped by direction,
/// so the rider can jump directly to `StopArrivalsScreen`.
struct WatchRouteStopsView: View {
    let route: Route
    let service: WatchSearchService

    @State private var phase: LoadPhase = .loading

    private enum LoadPhase {
        case loading
        case offline
        case failed(String)
        case empty
        case loaded([StopsForRoute.StopGroup])
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView(OBALoc("search.route_stops.loading", value: "Loading route stops…", comment: "Progress text while loading stops for a selected route on Apple Watch"))
            case .offline:
                MessageView(
                    text: Strings.offlineTitle,
                    secondaryText: Strings.offlineSummary,
                    systemImage: "wifi.slash",
                    actionTitle: Strings.retry,
                    action: { Task { await loadStops() } }
                )
            case .failed(let message):
                MessageView(
                    text: message,
                    systemImage: "exclamationmark.triangle",
                    actionTitle: Strings.retry,
                    action: { Task { await loadStops() } }
                )
            case .empty:
                MessageView(
                    text: OBALoc("search.route_stops.empty", value: "No stops found for this route.", comment: "Empty state when a route has no listed stops on Apple Watch"),
                    systemImage: "bus"
                )
            case .loaded(let groups):
                List {
                    ForEach(groups, id: \.id) { group in
                        Section(group.name) {
                            ForEach(group.stops) { stop in
                                NavigationLink(value: stop) {
                                    WatchSearchStopRow(stop: stop, isExactMatch: false)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(route.shortName)
        .task(id: route.id) {
            await loadStops()
        }
    }

    private func loadStops() async {
        phase = .loading
        do {
            let stopsForRoute = try await service.stopsForRoute(route)
            guard !Task.isCancelled else { return }
            let groups = stopsForRoute.stopGroupings
                .flatMap(\.stopGroups)
                .filter { !$0.stops.isEmpty }
            phase = groups.isEmpty ? .empty : .loaded(groups)
        } catch {
            guard !Task.isCancelled else { return }
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                return
            }
            if ErrorClassifier.category(for: error) == .offline {
                phase = .offline
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }
}
