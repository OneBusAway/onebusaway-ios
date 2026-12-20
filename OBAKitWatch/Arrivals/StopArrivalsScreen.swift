//
//  StopArrivalsScreen.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Owns the stop screen's model for the lifetime of the pushed view, so a
/// parent re-render (scene phase, authorization change) cannot replace it
/// with a fresh `.loading` model and orphan the running poll.
struct StopArrivalsScreen: View {
    let stop: Stop
    @Environment(WatchAppHost.self) private var host
    @State private var model: StopArrivalsModel?
    /// The region when the model was made, for recent stops.
    @State private var openedInRegion: Int?
    /// The stop recent stops last took from this screen, so it records once
    /// per stop rather than on every poll.
    @State private var recordedStopID: StopID?

    var body: some View {
        Group {
            if let model {
                StopArrivalsView(model: model)
            } else {
                ProgressView()
            }
        }
        .task(id: stop.id) {
            guard model?.stop.id != stop.id else { return }
            openedInRegion = host.currentRegion?.regionIdentifier
            model = StopArrivalsModel(host: host, stop: stop)
        }
        .onChange(of: model?.phase) { _, phase in
            // The model's own stop: the phase is that stop's answer.
            guard let model, let phase, recordedStopID != model.stop.id else { return }
            if host.recentStops.record(
                model.stop,
                after: phase,
                openedInRegion: openedInRegion,
                currentRegion: host.currentRegion?.regionIdentifier,
                bookmarks: host.bookmarks
            ) {
                recordedStopID = model.stop.id
            }
        }
    }
}

extension StopArrivalsModel {
    public convenience init(host: WatchAppHost, stop: Stop, interval: Duration = .seconds(30)) {
        self.init(
            stop: stop,
            apiServiceProvider: { [weak host] in host?.apiService },
            interval: interval,
            poller: .watchDefault,
            maxCachedAge: SavedArrivalsStore.defaultMaxArrivalsAge
        )
    }
}
