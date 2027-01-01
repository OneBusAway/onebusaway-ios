//
//  RESTAPIServiceExtendedOperationsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Extended test coverage for `RESTAPIService` service queries:
/// circular region stop discovery, bounding coordinate queries, route queries,
/// stop schedules, and error status handling.
@Suite(.serialized)
final class RESTAPIServiceExtendedOperationsTests: OBATestCase {

    private var dataLoader: MockDataLoader!

    override init() async throws {
        try await super.init()
        dataLoader = try #require(restService.dataLoader as? MockDataLoader)
    }

    // MARK: - getStops with Circular Region and Query

    @Test func `getStops with circularRegion and query crafts correct URL and decodes stops`() async throws {
        let center = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let circularRegion = CLCircularRegion(center: center, radius: 500, identifier: "test_circle")
        let query = "Downtown"

        let fixtureData = Fixtures.loadData(file: "stops_for_location_seattle.json")

        dataLoader.mock(data: fixtureData) { request in
            guard let url = request.url else { return false }
            return url.path.contains("/api/where/stops-for-location.json") &&
                url.containsQueryParams([
                    "lat": "47.6062",
                    "lon": "-122.3321",
                    "radius": "500",
                    "query": "Downtown"
                ])
        }

        let response = try await restService.getStops(circularRegion: circularRegion, query: query)
        #expect(!response.list.isEmpty)
        #expect(response.list.first?.name != nil)
    }

    // MARK: - getStops with Coordinate

    @Test func `getStops with single coordinate crafts correct location URL`() async throws {
        let coordinate = CLLocationCoordinate2D(latitude: 47.6097, longitude: -122.3331)
        let fixtureData = Fixtures.loadData(file: "stops_for_location_seattle.json")

        dataLoader.mock(data: fixtureData) { request in
            guard let url = request.url else { return false }
            return url.path.contains("/api/where/stops-for-location.json") &&
                url.containsQueryParams([
                    "lat": "47.6097",
                    "lon": "-122.3331"
                ])
        }

        let response = try await restService.getStops(coordinate: coordinate)
        #expect(!response.list.isEmpty)
    }

    // MARK: - getRoute with Circular Region

    @Test func `getRoute with query and circular region crafts routes-for-location request`() async throws {
        let center = CLLocationCoordinate2D(latitude: 47.6097, longitude: -122.3331)
        let circularRegion = CLCircularRegion(center: center, radius: 1000, identifier: "routes_circle")
        let query = "Downtown"

        let fixtureData = Fixtures.loadData(file: "routes_for_location_downtown_seattle1.json")

        dataLoader.mock(data: fixtureData) { request in
            guard let url = request.url else { return false }
            return url.path.contains("/api/where/routes-for-location.json") &&
                url.containsQueryParams([
                    "lat": "47.6097",
                    "lon": "-122.3331",
                    "radius": "40000.0",
                    "query": "Downtown"
                ])
        }

        let response = try await restService.getRoute(query: query, region: circularRegion)
        #expect(!response.list.isEmpty)
    }

    // MARK: - getRoutesForAgency

    @Test func `getRoutesForAgency requests the agency's routes and decodes every one, with its agency`() async throws {
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_agency_40.json")) { request in
            request.url?.path.hasSuffix("/api/where/routes-for-agency/40.json") ?? false
        }

        let response = try await restService.getRoutesForAgency(agencyID: "40")

        #expect(response.list.map(\.id) == [
            "40_532", "40_560", "40_SNDR_EV", "40_TLINE", "40_SNDR_TL",
            "40_2-SHUTTLE", "40_100236", "40_100479", "40_2LINE", "40_1-SHUTTLE"
        ])
        #expect(Set(response.list.map { $0.agency?.name }) == ["Sound Transit"])
    }

    /// A region sync runs on its own. Opening an agency's routes is the rider's choice.
    @Test func `Only a region sync's route requests refuse Low Data Mode`() async throws {
        let allowed = SendableBox<Bool?>(nil)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_agency_40.json")) { request in
            guard request.url?.path.hasSuffix("/api/where/routes-for-agency/40.json") ?? false else { return false }
            allowed.value = request.allowsConstrainedNetworkAccess
            return true
        }

        let synced = try await restService.getRoutesForAgency(id: "40")
        #expect(synced.count == 10)
        #expect(allowed.value == false)

        _ = try await restService.getRoutesForAgency(agencyID: "40")
        #expect(allowed.value == true)
    }

    // MARK: - getScheduleForStop with Date

    @Test func `getScheduleForStop includes formatted date in request query`() async throws {
        let stopID = "1_75403"
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        let fixtureData = Fixtures.loadData(file: "schedule-for-stop_1_75403.json")

        dataLoader.mock(data: fixtureData) { request in
            guard let url = request.url else { return false }
            return url.path.contains("/api/where/schedule-for-stop/\(stopID).json") &&
                url.containsQueryParams(["date": "2020-09-13"])
        }

        let response = try await restService.getScheduleForStop(stopID: stopID, date: date)
        #expect(response.entry.stopID == stopID)
    }

    // MARK: - getScheduleForRoute with Date

    @Test func `getScheduleForRoute includes formatted date in request query`() async throws {
        let routeID = "1_100223"
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        let fixtureData = Fixtures.loadData(file: "schedule-for-route_1_100223.json")

        dataLoader.mock(data: fixtureData) { request in
            guard let url = request.url else { return false }
            return url.path.contains("/api/where/schedule-for-route/\(routeID).json") &&
                url.containsQueryParams(["date": "2020-09-13"])
        }

        let response = try await restService.getScheduleForRoute(routeID: routeID, date: date)
        #expect(response.entry.routeID == routeID)
    }

    @Test func `getScheduleForStop and getScheduleForRoute format date in explicit timeZone`() async throws {
        let stopID = "1_75403"
        let routeID = "1_100223"
        // 2020-09-13 04:00:00 UTC → 2020-09-12 21:00:00 PDT in America/Los_Angeles.
        let date = Date(timeIntervalSince1970: 1_599_969_600)
        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))

        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-stop_1_75403.json")) { request in
            guard let url = request.url else { return false }
            return url.path.contains("/api/where/schedule-for-stop/\(stopID).json") &&
                url.containsQueryParams(["date": "2020-09-12"])
        }
        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-route_1_100223.json")) { request in
            guard let url = request.url else { return false }
            return url.path.contains("/api/where/schedule-for-route/\(routeID).json") &&
                url.containsQueryParams(["date": "2020-09-12"])
        }

        let stopResponse = try await restService.getScheduleForStop(stopID: stopID, date: date, timeZone: losAngeles)
        let routeResponse = try await restService.getScheduleForRoute(routeID: routeID, date: date, timeZone: losAngeles)
        #expect(stopResponse.entry.stopID == stopID)
        #expect(routeResponse.entry.routeID == routeID)
    }

    @Test(arguments: [String?.none, "true", " TRUE ", "false", "unknown"])
    func `Schedule responses retain explicit expiry headers`(header: String?) async throws {
        let stopID = "1_75403"
        let routeID = "1_100223"
        let headers = header.map { ["x-data-expired": $0] } ?? [:]
        let isExpired = header == "true" || header == " TRUE "
        let stopURL = restService.urlBuilder.getScheduleForStop(id: stopID, date: nil)
        let routeURL = restService.urlBuilder.getScheduleForRoute(id: routeID, date: nil)
        let stopFixture = Fixtures.loadData(file: "schedule-for-stop_1_75403.json")
        dataLoader.mock(url: stopURL, with: stopFixture, headers: headers)
        dataLoader.mock(url: routeURL, with: Fixtures.loadData(file: "schedule-for-route_1_100223.json"), headers: headers)

        let stop = try await restService.getScheduleForStop(stopID: stopID)
        let route = try await restService.getScheduleForRoute(routeID: routeID)
        let (keptStop, body) = try await restService.getScheduleForStopKeepingBody(stopID: stopID)
        #expect(stop.isStaticDataExpired == isExpired)
        #expect(route.isStaticDataExpired == isExpired)
        #expect(keptStop.withServerClock(nil).isStaticDataExpired == isExpired)
        #expect(body == stopFixture)
    }

    // MARK: - HTTP Error Handling

    @Test func `RESTAPIService throws APIError on HTTP 404 response`() async throws {
        let nonExistentStopID = "999_nonexistent"
        let notFoundURL = restService.urlBuilder.getStop(stopID: nonExistentStopID)

        dataLoader.mock(
            data: Data("{\"code\": 404, \"text\": \"Not Found\"}".utf8),
            statusCode: 404
        ) { request in
            request.url?.path == notFoundURL.path
        }

        do {
            _ = try await restService.getStop(id: nonExistentStopID)
            Issue.record("Expected APIError.requestNotFound")
        } catch APIError.requestNotFound(let response) {
            #expect(response.statusCode == 404)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func `RESTAPIService throws APIError on HTTP 500 server error response`() async throws {
        let stopID = "1_10020"
        let serverErrorURL = restService.urlBuilder.getArrivalsAndDeparturesForStop(id: stopID, minutesBefore: 5, minutesAfter: 35)

        dataLoader.mock(
            data: Data("{\"code\": 500, \"text\": \"Internal Server Error\"}".utf8),
            statusCode: 500
        ) { request in
            request.url?.path == serverErrorURL.path
        }

        do {
            _ = try await restService.getArrivalsAndDeparturesForStop(id: stopID, minutesBefore: 5, minutesAfter: 35)
            Issue.record("Expected APIError.requestFailure")
        } catch APIError.requestFailure(let response) {
            #expect(response.statusCode == 500)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
