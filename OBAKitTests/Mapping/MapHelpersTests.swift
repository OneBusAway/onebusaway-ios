//
//  MapHelpersTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import Testing
@testable import OBAKit

@Suite(.serialized)
struct MapHelpersTests {

    @Test func `Origin maps to Mercator center offset and back`() {
        let centerPixel = 268_435_456.0
        #expect(MapHelpers.longitudeToPixelSpaceX(longitude: 0.0) == centerPixel)
        #expect(MapHelpers.latitudeToPixelSpaceY(latitude: 0.0) == centerPixel)
        #expect(abs(MapHelpers.pixelSpaceXToLongitude(pixelX: centerPixel)) < 1e-9)
        #expect(abs(MapHelpers.pixelSpaceYToLatitude(pixelY: centerPixel)) < 1e-9)
    }

    @Test func `Longitude round-trips across hemispheres and antimeridian edges`() {
        for longitude in [-179.5, -122.3321, -0.5, 0.5, 151.2093, 179.5] {
            let pixelX = MapHelpers.longitudeToPixelSpaceX(longitude: longitude)
            let roundTripped = MapHelpers.pixelSpaceXToLongitude(pixelX: pixelX)
            #expect(abs(roundTripped - longitude) < 1e-5)
        }
    }

    @Test func `Latitude round-trips in both hemispheres and preserves Mercator direction`() {
        for latitude in [-33.8688, -1.0, 1.0, 47.6062] {
            let pixelY = MapHelpers.latitudeToPixelSpaceY(latitude: latitude)
            let roundTripped = MapHelpers.pixelSpaceYToLatitude(pixelY: pixelY)
            // `latitudeToPixelSpaceY` computes intermediates in Float precision.
            #expect(abs(roundTripped - latitude) < 1e-3)
        }

        // In Web Mercator pixel space, y decreases moving north.
        let seattleY = MapHelpers.latitudeToPixelSpaceY(latitude: 47.6062)
        let sydneyY = MapHelpers.latitudeToPixelSpaceY(latitude: -33.8688)
        #expect(seattleY < sydneyY)
    }

    @Test func `coordinateSpanFrom halves span for each zoom level step`() {
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let size = CGSize(width: 390, height: 844)

        let span12 = MapHelpers.coordinateSpanFrom(size: size, centerCoordinate: center, zoomLevel: 12)
        let span13 = MapHelpers.coordinateSpanFrom(size: size, centerCoordinate: center, zoomLevel: 13)

        #expect(span12.latitudeDelta > 0)
        #expect(span12.longitudeDelta > 0)
        #expect(span13.latitudeDelta > 0)
        #expect(span13.longitudeDelta > 0)

        let lonRatio = span12.longitudeDelta / span13.longitudeDelta
        let latRatio = span12.latitudeDelta / span13.latitudeDelta
        #expect(abs(lonRatio - 2.0) < 0.01)
        #expect(abs(latRatio - 2.0) < 0.01)
    }

    @Test func `coordinateRegionWith preserves center and matches zoomLevel inverse`() {
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let size = CGSize(width: 390, height: 844)

        for targetZoom in [8, 12, 16] {
            let region = MapHelpers.coordinateRegionWith(center: center, zoomLevel: targetZoom, size: size)
            let expectedSpan = MapHelpers.coordinateSpanFrom(size: size, centerCoordinate: center, zoomLevel: targetZoom)

            #expect(region.center.latitude == center.latitude)
            #expect(region.center.longitude == center.longitude)
            #expect(region.span.latitudeDelta == expectedSpan.latitudeDelta)
            #expect(region.span.longitudeDelta == expectedSpan.longitudeDelta)

            let recoveredZoom = MapHelpers.zoomLevel(centerCoordinate: center, region: region, pixelWidth: size.width)
            #expect(abs(recoveredZoom - Double(targetZoom)) < 0.05)
        }
    }

    @Test func `logC computes arbitrary base logarithms`() {
        #expect(abs(MapHelpers.logC(val: 8.0, forBase: 2.0) - 3.0) < 1e-9)
        #expect(abs(MapHelpers.logC(val: 1000.0, forBase: 10.0) - 3.0) < 1e-9)
        #expect(abs(MapHelpers.logC(val: 7.0, forBase: 7.0) - 1.0) < 1e-9)
    }
}
