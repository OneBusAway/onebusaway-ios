//
//  ArrivalDeparture.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public typealias TripIdentifier = String

// @unchecked Sendable per the HasReferences concurrency contract (see References.swift):
// mutation is confined to decode + loadReferences, before the instance is shared.
public final class ArrivalDeparture: NSObject, Identifiable, Decodable, HasReferences, @unchecked Sendable {

    /// true if this transit vehicle is one that riders could arrive on
    public let arrivalEnabled: Bool

    /// the index of this arrival's trip into the sequence of trips for the active block.
    /// Compare to `blockTripSequence` in a `TripStatus` element to determine where the
    /// `ArrivalDeparture` is on the block in comparison to the active block location.
    public let blockTripSequence: Int

    /// true if this transit vehicle is one that riders can depart on
    public let departureEnabled: Bool

    /// distance of the arriving transit vehicle from the stop, in meters
    public let distanceFromStop: Double

    /// Information about frequency based scheduling, if applicable to the trip
    public let frequency: Frequency?

    public let lastUpdated: Date

    /// The number of stops between the arriving transit vehicle and the current stop (doesn’t include the current stop)
    public let numberOfStopsAway: Int

    ///  true if we have real-time arrival info available for this trip
    public let predicted: Bool

    /// Predicted arrival time. `nil` if no real-time information is available.
    public let predictedArrival: Date?

    /// Predicted departure time. `nil` if no real-time information is available.
    public let predictedDeparture: Date?

    /// the route id for the arriving vehicle
    public let routeID: RouteID

    /// the route for the arriving vehicle
    public private(set) var route: Route?

    /// the route long name that potentially overrides the route long name in the referenced `Route` element
    internal let _routeLongName: String?

    /// the route short name that potentially overrides the route short name in the referenced `Route` element
    internal let _routeShortName: String?

    /// The arrival date according to the schedule
    public let scheduledArrival: Date

    /// The departure date according to the schedule
    public let scheduledDeparture: Date

    /// Time of midnight for start of the service date for the trip
    public let serviceDate: Date

    /// Active service alert IDs for this trip.
    let situationIDs: [String]

    /// Active service alerts for this trip
    public private(set) var serviceAlerts = [ServiceAlert]()

    public let status: String

    /// The stop id of the stop the vehicle is arriving at
    public let stopID: StopID

    /// The stop the vehicle is arriving at
    public private(set) var stop: Stop?

    /// The index of the stop into the sequence of stops that make up the trip for this arrival
    public let stopSequence: Int

    /// The number of stops in this active trip
    public let totalStopsInTrip: Int?

    /// The trip headsign that potentially overrides the trip headsign in the referenced `Trip` element
    internal let _tripHeadsign: String?

    /// The trip id for the arriving vehicle
    public let tripID: TripIdentifier

    /// The Trip for the arriving vehicle
    public private(set) var trip: Trip?

    /// Trip-specific status for the arriving transit vehicle
    public let tripStatus: TripStatus?

    /// The ID of the arriving transit vehicle
    public let vehicleID: String?

    public private(set) var regionIdentifier: Int?

    private enum CodingKeys: String, CodingKey {
        case arrivalEnabled
        case blockTripSequence
        case departureEnabled
        case distanceFromStop
        case frequency
        case occupancyStatus
        case historicalOccupancyStatus = "historicalOccupancy"
        case lastUpdated = "lastUpdateTime"
        case numberOfStopsAway
        case predicted
        case predictedArrival = "predictedArrivalTime"
        case predictedDeparture = "predictedDepartureTime"
        case routeID = "routeId"
        case routeLongName
        case routeShortName
        case scheduledArrival = "scheduledArrivalTime"
        case scheduledDeparture = "scheduledDepartureTime"
        case serviceDate
        case situationIDs = "situationIds"
        case status
        case stopID = "stopId"
        case stopSequence
        case totalStopsInTrip
        case tripHeadsign
        case tripID = "tripId"
        case tripStatus
        case vehicleID = "vehicleId"
    }

    public init(
        arrivalEnabled: Bool = true,
        blockTripSequence: Int = 0,
        departureEnabled: Bool = true,
        distanceFromStop: Double = 0.0,
        frequency: Frequency? = nil,
        lastUpdated: Date = Date(),
        numberOfStopsAway: Int = 0,
        predicted: Bool = false,
        predictedArrival: Date? = nil,
        predictedDeparture: Date? = nil,
        routeID: RouteID,
        route: Route? = nil,
        routeLongName: String? = nil,
        routeShortName: String? = nil,
        scheduledArrival: Date,
        scheduledDeparture: Date,
        serviceDate: Date,
        situationIDs: [String] = [],
        serviceAlerts: [ServiceAlert] = [],
        status: String = "default",
        stopID: StopID,
        stop: Stop? = nil,
        stopSequence: Int = 0,
        totalStopsInTrip: Int? = nil,
        tripHeadsign: String? = nil,
        tripID: TripIdentifier,
        trip: Trip? = nil,
        tripStatus: TripStatus? = nil,
        vehicleID: String? = nil,
        regionIdentifier: Int? = nil,
        occupancyStatus: OccupancyStatus? = nil,
        historicalOccupancyStatus: OccupancyStatus? = nil
    ) {
        self.arrivalEnabled = arrivalEnabled
        self.blockTripSequence = blockTripSequence
        self.departureEnabled = departureEnabled
        self.distanceFromStop = distanceFromStop
        self.frequency = frequency
        self.lastUpdated = lastUpdated
        self.numberOfStopsAway = numberOfStopsAway
        self.predicted = predicted
        self.predictedArrival = predictedArrival
        self.predictedDeparture = predictedDeparture
        self.routeID = routeID
        self.route = route
        self._routeLongName = routeLongName
        self._routeShortName = routeShortName
        self.scheduledArrival = scheduledArrival
        self.scheduledDeparture = scheduledDeparture
        self.serviceDate = serviceDate
        self.situationIDs = situationIDs
        self.serviceAlerts = serviceAlerts
        self.status = status
        self.stopID = stopID
        self.stop = stop
        self.stopSequence = stopSequence
        self.totalStopsInTrip = totalStopsInTrip
        self._tripHeadsign = tripHeadsign
        self.tripID = tripID
        self.trip = trip
        self.tripStatus = tripStatus
        self.vehicleID = vehicleID
        self.regionIdentifier = regionIdentifier
        self.occupancyStatus = occupancyStatus
        self.historicalOccupancyStatus = historicalOccupancyStatus
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        arrivalEnabled = try container.decode(Bool.self, forKey: .arrivalEnabled)
        blockTripSequence = try container.decode(Int.self, forKey: .blockTripSequence)
        departureEnabled = try container.decode(Bool.self, forKey: .departureEnabled)
        distanceFromStop = try container.decode(Double.self, forKey: .distanceFromStop)
        frequency = try? container.decodeIfPresent(Frequency.self, forKey: .frequency)
        lastUpdated = try container.decode(Date.self, forKey: .lastUpdated)
        numberOfStopsAway = try container.decode(Int.self, forKey: .numberOfStopsAway)
        predicted = try container.decode(Bool.self, forKey: .predicted)

        if let predictedArrivalDate = try container.decodeIfPresent(Date.self, forKey: .predictedArrival) {
            predictedArrival = ModelHelpers.nilifyDate(predictedArrivalDate, earlierThan: Self.earliestPlausibleDate)
        } else {
            predictedArrival = nil
        }

        if let predictedDepartureDate = try container.decodeIfPresent(Date.self, forKey: .predictedDeparture) {
            predictedDeparture = ModelHelpers.nilifyDate(predictedDepartureDate, earlierThan: Self.earliestPlausibleDate)
        } else {
            predictedDeparture = nil
        }

        routeID = try container.decode(RouteID.self, forKey: .routeID)

        _routeLongName = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .routeLongName))
        _routeShortName = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .routeShortName))
        scheduledArrival = try container.decode(Date.self, forKey: .scheduledArrival)
        scheduledDeparture = try container.decode(Date.self, forKey: .scheduledDeparture)
        serviceDate = try container.decode(Date.self, forKey: .serviceDate)

        situationIDs = try container.decode([String].self, forKey: .situationIDs)

        status = try container.decode(String.self, forKey: .status)

        stopID = try container.decode(String.self, forKey: .stopID)

        stopSequence = try container.decode(Int.self, forKey: .stopSequence)
        totalStopsInTrip = try? container.decodeIfPresent(Int.self, forKey: .totalStopsInTrip)
        _tripHeadsign = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .tripHeadsign))

        tripID = try container.decode(TripIdentifier.self, forKey: .tripID)

        tripStatus = try? container.decodeIfPresent(TripStatus.self, forKey: .tripStatus)
        vehicleID = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .vehicleID))

        occupancyStatus = try container.decodeIfPresent(OccupancyStatus.self, forKey: .occupancyStatus)
        historicalOccupancyStatus = try container.decodeIfPresent(OccupancyStatus.self, forKey: .historicalOccupancyStatus)
    }

    // MARK: - HasReferences

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        // `route`, `stop`, and `trip` are optionals, so an API
        // payload whose references omit any of them must leave it nil rather than
        // trap here. Consumers coalesce them; see `routeShortName`,
        // `routeLongName`, and `tripHeadsign` below.
        route = references.routeWithID(routeID)
        serviceAlerts = references.serviceAlertsWithIDs(situationIDs)
        stop = references.stopWithID(stopID)
        trip = references.tripWithID(tripID)
        tripStatus?.loadReferences(references, regionIdentifier: regionIdentifier)
        self.regionIdentifier = regionIdentifier
    }

    // MARK: - Helpers/Names

    /// Provides an ID for this arrival departure consisting of its Stop, Trip, and Route IDs,
    /// plus the service date and stop sequence. The latter two disambiguate the same trip
    /// serving this stop more than once: loop routes visit a stop at multiple sequences, and
    /// trips can repeat across consecutive service dates.
    public var id: String {
        return "stop=\(stopID),trip=\(tripID),route=\(routeID),serviceDate=\(serviceDate.timeIntervalSince1970),sequence=\(stopSequence),status=\(arrivalDepartureStatus)"
    }

    /// Provides the best available trip headsign.
    public var tripHeadsign: String? {
        return _tripHeadsign ?? trip?.headsign
    }

    /// Provides the best available long name for this route.
    public var routeLongName: String? {
        return _routeLongName ?? route?.longName
    }

    /// Provides the best available short name for this route.
    public var routeShortName: String {
        return _routeShortName ?? route?.shortName ?? ""
    }

    /// Best available rider-facing route name, never blank: the short name,
    /// then the long name, then the route ID as a last resort. An unresolved
    /// route with no name on the entry still shows an identifier instead of
    /// a blank badge.
    public var routeDisplayName: String {
        if !routeShortName.isEmpty { return routeShortName }
        if let routeLongName, !routeLongName.isEmpty { return routeLongName }
        return routeID
    }

    /// Provides the best available name for this route.
    public var routeName: String {
        return routeShortName
    }

    /// A composite of the route name and headsign.
    public var routeAndHeadsign: String {
        [String.nilifyBlankValue(routeName), String.nilifyBlankValue(tripHeadsign)]
            .compactMap { $0 }
            .joined(separator: " - ")
    }

    /// Reference-safe accessors for callers that may receive partial fixtures without loaded references.
    var safeRouteShortName: String? {
        if let short = String.nilifyBlankValue(_routeShortName) { return short }
        let loadedRoute: Route? = route
        return String.nilifyBlankValue(loadedRoute?.shortName)
            ?? String.nilifyBlankValue(_routeLongName)
            ?? String.nilifyBlankValue(loadedRoute?.longName)
    }

    var safeTripHeadsign: String? {
        if let headsign = String.nilifyBlankValue(_tripHeadsign) { return headsign }
        let loadedTrip: Trip? = trip
        return String.nilifyBlankValue(loadedTrip?.headsign)
    }

    var safeRouteColorHex: String? {
        let loadedRoute: Route? = route
        return loadedRoute?.color?.toHex
    }

    var safeRouteTextColorHex: String? {
        let loadedRoute: Route? = route
        return loadedRoute?.textColor?.toHex
    }

    // MARK: - Helpers/Statuses+Times

    /// Whether this trip represents an arrival at or departure from this stop.
    ///
    /// This becomes relevant at the beginning of a trip, where a vehicle may have a significant delay
    /// between its arrival and departure due to a scheduled layover.
    public var arrivalDepartureStatus: ArrivalDepartureStatus {
        if arrivalEnabled != departureEnabled { return departureEnabled ? .departing : .arriving }
        return stopSequence == 0 ? .departing : .arriving
    }

    /// True if this is the last stop on a given trip, false if it is not, and nil if the result can't be determined.
    public var isLastStopOnTrip: Bool? {
        guard let totalStopsInTrip = totalStopsInTrip else { return nil }

        return stopSequence == totalStopsInTrip - 1
    }

    /// The earliest date considered plausible for display. Matches the threshold used by
    /// `ModelHelpers.nilifyDate` when nullifying predicted times during decode.
    public static let earliestPlausibleDate = Date(timeIntervalSinceReferenceDate: 1.0)

    /// Whether `arrivalDepartureDate` is after the epoch/null sentinel threshold.
    public var hasPlausibleArrivalDepartureDate: Bool {
        arrivalDepartureDate >= Self.earliestPlausibleDate
    }

    /// Best available departure timestamp, independent of `stopSequence` layover arrival vs.
    /// departure heuristics: the prediction when the feed vouches for it, else the timetable.
    public var departureDate: Date {
        predicted ? predictedDeparture ?? scheduledDeparture : scheduledDeparture
    }

    /// Whether `departureDate` is after the epoch/null sentinel threshold.
    public var hasPlausibleDepartureDate: Bool {
        departureDate >= Self.earliestPlausibleDate
    }

    /// A singular value that can be displayed in the UI to represent the best date for this trip.
    ///
    /// A payload can carry prediction timestamps while declaring `predicted: false`. Those aren't
    /// trusted, so the timetable is used instead.
    public var arrivalDepartureDate: Date {
        predicted ? reportedDate : scheduledDate
    }

    /// The prediction exactly as the feed reported it, whether or not `predicted` vouches for it.
    private var reportedDate: Date {
        switch arrivalDepartureStatus {
        case .arriving:
            return predictedArrival ?? scheduledArrival
        case .departing:
            return predictedDeparture ?? scheduledDeparture
        }
    }

    /// A singular value that can be displayed in the UI to represent the best scheduled date for this trip.
    public var scheduledDate: Date {
        switch arrivalDepartureStatus {
        case .arriving:
            return scheduledArrival
        case .departing:
            return scheduledDeparture
        }
    }

    /// Number of minutes until/after `arrivalDepartureDate` relative to `date`, rounded down to the
    /// minute containing the departure: the minute still in progress is 0, and any elapsed time
    /// after the departure is negative, so the `.past` boundary in `temporalState(at:)` lands on
    /// the departure itself instead of a minute after it.
    public func arrivalDepartureMinutes(from date: Date) -> Int {
        Int(floor(arrivalDepartureDate.timeIntervalSince(date) / 60.0))
    }

    /// Number of minutes until/after `arrivalDepartureDate`, rounded down to the
    /// minute containing the departure.
    public var arrivalDepartureMinutes: Int {
        arrivalDepartureMinutes(from: Date())
    }

    /// Whether `arrivalDepartureDate` occurred in the past, is occurring now, or is occurring in the
    /// future relative to `date`.
    public func temporalState(at date: Date) -> TemporalState {
        let minutes = arrivalDepartureMinutes(from: date)
        if minutes < 0 {
            // Arrived/Departed abs(minutes) min ago
            return .past
        }
        else if minutes == 0 {
            // Arriving/Departing now
            return .present
        }
        else {
            // Arrives/Departs in (minutes) min
            return .future
        }
    }

    /// Whether `arrivalDepartureDate` occurred in the past, is occurring now, or is occurring in the future.
    public var temporalState: TemporalState {
        temporalState(at: Date())
    }

    /// This is the number of minutes that the predicted arrival/departure time deviates
    /// from the official, scheduled arrival/departure time for this vehicle on this trip.
    ///
    /// - Note: Rounded to the nearest whole minute.
    public var deviationFromScheduleInMinutes: Int {
        scheduleDeviation?.minutes ?? 0
    }

    /// Compare arrivals against scheduled arrival to exclude any layover.
    private var scheduleDeviation: ScheduleDeviation? {
        ScheduleDeviation(seconds: reportedDate.timeIntervalSince(scheduledDate))
    }

    /// Is this trip early, on time, delayed, or of an unknown status?
    public var scheduleStatus: ScheduleStatus {
        guard predicted else { return .unknown }
        return scheduleDeviation?.status ?? .unknown
    }

    // MARK: - Occupancy Status

    /// For transit systems that support it, this value represents the current occupancy
    /// of the vehicle represented by this ArrivalDeparture object.
    ///
    /// For more information, see https://developers.google.com/transit/gtfs-realtime/reference#enum-occupancystatus
    public let occupancyStatus: OccupancyStatus?

    /// For transit systems that support it, this value represents the historical occupancy
    /// of the vehicle represented by this ArrivalDeparture object.
    public let historicalOccupancyStatus: OccupancyStatus?

    public enum OccupancyStatus: String, Codable, Sendable {
        case unknown = ""
        case empty = "EMPTY"
        case manySeatsAvailable = "MANY_SEATS_AVAILABLE"
        case fewSeatsAvailable = "FEW_SEATS_AVAILABLE"
        case standingRoomOnly = "STANDING_ROOM_ONLY"
        case crushedStandingRoomOnly = "CRUSHED_STANDING_ROOM_ONLY"
        case full = "FULL"
        case notAcceptingPassengers = "NOT_ACCEPTING_PASSENGERS"
        case noDataAvailable = "NO_DATA_AVAILABLE"
        case notBoardable = "NOT_BOARDABLE"
    }

    // MARK: - Equality and Hashing

    public override func isEqual(_ object: Any?) -> Bool {
        guard let rhs = object as? ArrivalDeparture else { return false }
        return
            arrivalEnabled == rhs.arrivalEnabled &&
            blockTripSequence == rhs.blockTripSequence &&
            departureEnabled == rhs.departureEnabled &&
            distanceFromStop == rhs.distanceFromStop &&
            frequency == rhs.frequency &&
            lastUpdated == rhs.lastUpdated &&
            numberOfStopsAway == rhs.numberOfStopsAway &&
            occupancyStatus == rhs.occupancyStatus &&
            predicted == rhs.predicted &&
            predictedArrival == rhs.predictedArrival &&
            predictedDeparture == rhs.predictedDeparture &&
            regionIdentifier == rhs.regionIdentifier &&
            routeID == rhs.routeID &&
            route == rhs.route &&
            _routeLongName == rhs._routeLongName &&
            _routeShortName == rhs._routeShortName &&
            scheduledArrival == rhs.scheduledArrival &&
            scheduledDeparture == rhs.scheduledDeparture &&
            serviceDate == rhs.serviceDate &&
            situationIDs == rhs.situationIDs &&
            serviceAlerts == rhs.serviceAlerts &&
            status == rhs.status &&
            stopID == rhs.stopID &&
            stop == rhs.stop &&
            stopSequence == rhs.stopSequence &&
            totalStopsInTrip == rhs.totalStopsInTrip &&
            _tripHeadsign == rhs._tripHeadsign &&
            tripID == rhs.tripID &&
            trip == rhs.trip &&
            tripStatus == rhs.tripStatus &&
            vehicleID == rhs.vehicleID
    }

    override public var hash: Int {
        var hasher = Hasher()
        hasher.combine(arrivalEnabled)
        hasher.combine(blockTripSequence)
        hasher.combine(departureEnabled)
        hasher.combine(distanceFromStop)
        hasher.combine(frequency)
        hasher.combine(lastUpdated)
        hasher.combine(numberOfStopsAway)
        hasher.combine(occupancyStatus)
        hasher.combine(predicted)
        hasher.combine(predictedArrival)
        hasher.combine(predictedDeparture)
        hasher.combine(regionIdentifier)
        hasher.combine(routeID)
        hasher.combine(route)
        hasher.combine(_routeLongName)
        hasher.combine(_routeShortName)
        hasher.combine(scheduledArrival)
        hasher.combine(scheduledDeparture)
        hasher.combine(serviceDate)
        hasher.combine(situationIDs)
        hasher.combine(serviceAlerts)
        hasher.combine(status)
        hasher.combine(stopID)
        hasher.combine(stop)
        hasher.combine(stopSequence)
        hasher.combine(totalStopsInTrip)
        hasher.combine(_tripHeadsign)
        hasher.combine(tripID)
        hasher.combine(trip)
        hasher.combine(tripStatus)
        hasher.combine(vehicleID)
        return hasher.finalize()
    }

    public override var debugDescription: String {
        var builder = DebugDescriptionBuilder(baseDescription: super.debugDescription)
        builder.add(key: "routeAndHeadsign", value: routeAndHeadsign)
        builder.add(key: "arrivalEnabled", value: arrivalEnabled)
        builder.add(key: "blockTripSequence", value: blockTripSequence)
        builder.add(key: "departureEnabled", value: departureEnabled)
        builder.add(key: "distanceFromStop", value: distanceFromStop)
        builder.add(key: "frequency", value: frequency)
        builder.add(key: "lastUpdated", value: lastUpdated)
        builder.add(key: "numberOfStopsAway", value: numberOfStopsAway)
        builder.add(key: "occupancyStatus", value: occupancyStatus)
        builder.add(key: "predicted", value: predicted)
        builder.add(key: "predictedArrival", value: predictedArrival)
        builder.add(key: "predictedDeparture", value: predictedDeparture)
        builder.add(key: "regionIdentifier", value: regionIdentifier)
        builder.add(key: "routeID", value: routeID)
        builder.add(key: "scheduledArrival", value: scheduledArrival)
        builder.add(key: "scheduledDeparture", value: scheduledDeparture)
        builder.add(key: "serviceDate", value: serviceDate)
        builder.add(key: "situationIDs", value: situationIDs)
        builder.add(key: "status", value: status)
        builder.add(key: "stopID", value: stopID)
        builder.add(key: "stopSequence", value: stopSequence)
        builder.add(key: "totalStopsInTrip", value: totalStopsInTrip)
        builder.add(key: "_tripHeadsign", value: _tripHeadsign)
        builder.add(key: "tripID", value: tripID)
        builder.add(key: "tripStatus", value: tripStatus)
        builder.add(key: "vehicleID", value: vehicleID)
        return builder.description
    }
}

public enum ArrivalDepartureStatus: Int {
    case arriving, departing
}

public enum ScheduleStatus: Int, Sendable {
    case unknown, early, onTime, delayed
}

/// Classify the unrounded delay, but display it in whole minutes.
package struct ScheduleDeviation {
    package let minutes: Int
    package let status: ScheduleStatus

    package init?(seconds: TimeInterval) {
        guard let minutes = Int(exactly: (seconds / 60).rounded()), minutes != Int.min else { return nil }
        self.minutes = minutes
        if seconds < -90 {
            status = .early
        } else if seconds < 90 {
            status = .onTime
        } else {
            status = .delayed
        }
    }
}

public enum TemporalState: Int {
    case past, present, future
}

// MARK: - [ArrivalDeparture] Extensions

public extension Sequence where Element == ArrivalDeparture {
    /// Filters out all `ArrivalDeparture` objects from the receiver that should be hidden according to `preferences`.
    /// - Parameter preferences: The `StopPreferences` object that will be used to hide `ArrivalDeparture`s.
    func filter(preferences: StopPreferences) -> [ArrivalDeparture] {
        filter { !preferences.isRouteIDHidden($0.routeID) }
    }

    /// Filters arrivals/departures based on real-time data availability.
    /// - Parameter arrivalDepartureFilter: Controls whether to show all, only estimated, or only scheduled arrivals.
    func filter(by arrivalDepartureFilter: ArrivalDepartureFilter) -> [ArrivalDeparture] {
        switch arrivalDepartureFilter {
        case .all:
            return Array(self)
        case .estimatedOnly:
            return filter { $0.predicted }
        case .scheduledOnly:
            return filter { !$0.predicted }
        }
    }

    /// Filters out `Route`s that are marked as hidden by `preferences`, and then groups the remaining `ArrivalDeparture`s by `Route`.
    /// - Parameter preferences: The `StopPreferences` object that will be used to hide `ArrivalDeparture`s.
    /// - Parameter filter: Whether the groups should also be filtered (i.e. have `Route`s hidden).
    func group(preferences: StopPreferences, filter: Bool) -> [GroupedArrivalDeparture] {
        let hiddenRoutes = Set(preferences.hiddenRoutes)

        var groups = [Route: [ArrivalDeparture]]()

        for arrDep in self {
            if filter && hiddenRoutes.contains(arrDep.routeID) {
                continue
            }

            // Grouping is keyed by route, so an arrival whose route reference is
            // unresolved has no group to belong to; skip it rather than trap.
            guard let route = arrDep.route else {
                continue
            }

            var list = groups[route, default: [ArrivalDeparture]()]
            list.append(arrDep)
            groups[route] = list
        }

        return groups.map { (k, v) -> GroupedArrivalDeparture in
            GroupedArrivalDeparture(route: k, arrivalDepartures: v)
        }
    }
}
