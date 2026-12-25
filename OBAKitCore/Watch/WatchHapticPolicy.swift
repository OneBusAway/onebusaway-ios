//
//  WatchHapticPolicy.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Semantic haptic cues triggered by watchOS transit interactions.
public enum WatchHapticCue: Equatable, Sendable {
    case refreshSuccess
    case refreshFailure
    case arrivalThresholdReached
    case alightingApproaching
    case alightingArrived
}

/// Equatable trigger passed to SwiftUI's `.sensoryFeedback` modifier so consecutive
/// cues of the same kind still fire cleanly.
public struct WatchHapticTrigger: Equatable, Sendable {
    public let generation: UInt64
    public let cue: WatchHapticCue

    public init(generation: UInt64, cue: WatchHapticCue) {
        self.generation = generation
        self.cue = cue
    }
}

/// Reports completion of an individual refresh attempt using an incrementing
/// sequence number so equal-phase refreshes (e.g. a failed fetch on an
/// already-stale list) still trigger completion observers.
public struct WatchRefreshOutcome: Equatable, Sendable {
    public let id: UInt64
    public let succeeded: Bool

    public init(id: UInt64, succeeded: Bool) {
        self.id = id
        self.succeeded = succeeded
    }
}

/// Environmental conditions controlling whether watch haptics may fire.
/// System silent mode and haptics settings are respected natively by `.sensoryFeedback`.
public struct WatchHapticEnvironment: Equatable, Sendable {
    public var isForeground: Bool

    public init(isForeground: Bool = true) {
        self.isForeground = isForeground
    }

    public var canPlayHaptics: Bool {
        isForeground
    }
}

/// Lightweight arrival identifier and departure timestamp tracked for 1-minute threshold cues.
public struct WatchArrivalSnapshot: Equatable, Sendable {
    public let id: String
    public let departureDate: Date

    public init(id: String, departureDate: Date) {
        self.id = id
        self.departureDate = departureDate
    }
}

/// Governs haptic feedback emission on Apple Watch:
/// - Plays success or error feedback only for user-initiated refreshes.
/// - Emits a single alert when an approaching vehicle crosses the 1-minute threshold.
/// - Suppresses all cues when backgrounded.
public struct WatchHapticPolicy: Equatable, Sendable {
    public let arrivalThresholdSeconds: TimeInterval
    public private(set) var isManualRefreshPending: Bool = false

    private var previousRemainingByID: [String: TimeInterval] = [:]
    private var alertedIDs: Set<String> = []

    public init(arrivalThresholdSeconds: TimeInterval = 60) {
        self.arrivalThresholdSeconds = arrivalThresholdSeconds
    }

    public mutating func beginManualRefresh() {
        isManualRefreshPending = true
    }

    /// Resolves the completion of a refresh cycle, returning a haptic cue only if
    /// the refresh was user-initiated and haptics are permitted.
    public mutating func completeManualRefresh(
        succeeded: Bool,
        environment: WatchHapticEnvironment
    ) -> WatchHapticCue? {
        let wasManual = isManualRefreshPending
        isManualRefreshPending = false

        guard wasManual, environment.canPlayHaptics else {
            return nil
        }

        return succeeded ? .refreshSuccess : .refreshFailure
    }

    /// Evaluates arrival countdown deltas and returns `.arrivalThresholdReached`
    /// once per vehicle as its remaining time crosses into `0...arrivalThresholdSeconds`.
    public mutating func evaluateArrivalThresholds(
        snapshots: [WatchArrivalSnapshot],
        now: Date,
        environment: WatchHapticEnvironment
    ) -> WatchHapticCue? {
        let currentIDs = Set(snapshots.map(\.id))
        previousRemainingByID = previousRemainingByID.filter { currentIDs.contains($0.key) }
        alertedIDs = alertedIDs.intersection(currentIDs)

        var triggered = false
        for snapshot in snapshots {
            let remaining = snapshot.departureDate.timeIntervalSince(now)
            let previousRemaining = previousRemainingByID[snapshot.id]
            previousRemainingByID[snapshot.id] = remaining

            guard let previousRemaining,
                  previousRemaining > arrivalThresholdSeconds,
                  remaining <= arrivalThresholdSeconds,
                  remaining >= 0,
                  !alertedIDs.contains(snapshot.id) else {
                continue
            }

            alertedIDs.insert(snapshot.id)
            if environment.canPlayHaptics {
                triggered = true
            }
        }

        return triggered ? .arrivalThresholdReached : nil
    }

    public mutating func reset() {
        isManualRefreshPending = false
        previousRemainingByID.removeAll()
        alertedIDs.removeAll()
    }
}
