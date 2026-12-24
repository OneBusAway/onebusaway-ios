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
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class UniversalLinkTripRoutingTests: OBATestCase {

    @Test func `URLSchemeRouter round-trips view-trip deep links and normalizes empty optional values`() throws {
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

        guard case .viewTrip(let decodedFromURLType)? = router.decodeURLType(from: encoded) else {
            Issue.record("Expected decodeURLType to return .viewTrip for \(encoded)")
            return
        }
        #expect(decodedFromURLType == trip)

        let decodedCustom = try #require(router.decodeIncomingTripURL(from: encoded))
        #expect(decodedCustom == trip)

        // Empty optional query values decode to nil to match the encoder.
        let emptyOptionalsURL = try #require(
            URL(string: "onebusaway://view-trip?stop_id=1_75403&region_id=1&trip_id=trip_44&service_date=1700000000&stop_sequence=12&vehicle_id=&destination_stop_id=")
        )
        let decodedEmpty = try #require(router.decodeIncomingTripURL(from: emptyOptionalsURL))
        #expect(decodedEmpty.vehicleID == nil)
        #expect(decodedEmpty.destinationStopID == nil)

        // Malformed URLs and non-matching schemes safely return nil.
        if router.decodeURLType(from: URL(string: "onebusaway://view-trip?stop_id=1_75403")!) != nil {
            Issue.record("Expected malformed view-trip URL to decode to nil")
        }
        #expect(router.decodeIncomingTripURL(from: URL(string: "https://onebusaway.co/regions/1/stops/1_75403/trips?trip_id=trip_44&service_date=1700000000&stop_sequence=12")!) == nil)
        #expect(router.decodeIncomingTripURL(from: URL(string: "ftp://onebusaway.co/regions/1/stops/1_75403/trips")!) == nil)
    }

    @Test func `Custom view-trip URL routes through Application open URL to queueOrOpenTrip`() throws {
        let scheme = try #require(Bundle.main.extensionURLScheme)
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        application.regionsService.currentRegion = Fixtures.pugetSoundRegion

        let router = URLSchemeRouter(scheme: scheme)
        let trip = TripURLData(
            stopID: "1_75403",
            regionID: Fixtures.pugetSoundRegion.regionIdentifier,
            tripID: "trip_44",
            serviceDate: Date(timeIntervalSince1970: 1_700_000_000),
            stopSequence: 12,
            vehicleID: "veh_901",
            destinationStopID: "1_75499"
        )
        let url = router.encodeViewTrip(trip)

        let handled = application.application(UIApplication.shared, open: url, options: [:])
        #expect(handled == true)

        let pending = try #require(application.pendingTripDeepLink)
        #expect(pending.regionID == trip.regionID)
        #expect(pending.stopID == trip.stopID)
        #expect(pending.tripID == trip.tripID)
        #expect(pending.serviceDate == trip.serviceDate)
        #expect(pending.stopSequence == trip.stopSequence)
        #expect(pending.vehicleID == trip.vehicleID)
        #expect(pending.destinationStopID == trip.destinationStopID)
    }

    @Test func `Universal https trip link continues to route through AppLinksRouter`() throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let appLinksRouter = try #require(AppLinksRouter(application: application))

        var received: ArrivalDepartureDeepLink?
        appLinksRouter.showArrivalDepartureDeepLink = { received = $0 }

        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = try #require(
            URL(string: "https://onebusaway.co/regions/1/stops/1_75403/trips?trip_id=trip_44&service_date=1700000000&stop_sequence=12&destination_stop_id=1_75499")
        )
        #expect(appLinksRouter.route(userActivity: activity) == true)
        #expect(received?.tripID == "trip_44")
        #expect(received?.destinationStopID == "1_75499")
    }

    @Test(arguments: [
        "1e300",
        "-1e300",
        "nan",
        "inf",
        "946684799",   // 1999-12-31T23:59:59Z (pre-2000)
        "4102444801"   // 2100-01-01T00:00:01Z (post-2100)
    ])
    func `view-trip rejects out-of-range or non-finite service_date values`(serviceDate: String) throws {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = try #require(
            URL(string: "onebusaway://view-trip?stop_id=1_75403&region_id=1&trip_id=trip_44&service_date=\(serviceDate)&stop_sequence=12")
        )
        #expect(router.decodeIncomingTripURL(from: url) == nil)
        #expect(router.decodeURLType(from: url) == nil)
    }

    @Test(arguments: [
        "946684800",   // 2000-01-01T00:00:00Z
        "4102444800"   // 2100-01-01T00:00:00Z
    ])
    func `view-trip accepts service_date values at sane range boundaries`(serviceDate: String) throws {
        let router = URLSchemeRouter(scheme: "onebusaway")
        let url = try #require(
            URL(string: "onebusaway://view-trip?stop_id=1_75403&region_id=1&trip_id=trip_44&service_date=\(serviceDate)&stop_sequence=12")
        )
        let decoded = try #require(router.decodeIncomingTripURL(from: url))
        #expect(decoded.serviceDate == Date(timeIntervalSince1970: TimeInterval(serviceDate)!))
    }
}
