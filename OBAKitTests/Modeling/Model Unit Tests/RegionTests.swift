//
//  RegionTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class RegionTests: OBATestCase {

    private func createTestRegion(
        id: Int = 999,
        baseURL: String = "https://example.com/api/",
        bounds: [[String: Double]] = [
            ["lat": 47.6097, "lon": -122.3331, "latSpan": 0.5, "lonSpan": 0.5]
        ],
        paymentScheme: String? = nil,
        paymentWarningTitle: String? = nil,
        paymentWarningBody: String? = nil,
        openTripPlannerURL: String? = nil,
        openTripPlannerGraphQLURL: String? = nil,
        supportsOTPGraphQLBikeshare: Bool = false,
        open311Servers: [[String: Any]]? = nil,
        language: String? = "en_US",
        includeLanguageKey: Bool = true
    ) throws -> Region {
        var dict: [String: Any] = [
            "regionName": "Test Region",
            "id": id,
            "obaBaseUrl": baseURL,
            "siriBaseUrl": "",
            "bounds": bounds,
            "contactEmail": "test@example.com",
            "supportsObaDiscoveryApis": true,
            "supportsObaRealtimeApis": true,
            "supportsSiriRealtimeApis": false,
            "supportsEmbeddedSocial": false,
            "supportsOtpBikeshare": false,
            "supportsOtpGraphqlBikeshare": supportsOTPGraphQLBikeshare,
            "active": true,
            "experimental": false,
            "obaVersionInfo": "2.4.0|2|4|0"
        ]

        if includeLanguageKey {
            dict["language"] = language ?? NSNull()
        }
        if let open311Servers {
            dict["open311Servers"] = open311Servers
        }

        if let paymentScheme {
            dict["paymentiOSAppUrlScheme"] = paymentScheme
        }
        if let paymentWarningTitle {
            dict["paymentWarningTitle"] = paymentWarningTitle
        }
        if let paymentWarningBody {
            dict["paymentWarningBody"] = paymentWarningBody
        }
        if let openTripPlannerURL {
            dict["otpBaseUrl"] = openTripPlannerURL
        }
        if let openTripPlannerGraphQLURL {
            dict["otpBaseGraphqlUrl"] = openTripPlannerGraphQLURL
        }

        return try Fixtures.dictionaryToModel(type: Region.self, dictionary: dict)
    }

    // MARK: - OpenTripPlanner Capabilities

    @Test func `supportsOTP returns true when either GraphQL or REST URL is present`() throws {
        let restOnly = try createTestRegion(openTripPlannerURL: "https://otp.example.com/rest")
        #expect(restOnly.supportsOTP)

        let graphQLOnly = try createTestRegion(openTripPlannerGraphQLURL: "https://otp.example.com/graphql")
        #expect(graphQLOnly.supportsOTP)

        let neither = try createTestRegion()
        #expect(!neither.supportsOTP)
    }

    @Test func `isBikeshareEnabled requires both opt-in flag and GraphQL endpoint`() throws {
        let fullyConfigured = try createTestRegion(
            openTripPlannerGraphQLURL: "https://otp.example.com/graphql",
            supportsOTPGraphQLBikeshare: true
        )
        #expect(fullyConfigured.isBikeshareEnabled)

        let missingURL = try createTestRegion(
            openTripPlannerGraphQLURL: nil,
            supportsOTPGraphQLBikeshare: true
        )
        #expect(!missingURL.isBikeshareEnabled)

        let flagDisabled = try createTestRegion(
            openTripPlannerGraphQLURL: "https://otp.example.com/graphql",
            supportsOTPGraphQLBikeshare: false
        )
        #expect(!flagDisabled.isBikeshareEnabled)
    }

    // MARK: - Fare Payment

    @Test func `supportsMobileFarePayment reflects presence of iOS app URL scheme`() throws {
        let withScheme = try createTestRegion(paymentScheme: "orca-card")
        #expect(withScheme.supportsMobileFarePayment)
        #expect(withScheme.paymentAppDeepLinkURL?.absoluteString == "orca-card://onebusaway")

        let withoutScheme = try createTestRegion(paymentScheme: nil)
        #expect(!withoutScheme.supportsMobileFarePayment)
        #expect(withoutScheme.paymentAppDeepLinkURL == nil)
    }

    @Test func `paymentAppDoesNotCoverFullRegion requires both title and body`() throws {
        let partialCoverage = try createTestRegion(
            paymentScheme: "app",
            paymentWarningTitle: "Notice",
            paymentWarningBody: "Fares not supported on ferries"
        )
        #expect(partialCoverage.paymentAppDoesNotCoverFullRegion)

        let titleOnly = try createTestRegion(
            paymentScheme: "app",
            paymentWarningTitle: "Notice",
            paymentWarningBody: nil
        )
        #expect(!titleOnly.paymentAppDoesNotCoverFullRegion)

        let bodyOnly = try createTestRegion(
            paymentScheme: "app",
            paymentWarningTitle: nil,
            paymentWarningBody: "Body text"
        )
        #expect(!bodyOnly.paymentAppDoesNotCoverFullRegion)

        let neither = try createTestRegion(paymentScheme: "app")
        #expect(!neither.paymentAppDoesNotCoverFullRegion)
    }

    // MARK: - Location Helpers

    @Test func `contains returns true for coordinates inside bounds and false outside`() throws {
        // Center: (47.6097, -122.3331) with span: 0.5 lat and 0.5 lon
        let region = try createTestRegion(bounds: [
            ["lat": 47.6097, "lon": -122.3331, "latSpan": 0.5, "lonSpan": 0.5]
        ])

        let insideLoc = CLLocation(latitude: 47.6097, longitude: -122.3331)
        #expect(region.contains(location: insideLoc))

        let nearEdgeInside = CLLocation(latitude: 47.7, longitude: -122.3)
        #expect(region.contains(location: nearEdgeInside))

        let farOutside = CLLocation(latitude: 28.0587, longitude: -82.4139) // Tampa
        #expect(!region.contains(location: farOutside))

        #expect(!region.contains(location: nil))
    }

    @Test func `contains supports multi-bound region unions`() throws {
        let multiBoundRegion = try createTestRegion(bounds: [
            ["lat": 47.0, "lon": -122.0, "latSpan": 0.2, "lonSpan": 0.2],
            ["lat": 48.0, "lon": -122.0, "latSpan": 0.2, "lonSpan": 0.2]
        ])

        let loc1 = CLLocation(latitude: 47.05, longitude: -122.0)
        let loc2 = CLLocation(latitude: 47.95, longitude: -122.0)
        let locBetween = CLLocation(latitude: 47.5, longitude: -122.0) // Inside bounding serviceRect

        #expect(multiBoundRegion.contains(location: loc1))
        #expect(multiBoundRegion.contains(location: loc2))
        #expect(multiBoundRegion.contains(location: locBetween))
    }

    @Test(arguments: [179.0, -179.0])
    func `A region crossing the date line includes riders on both sides`(centerLongitude: Double) throws {
        let region = try createTestRegion(bounds: [
            ["lat": 10, "lon": centerLongitude, "latSpan": 2, "lonSpan": 4]
        ])

        #expect(region.contains(location: CLLocation(latitude: 10, longitude: 179.5)))
        #expect(region.contains(location: CLLocation(latitude: 10, longitude: -179.5)))
        #expect(!region.contains(location: CLLocation(latitude: 10, longitude: 0)))
        #expect(!region.contains(location: CLLocation(latitude: 20, longitude: 179.5)))
        #expect(abs(region.centerCoordinate.longitude - centerLongitude) < 0.001)
        #expect(abs(region.serviceRect.width / MKMapRect.world.width * 360 - 4) < 0.001)
    }

    @Test func `Separate region bounds near the date line share one local viewport`() throws {
        let region = try createTestRegion(bounds: [
            ["lat": 10, "lon": 179, "latSpan": 2, "lonSpan": 1],
            ["lat": 10, "lon": -179, "latSpan": 2, "lonSpan": 1]
        ])

        #expect(region.contains(location: CLLocation(latitude: 10, longitude: 179)))
        #expect(region.contains(location: CLLocation(latitude: 10, longitude: -179)))
        #expect(!region.contains(location: CLLocation(latitude: 10, longitude: 0)))
        #expect(abs(region.serviceRect.width / MKMapRect.world.width * 360 - 3) < 0.001)
    }

    @Test func `distanceFrom calculates distance from region center`() throws {
        let centerLat = 47.6097
        let centerLon = -122.3331
        let region = try createTestRegion(bounds: [
            ["lat": centerLat, "lon": centerLon, "latSpan": 0.5, "lonSpan": 0.5]
        ])

        // Region.centerCoordinate is the midpoint of serviceRect in MKMapPoint
        // (Mercator) space, which maps back ~66 m north of the input latitude
        // for a 0.5° latitude span around 47.61°. Verify against region.centerCoordinate.
        let calculatedCenterLoc = CLLocation(
            latitude: region.centerCoordinate.latitude,
            longitude: region.centerCoordinate.longitude
        )
        let distanceAtCalculatedCenter = region.distanceFrom(location: calculatedCenterLoc)
        #expect(distanceAtCalculatedCenter < 1.0)

        // Tolerance around the raw bound coordinates accounts for the Mercator projection offset.
        let boundCenterLoc = CLLocation(latitude: centerLat, longitude: centerLon)
        let distanceAtBoundCenter = region.distanceFrom(location: boundCenterLoc)
        #expect(distanceAtBoundCenter < 100.0)

        let offsetLoc = CLLocation(latitude: 47.7, longitude: -122.3331)
        let distanceOffset = region.distanceFrom(location: offsetLoc)
        #expect(distanceOffset > 5000.0) // ~10 km away
    }

    @Test func `empty bounds produce null serviceRect and invalid center`() throws {
        let emptyRegion = try createTestRegion(bounds: [])
        let boundedRegion = try createTestRegion(bounds: [
            ["lat": 28.0587, "lon": -82.4139, "latSpan": 0.5, "lonSpan": 0.5]
        ])

        #expect(emptyRegion.serviceRect.isNull)
        #expect(MKMapRectEqualToRect(emptyRegion.serviceRect, .null))
        #expect(!CLLocationCoordinate2DIsValid(emptyRegion.centerCoordinate))

        let seattle = CLLocation(latitude: 47.6097, longitude: -122.3331)
        #expect(!emptyRegion.contains(location: seattle))
        #expect(emptyRegion.distanceFrom(location: seattle) == .greatestFiniteMagnitude)
        #expect(boundedRegion.distanceFrom(location: seattle) < emptyRegion.distanceFrom(location: seattle))
    }

    // MARK: - Region Identification & Equality

    @Test func `Region equality matches on identifier`() throws {
        let regionA = try createTestRegion(id: 42, baseURL: "https://example.com/api/")
        let regionAIdentical = try createTestRegion(id: 42, baseURL: "https://example.com/api/")
        let regionB = try createTestRegion(id: 99, baseURL: "https://example.com/api/")

        #expect(regionA == regionAIdentical)
        #expect(regionA != regionB)
        #expect(regionA.id == 42)
        #expect(regionB.id == 99)
    }

    // MARK: - Open311Server

    @Test func `Open311Server decodes, round-trips, and participates in equality`() throws {
        let json = """
        {
            "jurisdictionId": "city-seattle",
            "apiKey": "key_open311_123",
            "baseUrl": "https://seeclickfix.com/open311/v2"
        }
        """
        let server = try JSONDecoder().decode(Open311Server.self, from: Data(json.utf8))
        #expect(server.jurisdictionID == "city-seattle")
        #expect(server.apiKey == "key_open311_123")
        #expect(server.baseURL.absoluteString == "https://seeclickfix.com/open311/v2")

        let encoded = try JSONEncoder().encode(server)
        let roundTripped = try JSONDecoder().decode(Open311Server.self, from: encoded)
        #expect(server == roundTripped)

        let diffServer = try JSONDecoder().decode(Open311Server.self, from: Data("""
        {
            "jurisdictionId": "city-bellevue",
            "apiKey": "key_open311_123",
            "baseUrl": "https://seeclickfix.com/open311/v2"
        }
        """.utf8))
        #expect(server != diffServer)
    }

    @Test func `Open311Server decodes with nil optional jurisdictionId`() throws {
        let json = """
        {
            "apiKey": "key_simple",
            "baseUrl": "https://open311.example.com"
        }
        """
        let server = try JSONDecoder().decode(Open311Server.self, from: Data(json.utf8))
        #expect(server.jurisdictionID == nil)
        #expect(server.apiKey == "key_simple")
        #expect(server.baseURL.absoluteString == "https://open311.example.com")
    }

    @Test func `Equal Open311Server instances produce identical hashes and deduplicate in Set`() throws {
        let json = """
        {
            "jurisdictionId": "city-seattle",
            "apiKey": "key_open311_123",
            "baseUrl": "https://seeclickfix.com/open311/v2"
        }
        """
        let serverA = try JSONDecoder().decode(Open311Server.self, from: Data(json.utf8))
        let serverB = try JSONDecoder().decode(Open311Server.self, from: Data(json.utf8))

        #expect(serverA == serverB)
        #expect(serverA.hash == serverB.hash)
        #expect(Set([serverA, serverB]).count == 1)
    }

    @Test func `Equal Region instances with open311Servers share a hash and deduplicate in Set`() throws {
        let servers: [[String: Any]] = [[
            "jurisdictionId": "city-seattle",
            "apiKey": "key_open311_123",
            "baseUrl": "https://seeclickfix.com/open311/v2"
        ]]

        let regionA = try createTestRegion(id: 42, open311Servers: servers)
        let regionB = try createTestRegion(id: 42, open311Servers: servers)

        #expect(regionA == regionB)
        #expect(regionA.hash == regionB.hash)
        #expect(Set([regionA, regionB]).count == 1)
    }

    @Test func `Region decodes with null or omitted language and round-trips nil language`() throws {
        let omitted = try createTestRegion(language: nil, includeLanguageKey: false)
        #expect(omitted.language == nil)

        let explicitNull = try createTestRegion(language: nil, includeLanguageKey: true)
        #expect(explicitNull.language == nil)
        #expect(omitted == explicitNull)

        let encoded = try JSONEncoder().encode(omitted)
        let roundTripped = try JSONDecoder().decode(Region.self, from: encoded)
        #expect(roundTripped.language == nil)
        #expect(roundTripped == omitted)
    }

    @Test func `Region active flag decodes into isActive property`() throws {
        let active = try createTestRegion(id: 1, baseURL: "https://example.com/active")
        #expect(active.isActive == true)

        var inactiveDict: [String: Any] = [
            "regionName": "Inactive Region",
            "id": 2,
            "obaBaseUrl": "https://example.com/inactive",
            "siriBaseUrl": "",
            "bounds": [["lat": 47.6, "lon": -122.3, "latSpan": 0.5, "lonSpan": 0.5]],
            "language": "en_US",
            "contactEmail": "test@example.com",
            "supportsObaDiscoveryApis": true,
            "supportsObaRealtimeApis": true,
            "supportsSiriRealtimeApis": false,
            "supportsEmbeddedSocial": false,
            "supportsOtpBikeshare": false,
            "active": false,
            "experimental": false,
            "obaVersionInfo": "2.4.0|2|4|0"
        ]
        let inactive = try Fixtures.dictionaryToModel(type: Region.self, dictionary: inactiveDict)
        #expect(inactive.isActive == false)
    }

    // MARK: - RegionBound Spans

    /// `lonSpanMeters` must convert `lat` from degrees to radians before
    /// calling `cos`, and must multiply by the bound's own `lonSpan`. The old
    /// implementation did neither, returning meters per degree — and a
    /// negative value anywhere north of the equator.
    @Test func `RegionBound longitude span measures the bound`() {
        let equator = Region.RegionBound(lat: 0, lon: 0, latSpan: 0, lonSpan: 1)
        expectClose(equator.lonSpanMeters, 111_320, within: 1)

        // A degree of longitude is half as wide at 60° as at the equator.
        let sixtyNorth = Region.RegionBound(lat: 60, lon: 0, latSpan: 0, lonSpan: 1)
        expectClose(sixtyNorth.lonSpanMeters, 55_660, within: 1)

        let seattle = Region.RegionBound(lat: 47.6, lon: -122.3, latSpan: 0.5, lonSpan: 0.5)
        expectClose(seattle.lonSpanMeters, 37_532, within: 1)
        #expect(seattle.lonSpanMeters > 0)
    }

    @Test func `RegionBound longitude span scales with the longitude span`() {
        let halfDegree = Region.RegionBound(lat: 47.6, lon: -122.3, latSpan: 0.5, lonSpan: 0.5)
        let fullDegree = Region.RegionBound(lat: 47.6, lon: -122.3, latSpan: 0.5, lonSpan: 1.0)

        expectClose(fullDegree.lonSpanMeters, halfDegree.lonSpanMeters * 2, within: 0.001)
    }
}
