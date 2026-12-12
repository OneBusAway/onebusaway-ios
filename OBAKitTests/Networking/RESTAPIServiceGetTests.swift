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
        let fixtureData = Fixtures.loadData(file: "current-time.json")
        dataLoader.mock(data: fixtureData) { request in
            request.url?.path.contains("/api/where/current-time.json") == true
        }

        let response = try await restService.getCurrentTime()
        #expect(response.code == 200)
        #expect(response.currentTime.timeIntervalSince1970 > 0)
    }

    @Test func `getCurrentTime propagates HTTP error status`() async throws {
        dataLoader.mock(URLData(data: Data(), response: HTTPURLResponse(
            url: URL(string: "https://example.com/api/where/current-time.json")!,
            statusCode: 500,
            httpVersion: nil,
            headerFields: nil
        )!)) { request in
            request.url?.path.contains("/api/where/current-time.json") == true
        }

        await #expect(throws: (any Error).self) {
            _ = try await restService.getCurrentTime()
        }
    }

    // MARK: - Stops & Arrivals

    @Test func `getStop decodes stop entry and propagates 404`() async throws {
        let stopID = "1_75403"
        let fixtureData = Fixtures.loadData(file: "stop-1_75403.json")
        dataLoader.mock(data: fixtureData) { request in
            request.url?.path.contains("/api/where/stop/\(stopID).json") == true
        }

        let response = try await restService.getStop(id: stopID)
        #expect(response.code == 200)
        #expect(response.entry.id == stopID)

        dataLoader.removeAllStubs()
        dataLoader.mock(URLData(data: Data(), response: HTTPURLResponse(
            url: URL(string: "https://example.com/api/where/stop/missing.json")!,
            statusCode: 404,
            httpVersion: nil,
            headerFields: nil
        )!)) { request in
            request.url?.path.contains("/api/where/stop/missing.json") == true
        }

        await #expect(throws: (any Error).self) {
            _ = try await restService.getStop(id: "missing")
        }
    }

    @Test func `getArrivalsAndDeparturesForStop sends window parameters and decodes departures`() async throws {
        let stopID = "1_10914"
        let fixtureData = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        dataLoader.mock(data: fixtureData) { request in
            guard let url = request.url else { return false }
            return url.path.contains("/api/where/arrivals-and-departures-for-stop/\(stopID).json") &&
                url.containsQueryParams([
                    "minutesBefore": "5",
                    "minutesAfter": "35"
                ])
        }

        let response = try await restService.getArrivalsAndDeparturesForStop(
            id: stopID,
            minutesBefore: 5,
            minutesAfter: 35
        )
        #expect(response.code == 200)
        #expect(!response.entry.arrivalsAndDepartures.isEmpty)
    }

    // MARK: - Trip Details & Schedule

    @Test func `getTripDetails decodes trip details`() async throws {
        let tripID = "1_18196913"
        let fixtureData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        dataLoader.mock(data: fixtureData) { request in
            request.url?.path.contains("/api/where/trip-details/\(tripID).json") == true
        }

        let response = try await restService.getTripDetails(tripID: tripID)
        #expect(response.code == 200)
        #expect(response.entry.tripID == tripID)
    }

    @Test func `getScheduleForStop decodes stop schedule`() async throws {
        let stopID = "1_75403"
        let fixtureData = Fixtures.loadData(file: "schedule-for-stop-1_75403.json")
        dataLoader.mock(data: fixtureData) { request in
            request.url?.path.contains("/api/where/schedule-for-stop/\(stopID).json") == true
        }

        let response = try await restService.getScheduleForStop(stopID: stopID, date: Date())
        #expect(response.code == 200)
        #expect(response.entry.stopID == stopID)
    }

    // MARK: - Agencies

    @Test func `getAgenciesWithCoverage decodes agency list`() async throws {
        let fixtureData = Fixtures.loadData(file: "agencies_with_coverage.json")
        dataLoader.mock(data: fixtureData) { request in
            request.url?.path.contains("/api/where/agencies-with-coverage.json") == true
        }

        let response = try await restService.getAgenciesWithCoverage()
        #expect(response.code == 200)
        #expect(!response.list.isEmpty)
    }
}
