//
//  WatchHaptics.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Observation
import SwiftUI
import OBAKitCore

/// Equatable trigger passed to SwiftUI's `.sensoryFeedback` modifier so consecutive
/// cues of the same kind still fire cleanly.
public struct WatchHapticTrigger: Equatable, Sendable {
    public let generation: UInt64
    public let cue: WatchHapticCue
}

/// Bridges `WatchHapticPolicy` onto SwiftUI views using `.sensoryFeedback`.
@MainActor
@Observable
public final class WatchHapticController {
    public private(set) var lastTrigger: WatchHapticTrigger?

    @ObservationIgnored private var policy: WatchHapticPolicy
    @ObservationIgnored private var generation: UInt64 = 0

    public init(arrivalThresholdSeconds: TimeInterval = 60) {
        self.policy = WatchHapticPolicy(arrivalThresholdSeconds: arrivalThresholdSeconds)
    }

    public func beginManualRefresh() {
        policy.beginManualRefresh()
    }

    public func completeManualRefresh(
        succeeded: Bool,
        scenePhase: ScenePhase
    ) {
        let environment = WatchHapticEnvironment(isForeground: scenePhase == .active)
        if let cue = policy.completeManualRefresh(succeeded: succeeded, environment: environment) {
            emit(cue)
        }
    }

    public func evaluateArrivals(
        _ snapshots: [WatchArrivalSnapshot],
        now: Date = Date(),
        scenePhase: ScenePhase
    ) {
        let environment = WatchHapticEnvironment(isForeground: scenePhase == .active)
        if let cue = policy.evaluateArrivalThresholds(snapshots: snapshots, now: now, environment: environment) {
            emit(cue)
        }
    }

    private func emit(_ cue: WatchHapticCue) {
        generation &+= 1
        lastTrigger = WatchHapticTrigger(generation: generation, cue: cue)
    }
}

extension View {
    /// Plays SwiftUI sensory feedback whenever `trigger` updates.
    func watchSensoryHaptics(trigger: WatchHapticTrigger?) -> some View {
        sensoryFeedback(trigger: trigger) { _, newValue in
            guard let newValue else { return nil }
            switch newValue.cue {
            case .refreshSuccess:
                return .success
            case .refreshFailure:
                return .error
            case .arrivalThresholdReached, .alightingApproaching:
                return .warning
            case .alightingArrived:
                return .impact(weight: .heavy, intensity: 1.0)
            }
        }
    }
}
