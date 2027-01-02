//
//  GetOffAlertRadiusTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import OTPKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
struct GetOffAlertRadiusTests {

    private typealias F = GetOffAlertFixtures

    private static let start = CLLocationCoordinate2D(latitude: 47.6097, longitude: -122.3378)

    /// A leg whose ends are `straightLine` metres apart.
    private static func leg(distance: Double, duration: Int, straightLine: Double = 10_000) -> Leg {
        F.leg(
            from: F.place(start, stopId: "kcm:1"),
            to: F.place(F.coordinate(start, metresNorth: straightLine), stopId: "kcm:2"),
            distance: distance,
            duration: duration
        )
    }

    /// 3 km in 10 minutes is 5 m/s, so 90 seconds is 450 m.
    @Test func `A bus gets 90 seconds of travel`() {
        #expect(abs(GetOffAlertRadius.meters(for: Self.leg(distance: 3_000, duration: 600)) - 450) < 0.001)
    }

    /// 15 m/s would be 1350 m.
    @Test func `A fast train is held to 1000 m`() {
        #expect(GetOffAlertRadius.meters(for: Self.leg(distance: 9_000, duration: 600)) == GetOffAlertRadius.maximumMeters)
    }

    /// 1 m/s would be 90 m.
    @Test func `A slow leg is held to 200 m`() {
        #expect(GetOffAlertRadius.meters(for: Self.leg(distance: 600, duration: 600)) == GetOffAlertRadius.minimumMeters)
    }

    @Test func `The limits are the Stop page radius and 1000 m`() {
        #expect(GetOffAlertRadius.minimumMeters == ProximityAlert.defaultRadiusMeters)
        #expect(GetOffAlertRadius.maximumMeters == 1_000)
    }

    @Test func `A leg with no duration gets 200 m`() {
        #expect(GetOffAlertRadius.meters(for: Self.leg(distance: 3_000, duration: 0)) == GetOffAlertRadius.minimumMeters)
    }

    /// A circle reaching the boarding stop would never fire: iOS sends no entry
    /// for a region the device starts inside.
    @Test func `A short leg gets no more than half its length`() {
        let radius = GetOffAlertRadius.meters(for: Self.leg(distance: 300, duration: 60, straightLine: 300))

        #expect(abs(radius - 150) < 1)
    }

    /// Half of 60 m is 30 m, under the 50 m `ProximityAlert` arms at least.
    @Test func `A leg under 100 m gets the alert's 50 m floor`() {
        let radius = GetOffAlertRadius.meters(for: Self.leg(distance: 60, duration: 30, straightLine: 60))

        #expect(radius == ProximityAlert.minimumRadiusMeters)
    }
}
