//
//  RESTAPIServiceGetTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class RESTAPIServiceGetTests: OBATestCase {

    private var dataLoader: MockDataLoader!

    override init() async throws {
        try await super.init()
        dataLoader = try #require(restService.dataLoader as? MockDataLoader)
    }

    // MARK: - Current Time

    @Test func `getCurrentTime decodes server time`() async throws {
        let fixtureData = Fixtures.loadData(file: "current_time.json")
        dataLoader.mock(data: fixtureData) { request in
            request.url?.path.contains("/api/where/current-time.json") == true
        }

        let response = try await restService.getCurrentTime()
        #expect(response.code == 200)
        #expect((response.currentTime ?? 0) > 0)
    }

    @Test func `getCurrentTime propagates HTTP 500 as requestFailure`() async throws {
        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/current-time.json") == true
        }

        do {
            _ = try await restService.getCurrentTime()
            Issue.record("Expected APIError.requestFailure")
        } catch APIError.requestFailure(let response) {
            #expect(response.statusCode == 500)
        }
    }

    // MARK: - Trip

    @Test func `getTrip decodes trip details and propagates 404 as requestNotFound`() async throws {
        let tripID = "1_18196913"
        let fixtureData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        dataLoader.mock(data: fixtureData) { request in
            request.url?.path.contains("/api/where/trip-details/\(tripID).json") == true
        }

        let response = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)
        #expect(response.code == 200)
        #expect(response.entry.tripID == tripID)

        dataLoader.mock(data: Data(), statusCode: 404) { request in
            request.url?.path.contains("/api/where/trip-details/missing.json") == true
        }

        do {
            _ = try await restService.getTrip(tripID: "missing", vehicleID: nil, serviceDate: nil)
            Issue.record("Expected APIError.requestNotFound")
        } catch APIError.requestNotFound(let response) {
            #expect(response.statusCode == 404)
        }
    }
}
