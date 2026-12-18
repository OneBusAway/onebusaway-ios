//
//  WatchAlightingPolicyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WatchAlightingPolicyTests: OBATestCase {

    // Target stop at 3rd & Pike, Seattle.
    private let targetLat: CLLocationDegrees = 47.6097
    private let targetLon: CLLocationDegrees = -122.3378

    private func makeTarget() -> WatchAlightingTarget {
        let stop = Stop(
            id: "1_100",
            name: "3rd Ave & Pike St",
            direction: "S",
            location: CLLocation(latitude: targetLat, longitude: targetLon)
        )
        return WatchAlightingTarget(stop: stop)
    }

    /// Returns a location roughly `northMeters` north of the target stop.
    private func location(northMeters: CLLocationDistance, accuracy: CLLocationDistance = 15) -> CLLocation {
        let latOffset = northMeters / 111_111.0
        return CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: targetLat + latOffset, longitude: targetLon),
            altitude: 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: 10,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    @Test func `Target initializes from Stop with localized name and coordinates`() {
        let target = makeTarget()
        #expect(target.stopID == "1_100")
        #expect(target.stopName.contains("3rd Ave & Pike St"))
        #expect(target.latitude == targetLat)
        #expect(target.longitude == targetLon)

        let region = WatchAlightingPolicy.circularRegion(for: target)
        #expect(region.identifier == "watch-alighting-1_100")
        #expect(region.radius == WatchAlightingConfiguration.standard.approachingThresholdMeters)
    }

    @Test func `Invalid or overly coarse fixes are ignored without mutating stage`() {
        var policy = WatchAlightingPolicy(target: makeTarget())

        let negativeAccuracy = location(northMeters: 50, accuracy: -1)
        #expect(policy.evaluate(location: negativeAccuracy) == nil)
        #expect(policy.stage == .idle)

        let coarseFix = location(northMeters: 50, accuracy: 250)
        #expect(policy.evaluate(location: coarseFix) == nil)
        #expect(policy.stage == .idle)
        #expect(!policy.hasFiredApproaching)
        #expect(!policy.hasFiredArrived)
    }

    @Test func `Approaching and arrival thresholds require consecutive fixes and escalate once`() {
        var policy = WatchAlightingPolicy(target: makeTarget())

        // 1. Far away (1000 m) -> .monitoring
        #expect(policy.evaluate(location: location(northMeters: 1000)) == nil)
        guard case .monitoring(let farDistance) = policy.stage else {
            Issue.record("Expected monitoring stage, got \(policy.stage)")
            return
        }
        #expect(farDistance > 900)

        // 2. Single stray fix inside 450 m (400 m) does not fire immediately.
        #expect(policy.evaluate(location: location(northMeters: 400)) == nil)
        #expect(!policy.hasFiredApproaching)

        // 3. Second consecutive fix inside 450 m triggers .approachingAlert once.
        let action1 = policy.evaluate(location: location(northMeters: 380))
        guard case .approachingAlert(let stopName, let dist1) = action1 else {
            Issue.record("Expected approachingAlert, got \(String(describing: action1))")
            return
        }
        #expect(stopName.contains("3rd Ave & Pike St"))
        #expect(dist1 <= 450)
        #expect(policy.hasFiredApproaching)

        // 4. Subsequent fix inside approaching zone does not re-fire.
        #expect(policy.evaluate(location: location(northMeters: 300)) == nil)

        // 5. GPS wobble into hysteresis band (490 m, within 450 + 100 m) keeps .approaching stage.
        #expect(policy.evaluate(location: location(northMeters: 490)) == nil)
        guard case .approaching = policy.stage else {
            Issue.record("Expected hysteresis to keep approaching stage, got \(policy.stage)")
            return
        }

        // 6. Single fix inside arrival zone (100 m) waits for second consecutive fix.
        #expect(policy.evaluate(location: location(northMeters: 100)) == nil)
        #expect(!policy.hasFiredArrived)

        // 7. Second consecutive fix inside 150 m escalates to .arrivedAlert once.
        let action2 = policy.evaluate(location: location(northMeters: 80))
        guard case .arrivedAlert(let arrivedName, let dist2) = action2 else {
            Issue.record("Expected arrivedAlert, got \(String(describing: action2))")
            return
        }
        #expect(arrivedName.contains("3rd Ave & Pike St"))
        #expect(dist2 <= 150)
        #expect(policy.hasFiredArrived)

        // 8. Further updates never fire again.
        #expect(policy.evaluate(location: location(northMeters: 20)) == nil)
    }

    @Test func `Direct entry into arrival threshold escalates directly to arrived without duplicate alert`() {
        let config = WatchAlightingConfiguration(requiredConsecutiveFixes: 1)
        var policy = WatchAlightingPolicy(target: makeTarget(), configuration: config)

        let action = policy.evaluate(location: location(northMeters: 90))
        guard case .arrivedAlert = action else {
            Issue.record("Expected immediate arrivedAlert, got \(String(describing: action))")
            return
        }
        #expect(policy.hasFiredArrived)
        #expect(policy.hasFiredApproaching)
        #expect(policy.evaluate(location: location(northMeters: 50)) == nil)
    }

    @Test func `Denied location authorization is reflected cleanly by LocationService`() {
        let deniedManager = AuthorizableLocationManagerMock(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        deniedManager._authorizationStatus = .denied
        let service = LocationService(
            userDefaults: userDefaults,
            locationManager: deniedManager,
            startsUpdatesOnAuthorization: false
        )
        #expect(service.authorizationStatus == .denied)
    }
}
