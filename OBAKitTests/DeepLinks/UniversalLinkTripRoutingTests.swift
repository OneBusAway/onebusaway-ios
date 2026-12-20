//
//  UniversalLinkTripRoutingTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
struct UniversalLinkTripRoutingTests {

    @Test func `URLSchemeRouter round-trips view-trip deep links and decodes universal trip links`() throws {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let trip = TripURLData(
            stopID: "1_75403",
            regionID: 1,
            tripID: "trip_44",
            serviceDate: Date(timeIntervalSince1970: 1_700_000_000),
            stopSequence: 12,
            vehicleID: "veh_901",
            destinationStopID: "1_75499"
        )

        let encoded = router.encodeViewTrip(trip)
        #expect(encoded.scheme == "onebusaway")
        #expect(encoded.host == "view-trip")

        let decodedCustom = try #require(router.decodeIncomingTripURL(from: encoded))
        #expect(decodedCustom == trip)

        let universalURL = try #require(
            URL(string: "https://onebusaway.co/regions/1/stops/1_75403/trips?trip_id=trip_44&service_date=1700000000&stop_sequence=12&destination_stop_id=1_75499")
        )
        let decodedUniversal = try #require(router.decodeIncomingTripURL(from: universalURL))
        #expect(decodedUniversal.stopID == "1_75403")
        #expect(decodedUniversal.regionID == 1)
        #expect(decodedUniversal.tripID == "trip_44")
        #expect(decodedUniversal.stopSequence == 12)
        #expect(decodedUniversal.destinationStopID == "1_75499")

        // Malformed URLs safely return nil.
        #expect(router.decodeIncomingTripURL(from: URL(string: "onebusaway://view-trip?stop_id=1_75403")!) == nil)
        #expect(router.decodeIncomingTripURL(from: URL(string: "ftp://onebusaway.co/regions/1/stops/1_75403/trips")!) == nil)
        #expect(AppLinksRouter.tripDestination(from: universalURL)?.tripID == "trip_44")
    }
}
