//
//  VehicleReplayRegressionTests.swift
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

@Suite(.serialized)
struct VehicleReplayRegressionTests {

    private struct ScenarioFile: Decodable {
        struct Scenario: Decodable {
            struct Point: Decodable {
                let latitude: Double
                let longitude: Double
            }
            struct Fix: Decodable {
                let offsetSeconds: TimeInterval
                let latitude: Double
                let longitude: Double
                let deviationSeconds: TimeInterval
            }
            let name: String
            let shapeCoordinates: [Point]
            let fixes: [Fix]
        }
        let scenarios: [Scenario]
    }

    @Test func `Replay scenarios maintain monotonic distance along shape and classify off-shape detours`() throws {
        let data = Fixtures.loadData(file: "vehicle-replay-scenarios.json")
        let decoded = try JSONDecoder().decode(ScenarioFile.self, from: data)
        #expect(decoded.scenarios.count == 2)

        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)

        for scenario in decoded.scenarios {
            let coords = scenario.shapeCoordinates.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            let shape = try #require(ShapeLine(coordinates: coords))
            let stopTimes = [
                TripGeometry.StopTime(distanceAlongTrip: 0, arrival: t0, departure: t0),
                TripGeometry.StopTime(distanceAlongTrip: shape.length, arrival: t0.addingTimeInterval(180), departure: t0.addingTimeInterval(180)),
            ]
            let geometry = TripGeometry(shape: shape, stopTimes: stopTimes, serverTripLength: shape.length)
            var track = VehicleTrack(geometry: geometry)

            var lastDistance: Double = -1
            for fixInput in scenario.fixes {
                let fixTime = t0.addingTimeInterval(fixInput.offsetSeconds)
                let fix = VehicleFix(
                    tripID: "trip-\(scenario.name)",
                    vehicleID: "veh-1",
                    fixTime: fixTime,
                    coordinate: CLLocationCoordinate2D(latitude: fixInput.latitude, longitude: fixInput.longitude),
                    scheduleDeviation: fixInput.deviationSeconds
                )
                let ingestResult = track.ingest(fix, now: fixTime)
                let estimate = track.estimate(at: fixTime.addingTimeInterval(5))
                if scenario.name == "express_corridor_glide" {
                    #expect(ingestResult == .accepted)
                    let est = try #require(estimate)
                    let dist = try #require(est.distanceAlongShape)
                    #expect(!dist.isNaN)
                    #expect(dist >= lastDistance)
                    lastDistance = dist
                } else {
                    #expect(ingestResult == .offShape)
                    let est = try #require(estimate)
                    #expect(est.mode == .raw(.offShape))
                }
            }
        }
    }
}
