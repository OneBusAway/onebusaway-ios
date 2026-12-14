//
//  URLSchemeRouterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct URLSchemeRouterTests {

    // MARK: - Initialization Tests

    @Test func `Default scheme initializes correctly`() {
        let router = URLSchemeRouter()

        #expect(router.scheme == "onebusaway")
    }

    @Test func `Custom scheme initializes correctly`() {
        let router = URLSchemeRouter(scheme: "custombus")

        #expect(router.scheme == "custombus")
    }

    @Test func `Scheme with special characters initializes correctly`() {
        let router = URLSchemeRouter(scheme: "my-app-scheme")

        #expect(router.scheme == "my-app-scheme")
    }

    // MARK: - encodeViewStop Tests

    @Test func `encodeViewStop with stopID and regionID creates correct URL`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewStop(stopID: "1_12345", regionID: 1)

        #expect(url.scheme == "onebusaway")
        #expect(url.host == "view-stop")
        let query = url.queryParameters
        #expect(query["stopID"] == "1_12345")
        #expect(query["regionID"] == "1")
    }

    @Test func `encodeViewStop with special characters in stopID percent-encodes`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewStop(stopID: "stop with spaces", regionID: 2)

        #expect(url.scheme == "onebusaway")
        #expect(url.host == "view-stop")
        let query = url.queryParameters
        #expect(query["stopID"] == "stop with spaces")
        #expect(query["regionID"] == "2")
    }

    @Test func `encodeViewStop with zero regionID works`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewStop(stopID: "1_1", regionID: 0)

        let query = url.queryParameters
        #expect(query["regionID"] == "0")
    }

    @Test func `encodeViewStop with negative regionID works`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewStop(stopID: "1_1", regionID: -1)

        let query = url.queryParameters
        #expect(query["regionID"] == "-1")
    }

    // MARK: - encodeViewRentals Tests

    @Test func `encodeViewRentals with valid coordinates creates correct URL`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewRentals(coordinate: (lat: 47.6062, lon: -122.3321))

        #expect(url.scheme == "onebusaway")
        #expect(url.host == "rentals")
        let query = url.queryParameters
        #expect(query["lat"] == "47.6062")
        #expect(query["lon"] == "-122.3321")
    }

    @Test func `encodeViewRentals with zero coordinates works`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewRentals(coordinate: (lat: 0, lon: 0))

        let query = url.queryParameters
        #expect(query["lat"] == "0")
        #expect(query["lon"] == "0")
    }

    @Test func `encodeViewRentals with negative coordinates works`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewRentals(coordinate: (lat: -33.8688, lon: 151.2093))

        let query = url.queryParameters
        #expect(query["lat"] == "-33.8688")
        #expect(query["lon"] == "151.2093")
    }

    @Test func `encodeViewRentals with high precision coordinates preserves precision`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewRentals(coordinate: (lat: 47.60620000000001, lon: -122.33209999999999))

        let query = url.queryParameters
        #expect(query["lat"] == "47.60620000000001")
        #expect(query["lon"] == "-122.33209999999999")
    }

    // MARK: - encodeAddCustomRegion Tests

    @Test func `encodeAddCustomRegion with required parameters creates correct URL`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let obaURL = "https://api.pugetsound.onebusaway.org"
        let encodedOBAURL = obaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!

        let url = router.encodeAddCustomRegion(
            name: "Test Region",
            obaURL: obaURL
        )

        #expect(url.scheme == "onebusaway")
        #expect(url.host == "add-region")
        let query = url.queryParameters
        #expect(query["name"] == "Test Region")
        #expect(query["oba-url"] == encodedOBAURL)
    }

    @Test func `encodeAddCustomRegion with all parameters creates correct URL`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let obaURL = "https://api.example.org"
        let otpURL = "https://otp.example.org"
        let otpGraphQLURL = "https://otp.example.org/otp/gtfs/v1"
        let sidecarURL = "https://sidecar.example.org"
        let umamiURL = "https://analytics.example.org"
        let encodedOBAURL = obaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let encodedOTPURL = otpURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let encodedGraphQLURL = otpGraphQLURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let encodedSidecarURL = sidecarURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let encodedUmamiURL = umamiURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!

        let url = router.encodeAddCustomRegion(
            name: "Full Region",
            obaURL: obaURL,
            regionID: "custom-123",
            otpURL: otpURL,
            otpGraphQLURL: otpGraphQLURL,
            otpGraphQLBikeshare: true,
            sidecarURL: sidecarURL,
            umamiURL: umamiURL,
            umamiID: "umami-site-id"
        )

        #expect(url.scheme == "onebusaway")
        #expect(url.host == "add-region")
        let query = url.queryParameters
        #expect(query["name"] == "Full Region")
        #expect(query["oba-url"] == encodedOBAURL)
        #expect(query["region-id"] == "custom-123")
        #expect(query["otp-url"] == encodedOTPURL)
        #expect(query["otp-graphql-url"] == encodedGraphQLURL)
        #expect(query["otp-graphql-bikeshare"] == "true")
        #expect(query["sidecar-url"] == encodedSidecarURL)
        #expect(query["umami-url"] == encodedUmamiURL)
        #expect(query["umami-id"] == "umami-site-id")
    }

    @Test func `encodeAddCustomRegion with bikeshare false omits parameter`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let obaURL = "https://api.example.org"

        let url = router.encodeAddCustomRegion(
            name: "No Bike",
            obaURL: obaURL,
            otpGraphQLURL: "https://otp.example.org/gtfs",
            otpGraphQLBikeshare: false
        )

        let query = url.queryParameters
        #expect(query["otp-graphql-bikeshare"] == nil)
    }

    @Test func `encodeAddCustomRegion with special characters in name percent-encodes`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let obaURL = "https://api.example.org"
        let name = "Region with spaces & symbols!"

        let url = router.encodeAddCustomRegion(name: name, obaURL: obaURL)

        let query = url.queryParameters
        #expect(query["name"] == name)
    }

    // MARK: - decodeViewStop Tests

    @Test func `decodeViewStop extracts stopID and regionID`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://view-stop?stopID=1_12345&regionID=1")!

        let result = router.decodeViewStop(url)

        #expect(result != nil)
        #expect(result?.stopID == "1_12345")
        #expect(result?.regionID == 1)
    }

    @Test func `decodeViewStop with missing stopID returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://view-stop?regionID=1")!

        let result = router.decodeViewStop(url)

        #expect(result == nil)
    }

    @Test func `decodeViewStop with missing regionID returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://view-stop?stopID=1_12345")!

        let result = router.decodeViewStop(url)

        #expect(result == nil)
    }

    @Test func `decodeViewStop with invalid regionID returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://view-stop?stopID=1_12345&regionID=abc")!

        let result = router.decodeViewStop(url)

        #expect(result == nil)
    }

    @Test func `decodeViewStop with wrong scheme returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "otherapp://view-stop?stopID=1_12345&regionID=1")!

        let result = router.decodeViewStop(url)

        #expect(result == nil)
    }

    @Test func `decodeViewStop with wrong host returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://other-host?stopID=1_12345&regionID=1")!

        let result = router.decodeViewStop(url)

        #expect(result == nil)
    }

    // MARK: - decodeViewRentals Tests

    @Test func `decodeViewRentals extracts lat and lon`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://rentals?lat=47.6062&lon=-122.3321")!

        let result = router.decodeViewRentals(url)

        #expect(result != nil)
        #expect(result?.lat == 47.6062)
        #expect(result?.lon == -122.3321)
    }

    @Test func `decodeViewRentals with missing lat returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://rentals?lon=-122.3321")!

        let result = router.decodeViewRentals(url)

        #expect(result == nil)
    }

    @Test func `decodeViewRentals with missing lon returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://rentals?lat=47.6062")!

        let result = router.decodeViewRentals(url)

        #expect(result == nil)
    }

    @Test func `decodeViewRentals with invalid lat returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://rentals?lat=invalid&lon=-122.3321")!

        let result = router.decodeViewRentals(url)

        #expect(result == nil)
    }

    @Test func `decodeViewRentals with out of range lat returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://rentals?lat=91&lon=-122.3321")!

        let result = router.decodeViewRentals(url)

        #expect(result == nil)
    }

    @Test func `decodeViewRentals with out of range lon returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://rentals?lat=47.6062&lon=181")!

        let result = router.decodeViewRentals(url)

        #expect(result == nil)
    }

    // MARK: - decodeAddCustomRegion Tests

    @Test func `decodeAddCustomRegion extracts all parameters`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let obaURL = "https://api.example.org".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let url = URL(string: "onebusaway://add-region?name=Test&oba-url=\(obaURL)&region-id=custom-1&otp-url=https%3A%2F%2Fotp.example.org&otp-graphql-url=https%3A%2F%2Fotp.example.org%2Fgtfs&otp-graphql-bikeshare=true&sidecar-url=https%3A%2F%2Fsidecar.example.org&umami-url=https%3A%2F%2Fanalytics.example.org&umami-id=site123")!

        let result = router.decodeAddCustomRegion(url)

        #expect(result != nil)
        #expect(result?.name == "Test")
        #expect(result?.obaURL == "https://api.example.org")
        #expect(result?.regionID == "custom-1")
        #expect(result?.otpURL == "https://otp.example.org")
        #expect(result?.otpGraphQLURL == "https://otp.example.org/gtfs")
        #expect(result?.otpGraphQLBikeshare == true)
        #expect(result?.sidecarURL == "https://sidecar.example.org")
        #expect(result?.umamiURL == "https://analytics.example.org")
        #expect(result?.umamiID == "site123")
    }

    @Test func `decodeAddCustomRegion with missing required oba-url returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://add-region?name=Test")!

        let result = router.decodeAddCustomRegion(url)

        #expect(result == nil)
    }

    @Test func `decodeAddCustomRegion with missing required name returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let obaURL = "https://api.example.org".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let url = URL(string: "onebusaway://add-region?oba-url=\(obaURL)")!

        let result = router.decodeAddCustomRegion(url)

        #expect(result == nil)
    }

    @Test func `decodeAddCustomRegion with invalid oba-url returns nil`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://add-region?name=Test&oba-url=not-a-url")!

        let result = router.decodeAddCustomRegion(url)

        #expect(result == nil)
    }

    @Test func `decodeAddCustomRegion with bikeshare false parses correctly`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let obaURL = "https://api.example.org".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let url = URL(string: "onebusaway://add-region?name=Test&oba-url=\(obaURL)&otp-graphql-bikeshare=false")!

        let result = router.decodeAddCustomRegion(url)

        #expect(result != nil)
        #expect(result?.otpGraphQLBikeshare == false)
    }

    @Test func `decodeAddCustomRegion with bikeshare missing defaults to false`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let obaURL = "https://api.example.org".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!
        let url = URL(string: "onebusaway://add-region?name=Test&oba-url=\(obaURL)")!

        let result = router.decodeAddCustomRegion(url)

        #expect(result != nil)
        #expect(result?.otpGraphQLBikeshare == false)
    }

    // MARK: - Round-trip Tests

    @Test func `encodeViewStop then decodeViewStop preserves values`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let originalStopID = "1_12345"
        let originalRegionID = 42

        let url = router.encodeViewStop(stopID: originalStopID, regionID: originalRegionID)
        let decoded = router.decodeViewStop(url)

        #expect(decoded?.stopID == originalStopID)
        #expect(decoded?.regionID == originalRegionID)
    }

    @Test func `encodeViewRentals then decodeViewRentals preserves values`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let originalLat = 47.6062
        let originalLon = -122.3321

        let url = router.encodeViewRentals(coordinate: (lat: originalLat, lon: originalLon))
        let decoded = router.decodeViewRentals(url)

        #expect(decoded?.lat == originalLat)
        #expect(decoded?.lon == originalLon)
    }

    @Test func `encodeAddCustomRegion then decodeAddCustomRegion preserves values`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let name = "Test Region"
        let obaURL = "https://api.example.org"
        let regionID = "custom-123"
        let otpURL = "https://otp.example.org"
        let otpGraphQLURL = "https://otp.example.org/otp/gtfs/v1"
        let sidecarURL = "https://sidecar.example.org"
        let umamiURL = "https://analytics.example.org"
        let umamiID = "umami-site-id"

        let url = router.encodeAddCustomRegion(
            name: name,
            obaURL: obaURL,
            regionID: regionID,
            otpURL: otpURL,
            otpGraphQLURL: otpGraphQLURL,
            otpGraphQLBikeshare: true,
            sidecarURL: sidecarURL,
            umamiURL: umamiURL,
            umamiID: umamiID
        )
        let decoded = router.decodeAddCustomRegion(url)

        #expect(decoded?.name == name)
        #expect(decoded?.obaURL == obaURL)
        #expect(decoded?.regionID == regionID)
        #expect(decoded?.otpURL == otpURL)
        #expect(decoded?.otpGraphQLURL == otpGraphQLURL)
        #expect(decoded?.otpGraphQLBikeshare == true)
        #expect(decoded?.sidecarURL == sidecarURL)
        #expect(decoded?.umamiURL == umamiURL)
        #expect(decoded?.umamiID == umamiID)
    }

    // MARK: - Edge Cases

    @Test func `Custom scheme works for all encode/decode operations`() {
        let customScheme = "mytransitapp"
        let router = URLSchemeRouter(scheme: customScheme)

        // Test view stop
        let stopURL = router.encodeViewStop(stopID: "1_1", regionID: 1)
        #expect(stopURL.scheme == customScheme)
        let stopDecoded = router.decodeViewStop(stopURL)
        #expect(stopDecoded?.stopID == "1_1")

        // Test rentals
        let rentalsURL = router.encodeViewRentals(coordinate: (lat: 1.0, lon: 2.0))
        #expect(rentalsURL.scheme == customScheme)
        let rentalsDecoded = router.decodeViewRentals(rentalsURL)
        #expect(rentalsDecoded?.lat == 1.0)

        // Test add region
        let obaURL = "https://api.example.org"
        let addRegionURL = router.encodeAddCustomRegion(name: "Test", obaURL: obaURL)
        #expect(addRegionURL.scheme == customScheme)
        let addRegionDecoded = router.decodeAddCustomRegion(addRegionURL)
        #expect(addRegionDecoded?.name == "Test")
    }

    @Test func `Empty stopID in encodeViewStop creates valid URL`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = router.encodeViewStop(stopID: "", regionID: 1)

        let query = url.queryParameters
        #expect(query["stopID"] == "")
        #expect(query["regionID"] == "1")
    }

    @Test func `Very long obaURL in add region encodes correctly`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let longURL = "https://very-long-subdomain.example.com/api/v1/very/long/path/with/many/segments/and/query?param1=value1&param2=value2"

        let url = router.encodeAddCustomRegion(name: "Test", obaURL: longURL)

        let query = url.queryParameters
        let decodedOBAURL = query["oba-url"]?.removingPercentEncoding
        #expect(decodedOBAURL == longURL)
    }

    @Test func `decodeViewStop with extra query parameters still works`() {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = URL(string: "onebusaway://view-stop?stopID=1_12345&regionID=1&extra=ignored&another=param")!

        let result = router.decodeViewStop(url)

        #expect(result?.stopID == "1_12345")
        #expect(result?.regionID == 1)
    }
}

// MARK: - URL Query Parameters Extension

extension URL {
    var queryParameters: [String: String] {
        guard let components = URLComponents(url: self, resolvingAgainstBaseURL: false),
              let queryItems = components.queryItems else {
            return [:]
        }
        var params: [String: String] = [:]
        for item in queryItems {
            params[item.name] = item.value
        }
        return params
    }
}