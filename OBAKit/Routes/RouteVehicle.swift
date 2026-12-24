//
//  RouteVehicle.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import OBAKitCore

/// A vehicle running a route now, from trips-for-route: which way it is going,
/// where it is among that direction's stops, and how late it is. The route page's
/// list and its map are both built from these, so the two can't disagree.
struct RouteVehicle: Identifiable {

    /// Where the vehicle is among its direction's stops, by stop ID.
    enum Place: Equatable {
        /// At the stop, or about to reach it.
        case at(StopID)
        /// Past the stop before this one, and not yet at this one.
        case approaching(StopID)
    }

    /// The vehicle's ID, or its trip's when the agency reports none.
    let id: String
    /// The trip the vehicle is running, which a tap opens.
    let trip: TripDetails
    /// Nil on a route with no directions.
    let directionID: StopsForRoute.Direction.ID?
    /// Nil when the list can't place it, as on a loop's revisited stop. The map
    /// still draws it.
    let place: Place?
    let coordinate: CLLocationCoordinate2D
    /// In degrees, as OBA reports it.
    let orientation: CLLocationDirection
    let routeType: Route.RouteType
    let status: DepartureStatus
    /// What the list row shows above the lateness, and VoiceOver reads first.
    let placeDescription: String?
    let accessibilityLabel: String

    /// A fix older than this no longer says where the vehicle is.
    static let staleFixAge: TimeInterval = 300

    /// Within this many seconds of its next stop, by the schedule, a vehicle is at it.
    static let atStopSeconds = 30

    /// Every vehicle the response shows running `stopsForRoute`, once each.
    ///
    /// The response lists every trip of each vehicle's block, so an entry is kept
    /// only when its status is live and for that very trip (`VehicleFix` says so):
    /// that drops a block's other trips, other routes' trips, scheduled-only and
    /// canceled trips, and the placeholder entries that report no GPS fix.
    static func vehicles(from trips: [TripDetails], on stopsForRoute: StopsForRoute, serverTime: Date) -> [RouteVehicle] {
        var seen = Set<String>()
        return trips.compactMap { details -> RouteVehicle? in
            guard let status = details.status,
                  let fix = VehicleFix(tripStatus: status, tripID: details.tripID),
                  serverTime.timeIntervalSince(fix.fixTime) <= staleFixAge,
                  let trip = details.trip, trip.routeID == stopsForRoute.id,
                  let coordinate = coordinate(of: status),
                  case .resolved(let directionID) = directionMatch(
                      tripDirection: trip.direction,
                      nextStopID: status.nextStopID,
                      in: stopsForRoute.directions
                  ),
                  seen.insert(status.vehicleID ?? details.tripID).inserted
            else { return nil }

            let direction = stopsForRoute.directions.first { $0.id == directionID }
            let place = direction.flatMap { place(of: status, along: $0) }
            let deviation = ScheduleDeviation(seconds: status.scheduleDeviation)
            let departureStatus = DepartureStatus(
                isRealTime: true,
                scheduleStatus: deviation?.status ?? .unknown,
                deviationMinutes: deviation?.minutes ?? 0
            )
            let stopName = place.flatMap { place in
                direction?.stops.first { $0.id == place.stopID }?.name
            }
            let placeDescription = place.flatMap { place in stopName.map { describe(place, stopName: $0) } }
            let routeType = stopsForRoute.route?.routeType ?? .bus
            let mode = Formatters.routeTypeToString(routeType) ?? Formatters.routeTypeToString(.bus) ?? ""

            return RouteVehicle(
                id: status.vehicleID ?? details.tripID,
                trip: details,
                directionID: directionID,
                place: place,
                coordinate: coordinate,
                orientation: status.orientation,
                routeType: routeType,
                status: departureStatus,
                placeDescription: placeDescription,
                accessibilityLabel: [mode, placeDescription, departureStatus.label].compactMap { $0 }.joined(separator: ", ")
            )
        }
    }

    enum DirectionMatch: Equatable {
        /// Nil on a route with no directions, where every vehicle belongs.
        case resolved(StopsForRoute.Direction.ID?)
        /// Can't be told, so the vehicle is shown in neither.
        case unknown
    }

    /// The direction a trip runs: the one whose stop group carries its GTFS
    /// direction, or failing that the only one that has its next stop.
    static func directionMatch(
        tripDirection: String?,
        nextStopID: StopID?,
        in directions: [StopsForRoute.Direction]
    ) -> DirectionMatch {
        guard !directions.isEmpty else { return .resolved(nil) }
        if let tripDirection {
            let matches = directions.filter { $0.tripDirection == tripDirection }
            if matches.count == 1 { return .resolved(matches[0].id) }
        }
        if let nextStopID {
            let holders = directions.filter { direction in direction.stops.contains { $0.id == nextStopID } }
            if holders.count == 1 { return .resolved(holders[0].id) }
        }
        return .unknown
    }

    /// Where the vehicle is along `direction`: at its next stop when it is about to
    /// reach it, or before that stop otherwise. A vehicle bound for the first stop
    /// is waiting there to start.
    static func place(of status: TripStatus, along direction: StopsForRoute.Direction) -> Place? {
        guard let nextStopID = status.nextStopID,
              !direction.revisitedStopIDs.contains(nextStopID),
              let index = direction.stops.firstIndex(where: { $0.id == nextStopID }) else { return nil }
        if index == 0 || (status.closestStopID == nextStopID && status.nextStopTimeOffset <= atStopSeconds) {
            return .at(nextStopID)
        }
        return .approaching(nextStopID)
    }

    /// `position` preferred, as on the stop page's map, and never null island.
    private static func coordinate(of status: TripStatus) -> CLLocationCoordinate2D? {
        guard let coordinate = (status.position ?? status.lastKnownLocation)?.coordinate,
              CLLocationCoordinate2DIsValid(coordinate), !coordinate.isNullIsland else { return nil }
        return coordinate
    }

    private static func describe(_ place: Place, stopName: String) -> String {
        switch place {
        case .at:
            let format = OBALoc("route_stops.vehicle.at_fmt", value: "At %@", comment: "Where a vehicle is in a route's stop list. %@ is the name of the stop it is at.")
            return String(format: format, stopName)
        case .approaching:
            let format = OBALoc("route_stops.vehicle.approaching_fmt", value: "Approaching %@", comment: "Where a vehicle is in a route's stop list. %@ is the name of the next stop it will reach.")
            return String(format: format, stopName)
        }
    }
}

extension RouteVehicle.Place {
    var stopID: StopID {
        switch self {
        case .at(let stopID), .approaching(let stopID): stopID
        }
    }
}
