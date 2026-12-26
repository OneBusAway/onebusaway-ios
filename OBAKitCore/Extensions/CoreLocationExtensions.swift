//
//  CoreLocation.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreGraphics
import CoreLocation
import MapKit

extension CLAuthorizationStatus: @retroactive CustomStringConvertible {}
extension CLAuthorizationStatus: @retroactive LosslessStringConvertible {
    public init?(_ description: String) { nil }

    public var description: String {
        switch self {
        case .authorizedAlways: return "authorizedAlways"
        case .authorizedWhenInUse: return "authorizedWhenInUse"
        case .denied: return "denied"
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        @unknown default:
            return "unknown value: \(self)"
        }
    }
}

public extension CLAuthorizationStatus {
    /// Whether this status grants the app location access, foreground or always.
    /// The single definition of the "is this authorized?" predicate that both
    /// the per-app and effective status checks share.
    var isAuthorized: Bool {
        self == .authorizedWhenInUse || self == .authorizedAlways
    }
}

public extension CLLocationDirection {

    /// Creates an affine transform from the specified rotation, and allows for an
    /// additional rotation value to be applied to it as well in order to accomodate
    /// different coordinate systems.
    ///
    /// - Parameter rotation: An additional, optional rotation expressed in radians.
    /// - Returns: The equivalent CGAffineTransform
    func affineTransform(rotatedBy rotation: CGFloat) -> CGAffineTransform {
        return CGAffineTransform(rotationAngle: CGFloat(radians)).rotated(by: rotation)
    }

    /// Converts this `CLLocationDirection` value from degrees to radians.
    var radians: Double {
        return Measurement(value: self, unit: UnitAngle.degrees).converted(to: UnitAngle.radians).value
    }
}

public extension CLLocationCoordinate2D {

    /// Calculates the distance from the receiver to `coordinate`.
    ///
    /// - Parameter coordinate: The location to which distance will be calculated.
    /// - Returns: The distance between `self` and `coordinate`.
    func distance(from coordinate: CLLocationCoordinate2D) -> CLLocationDistance {
        let start = CLLocation(latitude: latitude, longitude: longitude)
        let end = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return start.distance(from: end)
    }

    /// Returns `true` if the coordinate represents (0,0), where the equator and prime meridian intersect.
    /// A coordinate value of (0,0) is a pretty good indication that you've gotten some bogus data somewhere
    /// along the way.
    var isNullIsland: Bool {
        latitude == 0.0 && longitude == 0.0
    }
}

public extension CLCircularRegion {

    /// Creates a reasonably accurate circular region from the specified map rect.
    ///
    /// - Parameter mapRect: The map rect that will be translated into a circular region.
    convenience init(mapRect: MKMapRect) {
        let northeast = MKMapPoint(x: mapRect.maxX, y: mapRect.minY).coordinate
        let southwest = MKMapPoint(x: mapRect.minX, y: mapRect.maxY).coordinate
        let center = MKMapPoint(x: mapRect.midX, y: mapRect.midY).coordinate
        // MapKit's projected midpoint is not the halfway point on the geodesic
        // diagonal. East and west are symmetric, so check one corner per latitude.
        let radius = max(center.distance(from: northeast), center.distance(from: southwest))

        self.init(center: center, radius: radius, identifier: "MapRectRegion")
    }
}
