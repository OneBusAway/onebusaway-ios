//
//  ScheduledDeparture.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// One trip's time at a stop from the stop's printed timetable: what a
/// bookmark can still show offline once its saved real-time departures run out.
///
/// `@unchecked Sendable` for the same reason as `ArrivalDeparture`: `route` is
/// a decoded model that nothing changes once its references are loaded.
public struct ScheduledDeparture: Hashable, @unchecked Sendable {
    public let tripID: TripIdentifier
    public let routeID: RouteID
    public let tripHeadsign: String
    private var stopHeadsign: String?

    /// The route, from the timetable's references, for its color.
    public let route: Route?

    /// When the trip leaves the stop, or reaches it if the stop is drop-off only.
    public let date: Date

    public init(tripID: TripIdentifier, routeID: RouteID, tripHeadsign: String, route: Route?, date: Date) {
        self.tripID = tripID
        self.routeID = routeID
        self.tripHeadsign = tripHeadsign
        self.route = route
        self.date = date
    }

    fileprivate func withStopHeadsign(_ headsign: String) -> ScheduledDeparture {
        var departure = self
        departure.stopHeadsign = String.nilifyBlankValue(headsign)
        return departure
    }

    /// Minutes from `date`, counted the way `ArrivalDeparture.arrivalDepartureMinutes`
    /// counts them, so a timetable row and a live row read the same.
    public func minutes(from date: Date) -> Int {
        Int(floor(self.date.timeIntervalSince(date) / 60.0))
    }

    /// Minutes from now.
    public var minutes: Int {
        minutes(from: .now)
    }

    /// "75 - Northgate", as `ArrivalDeparture.routeAndHeadsign` reads, so a
    /// timetable row reads like a live one.
    public var routeAndHeadsign: String {
        [route?.shortName, tripHeadsign]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " - ")
    }

    /// Whether this departure is for the trips `key` bookmarks. The timetable
    /// can publish a stop-specific headsign, or its direction headsign can
    /// be associated with the bookmark by a saved arrival.
    func matches(_ key: TripBookmarkKey, timetableHeadsigns: Set<String> = []) -> Bool {
        routeID == key.routeID
            && (tripHeadsign == key.tripHeadsign || stopHeadsign == key.tripHeadsign || timetableHeadsigns.contains(tripHeadsign))
    }

    /// Maximum scheduled-time difference between a saved `ArrivalDeparture` and
    /// its corresponding timetable entry in early-departure cases. Distinct loop
    /// visits by the same trip at the same stop are further apart than this.
    private static let sameVisitTimeTolerance: TimeInterval = 4 * 60

    /// Drops only the timetable entry each saved `ArrivalDeparture` corresponds to,
    /// rather than every entry sharing its `tripID`, so a later loop-route visit
    /// on the same trip stays in the timetable.
    public static func excludingSavedVisits(
        matching arrivals: [ArrivalDeparture],
        from scheduledDepartures: [ScheduledDeparture]
    ) -> [ScheduledDeparture] {
        guard !arrivals.isEmpty, !scheduledDepartures.isEmpty else {
            return scheduledDepartures
        }

        var candidateIndicesByTrip = [TripIdentifier: [Int]]()
        for (index, departure) in scheduledDepartures.enumerated() {
            candidateIndicesByTrip[departure.tripID, default: []].append(index)
        }

        var excludedIndices = Set<Int>()
        for arrival in arrivals {
            guard let candidates = candidateIndicesByTrip[arrival.tripID] else { continue }
            let visitDate = arrival.departureEnabled || !arrival.arrivalEnabled
                ? arrival.scheduledDeparture
                : arrival.scheduledArrival

            let bestIndex = candidates
                .filter { !excludedIndices.contains($0) }
                .min { lhs, rhs in
                    abs(scheduledDepartures[lhs].date.timeIntervalSince(visitDate))
                        < abs(scheduledDepartures[rhs].date.timeIntervalSince(visitDate))
                }

            if let bestIndex, abs(scheduledDepartures[bestIndex].date.timeIntervalSince(visitDate)) <= sameVisitTimeTolerance {
                excludedIndices.insert(bestIndex)
            }
        }

        return scheduledDepartures.enumerated().compactMap { index, departure in
            excludedIndices.contains(index) ? nil : departure
        }
    }
}

extension ScheduleForStop {
    /// Every trip in this timetable, soonest first.
    public var scheduledDepartures: [ScheduledDeparture] {
        stopRouteSchedules.flatMap { routeSchedule in
            routeSchedule.stopRouteDirectionSchedules.flatMap { direction in
                direction.scheduleStopTimes.map { stopTime in
                    ScheduledDeparture(
                        tripID: stopTime.tripID,
                        routeID: routeSchedule.routeID,
                        tripHeadsign: direction.tripHeadsign,
                        route: routeSchedule.route,
                        date: stopTime.departureEnabled || !stopTime.arrivalEnabled ? stopTime.departureDate : stopTime.arrivalDate
                    )
                    .withStopHeadsign(stopTime.stopHeadsign)
                }
            }
        }
        .sorted { $0.date < $1.date }
    }
}

// MARK: - Formatting

public extension Formatters {
    /// "7m", or "NOW", for a timetable departure, as `shortFormattedTime(until:now:)`
    /// reads a live one.
    func shortFormattedTime(until departure: ScheduledDeparture, now: Date = Date()) -> String {
        let minutes = departure.minutes(from: now)
        return shortFormattedTime(untilMinutes: minutes, temporalState: ScheduledDeparture.temporalState(forMinutes: minutes))
    }

    /// "Departs in 7 min" for a timetable departure, as `explanation(from:now:)`
    /// reads a live one.
    func explanation(from departure: ScheduledDeparture, now: Date = Date()) -> String {
        let minutes = departure.minutes(from: now)
        return explanationForArrivalDeparture(
            tempuraState: ScheduledDeparture.temporalState(forMinutes: minutes),
            arrivalDepartureStatus: .departing,
            arrivalDepartureMinutes: minutes
        )
    }
}

private extension ScheduledDeparture {
    static func temporalState(forMinutes minutes: Int) -> TemporalState {
        if minutes < 0 {
            return .past
        } else if minutes == 0 {
            return .present
        } else {
            return .future
        }
    }
}
