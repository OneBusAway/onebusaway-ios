//
//  TransferTripHighlight.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Pure helpers that decide which departure trip (if any) should be visually
/// highlighted when a stop is opened as a transfer destination.
///
/// Kept free of UI so the selection rule can be unit-tested without hosting a
/// stop page. The redesigned stop page highlights the matching row; it does
/// not reintroduce relative NOW/−5m banner timing.
public enum TransferTripHighlight {

    /// The trip ID to highlight for `context`, or `nil` when there is no
    /// transfer / no known originating trip.
    public static func tripID(from context: TransferContext?) -> TripIdentifier? {
        context?.fromTripID
    }

    /// The `ArrivalDeparture.id` of the departure to highlight for `context`: of
    /// the departures on the rider's trip and originating service date, the one
    /// closest to when the trip reaches this stop. When the context has no
    /// service date, only the trip ID is required. On a loop route, only the
    /// visit the rider gets off at is the transfer. Closest rather than
    /// equal, because predictions move the times after the context is made.
    public static func departureID(in departures: [ArrivalDeparture], context: TransferContext?) -> String? {
        guard let context, let tripID = tripID(from: context) else { return nil }
        func distance(_ departure: ArrivalDeparture) -> TimeInterval {
            abs(departure.arrivalDepartureDate.timeIntervalSince(context.arrivalTime))
        }
        return departures
            .filter { departure in
                departure.tripID == tripID
                    && (context.fromTripServiceDate == nil || departure.serviceDate == context.fromTripServiceDate)
            }
            .min { distance($0) < distance($1) }?
            .id
    }

    /// Whether a departure whose `tripID` is `tripID` should receive the
    /// transfer highlight for `context`.
    public static func shouldHighlight(tripID: TripIdentifier, context: TransferContext?) -> Bool {
        guard let highlighted = context?.fromTripID else { return false }
        return highlighted == tripID
    }
}
