//
//  TripStatus.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation

/// The `tripStatus` element captures information about the current status of a transit vehicle serving a trip. It is returned as a sub-element in a number of REST API calls.
public class TripStatus: NSObject, Identifiable, Decodable, HasReferences {
    public var id: String {
        return self.activeTripID
    }

    /// the trip id of the trip the vehicle is actively serving. All trip-specific values will be in reference to this active trip
    let activeTripID: String

    /// the trip the vehicle is actively serving. All trip-specific values will be in reference to this active trip
    public private(set) var activeTrip: Trip?

    /// the index of the active trip into the sequence of trips for the active block. Compare to `blockTripSequence`
    /// in `ArrivalAndDeparture` to determine where the active block location is relative to an arrival-and-departure.
    public let blockTripSequence: Int

    /// the id of the closest stop to the current location of the transit vehicle, whether from schedule or
    /// real-time predicted location data
    public let closestStopID: StopID

    /// The closest stop to the current location of the transit vehicle, whether from schedule or
    /// real-time predicted location data
    public private(set) var closestStop: Stop?

    /// the time offset, in seconds, from the closest stop to the current position of the transit vehicle
    /// among the stop times of the current trip. If the number is positive, the stop is coming up.
    /// If negative, the stop has already been passed.
    public let closestStopTimeOffset: Int

    /// the distance, in meters, the transit vehicle has progressed along the active trip.
    /// This is an optional value that will only be present if the underlying AVL system
    /// supplies it and is potential extrapolated from the last known reading to the current time.
    public let distanceAlongTrip: Double

    /// information about frequency based scheduling, if applicable to the trip
    public let frequency: Frequency?

    /// The last known distance along trip value received in real-time from the transit vehicle,
    /// in meters. `nil` when the server has none: Java never sets it, and maglev sends `0`
    /// when it could not project the vehicle onto the shape, so `0` decodes as `nil`.
    ///
    /// `Double`, not `Int`: maglev sends the projection fractional, and decoding that
    /// as `Int` throws, losing the whole status.
    public let lastKnownDistanceAlongTrip: Double?

    /// Last known location of the transit vehicle. This differs from the existing position field,
    /// in that the position field is potential extrapolated forward from the last known position and other data.
    public let lastKnownLocation: CLLocation?

    /// The last known orientation value received in real-time from the transit vehicle.
    public let lastKnownOrientation: CLLocationDirection?

    /// The last known real-time location update from the transit vehicle. This is different
    /// from lastUpdateTime in that it reflects the last known location update. An update from
    /// a vehicle might not contain location info, which means this field will not be updated.
    /// Will be zero if we haven't had a location update from the vehicle.
    /// `Int64`, not `Int`: this is epoch milliseconds and `Int` is 32 bits on `arm64_32` watches.
    public let lastLocationUpdateTime: Int64

    /// The last known real-time update from the transit vehicle. Will be `nil` if we haven't heard anything from the vehicle.
    public let lastUpdate: Date?

    /// Similar to `closestStopID`, except that it always captures the next stop, not the closest stop.
    /// Optional, as a vehicle may have progressed past the last stop in a trip.
    public let nextStopID: StopID?

    /// Similar to `closestStop`, except that it always captures the next stop, not the closest stop.
    /// Optional, as a vehicle may have progressed past the last stop in a trip.
    public private(set) var nextStop: Stop?

    /// Similar to `closestStopTimeOffset`, except that it always captures the next stop, not the closest stop.
    /// Optional, as a vehicle may have progressed past the last stop in a trip.
    public let nextStopTimeOffset: Int

    /// How full the vehicle is, for transit systems that report it.
    public let occupancyStatus: ArrivalDeparture.OccupancyStatus?

    /// The orientation of the transit vehicle, as an angle in degrees.
    /// Here, 0º is east, 90º is north, 180º is west, and 270º is south.
    /// This is an optional value that may be extrapolated from other data.
    public let orientation: CLLocationDirection

    /// The current journey phase of the trip
    public let phase: String

    /// Current position of the transit vehicle. This element is optional, and will only be
    /// present if the trip is actively running. If real-time arrival data is available,
    /// the position will take that into account, otherwise the position reflects the
    /// scheduled position of the vehicle.
    public let position: CLLocation?

    /// True if we have real-time arrival info available for this trip
    public let isRealTime: Bool

    /// If real-time arrival info is available, this lists the deviation from the schedule in seconds, where positive number indicates the trip is running late and negative indicates the trips is running early. If not real-time arrival info is available, this will be zero.
    public let scheduleDeviation: TimeInterval

    /// The distance, in meters, the transit vehicle is scheduled to have progress along the active trip. This is an optional value, and will only be present if the trip is in progress.
    public let scheduledDistanceAlongTrip: Double

    /// Time of midnight for start of the service date for the trip.
    public let serviceDate: Date

    /// References to `Situation`s for active service alerts applicable to this trip.
    let situationIDs: [String]

    /// Active service alerts applicable to this trip.
    public private(set) var serviceAlerts = [ServiceAlert]()

    /// Status modifier for the trip
    public let statusModifier: StatusModifier

    public enum StatusModifier: Equatable, Hashable {
        case `default`, scheduled, canceled
        case other(String)

        /// Converts a `String` into a `StatusModifier` enum value.
        /// - Parameter status: The status string.
        /// - Returns: An enum value.
        fileprivate static func decode(_ status: String) -> StatusModifier {
            switch status.uppercased() {
            case "DEFAULT": return .default
            case "SCHEDULED": return .scheduled
            case "CANCELED": return .canceled
            default: return .other(status)
            }
        }
    }

    /// The total length of the trip, in meters
    public let totalDistanceAlongTrip: Double

    /// If real-time arrival info is available, this lists the id of the transit vehicle currently running the trip.
    public let vehicleID: String?

    public private(set) var regionIdentifier: Int?

    private enum CodingKeys: String, CodingKey {
        case activeTripID = "activeTripId"
        case blockTripSequence
        case closestStopID = "closestStop"
        case closestStopTimeOffset, distanceAlongTrip, lastKnownDistanceAlongTrip, lastKnownLocation, lastKnownOrientation, lastLocationUpdateTime
        case lastUpdate = "lastUpdateTime"
        case nextStopID = "nextStop"
        case nextStopTimeOffset, occupancyStatus, orientation, phase, position
        case isRealTime = "predicted"
        case scheduleDeviation, scheduledDistanceAlongTrip, serviceDate
        case situationIDs = "situationIds"
        case status, totalDistanceAlongTrip
        case vehicleID = "vehicleId"
        case frequency
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        activeTripID = try container.decode(String.self, forKey: .activeTripID)

        blockTripSequence = try container.decode(Int.self, forKey: .blockTripSequence)

        closestStopID = try container.decode(StopID.self, forKey: .closestStopID)

        closestStopTimeOffset = try container.decode(Int.self, forKey: .closestStopTimeOffset)
        distanceAlongTrip = try container.decode(Double.self, forKey: .distanceAlongTrip)
        frequency = try container.decodeIfPresent(Frequency.self, forKey: .frequency)
        lastKnownDistanceAlongTrip = try container.decodeIfPresent(Double.self, forKey: .lastKnownDistanceAlongTrip).flatMap { $0 == 0 ? nil : $0 }
        lastKnownLocation = try? CLLocation(container: container, key: .lastKnownLocation)
        lastKnownOrientation = try container.decodeIfPresent(CLLocationDirection.self, forKey: .lastKnownOrientation)
        lastLocationUpdateTime = try container.decode(Int64.self, forKey: .lastLocationUpdateTime)

        let lastUpdateTime = try container.decode(TimeInterval.self, forKey: .lastUpdate)
        lastUpdate = ModelHelpers.epochMillisecondsToDate(lastUpdateTime)

        nextStopID = try container.decodeIfPresent(StopID.self, forKey: .nextStopID)

        nextStopTimeOffset = try container.decode(Int.self, forKey: .nextStopTimeOffset)
        // `try?`: a value this version doesn't know is no reason to lose the vehicle.
        occupancyStatus = try? container.decodeIfPresent(ArrivalDeparture.OccupancyStatus.self, forKey: .occupancyStatus)
        orientation = try container.decode(CLLocationDirection.self, forKey: .orientation)
        phase = try container.decode(String.self, forKey: .phase)
        position = try? CLLocation(container: container, key: .position)
        isRealTime = try container.decode(Bool.self, forKey: .isRealTime)
        scheduleDeviation = try container.decode(TimeInterval.self, forKey: .scheduleDeviation)
        scheduledDistanceAlongTrip = try container.decode(Double.self, forKey: .scheduledDistanceAlongTrip)
        serviceDate = try container.decode(Date.self, forKey: .serviceDate)

        situationIDs = try container.decode([String].self, forKey: .situationIDs)

        let status = try container.decode(String.self, forKey: .status)
        statusModifier = StatusModifier.decode(status)

        totalDistanceAlongTrip = try container.decode(Double.self, forKey: .totalDistanceAlongTrip)
        vehicleID = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .vehicleID))
    }

    public init(
        activeTripID: String,
        blockTripSequence: Int = 0,
        closestStopID: StopID = "",
        closestStopTimeOffset: Int = 0,
        distanceAlongTrip: Double = 0.0,
        frequency: Frequency? = nil,
        lastKnownDistanceAlongTrip: Double? = nil,
        lastKnownLocation: CLLocation? = nil,
        lastKnownOrientation: CLLocationDirection? = nil,
        lastLocationUpdateTime: Int64 = 0,
        lastUpdate: Date? = nil,
        nextStopID: StopID? = nil,
        nextStopTimeOffset: Int = 0,
        occupancyStatus: ArrivalDeparture.OccupancyStatus? = nil,
        orientation: CLLocationDirection = 0,
        phase: String = "",
        position: CLLocation? = nil,
        isRealTime: Bool = false,
        scheduleDeviation: TimeInterval = 0,
        scheduledDistanceAlongTrip: Double = 0.0,
        serviceDate: Date = Date(),
        situationIDs: [String] = [],
        statusModifier: StatusModifier = .default,
        totalDistanceAlongTrip: Double = 0.0,
        vehicleID: String? = nil,
        regionIdentifier: Int? = nil,
        activeTrip: Trip? = nil,
        closestStop: Stop? = nil,
        nextStop: Stop? = nil,
        serviceAlerts: [ServiceAlert] = []
    ) {
        self.activeTripID = activeTripID
        self.blockTripSequence = blockTripSequence
        self.closestStopID = closestStopID
        self.closestStopTimeOffset = closestStopTimeOffset
        self.distanceAlongTrip = distanceAlongTrip
        self.frequency = frequency
        self.lastKnownDistanceAlongTrip = lastKnownDistanceAlongTrip
        self.lastKnownLocation = lastKnownLocation
        self.lastKnownOrientation = lastKnownOrientation
        self.lastLocationUpdateTime = lastLocationUpdateTime
        self.lastUpdate = lastUpdate
        self.nextStopID = nextStopID
        self.nextStopTimeOffset = nextStopTimeOffset
        self.occupancyStatus = occupancyStatus
        self.orientation = orientation
        self.phase = phase
        self.position = position
        self.isRealTime = isRealTime
        self.scheduleDeviation = scheduleDeviation
        self.scheduledDistanceAlongTrip = scheduledDistanceAlongTrip
        self.serviceDate = serviceDate
        self.situationIDs = situationIDs
        self.statusModifier = statusModifier
        self.totalDistanceAlongTrip = totalDistanceAlongTrip
        self.vehicleID = vehicleID
        self.regionIdentifier = regionIdentifier
        self.activeTrip = activeTrip
        self.closestStop = closestStop
        self.nextStop = nextStop
        self.serviceAlerts = serviceAlerts
    }

    /// Returns a copy of this `TripStatus` with updated fields.
    public func updating(
        statusModifier: StatusModifier? = nil,
        isRealTime: Bool? = nil,
        scheduleDeviation: TimeInterval? = nil,
        lastUpdate: Date? = nil,
        vehicleID: String? = nil
    ) -> TripStatus {
        TripStatus(
            activeTripID: activeTripID,
            blockTripSequence: blockTripSequence,
            closestStopID: closestStopID,
            closestStopTimeOffset: closestStopTimeOffset,
            distanceAlongTrip: distanceAlongTrip,
            frequency: frequency,
            lastKnownDistanceAlongTrip: lastKnownDistanceAlongTrip,
            lastKnownLocation: lastKnownLocation,
            lastKnownOrientation: lastKnownOrientation,
            lastLocationUpdateTime: lastLocationUpdateTime,
            lastUpdate: lastUpdate ?? self.lastUpdate,
            nextStopID: nextStopID,
            nextStopTimeOffset: nextStopTimeOffset,
            occupancyStatus: occupancyStatus,
            orientation: orientation,
            phase: phase,
            position: position,
            isRealTime: isRealTime ?? self.isRealTime,
            scheduleDeviation: scheduleDeviation ?? self.scheduleDeviation,
            scheduledDistanceAlongTrip: scheduledDistanceAlongTrip,
            serviceDate: serviceDate,
            situationIDs: situationIDs,
            statusModifier: statusModifier ?? self.statusModifier,
            totalDistanceAlongTrip: totalDistanceAlongTrip,
            vehicleID: vehicleID ?? self.vehicleID,
            regionIdentifier: regionIdentifier,
            activeTrip: activeTrip,
            closestStop: closestStop,
            nextStop: nextStop,
            serviceAlerts: serviceAlerts
        )
    }

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        // `activeTrip` and `closestStop` are optionals, so an
        // API payload whose references omit either one must leave it nil rather
        // than trap here. Consumers coalesce them.
        activeTrip = references.tripWithID(activeTripID)
        closestStop = references.stopWithID(closestStopID)
        nextStop = references.stopWithID(nextStopID)
        serviceAlerts = references.serviceAlertsWithIDs(situationIDs)
        self.regionIdentifier = regionIdentifier
    }

    // MARK: - Equality

    private static func locationsEqual(_ lhs: CLLocation?, _ rhs: CLLocation?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs.coordinate.latitude == rhs.coordinate.latitude &&
                lhs.coordinate.longitude == rhs.coordinate.longitude
        default:
            return false
        }
    }

    private static func combineLocation(_ location: CLLocation?, into hasher: inout Hasher) {
        if let location {
            hasher.combine(true)
            hasher.combine(location.coordinate.latitude)
            hasher.combine(location.coordinate.longitude)
        } else {
            hasher.combine(false)
        }
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let rhs = object as? TripStatus else { return false }
        return
            activeTrip == rhs.activeTrip &&
            activeTripID == rhs.activeTripID &&
            blockTripSequence == rhs.blockTripSequence &&
            closestStop == rhs.closestStop &&
            closestStopID == rhs.closestStopID &&
            closestStopTimeOffset == rhs.closestStopTimeOffset &&
            distanceAlongTrip == rhs.distanceAlongTrip &&
            frequency == rhs.frequency &&
            isRealTime == rhs.isRealTime &&
            lastKnownDistanceAlongTrip == rhs.lastKnownDistanceAlongTrip &&
            Self.locationsEqual(lastKnownLocation, rhs.lastKnownLocation) &&
            lastKnownOrientation == rhs.lastKnownOrientation &&
            lastLocationUpdateTime == rhs.lastLocationUpdateTime &&
            lastUpdate == rhs.lastUpdate &&
            nextStop == rhs.nextStop &&
            nextStopID == rhs.nextStopID &&
            nextStopTimeOffset == rhs.nextStopTimeOffset &&
            occupancyStatus == rhs.occupancyStatus &&
            orientation == rhs.orientation &&
            phase == rhs.phase &&
            Self.locationsEqual(position, rhs.position) &&
            regionIdentifier == rhs.regionIdentifier &&
            scheduleDeviation == rhs.scheduleDeviation &&
            scheduledDistanceAlongTrip == rhs.scheduledDistanceAlongTrip &&
            serviceAlerts == rhs.serviceAlerts &&
            serviceDate == rhs.serviceDate &&
            situationIDs == rhs.situationIDs &&
            statusModifier == rhs.statusModifier &&
            totalDistanceAlongTrip == rhs.totalDistanceAlongTrip &&
            vehicleID == rhs.vehicleID
    }

    override public var hash: Int {
        var hasher = Hasher()
        hasher.combine(activeTrip)
        hasher.combine(activeTripID)
        hasher.combine(blockTripSequence)
        hasher.combine(closestStop)
        hasher.combine(closestStopID)
        hasher.combine(closestStopTimeOffset)
        hasher.combine(distanceAlongTrip)
        hasher.combine(frequency)
        hasher.combine(isRealTime)
        hasher.combine(lastKnownDistanceAlongTrip)
        Self.combineLocation(lastKnownLocation, into: &hasher)
        hasher.combine(lastKnownOrientation)
        hasher.combine(lastLocationUpdateTime)
        hasher.combine(lastUpdate)
        hasher.combine(nextStop)
        hasher.combine(nextStopID)
        hasher.combine(nextStopTimeOffset)
        hasher.combine(occupancyStatus)
        hasher.combine(orientation)
        hasher.combine(phase)
        Self.combineLocation(position, into: &hasher)
        hasher.combine(regionIdentifier)
        hasher.combine(scheduleDeviation)
        hasher.combine(scheduledDistanceAlongTrip)
        hasher.combine(serviceAlerts)
        hasher.combine(serviceDate)
        hasher.combine(situationIDs)
        hasher.combine(statusModifier)
        hasher.combine(totalDistanceAlongTrip)
        hasher.combine(vehicleID)

        return hasher.finalize()
    }
}

/// :nodoc:
public func == (lhs: TripStatus.StatusModifier, rhs: TripStatus.StatusModifier) -> Bool {
    switch (lhs, rhs) {
    case (.default, .default),
         (.scheduled, .scheduled),
         (.canceled, .canceled): return true
    case let (.other(a), .other(b)): return a == b
    default: return false
    }
}
