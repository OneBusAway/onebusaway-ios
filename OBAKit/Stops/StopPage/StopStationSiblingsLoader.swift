//
//  StopStationSiblingsLoader.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Loads the platforms or bays for the stop page's "Also at this station"
/// card, once per station or platform page.
///
/// The REST API has no call that lists a station's children: `stop/{id}` for
/// the station returns the station alone, and an arrivals response's
/// `nearbyStopIds` is a radius search that skips the far platform. At Westlake
/// it lists the station's entrances but not the other platform. So this asks
/// `stops-for-location` for the stops around the stop and keeps the ones with
/// the same `parent`.
///
/// The result goes to `onLoad`: empty for a stop outside any station and when
/// the search fails. Failures never surface as an error, as with the on-demand
/// card: the departures list is the page.
final class StopStationSiblingsLoader {

    private let onLoad: ([Stop]) -> Void

    /// The in-flight load; held for cancellation and so tests can await it.
    private(set) var task: Task<Void, Never>?

    /// The stop the current or last load was started for, recorded at the start
    /// so the 15 second refreshes don't search again. Nil after a failed load, or
    /// a refresh without an API service, so the next refresh retries.
    private var requestedKey: String?

    init(onLoad: @escaping ([Stop]) -> Void) {
        self.onLoad = onLoad
    }

    isolated deinit {
        task?.cancel()
    }

    /// Searches for `stop`'s station siblings unless it already has, cancelling
    /// a search still running for another stop so its result never lands.
    func refresh(for stop: Stop, apiService: RESTAPIService?) {
        let stationID = StationPlatforms.stationID(for: stop)
        let key = stationID.map { "\(stop.id)|\($0)" } ?? stop.id
        guard key != requestedKey else { return }

        task?.cancel()
        task = nil

        guard stationID != nil else {
            requestedKey = key
            onLoad([])
            return
        }

        guard let apiService else {
            requestedKey = nil
            onLoad([])
            return
        }

        requestedKey = key

        task = Task { [weak self] in
            let platforms = try? await StationPlatforms.load(around: stop, using: apiService)
            // The task's flag, not an error: a `URLError.cancelled` this task
            // didn't ask for is an ordinary failure that must still allow a retry.
            guard !Task.isCancelled, let self else { return }
            guard let platforms else {
                self.requestedKey = nil
                self.onLoad([])
                return
            }
            self.onLoad(platforms)
        }
    }

    /// Drops the card and forgets the stop, so a later refresh searches again.
    func clear() {
        task?.cancel()
        task = nil
        requestedKey = nil
        onLoad([])
    }
}
