//
//  TripArrivalsModelOperationTests.swift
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

// swiftlint:disable force_cast function_body_length

@Suite(.serialized)
final class TripArrivalsModelOperationTests: OBATestCase {
    let stopID = "1_10914"
    lazy var apiPath = "https://www.example.com/api/where/arrival-and-departure-for-stop/\(stopID).json"

    @Test func `Loading success`() async throws {
        let dataLoader = (restService.dataLoader as! MockDataLoader)
        let data = Fixtures.loadData(file: "arrival-and-departure-for-stop-MTS_11589.json")
        dataLoader.mock(URLString: apiPath, with: data)

        let response = try await restService.getTripArrivalDepartureAtStop(stopID: stopID, tripID: "trip123", serviceDate: Date(timeIntervalSince1970: 1234567890), vehicleID: "vehicle_123", stopSequence: 1)
        let arrDep = response.entry

        #expect(arrDep.arrivalEnabled)
        #expect(arrDep.blockTripSequence == 6)
        #expect(arrDep.departureEnabled)
        expectClose(arrDep.distanceFromStop, -2089.5461)
        #expect(arrDep.frequency == nil)

        #expect(arrDep.lastUpdated == Date.fromComponents(year: 2018, month: 10, day: 24, hour: 03, minute: 13, second: 42))

        #expect(arrDep.numberOfStopsAway == -4)
        #expect(arrDep.predicted)

        #expect(arrDep.arrivalDepartureDate == Date.fromComponents(year: 2018, month: 10, day: 24, hour: 03, minute: 10, second: 00))

        #expect(try #require(arrDep.route).id == "MTS_10")
        #expect(try #require(arrDep.route).shortName == "10")

        #expect(arrDep.routeLongName == "Old Town - University/College")
        #expect(arrDep.routeShortName == "10")

        #expect(arrDep.arrivalDepartureDate == Date.fromComponents(year: 2018, month: 10, day: 24, hour: 03, minute: 10, second: 00))

        #expect(arrDep.serviceDate == Date.fromComponents(year: 2018, month: 10, day: 23, hour: 07, minute: 00, second: 00))

        #expect(arrDep.serviceAlerts.count == 1)

        let situation = try #require(arrDep.serviceAlerts.first)
        let situationSummary = try #require(situation.summary)
        let firstConsequence = try #require(situation.consequences.first)

        #expect(situationSummary.value == "Washington St. ramp from Pac Hwy Closed")
        #expect(firstConsequence.condition == "detour")
        #expect(firstConsequence.conditionDetails?.diversionPath != nil)

        #expect(arrDep.status == "default")

        #expect(try #require(arrDep.stop).id == "MTS_11589")
        #expect(try #require(arrDep.stop).name == "Pacific Hwy & Sports Arena Bl")

        #expect(arrDep.stopSequence == 1)

        #expect(arrDep.totalStopsInTrip == nil)

        #expect(arrDep.tripHeadsign == "University & College")

        #expect(try #require(arrDep.trip).id == "MTS_13405160")
        #expect(try #require(arrDep.trip).shortName == nil)

        #expect(arrDep.tripStatus != nil)
        let tripStatus = try #require(arrDep.tripStatus)
        #expect(try #require(tripStatus.activeTrip).id == "MTS_13405160")

        #expect(arrDep.vehicleID == "MTS_806")

    }
}
