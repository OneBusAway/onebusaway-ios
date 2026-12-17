//
//  PlannedStopMatcherTests.swift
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
struct PlannedStopMatcherTests {

    private typealias F = GetOffAlertFixtures

    private static let downtown = CLLocationCoordinate2D(latitude: 47.6097, longitude: -122.3378)

    /// A stop near the planner's with a different ID, so a pair has to win on
    /// its ID and not on being the only stop there.
    private static func neighbour(of coordinate: CLLocationCoordinate2D) -> Stop {
        F.stop("1_99999", at: F.coordinate(coordinate, metresNorth: 20))
    }

    // MARK: - ID

    /// Stop pairs from a live Puget Sound trip plan, across five feeds.
    @Test(arguments: [
        ("kcm:72488", "1_72488"),
        ("40:E31-T2", "40_E31-T2"),
        ("96:WL", "96_WL"),
        ("CommTrans:2422", "29_2422"),
        ("Pierce:2485", "3_2485")
    ])
    func `The planner's stop matches the OneBusAway stop with the same agency ID`(plannerID: String, obaID: StopID) {
        let place = F.place(Self.downtown, stopId: plannerID)
        let stops = [Self.neighbour(of: Self.downtown), F.stop(obaID, at: Self.downtown)]

        #expect(PlannedStopMatcher.stop(for: place, in: stops)?.id == obaID)
    }

    /// At South Bellevue another stop is 3 m from `40_E09-T2`. With the planner's
    /// point a metre off, nearest would pick the wrong one.
    @Test func `The ID wins over a nearer stop`() {
        let platform = CLLocationCoordinate2D(latitude: 47.5866, longitude: -122.1905)
        let plannerPoint = F.coordinate(platform, metresNorth: 2)
        let stops = [
            F.stop("40_E09-T2", at: platform),
            F.stop("1_84264", at: F.coordinate(platform, metresNorth: 3))
        ]

        let match = PlannedStopMatcher.stop(for: F.place(plannerPoint, stopId: "40:E09-T2"), in: stops)

        #expect(match?.id == "40_E09-T2")
    }

    @Test func `The same ID 5 km away is not a match`() {
        let place = F.place(Self.downtown, stopId: "kcm:72488")
        let stops = [F.stop("1_72488", at: F.coordinate(Self.downtown, metresNorth: 5_000))]

        #expect(PlannedStopMatcher.stop(for: place, in: stops) == nil)
    }

    @Test func `A match has to be within 100 m`() {
        let place = F.place(Self.downtown, stopId: "kcm:72488")
        let inside = [F.stop("1_72488", at: F.coordinate(Self.downtown, metresNorth: 99))]
        let outside = [F.stop("1_72488", at: F.coordinate(Self.downtown, metresNorth: 101))]

        #expect(PlannedStopMatcher.stop(for: place, in: inside)?.id == "1_72488")
        #expect(PlannedStopMatcher.stop(for: place, in: outside) == nil)
    }

    @Test func `Of two stops with the ID, the nearer wins`() {
        let place = F.place(Self.downtown, stopId: "kcm:72488")
        let stops = [
            F.stop("1_72488", at: F.coordinate(Self.downtown, metresNorth: 60)),
            F.stop("2_72488", at: F.coordinate(Self.downtown, metresNorth: 10))
        ]

        #expect(PlannedStopMatcher.stop(for: place, in: stops)?.id == "2_72488")
    }

    // MARK: - Code

    /// `Pierce:2485` is signed as stop 4726: ID and code are different things.
    @Test func `With no ID match, an equal stop code matches`() {
        let place = F.place(Self.downtown, stopId: "Pierce:2485", stopCode: "4726")
        let stops = [Self.neighbour(of: Self.downtown), F.stop("3_9001", at: F.coordinate(Self.downtown, metresNorth: 5), code: "4726")]

        #expect(PlannedStopMatcher.stop(for: place, in: stops)?.id == "3_9001")
    }

    @Test func `An ID match wins over a code match`() {
        let place = F.place(Self.downtown, stopId: "Pierce:2485", stopCode: "4726")
        let stops = [
            F.stop("3_9001", at: Self.downtown, code: "4726"),
            F.stop("3_2485", at: F.coordinate(Self.downtown, metresNorth: 30), code: "9999")
        ]

        #expect(PlannedStopMatcher.stop(for: place, in: stops)?.id == "3_2485")
    }

    @Test func `Empty stop codes never match each other`() {
        let place = F.place(Self.downtown, stopId: "kcm:1", stopCode: "")
        let stops = [F.stop("1_2", at: Self.downtown, code: "")]

        #expect(PlannedStopMatcher.stop(for: place, in: stops) == nil)
    }

    @Test func `No match is nil`() {
        let place = F.place(Self.downtown, stopId: "kcm:72488", stopCode: "72488")

        #expect(PlannedStopMatcher.stop(for: place, in: [Self.neighbour(of: Self.downtown)]) == nil)
        #expect(PlannedStopMatcher.stop(for: place, in: []) == nil)
        #expect(PlannedStopMatcher.stop(for: F.place(Self.downtown), in: [F.stop("1_72488", at: Self.downtown)]) == nil)
    }

    // MARK: - Alerts

    @Test func `A stored alert matches its planner stop by ID`() {
        let place = F.place(Self.downtown, stopId: "kcm:72488")
        let ours = ProximityAlert(stop: F.stop("1_72488", at: Self.downtown))
        let other = ProximityAlert(stop: Self.neighbour(of: Self.downtown))

        #expect(PlannedStopMatcher.alert(for: place, in: [other, ours])?.id == ours.id)
        #expect(PlannedStopMatcher.alert(for: place, in: [other]) == nil)
    }

    // MARK: - Agency stop ID

    @Test func `The agency ID is everything after the first separator`() {
        #expect(PlannedStopMatcher.agencyStopID("kcm:72488", separator: ":") == "72488")
        #expect(PlannedStopMatcher.agencyStopID("40_E31-T2", separator: "_") == "E31-T2")
        #expect(PlannedStopMatcher.agencyStopID("a:b:c", separator: ":") == "b:c")
        #expect(PlannedStopMatcher.agencyStopID("72488", separator: ":") == nil)
        #expect(PlannedStopMatcher.agencyStopID("kcm:", separator: ":") == nil)
    }
}
