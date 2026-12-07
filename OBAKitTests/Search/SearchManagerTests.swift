//
//  SearchManagerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// `fetchResults` is the returning entry point the SwiftUI panel consumes. These
/// tests pin its output per search type; `search(request:)`'s publishing behavior for
/// the UIKit path is covered separately at the end.
@Suite(.serialized)
final class SearchManagerTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Stubs

    private func stubStopsForLocation(dataLoader: MockDataLoader) {
        let data = Fixtures.loadData(file: "stops_for_location_seattle.json")
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }
    }

    private func stubRoutesForLocation(dataLoader: MockDataLoader) {
        let data = Fixtures.loadData(file: "routes_for_location_query.json")
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
    }

    // MARK: - Stop number

    @Test @MainActor
    func `Fetch results for a stop number returns the matching stops`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForLocation(dataLoader: dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let manager = SearchManager(application: application)

        let request = SearchRequest(query: "1_75403", type: .stopNumber)
        let response = try #require(await manager.fetchResults(for: request))

        #expect(response.request === request)
        #expect(response.results.isEmpty == false)
        #expect(response.results.allSatisfy { $0 is Stop })
    }

    /// #1432: stop-number lookup must cover the region's full service rect (span),
    /// not a 15 km radius bubble that silently drops same-code stops at other agencies.
    @Test @MainActor
    func `Stop number search queries the region service span with the stop code`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let capturedRequest = SendableBox<URLRequest?>(nil)

        let data = Fixtures.loadData(file: "stops_for_location_seattle.json")
        dataLoader.mock(data: data) { request in
            if request.url?.path.contains("/api/where/stops-for-location.json") ?? false {
                capturedRequest.value = request
                return true
            }
            return false
        }

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let manager = SearchManager(application: application)

        _ = try #require(await manager.fetchResults(for: SearchRequest(query: "1000", type: .stopNumber)))

        let url = try #require(capturedRequest.value?.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })

        #expect(items["query"] == "1000")
        #expect(items["latSpan"] != nil)
        #expect(items["lonSpan"] != nil)
        #expect(items["radius"] == nil)

        // Puget Sound's service rect is far larger than the old 15 km radius cap.
        let latSpan = try #require(Double(items["latSpan"]!))
        let lonSpan = try #require(Double(items["lonSpan"]!))
        #expect(latSpan > 0.1)
        #expect(lonSpan > 0.1)
    }

    // MARK: - Route

    @Test @MainActor
    func `Fetch results for a route returns the matching routes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRoutesForLocation(dataLoader: dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let manager = SearchManager(application: application)

        let request = SearchRequest(query: "44", type: .route)
        let response = try #require(await manager.fetchResults(for: request))

        #expect(response.results.allSatisfy { $0 is Route })
    }

    // MARK: - Errors are thrown, not swallowed

    @Test @MainActor
    func `Fetch results throws when the route request fails`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: "not json".data(using: .utf8)!) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let manager = SearchManager(application: application)

        await #expect(throws: (any Error).self) {
            _ = try await manager.fetchResults(for: SearchRequest(query: "44", type: .route))
        }
    }

    // MARK: - The search region comes from lastVisibleMapRect

    @Test @MainActor
    func `Route search queries the recorded viewport`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let capturedRequest = SendableBox<URLRequest?>(nil)

        let data = Fixtures.loadData(file: "routes_for_location_query.json")
        dataLoader.mock(data: data) { request in
            if request.url?.path.contains("/api/where/routes-for-location.json") ?? false {
                capturedRequest.value = request
                return true
            }
            return false
        }

        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        // A small rect near Seattle; the request's lat/lon must land inside it.
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3),
            latitudinalMeters: 2_000,
            longitudinalMeters: 2_000
        )
        application.mapRegionManager.lastVisibleMapRect = MKMapRect(region)

        let manager = SearchManager(application: application)
        _ = try await manager.fetchResults(for: SearchRequest(query: "44", type: .route))

        let sent = try #require(capturedRequest.value)
        let url = try #require(sent.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let lat = try #require(components.queryItems?.first { $0.name == "lat" }?.value.flatMap(Double.init))
        let lon = try #require(components.queryItems?.first { $0.name == "lon" }?.value.flatMap(Double.init))

        #expect(abs(lat - 47.6) < 0.05)
        #expect(abs(lon - (-122.3)) < 0.05)
    }

    // MARK: - The UIKit path still publishes

    @Test @MainActor
    func `Search publishes the response to the region manager`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForLocation(dataLoader: dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let manager = SearchManager(application: application)

        await manager.search(request: SearchRequest(query: "1_75403", type: .stopNumber))

        #expect(application.mapRegionManager.searchResponse != nil)
    }

    private func makeStop(id: String, code: String, name: String) throws -> Stop {
        try Fixtures.dictionaryToModel(type: Stop.self, dictionary: [
            "id": id,
            "code": code,
            "name": name,
            "lat": 47.6062,
            "lon": -122.3321,
            "locationType": 0,
            "routeIds": []
        ])
    }

    @Test @MainActor
    func `Stop number search falls back to case-insensitive exact cached stop code match when offline`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        })

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let region = try #require(application.currentRegion)
        let exactStop = try makeStop(id: "1_123", code: "ab123", name: "Exact Stop")
        let prefixExtensionStop = try makeStop(id: "1_1230", code: "ab1230", name: "Extension Stop")
        application.stopCacheRepository?.saveStops([exactStop, prefixExtensionStop], regionId: region.regionIdentifier)

        let manager = SearchManager(application: application)
        let response = try #require(await manager.fetchResults(for: SearchRequest(query: "AB123", type: .stopNumber)))

        let returnedStops = response.results.compactMap { $0 as? Stop }
        #expect(returnedStops.map(\.id) == [exactStop.id])
    }

    @Test @MainActor
    func `Stop number search offline returns no results when only prefix extension is cached`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        })

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let region = try #require(application.currentRegion)
        let extensionStop = try makeStop(id: "1_1234", code: "1234", name: "Extension Only")
        application.stopCacheRepository?.saveStops([extensionStop], regionId: region.regionIdentifier)

        let manager = SearchManager(application: application)

        await #expect(throws: (any Error).self) {
            _ = try await manager.fetchResults(for: SearchRequest(query: "123", type: .stopNumber))
        }
    }

    @Test @MainActor
    func `Stop number search rethrows server and decode errors without falling back to cache`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: "not json".data(using: .utf8)!) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let region = try #require(application.currentRegion)
        let exactStop = try makeStop(id: "1_123", code: "123", name: "Cached Stop")
        application.stopCacheRepository?.saveStops([exactStop], regionId: region.regionIdentifier)

        let manager = SearchManager(application: application)

        await #expect(throws: (any Error).self) {
            _ = try await manager.fetchResults(for: SearchRequest(query: "123", type: .stopNumber))
        }
    }

    @Test @MainActor
    func `Stop number search rethrows offline error when cache has no matching stop codes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        })

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let manager = SearchManager(application: application)

        await #expect(throws: (any Error).self) {
            _ = try await manager.fetchResults(for: SearchRequest(query: "999999", type: .stopNumber))
        }
    }
}
