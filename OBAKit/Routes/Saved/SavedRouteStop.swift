//
//  SavedRouteStop.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import OBAKitCore

/// The stop a saved route's row gives times for in one direction: the one
/// nearest the rider.
struct SavedRouteStop: Identifiable {
    /// The direction's `id`, or nil on a route whose stops aren't grouped by direction.
    let directionID: StopsForRoute.Direction.ID?
    let directionName: String
    let stop: Stop
    let distance: CLLocationDistance

    var id: Int { directionID ?? -1 }

    /// Past this, about 25 minutes on foot, a stop's times are little use.
    static let farthest: CLLocationDistance = 2_000

    /// How much nearer another stop has to be to take over, so a rider midway
    /// between two doesn't see them swap with every fix.
    static let switchMargin: CLLocationDistance = 50

    /// Most routes have two directions. One with more shows its nearest two.
    static let directionLimit = 2

    /// The nearest stop of each direction, in the route's own order, so the
    /// lines don't swap as the rider moves.
    ///
    /// - Parameter current: The stops the row shows now, kept unless another is
    ///   nearer by `switchMargin`.
    static func nearest(on route: StopsForRoute, to origin: CLLocation, keeping current: [SavedRouteStop] = []) -> [SavedRouteStop] {
        let candidates = route.directions.isEmpty
            ? [nearest(among: route.stops ?? [], directionID: nil, name: "", to: origin, keeping: current)]
            : route.directions.map { direction in
                nearest(among: boardingStops(of: direction), directionID: direction.id, name: direction.name, to: origin, keeping: current)
            }
        return candidates
            .compactMap { $0 }
            .sorted { $0.distance < $1.distance }
            .prefix(directionLimit)
            .sorted { $0.id < $1.id }
    }

    /// Everyone gets off at the last stop. A loop's stops are listed once each,
    /// so there the last one in the list isn't where it ends.
    private static func boardingStops(of direction: StopsForRoute.Direction) -> [Stop] {
        direction.revisitedStopIDs.isEmpty ? direction.stops.dropLast() : direction.stops
    }

    private static func nearest(
        among stops: [Stop],
        directionID: StopsForRoute.Direction.ID?,
        name: String,
        to origin: CLLocation,
        keeping current: [SavedRouteStop]
    ) -> SavedRouteStop? {
        let currentID = current.first { $0.directionID == directionID }?.stop.id
        func ranked(_ distance: CLLocationDistance, _ stop: Stop) -> CLLocationDistance {
            stop.id == currentID ? distance - switchMargin : distance
        }
        return stops
            .map { SavedRouteStop(directionID: directionID, directionName: name, stop: $0, distance: $0.location.distance(from: origin)) }
            .filter { $0.distance <= farthest }
            .min { ranked($0.distance, $0.stop) < ranked($1.distance, $1.stop) }
    }
}
