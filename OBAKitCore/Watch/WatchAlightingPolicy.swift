//
//  WatchAlightingPolicy.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// Identifies the destination stop for an Apple Watch "Alert Me to Get Off" reminder.
public struct WatchAlightingTarget: Equatable, Sendable {
    public let stopID: StopID
    public let stopName: String
    public let latitude: CLLocationDegrees
    public let longitude: CLLocationDegrees

    public var location: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
    }

    public init(stopID: StopID, stopName: String, latitude: CLLocationDegrees, longitude: CLLocationDegrees) {
        self.stopID = stopID
        self.stopName = stopName
        self.latitude = latitude
        self.longitude = longitude
    }

    public init(stop: Stop) {
        self.init(
            stopID: stop.id,
            stopName: stop.nameWithLocalizedDirectionAbbreviation,
            latitude: stop.location.coordinate.latitude,
            longitude: stop.location.coordinate.longitude
        )
    }
}

/// Threshold, hysteresis, and accuracy filters for alighting proximity evaluation.
public struct WatchAlightingConfiguration: Equatable, Sendable {
    public var approachingThresholdMeters: CLLocationDistance
    public var approachingHysteresisMeters: CLLocationDistance
    public var arrivalThresholdMeters: CLLocationDistance
    public var maxHorizontalAccuracyMeters: CLLocationDistance
    public var requiredConsecutiveFixes: Int
    public var maxMonitoringDuration: Duration

    public static let standard = WatchAlightingConfiguration()

    public init(
        approachingThresholdMeters: CLLocationDistance = 450,
        approachingHysteresisMeters: CLLocationDistance = 100,
        arrivalThresholdMeters: CLLocationDistance = 150,
        maxHorizontalAccuracyMeters: CLLocationDistance = 120,
        requiredConsecutiveFixes: Int = 2,
        maxMonitoringDuration: Duration = .seconds(3 * 60 * 60)
    ) {
        self.approachingThresholdMeters = max(1, approachingThresholdMeters)
        self.approachingHysteresisMeters = max(0, approachingHysteresisMeters)
        self.arrivalThresholdMeters = min(self.approachingThresholdMeters, max(1, arrivalThresholdMeters))
        self.maxHorizontalAccuracyMeters = max(1, maxHorizontalAccuracyMeters)
        self.requiredConsecutiveFixes = max(1, requiredConsecutiveFixes)
        self.maxMonitoringDuration = maxMonitoringDuration > .zero ? maxMonitoringDuration : .seconds(1)
    }
}

/// Lifecycle stage of an active watch alighting reminder.
public enum WatchAlightingStage: Equatable, Sendable {
    case idle
    case monitoring(distanceMeters: CLLocationDistance)
    case approaching(distanceMeters: CLLocationDistance)
    case arrived(distanceMeters: CLLocationDistance)
}

/// Escalation action emitted once when the rider crosses approaching or arrival thresholds.
public enum WatchAlightingAction: Equatable, Sendable {
    case approachingAlert(stopName: String, distanceMeters: CLLocationDistance)
    case arrivedAlert(stopName: String, distanceMeters: CLLocationDistance)
}

/// Pure threshold and hysteresis state machine evaluating `CLLocation` fixes
/// against a destination `WatchAlightingTarget`.
public struct WatchAlightingPolicy: Equatable, Sendable {
    public let target: WatchAlightingTarget
    public let configuration: WatchAlightingConfiguration
    public private(set) var stage: WatchAlightingStage
    public private(set) var hasFiredApproaching = false
    public private(set) var hasFiredArrived = false

    // A cached fix can outlive the whole approach to a stop.
    private static let maximumFixAge: TimeInterval = 30

    private var consecutiveApproachingFixes = 0
    private var consecutiveArrivalFixes = 0
    private var previousValidFixTimestamp: Date?

    public init(
        target: WatchAlightingTarget,
        configuration: WatchAlightingConfiguration = .standard
    ) {
        self.target = target
        self.configuration = configuration
        self.stage = .idle
    }

    /// Evaluates `location` and returns an alert action when entering the approaching
    /// or arrival zone after `requiredConsecutiveFixes` recent, valid fixes.
    public mutating func evaluate(location: CLLocation, at now: Date = Date()) -> WatchAlightingAction? {
        guard location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= configuration.maxHorizontalAccuracyMeters,
              now.timeIntervalSince(location.timestamp) <= Self.maximumFixAge else {
            return nil
        }

        // A recent fix after a location gap starts a new confirmation sequence.
        if let previousValidFixTimestamp,
           location.timestamp.timeIntervalSince(previousValidFixTimestamp) > Self.maximumFixAge {
            consecutiveApproachingFixes = 0
            consecutiveArrivalFixes = 0
        }
        previousValidFixTimestamp = location.timestamp

        let distance = location.distance(from: target.location)

        if distance <= configuration.arrivalThresholdMeters {
            consecutiveArrivalFixes += 1
            consecutiveApproachingFixes += 1

            if !hasFiredArrived, consecutiveArrivalFixes >= configuration.requiredConsecutiveFixes {
                hasFiredArrived = true
                hasFiredApproaching = true
                stage = .arrived(distanceMeters: distance)
                return .arrivedAlert(stopName: target.stopName, distanceMeters: distance)
            }

            if !hasFiredApproaching, consecutiveApproachingFixes >= configuration.requiredConsecutiveFixes {
                hasFiredApproaching = true
                stage = .approaching(distanceMeters: distance)
                return .approachingAlert(stopName: target.stopName, distanceMeters: distance)
            }

            if hasFiredArrived {
                stage = .arrived(distanceMeters: distance)
            } else if hasFiredApproaching {
                stage = .approaching(distanceMeters: distance)
            } else {
                stage = .monitoring(distanceMeters: distance)
            }
            return nil
        }

        consecutiveArrivalFixes = 0

        if distance <= configuration.approachingThresholdMeters {
            consecutiveApproachingFixes += 1
            if !hasFiredApproaching, consecutiveApproachingFixes >= configuration.requiredConsecutiveFixes {
                hasFiredApproaching = true
                stage = .approaching(distanceMeters: distance)
                return .approachingAlert(stopName: target.stopName, distanceMeters: distance)
            }
            stage = hasFiredApproaching
                ? .approaching(distanceMeters: distance)
                : .monitoring(distanceMeters: distance)
            return nil
        }

        consecutiveApproachingFixes = 0

        let hysteresisExitBoundary = configuration.approachingThresholdMeters + configuration.approachingHysteresisMeters
        if hasFiredApproaching, !hasFiredArrived, distance <= hysteresisExitBoundary {
            stage = .approaching(distanceMeters: distance)
        } else if hasFiredArrived {
            stage = .arrived(distanceMeters: distance)
        } else {
            stage = .monitoring(distanceMeters: distance)
        }

        return nil
    }

    /// Builds a `CLCircularRegion` matching the target stop's approaching threshold.
    public static func circularRegion(
        for target: WatchAlightingTarget,
        radiusMeters: CLLocationDistance = WatchAlightingConfiguration.standard.approachingThresholdMeters
    ) -> CLCircularRegion {
        CLCircularRegion(
            center: CLLocationCoordinate2D(latitude: target.latitude, longitude: target.longitude),
            radius: radiusMeters,
            identifier: "watch-alighting-\(target.stopID)"
        )
    }
}
