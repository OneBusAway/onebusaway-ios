//
//  VehicleEstimationDriver.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

final class VehicleEstimationDriver {
    private let reduceMotion: () -> Bool
    private let clock: any Clock<Duration>
    private let now: () -> Date
    private let monotonicNow: () -> TimeInterval
    private let tunables: VehicleEstimationTunables

    private struct Vehicle: Sendable {
        let id: String
        var estimate: VehicleEstimate?
        var track: VehicleTrack
    }

    init(
        reduceMotion: @escaping () -> Bool = { UIAccessibility.isReduceMotionEnabled },
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping () -> Date = Date.init,
        monotonicNow: @escaping () -> TimeInterval = { ServerClockSample.currentMonotonicTimestamp },
        tunables: VehicleEstimationTunables = .default,
        notificationCenter: NotificationCenter = .default
    ) {
        self.reduceMotion = reduceMotion
        self.clock = clock
        self.now = now
        self.monotonicNow = monotonicNow
        self.tunables = tunables
    }

    func advance(using inputs: [VehicleInput]) -> [String: VehicleEstimate] {
        let serverClocks = inputs.map { $0.serverClockSample }

        let orderedClocks = serverClocks.sorted {
            $0.receivedAt.timeIntervalSince1970 < $1.receivedAt.timeIntervalSince1970
        }

        var skew = ClockSkewEstimator()
        orderedClocks.forEach { skew.record($0) }
        let serverNow = skew.advancingServerNow(deviceNow: now(), monotonicNow: monotonicNow())

        var next: [String: VehicleEstimate] = [:]
        for input in inputs {
            let vehicleID = input.vehicleID
            let sample = input.serverClockSample

            let estimatedServerNow = skew.advancingServerNow(
                deviceNow: now(),
                monotonicNow: monotonicNow()
            )

            let estimate = input.track.estimate(at: estimatedServerNow)

            next[vehicleID] = estimate
        }
        return next
    }
}

// MARK: - Supporting types

struct VehicleInput {
    let vehicleID: String
    let serverClockSample: ServerClockSample
}

struct VehicleEstimate: Sendable {
    let arrivalTime: Date
    let departureTime: Date
}

struct VehicleTrack {
    mutating func estimate(at serverNow: Date) -> VehicleEstimate {
        VehicleEstimate(
            arrivalTime: serverNow,
            departureTime: serverNow
        )
    }
}