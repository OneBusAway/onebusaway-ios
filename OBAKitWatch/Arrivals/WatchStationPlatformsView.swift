//
//  WatchStationPlatformsView.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

struct WatchStationPlatformsView: View {
    static let title = OBALoc("stop_page.station_siblings.title", value: "Also at this station", comment: "Title of the list of other platforms or bays at a station")

    let stop: Stop
    let region: Region
    let apiService: RESTAPIService

    @Environment(WatchAppHost.self) private var host
    @Environment(\.dismiss) private var dismiss
    @State private var attempt = 0
    @State private var phase = Phase.loading

    private enum Phase {
        case loading
        case loaded([Stop])
        case failed
    }

    private var isCurrentRegion: Bool {
        region.regionIdentifier == host.currentRegion?.regionIdentifier &&
            region.regionIdentifier == host.apiService?.regionIdentifier &&
            apiService.baseURL == host.apiService?.baseURL
    }

    var body: some View {
        Group {
            if isCurrentRegion {
                content
            }
        }
        .navigationTitle(Self.title)
        .task(id: attempt) { await load() }
        .onChange(of: isCurrentRegion, initial: true) { _, current in
            if !current { dismiss() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView(Strings.loading)
        case .loaded(let platforms) where platforms.isEmpty:
            MessageView(
                text: OBALoc("arrivals.station_platforms.empty", value: "No other platforms found.", comment: "Empty state for the other transit platforms or bus bays at a station"),
                systemImage: "signpost.right"
            )
        case .loaded(let platforms):
            List(platforms) { platform in
                NavigationLink(value: platform) {
                    Text(platform.nameWithLocalizedDirectionAbbreviation)
                }
            }
        case .failed:
            MessageView(text: ErrorReport.Subject.nearbyStops.title, systemImage: "exclamationmark.triangle", actionTitle: Strings.retry) {
                attempt += 1
            }
        }
    }

    private func load() async {
        guard isCurrentRegion else { return }
        phase = .loading
        do {
            let platforms = try await StationPlatforms.load(around: stop, using: apiService)
            guard !Task.isCancelled, isCurrentRegion else { return }
            phase = .loaded(platforms)
        } catch {
            guard !Task.isCancelled, isCurrentRegion else { return }
            phase = .failed
        }
    }
}
