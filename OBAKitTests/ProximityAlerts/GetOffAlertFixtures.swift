//
//  GetOffAlertFixtures.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import OTPKit
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_try

/// Planner legs and places for the get-off alert tests.
enum GetOffAlertFixtures {

    /// One metre of latitude, near enough anywhere.
    static let metreOfLatitude = 1.0 / 111_195

    static func coordinate(_ base: CLLocationCoordinate2D, metresNorth: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: base.latitude + metresNorth * metreOfLatitude, longitude: base.longitude)
    }

    static func place(
        _ coordinate: CLLocationCoordinate2D,
        stopId: String? = nil,
        stopCode: String? = nil,
        name: String = "Stop"
    ) -> Place {
        Place(
            name: name,
            lon: coordinate.longitude,
            lat: coordinate.latitude,
            vertexType: "TRANSIT",
            stopId: stopId,
            stopCode: stopCode
        )
    }

    static func stop(_ id: StopID, at coordinate: CLLocationCoordinate2D, code: String = "", name: String = "Stop") -> Stop {
        Stop(
            id: id,
            name: name,
            code: code,
            location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        )
    }

    /// `LegGeometry` has no public initializer.
    private static let emptyGeometry = try! JSONDecoder().decode(
        LegGeometry.self,
        from: Data(#"{"points":"","length":0}"#.utf8)
    )

    static func leg(
        from: Place,
        to: Place,
        distance: Double,
        duration: Int,
        transit: Bool = true
    ) -> Leg {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return Leg(
            startTime: start,
            endTime: start.addingTimeInterval(TimeInterval(duration)),
            mode: transit ? "BUS" : "WALK",
            routeType: nil,
            routeColor: nil,
            routeTextColor: nil,
            route: transit ? "8" : nil,
            agencyName: nil,
            from: from,
            to: to,
            legGeometry: emptyGeometry,
            distance: distance,
            transitLeg: transit,
            duration: duration,
            realTime: nil,
            streetNames: nil,
            pathway: nil,
            steps: nil,
            headsign: nil,
            intermediateStops: nil
        )
    }
}

// swiftlint:enable force_try
