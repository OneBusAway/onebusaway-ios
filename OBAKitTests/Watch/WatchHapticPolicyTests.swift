//
//  WatchHapticPolicyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite
struct WatchHapticPolicyTests {

    @Test func `manual refresh emits success or failure cue only when user initiated`() {
        var policy = WatchHapticPolicy()
        let activeEnv = WatchHapticEnvironment(isForeground: true)

        // Background poll without manual refresh emits nothing.
        let backgroundPollCue = policy.completeManualRefresh(succeeded: true, environment: activeEnv)
        #expect(backgroundPollCue == nil)

        policy.beginManualRefresh()
        let successCue = policy.completeManualRefresh(succeeded: true, environment: activeEnv)
        #expect(successCue == .refreshSuccess)

        // Subsequent completion without another beginManualRefresh emits nothing.
        let duplicateCue = policy.completeManualRefresh(succeeded: true, environment: activeEnv)
        #expect(duplicateCue == nil)

        policy.beginManualRefresh()
        let failureCue = policy.completeManualRefresh(succeeded: false, environment: activeEnv)
        #expect(failureCue == .refreshFailure)
    }

    @Test func `manual refresh resolved by outcome does not leak into later background poll`() {
        var policy = WatchHapticPolicy()
        let activeEnv = WatchHapticEnvironment(isForeground: true)

        // Begin manual -> refresh completes with equal stale failure -> immediate error cue.
        policy.beginManualRefresh()
        let outcome = WatchRefreshOutcome(id: 1, succeeded: false)
        let manualFailure = policy.completeManualRefresh(succeeded: outcome.succeeded, environment: activeEnv)
        #expect(manualFailure == .refreshFailure)
        #expect(!policy.isManualRefreshPending)

        // Subsequent background poll succeeds -> emits nothing because manual pending flag cleared.
        let backgroundOutcome = WatchRefreshOutcome(id: 2, succeeded: true)
        let subsequentPoll = policy.completeManualRefresh(succeeded: backgroundOutcome.succeeded, environment: activeEnv)
        #expect(subsequentPoll == nil)
    }

    @Test func `background environment suppresses all haptics`() {
        var policy = WatchHapticPolicy()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let backgroundEnv = WatchHapticEnvironment(isForeground: false)

        policy.beginManualRefresh()
        let refreshCue = policy.completeManualRefresh(succeeded: true, environment: backgroundEnv)
        #expect(refreshCue == nil)

        // Cross 1-minute threshold while backgrounded -> suppressed.
        let snapshot = WatchArrivalSnapshot(id: "trip-1", departureDate: now.addingTimeInterval(90))
        _ = policy.evaluateArrivalThresholds(snapshots: [snapshot], now: now, environment: backgroundEnv)
        let thresholdWhileBackgrounded = policy.evaluateArrivalThresholds(
            snapshots: [snapshot],
            now: now.addingTimeInterval(35),
            environment: backgroundEnv
        )
        #expect(thresholdWhileBackgrounded == nil)
    }

    @Test func `arrival threshold fires once when crossing into one minute window`() {
        var policy = WatchHapticPolicy(arrivalThresholdSeconds: 60)
        let activeEnv = WatchHapticEnvironment(isForeground: true)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let arrivingSoon = WatchArrivalSnapshot(id: "trip-A", departureDate: t0.addingTimeInterval(95))
        let alreadyClose = WatchArrivalSnapshot(id: "trip-B", departureDate: t0.addingTimeInterval(40))

        // Initial snapshot does not fire for an arrival already inside the threshold.
        let initialCue = policy.evaluateArrivalThresholds(snapshots: [arrivingSoon, alreadyClose], now: t0, environment: activeEnv)
        #expect(initialCue == nil)

        // At t0 + 40s: trip-A has 55s left (crossed 60s threshold) -> fires once.
        let crossedCue = policy.evaluateArrivalThresholds(
            snapshots: [arrivingSoon, alreadyClose],
            now: t0.addingTimeInterval(40),
            environment: activeEnv
        )
        #expect(crossedCue == .arrivalThresholdReached)

        // At t0 + 60s: trip-A has 35s left -> must not fire a second time.
        let repeatCue = policy.evaluateArrivalThresholds(
            snapshots: [arrivingSoon, alreadyClose],
            now: t0.addingTimeInterval(60),
            environment: activeEnv
        )
        #expect(repeatCue == nil)
    }
}
