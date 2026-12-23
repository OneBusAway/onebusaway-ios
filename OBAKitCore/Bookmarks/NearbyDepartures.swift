//
//  NearbyDepartures.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Which departures to list for the stops near the rider. The home sheet's
/// Nearby section and the nearby stops widget pick them the same way.
public enum NearbyDepartures {

    /// How many of the nearest stops have their arrivals fetched. Each is a
    /// request every load.
    public static let stopLimit = 3

    /// Departures listed per stop, so the nearest one, if it's busy, doesn't
    /// push every other stop out.
    public static let perStopLimit = 2

    /// The soonest departure of each route and headsign that hasn't left at
    /// `date`, soonest first.
    public static func next(
        from arrivals: [ArrivalDeparture],
        excluding: Set<TripBookmarkKey> = [],
        at date: Date = Date()
    ) -> [ArrivalDeparture] {
        var soonest: [TripBookmarkKey: ArrivalDeparture] = [:]
        for arrival in arrivals where arrival.temporalState(at: date) != .past {
            let key = TripBookmarkKey(arrivalDeparture: arrival)
            guard !excluding.contains(key) else { continue }
            if let current = soonest[key], current.arrivalDepartureDate <= arrival.arrivalDepartureDate { continue }
            soonest[key] = arrival
        }
        return soonest.values.sorted {
            if $0.arrivalDepartureDate != $1.arrivalDepartureDate {
                return $0.arrivalDepartureDate < $1.arrivalDepartureDate
            }
            // A stable order for departures at the same minute.
            return $0.tripID < $1.tripID
        }
    }
}
