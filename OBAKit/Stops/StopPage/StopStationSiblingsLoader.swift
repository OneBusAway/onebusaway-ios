//
//  StopStationSiblingsLoader.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import OBAKitCore

/// Loads the platforms or bays of a station for the stop page's "Also at this
/// station" card, once per station or platform page.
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

    /// How far from the stop the search reaches. The widest station in the
    /// Puget Sound data, Mountlake Terrace's bus bays, spans 335 m.
    static let searchRadius: CLLocationDistance = 400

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

    private static func stationID(for stop: Stop) -> StopID? {
        stop.locationType == .station ? stop.id : stop.parentStationID
    }

    /// The stops in `stops` that share `stop`'s station, without `stop` itself,
    /// sorted by name, direction and ID. Leaves out the station's entrances,
    /// which can't be boarded at.
    static func siblings(of stop: Stop, in stops: [Stop]) -> [Stop] {
        guard let parent = stationID(for: stop) else { return [] }
        var seen: Set<StopID> = [stop.id]
        return stops
            .filter { $0.parentStationID == parent && $0.locationType == .stop && seen.insert($0.id).inserted }
            .sorted {
                let byName = $0.name.localizedStandardCompare($1.name)
                if byName != .orderedSame { return byName == .orderedAscending }
                if $0.direction != $1.direction { return $0.direction < $1.direction }
                return $0.id < $1.id
            }
    }

    /// The area searched: a square `searchRadius` out from the stop on each side.
    static func searchRegion(around stop: Stop) -> MKCoordinateRegion {
        MKCoordinateRegion(
            center: stop.location.coordinate,
            latitudinalMeters: searchRadius * 2,
            longitudinalMeters: searchRadius * 2
        )
    }

    /// Searches for `stop`'s station siblings unless it already has, cancelling
    /// a search still running for another stop so its result never lands.
    func refresh(for stop: Stop, apiService: RESTAPIService?) {
        let stationID = Self.stationID(for: stop)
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
            let nearby = try? await apiService.getStops(region: Self.searchRegion(around: stop)).list
            // The task's flag, not an error: a `URLError.cancelled` this task
            // didn't ask for is an ordinary failure that must still allow a retry.
            guard !Task.isCancelled, let self else { return }
            guard let nearby else {
                self.requestedKey = nil
                self.onLoad([])
                return
            }
            self.onLoad(Self.siblings(of: stop, in: nearby))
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
