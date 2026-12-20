//
//  NetworkPathPolicyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct NetworkPathPolicyTests {

    @Test func `Constrained and expensive paths scale polling cadence cleanly`() {
        let base = Duration.seconds(30)

        let unconstrained = NetworkPathPolicy.scaledInterval(
            baseInterval: base,
            isLowPower: false,
            constraints: .unconstrained
        )
        #expect(unconstrained == .seconds(30))

        let expensive = NetworkPathPolicy.scaledInterval(
            baseInterval: base,
            isLowPower: false,
            constraints: NetworkPathConstraints(isSatisfied: true, isConstrained: false, isExpensive: true)
        )
        #expect(expensive == .seconds(45))

        let constrained = NetworkPathPolicy.scaledInterval(
            baseInterval: base,
            isLowPower: false,
            constraints: NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: true)
        )
        #expect(constrained == .seconds(60))

        let constrainedLowPower = NetworkPathPolicy.scaledInterval(
            baseInterval: base,
            isLowPower: true,
            lowPowerMultiplier: 2.0,
            constraints: NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: false)
        )
        #expect(constrainedLowPower == .seconds(120))
    }

    @Test func `RegionStopSyncPolicy defers background sync when network is constrained or offline`() {
        let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

        let lowData = NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: true)
        #expect(RegionStopSyncPolicy.decision(for: nil, now: now, appVersion: "26.5", constraints: lowData) == .skip)

        let offline = NetworkPathConstraints(isSatisfied: false, isConstrained: false, isExpensive: false)
        #expect(RegionStopSyncPolicy.decision(for: nil, now: now, appVersion: "26.5", constraints: offline) == .skip)

        #expect(RegionStopSyncPolicy.decision(for: nil, now: now, appVersion: "26.5", constraints: .unconstrained) == .full)

        let policy = NetworkPathPolicy(initialConstraints: lowData)
        #expect(!policy.allowsBackgroundPrefetch)
        policy.updateConstraints(.unconstrained)
        #expect(policy.allowsBackgroundPrefetch)
    }
}
