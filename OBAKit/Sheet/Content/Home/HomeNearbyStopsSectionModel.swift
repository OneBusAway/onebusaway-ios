//
//  HomeNearbyStopsSectionModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import CoreLocation
import OBAKitCore

/// The home sheet's nearby-stops preview: the few stops closest to the map's
/// center.
///
/// Reads `MapStopsObserver` rather than subscribing to `MapRegionManager`
/// itself. The observer is already that manager's subscriber, and a second
/// delegate would redo the accumulate-and-prune work on every map settle for
/// the sake of four rows. This costs no network requests at all — it re-slices
/// stops the map has already loaded.
@MainActor
final class HomeNearbyStopsSectionModel: ObservableObject {

    @Published private(set) var stops: [Stop] = []

    /// Whether the map's camera has settled at least once. Set after the `stops`
    /// that came with the settle, so whoever hears it never pairs it with an
    /// older, empty list.
    @Published private(set) var hasSettled = false

    private let observer: MapStopsObserver
    private let limit: Int

    /// The map's center, which `stops` are nearest to. `nil` before the map
    /// first settles.
    var viewportCenter: CLLocationCoordinate2D? { observer.viewportCenter }
    private var observerTask: Task<Void, Never>?

    init(observer: MapStopsObserver, limit: Int = HomeSheetSection.itemLimit) {
        self.observer = observer
        self.limit = limit

        // One snapshot of all three: a settle changes them together, and gets one
        // rebuild, a turn later.
        observerTask = observeTracking(
            track: { (stops: observer.stops, center: observer.viewportCenter, hasSettled: observer.hasSettledOnce) },
            apply: { [weak self] snapshot in
                guard let self else { return }
                rebuild(stops: snapshot.stops, center: snapshot.center)
                if snapshot.hasSettled, !hasSettled {
                    hasSettled = true
                }
            }
        )
    }

    isolated deinit {
        observerTask?.cancel()
    }

    /// `observeTracking` applies the current values at once, so the initial state
    /// is set above rather than duplicated here.
    private func rebuild(stops: [Stop], center: CLLocationCoordinate2D?) {
        // With no settle yet, the observer's id ordering is arbitrary but stable,
        // which beats rendering an empty section for the frame or two before
        // the first camera settle lands.
        let nearest = center.map { Stop.nearest(stops, to: $0, limit: limit) } ?? Array(stops.prefix(limit))
        // Every camera settle lands here, so publish only a changed list.
        guard nearest != self.stops else { return }
        self.stops = nearest
    }
}
