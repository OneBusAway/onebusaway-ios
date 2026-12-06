//
//  ScheduleForRoute.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

// swiftlint:disable nesting

// @unchecked Sendable per the HasReferences concurrency contract (see References.swift):
// mutation is confined to decode + loadReferences, before the instance is shared.

/// Retrieves a full schedule for a route for a particular day.
///
/// The schedule includes arrival/departure times for all stops along the route,
/// organized by direction of travel and trip.
public final class ScheduleForRoute: NSObject, Identifiable, Decodable, HasReferences, @unchecked Sendable {
    public var id: String {
        return routeID
    }

    /// The route ID
    public let routeID: String

    /// The date for which the schedule applies (Unix timestamp in milliseconds)
    public let scheduleDate: Date

    /// Service IDs active on this date
    public let serviceIDs: [String]

    /// Groupings of stops and trips by direction
    public let stopTripGroupings: [StopTripGrouping]

    /// The route object, populated from references
    public private(set) var route: Route?

    /// Region identifier for reference loading
    public private(set) var regionIdentifier: Int?

    private enum CodingKeys: String, CodingKey {
        case routeID = "routeId"
        case scheduleDate
        case serviceIDs = "serviceIds"
        case stopTripGroupings
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        routeID = try container.decode(String.self, forKey: .routeID)

        // scheduleDate is in milliseconds since epoch
        let scheduleDateMs = try container.decode(Double.self, forKey: .scheduleDate)
        scheduleDate = Date(timeIntervalSince1970: scheduleDateMs / 1000.0)

        serviceIDs = try container.decode([String].self, forKey: .serviceIDs)
        stopTripGroupings = try container.decode([StopTripGrouping].self, forKey: .stopTripGroupings)
    }

    // MARK: - HasReferences

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        route = references.routeWithID(routeID)
        stopTripGroupings.loadReferences(references, regionIdentifier: regionIdentifier)
        self.regionIdentifier = regionIdentifier
    }

    // MARK: - Nested Types

    /// A grouping of stops and trips for a particular direction
    public final class StopTripGrouping: NSObject, Decodable, HasReferences, @unchecked Sendable {
        /// The direction ID (e.g., "0" or "1")
        public let directionID: String

        /// The list of stop IDs in order for this direction
        public let stopIDs: [String]

        /// The headsigns for trips in this direction
        public let tripHeadsigns: [String]

        /// The trip IDs for this direction
        public let tripIDs: [String]

        /// Detailed stop time information for each trip
        public let tripsWithStopTimes: [TripWithStopTimes]

        /// Stops for this direction, populated from references
        public private(set) var stops: [Stop] = []

        /// Region identifier for reference loading
        public private(set) var regionIdentifier: Int?

        private enum CodingKeys: String, CodingKey {
            case directionID = "directionId"
            case stopIDs = "stopIds"
            case tripHeadsigns
            case tripIDs = "tripIds"
            case tripsWithStopTimes
        }

        public required init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            directionID = try container.decode(String.self, forKey: .directionID)
            stopIDs = try container.decode([String].self, forKey: .stopIDs)
            tripHeadsigns = try container.decode([String].self, forKey: .tripHeadsigns)
            tripIDs = try container.decode([String].self, forKey: .tripIDs)
            tripsWithStopTimes = try container.decode([TripWithStopTimes].self, forKey: .tripsWithStopTimes)
        }

        public func loadReferences(_ references: References, regionIdentifier: Int?) {
            stops = references.stopsWithIDs(stopIDs)
            self.regionIdentifier = regionIdentifier
        }
    }

    /// A single trip with its stop times
    public final class TripWithStopTimes: NSObject, Decodable, @unchecked Sendable {
        /// The trip ID
        public let tripID: String

        /// Stop times for this trip
        public let stopTimes: [RouteScheduleStopTime]

        private enum CodingKeys: String, CodingKey {
            case tripID = "tripId"
            case stopTimes
        }

        public required init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            tripID = try container.decode(String.self, forKey: .tripID)
            stopTimes = try container.decode([RouteScheduleStopTime].self, forKey: .stopTimes)
        }
    }

    /// A single stop time entry in the route schedule
    public final class RouteScheduleStopTime: NSObject, Decodable, @unchecked Sendable {
        /// The stop ID
        public let stopID: String

        /// The trip ID
        public let tripID: String

        /// Arrival time in GTFS seconds (from local noon minus 12 hours of the service day)
        public let arrivalTime: Int

        /// Departure time in GTFS seconds (from local noon minus 12 hours of the service day)
        public let departureTime: Int

        /// Whether arrival tracking is enabled
        public let arrivalEnabled: Bool

        /// Whether departure tracking is enabled
        public let departureEnabled: Bool

        /// The service ID (may be empty string)
        public let serviceID: String

        /// Stop headsign override (may be empty string)
        public let stopHeadsign: String

        private enum CodingKeys: String, CodingKey {
            case stopID = "stopId"
            case tripID = "tripId"
            case arrivalTime
            case departureTime
            case arrivalEnabled
            case departureEnabled
            case serviceID = "serviceId"
            case stopHeadsign
        }

        public required init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            stopID = try container.decode(String.self, forKey: .stopID)
            tripID = try container.decode(String.self, forKey: .tripID)
            // Seconds since midnight, not an epoch value — fits a 32-bit Int.
            // swiftlint:disable:next epoch_decoded_as_int
            arrivalTime = try container.decode(Int.self, forKey: .arrivalTime)
            // swiftlint:disable:next epoch_decoded_as_int
            departureTime = try container.decode(Int.self, forKey: .departureTime)
            arrivalEnabled = try container.decode(Bool.self, forKey: .arrivalEnabled)
            departureEnabled = try container.decode(Bool.self, forKey: .departureEnabled)
            serviceID = try container.decodeIfPresent(String.self, forKey: .serviceID) ?? ""
            stopHeadsign = try container.decodeIfPresent(String.self, forKey: .stopHeadsign) ?? ""
        }

        /// Formats the arrival time as a Date using the provided schedule date as the base.
        ///
        /// `timeZone` must match the zone used to *format* the result (typically
        /// `formatters.timeZone`). Values follow GTFS `stop_times.txt` semantics—seconds
        /// from "local noon minus 12 hours" of the service day in `timeZone`—so post-transition
        /// times do not shift by ±1 hour on DST transition days (#2021), and so they do not
        /// shift by the device↔region offset (#332 / PR #1308).
        public func arrivalDate(for scheduleDate: Date, timeZone: TimeZone) -> Date {
            Self.date(gtfsSeconds: arrivalTime, on: scheduleDate, timeZone: timeZone)
        }

        /// Formats the departure time as a Date using the provided schedule date as the base.
        /// See `arrivalDate(for:timeZone:)` for why `timeZone` is required.
        public func departureDate(for scheduleDate: Date, timeZone: TimeZone) -> Date {
            Self.date(gtfsSeconds: departureTime, on: scheduleDate, timeZone: timeZone)
        }

        private static func date(gtfsSeconds: Int, on scheduleDate: Date, timeZone: TimeZone) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            // Servers send either local midnight or noon minus 12h, which is 23:00 on the
            // previous day on a spring-forward day. Read the day 12h later so both land on it.
            var noonComponents = calendar.dateComponents([.year, .month, .day], from: scheduleDate.addingTimeInterval(12 * 3600))
            noonComponents.hour = 12
            // Gregorian local noon always exists; startOfDay is strictly a defensive fallback.
            let anchor = calendar.date(from: noonComponents)?.addingTimeInterval(-12 * 3600)
                ?? calendar.startOfDay(for: scheduleDate)
            return anchor.addingTimeInterval(TimeInterval(gtfsSeconds))
        }
    }
}

// swiftlint:enable nesting
