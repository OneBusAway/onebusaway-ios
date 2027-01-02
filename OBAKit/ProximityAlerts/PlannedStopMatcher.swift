//
//  PlannedStopMatcher.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import OTPKit
import OBAKitCore

/// Finds the OneBusAway stop that a trip planner stop stands for.
///
/// The two servers name a stop differently: the planner's `kcm:72488` is
/// OneBusAway's `1_72488`. The part before the separator names the feed, and
/// differs between the servers; the part after it is the agency's own stop ID,
/// and is the same. So that part is compared, and the stops must also be close,
/// because two agencies can use the same number for different stops.
///
/// Nearest stop alone is not a rule: at South Bellevue, `40_E09-T2` has another
/// stop 3 m away. When no ID matches, an equal stop code is the fallback; the code
/// is what riders see on the sign, and is often different from the ID.
///
/// No match is nil. An alert on a guessed stop would wake the rider at the
/// wrong place.
enum PlannedStopMatcher {

    /// Farther apart than this, two stops are not the same stop, whatever their
    /// IDs say. The planner and OneBusAway read the same feed, so a true match
    /// is usually at the same coordinate.
    static let maximumDistanceMeters: CLLocationDistance = 100

    /// The OneBusAway stop among `stops` that the planner's `place` stands for,
    /// or nil when none does.
    static func stop(for place: Place, in stops: [Stop]) -> Stop? {
        let stop = match(
            place,
            in: stops,
            id: { $0.id },
            code: { $0.code },
            coordinate: { $0.location.coordinate }
        )
        if stop == nil {
            Logger.warn("No stop from the region's server matches planner stop \(place.stopId ?? "(none)") (code \(place.stopCode ?? "none")) among \(stops.count) nearby.")
        }
        return stop
    }

    /// The alert among `alerts` that is set on the planner's `place`, or nil.
    ///
    /// By ID only: an alert keeps no stop code. Quiet when there is none, because
    /// this runs each time a trip's alert buttons are drawn.
    static func alert(for place: Place, in alerts: [ProximityAlert]) -> ProximityAlert? {
        match(
            place,
            in: alerts,
            id: { $0.stopID },
            code: { _ in nil },
            coordinate: { $0.coordinate }
        )
    }

    /// The nearest candidate whose ID matches `place`, else the nearest whose
    /// stop code does, within ``maximumDistanceMeters`` either way.
    static func match<Candidate>(
        _ place: Place,
        in candidates: [Candidate],
        id: (Candidate) -> StopID,
        code: (Candidate) -> String?,
        coordinate: (Candidate) -> CLLocationCoordinate2D
    ) -> Candidate? {
        let placeLocation = CLLocation(latitude: place.lat, longitude: place.lon)

        let nearby: [(candidate: Candidate, distance: CLLocationDistance)] = candidates.compactMap { candidate in
            let point = coordinate(candidate)
            let distance = placeLocation.distance(from: CLLocation(latitude: point.latitude, longitude: point.longitude))
            return distance <= maximumDistanceMeters ? (candidate, distance) : nil
        }

        if let plannerID = place.stopId.flatMap({ agencyStopID($0, separator: ":") }) {
            let byID = nearby.filter { agencyStopID(id($0.candidate), separator: "_") == plannerID }
            if let nearest = byID.min(by: { $0.distance < $1.distance }) {
                return nearest.candidate
            }
        }

        if let plannerCode = place.stopCode, !plannerCode.isEmpty {
            let byCode = nearby.filter { code($0.candidate) == plannerCode }
            if let nearest = byCode.min(by: { $0.distance < $1.distance }) {
                return nearest.candidate
            }
        }

        return nil
    }

    /// The agency's own stop ID: the part of `id` after the first `separator`.
    /// Nil when there is no separator or nothing after it.
    static func agencyStopID(_ id: String, separator: Character) -> String? {
        guard let index = id.firstIndex(of: separator) else { return nil }
        let rest = id[id.index(after: index)...]
        return rest.isEmpty ? nil : String(rest)
    }
}
