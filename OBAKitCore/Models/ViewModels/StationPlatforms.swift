//
//  StationPlatforms.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit

/// Looks up the other boardable stops that belong to the current stop's station.
public nonisolated enum StationPlatforms {
    // The widest station in Puget Sound, Mountlake Terrace's bus bays, spans 335 m.
    static let searchRadius: CLLocationDistance = 400

    /// A station is its own platform lookup; other stops use their parent.
    public static func stationID(for stop: Stop) -> StopID? {
        stop.locationType == .station ? stop.id : stop.parentStationID
    }

    /// Query stops-for-location because a request for the station itself does not list its children.
    public static func load(around stop: Stop, using service: RESTAPIService) async throws -> [Stop] {
        guard stationID(for: stop) != nil else { return [] }
        let nearby = try await service.getStops(region: searchRegion(around: stop)).list
        return matching(nearby, around: stop)
    }

    /// The stops in `stops` that share `stop`'s station, without `stop` itself,
    /// sorted by name, direction and ID. Leaves out the station's entrances,
    /// which can't be boarded at.
    static func matching(_ stops: [Stop], around stop: Stop) -> [Stop] {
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
}
