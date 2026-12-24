//
//  WatchVehicleStatus.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit

/// What the watch's trip header says about the vehicle, in the phone's trip
/// card's words: how far it is from the rider's stop, how full it is, which
/// vehicle it is, and how old its position is.
///
/// The phone reads these from the stop's arrival, which it fetches again; the
/// watch has one request per poll, trip-details, so they come from that. Only
/// a vehicle that is live on this trip has a status (see `WatchTripStops`):
/// schedule data is never shown as a tracked vehicle.
public struct WatchVehicleStatus: Sendable {

    /// The server's `distanceFromStop` and `numberOfStopsAway`, worked out
    /// from trip-details the way the server does. Negative past the stop.
    struct Approach: Equatable, Sendable {
        let meters: Double
        let stops: Int
    }

    /// `nil` when the response can't place the vehicle against the rider's stop.
    let approach: Approach?

    /// `nil` when the agency doesn't say, so there is never a badge that reads
    /// "Unknown".
    public let occupancy: ArrivalDeparture.OccupancyStatus?

    /// "Vehicle 1402", or `nil` for a feed that doesn't name the vehicle.
    public let vehicleLabel: String?

    /// When the vehicle was where the map draws it. A status without a
    /// location falls back to its last update, as the phone's card does.
    public let positionTime: Date?

    /// The server's clock when it answered; see `positionAge(at:receivedAt:)`.
    let serverTime: Date?

    init(
        status: TripStatus,
        stopTimes: [TripStopTime],
        stopList: TripStopListModel,
        vehicleFix: VehicleFix?,
        serverTime: Date?
    ) {
        self.approach = Self.approach(status: status, stopTimes: stopTimes, stopList: stopList)
        self.occupancy = switch status.occupancyStatus {
        case .unknown, .noDataAvailable, nil: nil
        case .some(let occupancy): occupancy
        }
        self.vehicleLabel = TripProvenanceLine.vehicleLabel(
            vehicleID: status.vehicleID.map(TripProvenanceLine.displayVehicleNumber)
        )
        self.positionTime = vehicleFix?.fixTime ?? status.lastUpdate
        self.serverTime = serverTime
    }

    private static func approach(
        status: TripStatus,
        stopTimes: [TripStopTime],
        stopList: TripStopListModel
    ) -> Approach? {
        guard
            let userIndex = stopList.userIndex,
            let vehicleIndex = stopList.vehicleIndex,
            let stopDistance = stopTimes[userIndex].distanceAlongTrip,
            let nextIndex = nextStopIndex(status: status, stopTimes: stopTimes, vehicleIndex: vehicleIndex)
        else { return nil }
        return Approach(meters: stopDistance - status.distanceAlongTrip, stops: userIndex - nextIndex)
    }

    /// How far past a stop, in meters, a vehicle still counts as standing at it.
    private static let standingDistance: Double = 50

    /// The visit to the next stop that is still ahead of the vehicle: a loop
    /// route lists a stop more than once. A visit with a distance is placed by
    /// it. One the server sends no distance for is placed by the stops around
    /// it: every visit up to the last stop the vehicle is known to be past is
    /// behind it. The vehicle's row can be a later lap than the one it is on, so
    /// that is the starting point only when the distances can't tell two visits
    /// apart.
    private static func nextStopIndex(status: TripStatus, stopTimes: [TripStopTime], vehicleIndex: Int) -> Int? {
        let lastPassed = stopTimes.lastIndex { stopTime in
            guard let distance = stopTime.distanceAlongTrip else { return false }
            return distance < status.distanceAlongTrip
        }
        let start = lastPassed.map { $0 + 1 } ?? stopTimes.startIndex
        let nextMeasured = stopTimes[start...].firstIndex { $0.distanceAlongTrip != nil } ?? stopTimes.endIndex

        let visits = stopTimes.indices.filter { stopTimes[$0].stopID == status.nextStopID }
        let ahead = visits.filter { index in
            guard let distance = stopTimes[index].distanceAlongTrip else { return index >= start }
            return distance >= status.distanceAlongTrip - standingDistance
        }
        if let next = ahead.first {
            let isMeasured = stopTimes[next].distanceAlongTrip != nil
            let isAmbiguous = !isMeasured && ahead.count > 1 && ahead[1] <= nextMeasured
            if !isAmbiguous { return next }
        }
        return visits.first { $0 >= vehicleIndex }
    }

    // MARK: - Distance

    /// "1.2 mi away · 3 stops", or `nil` once the vehicle is past the stop.
    public func distance(formatter: MKDistanceFormatter) -> TripETADistance? {
        guard let approach else { return nil }
        return TripETADistance.make(
            distanceMeters: approach.meters,
            stopsAway: approach.stops,
            isPredicted: true,
            formatter: formatter
        )
    }

    // MARK: - Provenance

    /// Whether `provenance(at:receivedAt:showsSeconds:)` ever has something to say.
    public var hasProvenance: Bool {
        vehicleLabel != nil || positionTime != nil
    }

    /// "Vehicle 1402 · position updated 12s ago".
    /// - Parameters:
    ///   - receivedAt: When the response arrived, by the watch's clock.
    ///   - showsSeconds: `false` while the screen is redrawn about once a
    ///     minute, as with the wrist down. An age in seconds would then be
    ///     wrong for most of that minute, so it is left out until it is a
    ///     minute or more.
    @MainActor public func provenance(at now: Date, receivedAt: Date, showsSeconds: Bool) -> String? {
        TripProvenanceLine.text(
            routeName: nil,
            vehicleLabel: vehicleLabel,
            freshness: freshness(at: now, receivedAt: receivedAt, showsSeconds: showsSeconds)
        )
    }

    @MainActor private func freshness(at now: Date, receivedAt: Date, showsSeconds: Bool) -> String? {
        guard let positionTime, let age = positionAge(at: now, receivedAt: receivedAt), showsSeconds || age >= 60 else {
            return nil
        }
        return TripProvenanceLine.freshness(lastUpdate: positionTime, isEstimated: false, relativeTo: positionTime + age)
    }

    /// How old the position is, by the server's clock: its age when the server
    /// answered, plus the time since. The watch's own clock can be off, so it
    /// only measures that second part. Never below a second, which would read
    /// "in 0s".
    func positionAge(at now: Date, receivedAt: Date) -> TimeInterval? {
        guard let positionTime else { return nil }
        let ageOnArrival = (serverTime ?? receivedAt).timeIntervalSince(positionTime)
        return max(ageOnArrival + max(now.timeIntervalSince(receivedAt), 0), 1)
    }
}
