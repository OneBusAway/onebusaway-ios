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
    /// Set for a trip bookmark's screen, which shows only that trip's
    /// departures, under its route and headsign.
    private let tripKey: TripBookmarkKey?
    private let tripTitle: String?
    @Environment(WatchAppHost.self) private var host
    @State private var model: StopArrivalsModel?
    /// The region when the model was made, for recent stops and platform lookups.
    @State private var openedInRegion: Region?
    /// The stop recent stops last took from this screen, so it records once
    /// per stop rather than on every poll.
    @State private var recordedStopID: StopID?

    init(stop: Stop, tripBookmark: WatchBookmark? = nil) {
        self.stop = stop
        if let tripBookmark,
           let tripKey = TripBookmarkKey(watchBookmark: tripBookmark),
           let routeShortName = tripBookmark.routeShortName,
           let headsign = tripBookmark.tripHeadsign {
            self.tripKey = tripKey
            self.tripTitle = RouteDirectionBadge.accessibilityLabel(routeShortName: routeShortName, headsign: headsign)
        } else {
            self.tripKey = nil
            self.tripTitle = nil
        }
    }

    var body: some View {
        Group {
            if let model {
                StopArrivalsView(model: model, tripTitle: tripTitle, openedInRegion: openedInRegion)
            } else {
                ProgressView()
            }
        }
        .task(id: stop.id) {
            guard model?.stop.id != stop.id else { return }
            openedInRegion = host.currentRegion
            model = StopArrivalsModel(host: host, stop: stop, tripKey: tripKey)
        }
        .onChange(of: model?.phase) { _, phase in
            // The model's own stop: the phase is that stop's answer.
            guard let model, let phase, recordedStopID != model.stop.id else { return }
            if host.recentStops.record(
                model.stop,
                after: phase,
                openedInRegion: openedInRegion?.regionIdentifier,
                currentRegion: host.currentRegion?.regionIdentifier,
                bookmarks: host.bookmarks
            ) {
                recordedStopID = model.stop.id
            }
        }
    }
}

extension StopArrivalsModel {
    public convenience init(host: WatchAppHost, stop: Stop, tripKey: TripBookmarkKey? = nil, interval: Duration = .seconds(30)) {
        self.init(
            stop: stop,
            tripKey: tripKey,
            apiServiceProvider: { [weak host] in host?.apiService },
            interval: interval,
            poller: StopArrivalsPoller(
                savedArrivals: host.savedArrivalsStore,
                agencyTimeZoneProvider: .shared,
                maxSavedArrivalsAge: SavedArrivalsStore.defaultMaxArrivalsAge,
                maxSavedScheduleAge: SavedArrivalsStore.defaultMaxScheduleAge
            ),
            maxCachedAge: SavedArrivalsStore.defaultMaxArrivalsAge,
            networkPathPolicy: host.networkPathPolicy
        )
    }
}
