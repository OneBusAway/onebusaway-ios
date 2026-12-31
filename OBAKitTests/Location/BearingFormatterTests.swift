//
//  BearingFormatterTests.swift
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
struct BearingFormatterTests {

    private static let allLocales = [
        "ar", "en", "es", "fil", "fr", "it", "ko", "pl", "pt-BR", "ru", "vi", "zh-Hans", "zh-Hant",
    ]

    private func lprojBundle(_ localeCode: String) throws -> Bundle {
        let path = try #require(
            Bundle.obaKitCore.path(forResource: localeCode, ofType: "lproj"),
            "Missing \(localeCode).lproj in OBAKitCore"
        )
        return try #require(Bundle(path: path))
    }

    // MARK: - Cardinal Directions (All 8 Sectors + Boundaries)

    @Test func `cardinalDirection maps all 8 compass sectors accurately`() {
        let cases: [(Double, Direction)] = [
            (0.0, .n),
            (22.4, .n),
            (22.5, .ne),
            (45.0, .ne),
            (67.4, .ne),
            (67.5, .e),
            (90.0, .e),
            (112.4, .e),
            (112.5, .se),
            (135.0, .se),
            (157.4, .se),
            (157.5, .s),
            (180.0, .s),
            (202.4, .s),
            (202.5, .sw),
            (225.0, .sw),
            (247.4, .sw),
            (247.5, .w),
            (270.0, .w),
            (292.4, .w),
            (292.5, .nw),
            (315.0, .nw),
            (337.4, .nw),
            (337.5, .n),
            (359.9, .n),
            (360.0, .n),
            (-45.0, .nw),
            (-90.0, .w),
        ]

        for (degrees, expected) in cases {
            #expect(BearingFormatter.cardinalDirection(forBearing: degrees) == expected, "Degrees \(degrees)")
        }

        #expect(BearingFormatter.cardinalDirection(forBearing: .nan) == .unknown)
        #expect(BearingFormatter.cardinalDirection(forBearing: .infinity) == .unknown)
    }

    @Test func `compassBearing and cardinalDirection resolve all 8 geographic directions from origin`() {
        let origin = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let dLat = 0.05
        let dLon = 0.05 / cos(origin.latitude * .pi / 180.0)

        let targets: [(CLLocationCoordinate2D, Direction)] = [
            (CLLocationCoordinate2D(latitude: origin.latitude + dLat, longitude: origin.longitude), .n),
            (CLLocationCoordinate2D(latitude: origin.latitude + dLat, longitude: origin.longitude + dLon), .ne),
            (CLLocationCoordinate2D(latitude: origin.latitude, longitude: origin.longitude + dLon), .e),
            (CLLocationCoordinate2D(latitude: origin.latitude - dLat, longitude: origin.longitude + dLon), .se),
            (CLLocationCoordinate2D(latitude: origin.latitude - dLat, longitude: origin.longitude), .s),
            (CLLocationCoordinate2D(latitude: origin.latitude - dLat, longitude: origin.longitude - dLon), .sw),
            (CLLocationCoordinate2D(latitude: origin.latitude, longitude: origin.longitude - dLon), .w),
            (CLLocationCoordinate2D(latitude: origin.latitude + dLat, longitude: origin.longitude - dLon), .nw),
        ]

        for (target, expected) in targets {
            #expect(BearingFormatter.cardinalDirection(from: origin, to: target) == expected)
        }

        #expect(BearingFormatter.cardinalDirection(from: origin, to: origin) == nil)
        #expect(BearingFormatter.cardinalDirection(from: origin, to: kCLLocationCoordinate2DInvalid) == nil)
    }

    // MARK: - Plural Counts & 13-Locale Loading

    @Test func `Plural counts format singular and plural in English and Polish`() throws {
        let enBundle = try lprojBundle("en")
        let enLocale = Locale(identifier: "en")
        #expect(BearingFormatter.formattedNearbyStopsCount(1, locale: enLocale, bundle: enBundle) == "1 nearby stop")
        #expect(BearingFormatter.formattedNearbyStopsCount(5, locale: enLocale, bundle: enBundle) == "5 nearby stops")
        #expect(BearingFormatter.formattedRoutesCount(1, locale: enLocale, bundle: enBundle) == "1 route")
        #expect(BearingFormatter.formattedRoutesCount(3, locale: enLocale, bundle: enBundle) == "3 routes")

        let plBundle = try lprojBundle("pl")
        let plLocale = Locale(identifier: "pl")
        #expect(BearingFormatter.formattedNearbyStopsCount(1, locale: plLocale, bundle: plBundle) == "1 pobliski przystanek")
        #expect(BearingFormatter.formattedNearbyStopsCount(3, locale: plLocale, bundle: plBundle) == "3 pobliskie przystanki")
        #expect(BearingFormatter.formattedNearbyStopsCount(5, locale: plLocale, bundle: plBundle) == "5 pobliskich przystanków")
        #expect(BearingFormatter.formattedRoutesCount(1, locale: plLocale, bundle: plBundle) == "1 linia")
        #expect(BearingFormatter.formattedRoutesCount(3, locale: plLocale, bundle: plBundle) == "3 linie")
        #expect(BearingFormatter.formattedRoutesCount(5, locale: plLocale, bundle: plBundle) == "5 linii")
    }

    @Test func `All 13 locales load all 8 cardinal directions and bearing summary templates`() throws {
        let directions: [Direction] = [.n, .ne, .e, .se, .s, .sw, .w, .nw]
        let origin = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let northeast = CLLocationCoordinate2D(latitude: 47.6162, longitude: -122.3200)

        for code in Self.allLocales {
            let bundle = try lprojBundle(code)
            let locale = Locale(identifier: code)

            for direction in directions {
                let name = try #require(
                    BearingFormatter.localizedDirectionName(direction, bundle: bundle),
                    "Missing localized direction name for \(direction) in \(code)"
                )
                #expect(!name.isEmpty)
            }

            let phrase = try #require(
                BearingFormatter.formattedBearingPhrase(from: origin, to: northeast, locale: locale, bundle: bundle),
                "Missing formattedBearingPhrase in \(code)"
            )
            #expect(!phrase.isEmpty)

            let emptySummary = BearingFormatter.transitSummary(stops: [], referenceCoordinate: origin, locale: locale, bundle: bundle)
            #expect(!emptySummary.isEmpty)
            #expect(emptySummary != "bearing_formatter.no_nearby_stops")

            for count in [0, 1, 2, 3, 5] {
                let stopsCount = BearingFormatter.formattedNearbyStopsCount(count, locale: locale, bundle: bundle)
                let routesCount = BearingFormatter.formattedRoutesCount(count, locale: locale, bundle: bundle)
                #expect(!stopsCount.isEmpty)
                #expect(!routesCount.isEmpty)
            }
        }
    }

    // MARK: - Structured Transit Summaries

    @Test func `transitSummary picks nearest stop with bearing, distance, and route count`() throws {
        let enBundle = try lprojBundle("en")
        let enLocale = Locale(identifier: "en")
        let origin = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)

        let farSouth = Stop(
            id: "far",
            name: "Far South Stop",
            location: CLLocation(latitude: 47.5862, longitude: -122.3321),
            routeIDs: ["r1"]
        )
        let nearNorth = Stop(
            id: "near",
            name: "Pine St & 3rd Ave",
            location: CLLocation(latitude: 47.6102, longitude: -122.3321),
            routeIDs: ["r1", "r2", "r3"]
        )

        let summary = BearingFormatter.transitSummary(
            stops: [farSouth, nearNorth],
            referenceCoordinate: origin,
            locale: enLocale,
            bundle: enBundle
        )

        #expect(summary.contains("2 nearby stops"))
        #expect(summary.contains("Nearest stop: Pine St & 3rd Ave"))
        #expect(summary.contains("To the North"))
        #expect(summary.contains("3 routes"))

        let singleSummary = BearingFormatter.transitSummary(
            stops: [farSouth],
            referenceCoordinate: origin,
            locale: enLocale,
            bundle: enBundle
        )
        #expect(singleSummary.contains("1 nearby stop."))
        #expect(singleSummary.contains("To the South"))
        #expect(singleSummary.contains("1 route"))
    }

    @Test func `Default bundle uses OBALoc strings and nearestStop selects closest stop`() {
        let origin = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let farStop = Stop(
            id: "far",
            name: "Far Stop",
            location: CLLocation(latitude: 47.5862, longitude: -122.3321),
            routeIDs: ["r1"]
        )
        let nearStop = Stop(
            id: "near",
            name: "Near Stop",
            location: CLLocation(latitude: 47.6072, longitude: -122.3321),
            routeIDs: ["r1", "r2"]
        )

        #expect(BearingFormatter.nearestStop(in: [], to: origin) == nil)
        #expect(BearingFormatter.nearestStop(in: [farStop, nearStop], to: origin)?.id == "near")
        #expect(BearingFormatter.nearestStop(in: [farStop, nearStop], to: nil)?.id == "far")

        // Exercises the default `bundle: nil` production OBALoc lookup path.
        let summary = BearingFormatter.transitSummary(
            stops: [farStop, nearStop],
            referenceCoordinate: origin
        )
        #expect(!summary.isEmpty)
        #expect(summary.contains("Near Stop"))
        #expect(!summary.contains("bearing_formatter."))

        let empty = BearingFormatter.transitSummary(stops: [], referenceCoordinate: origin)
        #expect(!empty.isEmpty)
        #expect(!empty.contains("bearing_formatter."))
    }
}
