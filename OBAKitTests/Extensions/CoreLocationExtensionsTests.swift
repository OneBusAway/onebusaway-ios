//
//  CoreLocationExtensionsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import MapKit
import CoreGraphics
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class CoreLocationExtensionsTests {
    
    @Test func `CL authorization status description`() {
        #expect(CLAuthorizationStatus.authorizedAlways.description == "authorizedAlways")
        #expect(CLAuthorizationStatus.authorizedWhenInUse.description == "authorizedWhenInUse")
        #expect(CLAuthorizationStatus.denied.description == "denied")
        #expect(CLAuthorizationStatus.notDetermined.description == "notDetermined")
        #expect(CLAuthorizationStatus.restricted.description == "restricted")
    }

    @Test func `CL authorization status isAuthorized predicate classification`() {
        #expect(CLAuthorizationStatus.authorizedAlways.isAuthorized == true)
        #expect(CLAuthorizationStatus.authorizedWhenInUse.isAuthorized == true)
        #expect(CLAuthorizationStatus.denied.isAuthorized == false)
        #expect(CLAuthorizationStatus.notDetermined.isAuthorized == false)
        #expect(CLAuthorizationStatus.restricted.isAuthorized == false)
    }
    
    @Test func `CL authorization status init from string`() {
        // LosslessStringConvertible init always returns nil as implemented
        #expect(CLAuthorizationStatus("authorizedAlways") == nil)
        #expect(CLAuthorizationStatus("denied") == nil)
        #expect(CLAuthorizationStatus("invalid") == nil)
    }
    
    @Test func `CL location direction radians`() {
        let direction: CLLocationDirection = 180.0 // 180 degrees
        let expectedRadians = Double.pi // π radians
        
        expectClose(direction.radians, expectedRadians, within: 0.0001)
        
        let direction90: CLLocationDirection = 90.0
        expectClose(direction90.radians, Double.pi / 2, within: 0.0001)
        
        let direction0: CLLocationDirection = 0.0
        expectClose(direction0.radians, 0.0, within: 0.0001)
    }
    
    @Test func `CL location direction affine transform`() {
        let direction: CLLocationDirection = 90.0 // 90 degrees
        let additionalRotation: CGFloat = CGFloat.pi / 4 // 45 degrees
        
        let transform = direction.affineTransform(rotatedBy: additionalRotation)
        
        #expect(type(of: transform) == CGAffineTransform.self)
        #expect(transform.isIdentity == false)
        
        // Test with zero additional rotation
        let transform0 = direction.affineTransform(rotatedBy: 0)
        #expect(type(of: transform0) == CGAffineTransform.self)
    }
    
    @Test func `CL location coordinate 2 d distance`() {
        let seattle = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let bellevue = CLLocationCoordinate2D(latitude: 47.6101, longitude: -122.2015)
        
        let distance = seattle.distance(from: bellevue)
        
        #expect(distance > 0)
        expectClose(distance, 10580, within: 1000) // Approximately 10.5km
        
        // Test distance to self
        let samePointDistance = seattle.distance(from: seattle)
        expectClose(samePointDistance, 0, within: 0.1)
    }
    
    @Test func `CL location coordinate 2 d is null island`() {
        let nullIsland = CLLocationCoordinate2D(latitude: 0.0, longitude: 0.0)
        #expect(nullIsland.isNullIsland == true)
        
        let seattle = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        #expect(seattle.isNullIsland == false)
        
        let nearNullIsland = CLLocationCoordinate2D(latitude: 0.0001, longitude: 0.0)
        #expect(nearNullIsland.isNullIsland == false)
        
        let otherZero = CLLocationCoordinate2D(latitude: 0.0, longitude: -122.3321)
        #expect(otherZero.isNullIsland == false)
    }
    
    @Test(arguments: [1.0, -1.0])
    func `The route search circle reaches every corner of the region`(hemisphere: Double) {
        let first = MKMapPoint(CLLocationCoordinate2D(latitude: 49 * hemisphere, longitude: -124))
        let last = MKMapPoint(CLLocationCoordinate2D(latitude: 46 * hemisphere, longitude: -120))
        let rect = MKMapRect(x: first.x, y: min(first.y, last.y), width: last.x - first.x, height: abs(last.y - first.y))
        let region = CLCircularRegion(mapRect: rect)
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                let corner = MKMapPoint(x: x, y: y).coordinate
                #expect(region.center.distance(from: corner) <= region.radius + 0.01)
            }
        }
    }

    @Test func `CL circular region init with map rect`() {
        let mapRect = MKMapRect(
            x: 43013871.99811534,
            y: 93728205.2278356,
            width: 1984.0073646754026,
            height: 3397.6126077622175
        )
        
        let region = CLCircularRegion(mapRect: mapRect)
        
        #expect(region.identifier == "MapRectRegion")
        #expect(region.radius > 0)
        #expect(region.center.latitude != 0)
        #expect(region.center.longitude != 0)
        
        // Test with a simple square map rect
        let simpleRect = MKMapRect(x: 0, y: 0, width: 1000, height: 1000)
        let simpleRegion = CLCircularRegion(mapRect: simpleRect)
        
        #expect(simpleRegion.radius > 0)
        #expect(simpleRegion.identifier == "MapRectRegion")

        // Test with a zero-dimension map rect
        let zeroRect = MKMapRect(x: 1000, y: 1000, width: 0, height: 0)
        let zeroRegion = CLCircularRegion(mapRect: zeroRect)
        #expect(zeroRegion.radius == 0)
        #expect(zeroRegion.identifier == "MapRectRegion")
    }

    @Test func `Coordinate distance is symmetric`() {
        let coordA = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let coordB = CLLocationCoordinate2D(latitude: 27.9506, longitude: -82.4572) // Tampa

        let distAB = coordA.distance(from: coordB)
        let distBA = coordB.distance(from: coordA)

        #expect(distAB > 0)
        expectClose(distAB, distBA, within: 0.001)
    }
}
