//
//  WatchTripStops.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// What the watch's trip screen shows for one trip-details response: the
/// phone's stop list, given a vehicle position only when the status can vouch
/// for it, and one line on where the trip stands for the rider. The map
/// draws from the same pass, so the two can't disagree.
public struct WatchTripStops: Sendable {

    /// Where the trip's vehicle is, as far as its status says.
    enum VehicleState: Equatable, Sendable {
        /// Live on this trip, nearest to this stop.
        case onTrip(closestStopID: StopID)
        /// Live, but still finishing an earlier trip of its block.
        case notStarted
        /// Live, and already on a later trip of its block: this one is over.
        case ended
        /// No live position: no status, a schedule-only status, or a canceled trip.
        case noRealTime
    }

    /// What the status line under the header says.
    public enum Progress: Equatable, Sendable {
        /// The vehicle is live on this trip and hasn't gone past the rider's stop.
        case live
        /// The vehicle is live on this trip, beyond the rider's stop.
        case pastYourStop
        /// The vehicle has moved on to a later trip of its block.
        case ended
        /// Nothing live to show for this trip: scheduled times only.
        case scheduled
    }

    public let stopList: TripStopListModel
    public let progress: Progress

    /// What the header says about the vehicle; `nil` unless it is live on this
    /// trip. One still on an earlier trip of its block has a distance and an
    /// age too, but this screen shows that trip as scheduled only.
    public let vehicleStatus: WatchVehicleStatus?

    /// The vehicle's last reported position, under `VehicleFix`'s rule: only
    /// while it is live on this trip.
    public let vehicleFix: VehicleFix?
    /// How far along the trip's shape the vehicle is, from 0 to 1; `nil`
    /// unless it is live on this trip. An earlier trip of the block measures
    /// along that trip's shape.
    public let lineProgress: Double?
    /// The trip's shape, for the map's route line.
    public let shapeID: String?
    /// The server's clock when it answered, so a fix's age needs no device clock.
    public let serverTime: Date?

    /// The rows' stops as the response's references resolved them, by ID.
    private let stopsByID: [StopID: Stop]
    /// The stop of the departure the trip was opened from.
    private let userStopID: StopID

    /// `nil` when the trip has no stop times to list.
    ///
    /// The vehicle comes from this response's status alone. The departure
    /// says which trip and stop the rider tapped, which don't change; its own
    /// status is from the moment of the tap, so it is never used: a response
    /// without a status means the server has none now.
    public init?(details: TripDetails, departure: ArrivalDeparture, serverTime: Date?) {
        self.init(
            stopTimes: details.stopTimes,
            status: details.status,
            tripID: departure.tripID,
            blockTripSequence: departure.blockTripSequence,
            userStopID: departure.stopID,
            userStopSequence: departure.stopSequence,
            shapeID: details.trip?.shapeID,
            serverTime: serverTime
        )
    }

    init?(
        stopTimes: [TripStopTime],
        status: TripStatus?,
        tripID: TripIdentifier,
        blockTripSequence: Int,
        userStopID: StopID,
        userStopSequence: Int?,
        shapeID: String?,
        serverTime: Date?
    ) {
        guard !stopTimes.isEmpty else { return nil }

        let vehicle = Self.vehicleState(status: status, tripID: tripID, blockTripSequence: blockTripSequence)
        var closestStopID: StopID?
        if case .onTrip(let stopID) = vehicle {
            closestStopID = stopID
        }
        let stopList = TripStopListModel.make(
            stopTimes: stopTimes,
            userStopID: userStopID,
            userStopSequence: userStopSequence,
            closestStopID: closestStopID,
            vehicleDistance: status?.distanceAlongTrip
        )

        self.stopList = stopList
        self.progress = Self.progress(vehicle: vehicle, vehicleIndex: stopList.vehicleIndex, userIndex: stopList.userIndex)
        if case .onTrip = vehicle, let status {
            let vehicleFix = VehicleFix(tripStatus: status, tripID: tripID)
            self.vehicleFix = vehicleFix
            self.vehicleStatus = WatchVehicleStatus(
                status: status,
                stopTimes: stopTimes,
                stopList: stopList,
                vehicleFix: vehicleFix,
                serverTime: serverTime
            )
            self.lineProgress = TripShapeSplit.fraction(
                distanceAlongTrip: status.distanceAlongTrip,
                totalDistanceAlongTrip: status.totalDistanceAlongTrip
            )
        } else {
            self.vehicleFix = nil
            self.vehicleStatus = nil
            self.lineProgress = nil
        }
        self.shapeID = shapeID
        self.serverTime = serverTime
        // A loop calls at some stops twice; both rows open the same stop.
        self.stopsByID = Dictionary(
            stopTimes.compactMap(\.stop).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.userStopID = userStopID
    }

    /// The stop whose departures a tap on `row` opens, or `nil` for a row that
    /// opens nothing.
    ///
    /// Nothing for a stop the response's references left out: there is no
    /// `Stop` to open. Nothing for the stop the trip was opened from, either,
    /// at any of its rows: its departures are one Back away, and opening them
    /// again would let the same stop and trip screens pile up on each other.
    public func stopOpened(by row: TripStopListModel.Row) -> Stop? {
        guard row.stopID != userStopID else { return nil }
        return stopsByID[row.stopID]
    }

    /// The closest stop counts only under the rule `VehicleFix` applies: a
    /// real-time status, not canceled, for this trip. A vehicle still finishing
    /// another trip of its block is near that trip's stops, not this one's;
    /// its block position says whether this trip is still ahead of it or over.
    static func vehicleState(status: TripStatus?, tripID: TripIdentifier, blockTripSequence: Int) -> VehicleState {
        guard let status, status.isRealTime, status.statusModifier != .canceled else {
            return .noRealTime
        }
        guard status.activeTripID == tripID else {
            return status.blockTripSequence > blockTripSequence ? .ended : .notStarted
        }
        return .onTrip(closestStopID: status.closestStopID)
    }

    private static func progress(vehicle: VehicleState, vehicleIndex: Int?, userIndex: Int?) -> Progress {
        switch vehicle {
        case .ended:
            return .ended
        case .notStarted, .noRealTime:
            return .scheduled
        case .onTrip:
            // A live vehicle whose stop isn't on the list is still live; it
            // just has no row to sit on.
            if let vehicleIndex, let userIndex, vehicleIndex > userIndex {
                return .pastYourStop
            }
            return .live
        }
    }
}
