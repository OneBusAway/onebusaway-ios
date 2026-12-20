//
//  WatchTripMap.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit

/// What the watch's trip map draws for one trip-details response: the vehicle,
/// the rider's stop, and the route line split at the vehicle, with the
/// phone's rules for each. Built from the same `WatchTripStops` as the list,
/// so the two agree on where the vehicle is and which stop is the rider's.
public struct WatchTripMap: Sendable {

    public struct Vehicle: Sendable {
        public let coordinate: CLLocationCoordinate2D
        public let fixTime: Date
        /// The fix is older than the phone's estimation horizon: the phone
        /// stops moving its marker then, and fades it.
        public let isOld: Bool
    }

    public struct Stop: Sendable {
        public let coordinate: CLLocationCoordinate2D
        public let name: String
    }

    /// The line under the map. Nothing while a fresh vehicle is on its way.
    public enum Caption: Equatable, Sendable {
        case pastYourStop
        case ended
        case scheduled
        case lastReported(Date)
    }

    /// The phone's alpha for a vehicle it has stopped estimating.
    public static let oldVehicleOpacity = 0.6

    /// Room the camera leaves on each side of what it frames, as a share of
    /// its size. The phone's map view pads its rect itself; a SwiftUI camera
    /// doesn't, so a marker on the edge is cut in half or sits under the
    /// navigation bar.
    public static let cameraPadding = 0.25

    public let vehicle: Vehicle?
    public let userStop: Stop?
    /// Behind the vehicle, drawn gray.
    public let spentLine: [CLLocationCoordinate2D]
    /// Ahead of the vehicle, drawn in the route's colour.
    public let aheadLine: [CLLocationCoordinate2D]
    /// Where the camera starts: the vehicle and the rider's stop together, with
    /// the line between them when it fits. `nil` with nothing to place.
    public let cameraRect: MKMapRect?
    public let caption: Caption?

    /// - Parameter horizon: How old a fix can be before it counts as old.
    public init(
        stops: WatchTripStops,
        shape: [CLLocationCoordinate2D]?,
        horizon: TimeInterval = VehicleEstimationTunables.default.horizon
    ) {
        let vehicle = stops.vehicleFix.map { fix in
            // Server time against server time: the watch's clock can be off.
            let age = stops.serverTime.map { $0.timeIntervalSince(fix.fixTime) }
            return Vehicle(coordinate: fix.coordinate, fixTime: fix.fixTime, isOld: (age ?? 0) > horizon)
        }
        let userStop = stops.stopList.rows.first(where: \.isUserStop).flatMap { row in
            row.coordinate.map { Stop(coordinate: $0, name: row.name) }
        }
        let line = Self.line(shape: shape ?? [], progress: stops.progress, lineProgress: stops.lineProgress)

        self.vehicle = vehicle
        self.userStop = userStop
        self.spentLine = line.spent
        self.aheadLine = line.ahead
        self.cameraRect = Self.cameraRect(vehicle: vehicle?.coordinate, userStop: userStop?.coordinate, ahead: line.ahead)
        self.caption = Self.caption(progress: stops.progress, vehicle: vehicle)
    }

    /// Whether there is anything to place on a map.
    public var hasContent: Bool {
        vehicle != nil || userStop != nil
    }

    // MARK: - Rules

    /// No reported progress draws the whole line as ahead, as on the phone,
    /// rather than inventing a split point. An ended trip has none left.
    private static func line(
        shape: [CLLocationCoordinate2D],
        progress: WatchTripStops.Progress,
        lineProgress: Double?
    ) -> TripShapeSplit.Result {
        guard shape.count >= 2 else { return .empty }
        if progress == .ended {
            return TripShapeSplit.Result(spent: shape, ahead: [])
        }
        guard let lineProgress else {
            return TripShapeSplit.Result(spent: [], ahead: shape)
        }
        return TripShapeSplit.split(coordinates: shape, atFraction: lineProgress)
    }

    /// The phone's framing with the rider's stop in place of the rider: both
    /// points, never closer than 400 m, then padded. With no vehicle, the
    /// stop alone; the whole shape would shrink it to a speck.
    private static func cameraRect(
        vehicle: CLLocationCoordinate2D?,
        userStop: CLLocationCoordinate2D?,
        ahead: [CLLocationCoordinate2D]
    ) -> MKMapRect? {
        let framed: MKMapRect?
        if let vehicle {
            framed = TripCameraFraming.rect(
                vehicle: vehicle,
                userLocation: userStop,
                corridor: TripCameraFraming.corridor(ahead: ahead, userLocation: userStop)
            )
        } else {
            framed = TripCameraFraming.rect(of: [userStop].compactMap { $0 })
        }
        return framed.map { $0.insetBy(dx: -$0.width * cameraPadding, dy: -$0.height * cameraPadding) }
    }

    private static func caption(progress: WatchTripStops.Progress, vehicle: Vehicle?) -> Caption? {
        switch progress {
        case .pastYourStop:
            return .pastYourStop
        case .ended:
            return .ended
        case .scheduled:
            return .scheduled
        case .live:
            guard let vehicle, vehicle.isOld else { return nil }
            return .lastReported(vehicle.fixTime)
        }
    }
}
