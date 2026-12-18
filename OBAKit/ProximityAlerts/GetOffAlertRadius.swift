//
//  GetOffAlertRadius.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import OTPKit
import OBAKitCore

/// How far from the stop a get-off alert fires, for one leg of a planned trip.
///
/// A fixed radius suits a bus but not a train. Core Location reports a crossing
/// only once the device is some way past the boundary, so at the Stop page's
/// 200 m a fast train can reach the platform before the alert. The radius is
/// about ``leadTimeSeconds`` of travel at the leg's average speed, kept between
/// ``minimumMeters`` and ``maximumMeters``.
///
/// It is then no more than half the straight line between where the leg starts
/// and ends. iOS sends no entry for a region the device is already inside, so a
/// circle that reached the boarding stop would never fire.
///
/// Last comes `ProximityAlert.minimumRadiusMeters`, which `ProximityAlert`
/// raises any smaller radius to. Applying it here keeps the already-near checks
/// measuring the circle that is armed on a leg shorter than twice that floor.
enum GetOffAlertRadius {

    /// Warning wanted before the stop: time to wake up, gather things and get to
    /// the door.
    static let leadTimeSeconds: Double = 90

    /// Never smaller than the radius the Stop page uses. Below it, the crossing
    /// cushion is a large share of the circle.
    static let minimumMeters: CLLocationDistance = ProximityAlert.defaultRadiusMeters

    /// Never larger than this. Farther out, the rider is more than a stop or two
    /// away, and the alert reads as early.
    static let maximumMeters: CLLocationDistance = 1000

    /// The radius for the alert at `leg.to`.
    ///
    /// A leg with no duration has no speed to go on, so it starts from
    /// ``minimumMeters``.
    static func meters(for leg: Leg) -> CLLocationDistance {
        let travelled: CLLocationDistance
        if leg.duration > 0 {
            let metersPerSecond = leg.distance / Double(leg.duration)
            travelled = metersPerSecond * leadTimeSeconds
        } else {
            travelled = minimumMeters
        }
        let kept = min(max(travelled, minimumMeters), maximumMeters)

        let start = CLLocation(latitude: leg.from.lat, longitude: leg.from.lon)
        let end = CLLocation(latitude: leg.to.lat, longitude: leg.to.lon)
        return max(min(kept, start.distance(from: end) / 2), ProximityAlert.minimumRadiusMeters)
    }
}
