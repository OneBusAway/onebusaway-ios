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

    // MARK: - Empty region bounds fallback

    @Test @MainActor
    func `Stop number search falls back to lastVisibleMapRect when region serviceRect is null`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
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
        let emptyRegion = try Fixtures.makeEmptyBoundsRegion(baseURL: Fixtures.pugetSoundRegion.OBABaseURL.absoluteString)
        try await application.regionsService.add(customRegion: emptyRegion)
        application.regionsService.currentRegion = emptyRegion
        try #require(application.currentRegion?.serviceRect.isNull == true)

        let viewport = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321),
            latitudinalMeters: 2_000,
            longitudinalMeters: 2_000
        )
        application.mapRegionManager.lastVisibleMapRect = MKMapRect(viewport)

        let manager = SearchManager(application: application)
        _ = try #require(await manager.fetchResults(for: SearchRequest(query: "1000", type: .stopNumber)))

        let url = try #require(capturedRequest.value?.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let lat = try #require(items["lat"].flatMap(Double.init))
        let lon = try #require(items["lon"].flatMap(Double.init))
        let latSpan = try #require(items["latSpan"].flatMap(Double.init))
        let lonSpan = try #require(items["lonSpan"].flatMap(Double.init))

        #expect(lat.isFinite && abs(lat - 47.6062) < 0.05)
        #expect(lon.isFinite && abs(lon - (-122.3321)) < 0.05)
        #expect(latSpan.isFinite && latSpan > 0 && latSpan < 1.0)
        #expect(lonSpan.isFinite && lonSpan > 0 && lonSpan < 1.0)
    }

    @Test @MainActor
    func `Stop number search skips null network request and uses cache when region and viewport lack bounds`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let didRequestStops = SendableBox(false)
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            if request.url?.path.contains("/api/where/stops-for-location.json") ?? false {
                didRequestStops.value = true
                return true
            }
            return false
        }

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let emptyRegion = try Fixtures.makeEmptyBoundsRegion(baseURL: Fixtures.pugetSoundRegion.OBABaseURL.absoluteString)
        try await application.regionsService.add(customRegion: emptyRegion)
        application.regionsService.currentRegion = emptyRegion
        application.mapRegionManager.lastVisibleMapRect = nil
        try #require(application.currentRegion?.serviceRect.isNull == true)
        try #require(application.mapRegionManager.lastVisibleMapRect == nil)

        let cachedStop = try makeStop(id: "999_123", code: "ab123", name: "Cached Stop")
        application.stopCacheRepository?.saveStops([cachedStop], regionId: emptyRegion.regionIdentifier)

        let manager = SearchManager(application: application)
        let response = try #require(await manager.fetchResults(for: SearchRequest(query: "AB123", type: .stopNumber)))

        #expect(!didRequestStops.value)
        let stops = response.results.compactMap { $0 as? Stop }
        #expect(stops.map(\.id) == [cachedStop.id])

        // Address search likewise degrades cleanly to nil rather than querying MKCoordinateRegion(.null).
        let addressResponse = try await manager.fetchResults(for: SearchRequest(query: "Pike", type: .address))
        #expect(addressResponse == nil)
    }

    @Test @MainActor
    func `Cancelling SearchManager search discards late response and ignores cancellation error`() async throws {
        let dataLoader = SearchManagerGatedMockDataLoader(testName: name, gating: "/api/where/routes-for-location.json", gateInitially: true)
        defer { dataLoader.gate.release() }

        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_query.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let manager = SearchManager(application: application)

        let cancelledTask = Task {
            await manager.search(request: SearchRequest(query: "44", type: .route))
        }
        await dataLoader.gate.waitUntilEntered()

        cancelledTask.cancel()
        dataLoader.gate.release()
        await cancelledTask.value

        #expect(application.mapRegionManager.searchResponse == nil)
        #expect(analytics.reportedErrors.isEmpty)

        // Cancelled hanging stop-number search must not publish an error SearchResponse either.
        let hangingLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: hangingLoader)
        hangingLoader.mock(hangs: { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        })

        let hangingApp = buildApplication(queue: queue, dataLoader: hangingLoader)
        let hangingAnalytics = try #require(hangingApp.analytics as? AnalyticsMock)
        let hangingManager = SearchManager(application: hangingApp)

        let hangingTask = Task {
            await hangingManager.search(request: SearchRequest(query: "1000", type: .stopNumber))
        }
        await poll(until: {
            hangingLoader.recordedRequestURLs.contains { $0.path.contains("/api/where/stops-for-location.json") }
        }, "hanging stop search never started")

        hangingTask.cancel()
        await hangingTask.value

        #expect(hangingApp.mapRegionManager.searchResponse == nil)
        #expect(hangingAnalytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Superseded SearchManager search does not overwrite newer searchResponse`() async throws {
        let dataLoader = SearchManagerGatedMockDataLoader(testName: name, gating: "/api/where/routes-for-location.json", gateInitially: true)
        defer { dataLoader.gate.release() }

        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_query.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let manager = SearchManager(application: application)

        let staleTask = Task {
            await manager.search(request: SearchRequest(query: "44", type: .route))
        }
        await dataLoader.gate.waitUntilEntered()

        dataLoader.setGatingEnabled(false)
        await manager.search(request: SearchRequest(query: "1000", type: .stopNumber))

        #expect(application.mapRegionManager.searchResponse?.request.searchType == .stopNumber)
        #expect(!(application.mapRegionManager.searchResponse?.results.isEmpty ?? true))

        dataLoader.gate.release()
        await staleTask.value

        #expect(application.mapRegionManager.searchResponse?.request.searchType == .stopNumber)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Superseded failing SearchManager search does not display error over newer search`() async throws {
        let dataLoader = SearchManagerGatedMockDataLoader(testName: name, gating: "/api/where/routes-for-location.json", gateInitially: true)
        defer { dataLoader.gate.release() }

        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let manager = SearchManager(application: application)

        let staleTask = Task {
            await manager.search(request: SearchRequest(query: "44", type: .route))
        }
        await dataLoader.gate.waitUntilEntered()

        dataLoader.setGatingEnabled(false)
        await manager.search(request: SearchRequest(query: "1000", type: .stopNumber))
        #expect(application.mapRegionManager.searchResponse?.request.searchType == .stopNumber)

        dataLoader.gate.release()
        await staleTask.value

        #expect(application.mapRegionManager.searchResponse?.request.searchType == .stopNumber)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test @MainActor
    func `Single-match vehicle search missing tripId throws noTripsAvailable while other missing keys throw DecodingError`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let vehicles = #"[{"id": "1", "name": "Metro Transit", "vehicle_id": "1_4351"}]"#
        dataLoader.mock(data: Data(vehicles.utf8)) { request in
            request.url?.path.contains("/vehicles") ?? false
        }

        let noTripVehicleJSON = #"""
        {"code":200,"currentTime":1588888802143,"data":{"entry":{"lastUpdateTime":1588888744000,"lastLocationUpdateTime":1588888744000,"phase":"in_progress","status":"SCHEDULED","tripStatus":{"activeTripId":"","blockTripSequence":0,"closestStop":"","closestStopTimeOffset":0,"distanceAlongTrip":0,"lastKnownDistanceAlongTrip":0,"lastLocationUpdateTime":0,"lastUpdateTime":0,"nextStop":"","nextStopTimeOffset":0,"orientation":0,"phase":"","position":{"lat":0,"lon":0},"predicted":false,"scheduleDeviation":0,"scheduledDistanceAlongTrip":0,"serviceDate":0,"situationIds":[],"status":"","totalDistanceAlongTrip":0,"vehicleId":""},"vehicleId":"1_4351"},"references":{"agencies":[],"routes":[],"situations":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """#
        dataLoader.mock(data: Data(noTripVehicleJSON.utf8)) { request in
            request.url?.path.contains("/api/where/vehicle/") ?? false
        }

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let manager = SearchManager(application: application)

        await #expect(throws: SearchError.noTripsAvailable) {
            _ = try await manager.fetchResults(for: SearchRequest(query: "4351", type: .vehicleID))
        }

        // Other missing keys (e.g. missing `phase`) must continue surfacing `DecodingError`.
        let malformedLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: malformedLoader)
        malformedLoader.mock(data: Data(vehicles.utf8)) { request in
            request.url?.path.contains("/vehicles") ?? false
        }
        let missingPhaseJSON = #"""
        {"code":200,"currentTime":1588888802143,"data":{"entry":{"lastUpdateTime":1588888744000,"lastLocationUpdateTime":1588888744000,"status":"SCHEDULED","tripId":"1_trip","tripStatus":{"activeTripId":"","blockTripSequence":0,"closestStop":"","closestStopTimeOffset":0,"distanceAlongTrip":0,"lastKnownDistanceAlongTrip":0,"lastLocationUpdateTime":0,"lastUpdateTime":0,"nextStop":"","nextStopTimeOffset":0,"orientation":0,"phase":"","position":{"lat":0,"lon":0},"predicted":false,"scheduleDeviation":0,"scheduledDistanceAlongTrip":0,"serviceDate":0,"situationIds":[],"status":"","totalDistanceAlongTrip":0,"vehicleId":""},"vehicleId":"1_4351"},"references":{"agencies":[],"routes":[],"situations":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """#
        malformedLoader.mock(data: Data(missingPhaseJSON.utf8)) { request in
            request.url?.path.contains("/api/where/vehicle/") ?? false
        }

        let malformedApp = buildApplication(queue: queue, dataLoader: malformedLoader)
        let malformedManager = SearchManager(application: malformedApp)

        do {
            _ = try await malformedManager.fetchResults(for: SearchRequest(query: "4351", type: .vehicleID))
            Issue.record("Expected DecodingError when phase is missing")
        } catch let error as DecodingError {
            if case let .keyNotFound(key, _) = error {
                #expect(key.stringValue == "phase")
            } else {
                Issue.record("Expected keyNotFound, got \(error)")
            }
        }
    }
}

private nonisolated final class SearchManagerRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if released { return true }
                releaseWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if entered { return true }
                enteredWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func release() {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }
    }
}

private nonisolated final class SearchManagerGatedMockDataLoader: MockDataLoader, @unchecked Sendable {
    let gate = SearchManagerRequestGate()
    private let lock = NSLock()
    private let gatedPathSubstring: String
    private var gatingEnabled: Bool

    init(testName: String, gating pathSubstring: String, gateInitially: Bool) {
        self.gatedPathSubstring = pathSubstring
        self.gatingEnabled = gateInitially
        super.init(testName: testName)
    }

    func setGatingEnabled(_ enabled: Bool) {
        lock.withLock { gatingEnabled = enabled }
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let result = try await super.data(for: request)
        let shouldGate = lock.withLock { gatingEnabled }
        if shouldGate, request.url?.path.contains(gatedPathSubstring) == true {
            await gate.enterAndWait()
        }
        return result
    }
}
