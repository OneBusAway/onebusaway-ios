//
//  StopWalkingDirectionsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import Testing
@testable import OBAKitCore

struct StopWalkingDirectionsTests {
    @Test func `Maps receives the stop name and coordinates with walking mode`() throws {
        let stop = Stop(id: "pine", name: "Pine Street", direction: "W", location: CLLocation(latitude: 47.61, longitude: -122.33))
        let directions = try #require(StopWalkingDirections(stop: stop))
        let destination = directions.destination
        let coordinate: CLLocationCoordinate2D
        if #available(iOS 26.0, watchOS 26.0, macOS 26.0, *) {
            coordinate = destination.location.coordinate
        } else {
            coordinate = destination.placemark.coordinate
        }

        #expect(coordinate.latitude == stop.location.coordinate.latitude)
        #expect(coordinate.longitude == stop.location.coordinate.longitude)
        #expect(destination.name == stop.nameWithLocalizedDirectionAbbreviation)
        #expect(directions.launchOptions[MKLaunchOptionsDirectionsModeKey] as? String == MKLaunchOptionsDirectionsModeWalking)
    }

    @Test func `Stops without usable coordinates do not offer directions`() {
        let missing = Stop(id: "missing", name: "Unknown Location")
        let invalid = Stop(id: "invalid", name: "Invalid", location: CLLocation(latitude: 95, longitude: -122.33))
        let primeMeridian = Stop(id: "greenwich", name: "Greenwich", location: CLLocation(latitude: 51.48, longitude: 0))

        #expect(StopWalkingDirections(stop: missing) == nil)
        #expect(StopWalkingDirections(stop: invalid) == nil)
        #expect(StopWalkingDirections(stop: primeMeridian) != nil)
    }
}
