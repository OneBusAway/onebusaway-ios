//
//  WatchSearchServiceTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WatchSearchServiceTests: OBATestCase {

    private func makeService(
        apiService: RESTAPIService?,
        region: Region? = Fixtures.pugetSoundRegion
    ) -> WatchSearchService {
        WatchSearchService(
            apiServiceProvider: { apiService },
            regionProvider: { region },
            userDefaults: userDefaults
        )
    }

    private func mockEmptyStopsAndRoutes(on loader: MockDataLoader) {
        let emptyListJSON = Data("""
        {"currentTime":1343587068906,"text":"OK","data":{"outOfRange":false,"limitExceeded":false,"references":{"stops":[],"situations":[],"trips":[],"routes":[],"agencies":[]},"list":[]},"code":200,"version":2}
        """.utf8)
        loader.mock(data: emptyListJSON) { request in
            let path = request.url?.path ?? ""
            return path.contains("stops-for-location") || path.contains("routes-for-location")
        }
    }

    @Test func `Initial state is idle and empty query resets to idle`() async {
        let apiService = buildRESTService(dataLoader: MockDataLoader(testName: name))
        let service = makeService(apiService: apiService)

        #expect(service.phase == .idle)
        #expect(service.recentSearches.isEmpty)

        await service.performSearch(query: "   ")
        #expect(service.phase == .idle)
        #expect(service.lastQuery.isEmpty)
    }

    @Test func `Missing API service or region transitions to noRegion`() async {
        let service = makeService(apiService: nil, region: nil)

        let phase = await service.performSearch(query: "26")

        #expect(phase == .noRegion)
        #expect(service.phase == .noRegion)
    }

    @Test func `Stop number search prioritizes exact stop code match and records recent query`() async throws {
        let loader = MockDataLoader(testName: name)
        // Multi-stop response where partial match appears before exact match "26".
        let multiStopsJSON = Data("""
        {
          "currentTime": 1343587068906,
          "text": "OK",
          "data": {
            "outOfRange": false,
            "limitExceeded": false,
            "references": {
              "stops": [],
              "situations": [],
              "trips": [],
              "routes": [],
              "agencies": []
            },
            "list": [
              {"id":"3_260","lon":-122.5,"direction":"E","locationType":0,"name":"Partial 260 Stop","routeIds":[],"code":"260","lat":47.15},
              {"id":"3_26","lon":-122.505051,"direction":"W","locationType":0,"name":"108th / Bridgeport","routeIds":[],"code":"26","lat":47.159439}
            ]
          },
          "code": 200,
          "version": 2
        }
        """.utf8)

        loader.mock(data: multiStopsJSON) { request in
            request.url?.path.contains("stops-for-location") == true
        }
        loader.mock(data: Data("""
        {"currentTime":1343587068906,"text":"OK","data":{"outOfRange":false,"limitExceeded":false,"references":{"stops":[],"situations":[],"trips":[],"routes":[],"agencies":[]},"list":[]},"code":200,"version":2}
        """.utf8)) { request in
            request.url?.path.contains("routes-for-location") == true
        }

        let apiService = buildRESTService(dataLoader: loader)
        let service = makeService(apiService: apiService)

        let phase = await service.performSearch(query: " 26 ")

        guard case .loaded(let results) = phase else {
            Issue.record("Expected loaded phase, got \(phase)")
            return
        }

        #expect(results.query == "26")
        #expect(results.exactStopMatch?.id == "3_26")
        #expect(results.stops.map(\.id) == ["3_26", "3_260"])
        #expect(results.routes.isEmpty)
        #expect(service.recentSearches == ["26"])
    }

    @Test func `Route search returns matching routes and fetches grouped stops`() async throws {
        let loader = MockDataLoader(testName: name)
        loader.mock(data: Data("""
        {"currentTime":1343587068906,"text":"OK","data":{"outOfRange":false,"limitExceeded":false,"references":{"stops":[],"situations":[],"trips":[],"routes":[],"agencies":[]},"list":[]},"code":200,"version":2}
        """.utf8)) { request in
            request.url?.path.contains("stops-for-location") == true
        }
        loader.mock(data: Fixtures.loadData(file: "routes_for_location_query.json")) { request in
            request.url?.path.contains("routes-for-location") == true
        }
        loader.mock(data: Fixtures.loadData(file: "stops_for_route_1_44.json")) { request in
            request.url?.path.contains("stops-for-route") == true
        }

        let apiService = buildRESTService(dataLoader: loader)
        let service = makeService(apiService: apiService)

        let phase = await service.performSearch(query: "11")
        guard case .loaded(let results) = phase else {
            Issue.record("Expected loaded phase, got \(phase)")
            return
        }

        #expect(results.exactStopMatch == nil)
        #expect(results.routes.count == 1)
        let route = try #require(results.routes.first)
        #expect(route.shortName == "11")

        let stopsForRoute = try await service.stopsForRoute(route)
        let groups = stopsForRoute.stopGroupings.flatMap(\.stopGroups)
        #expect(!groups.isEmpty)
        #expect(groups.contains { !$0.stops.isEmpty })
    }

    @Test func `Offline network failure transitions to offline phase`() async {
        let loader = MockDataLoader(testName: name)
        let offlineError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        loader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: offlineError,
            matcher: { _ in true }
        ))

        let apiService = buildRESTService(dataLoader: loader)
        let service = makeService(apiService: apiService)

        let phase = await service.performSearch(query: "44")

        #expect(phase == .offline)
        #expect(service.phase == .offline)
        #expect(service.recentSearches.isEmpty)
    }

    @Test func `Empty search response transitions to empty phase`() async {
        let loader = MockDataLoader(testName: name)
        mockEmptyStopsAndRoutes(on: loader)

        let apiService = buildRESTService(dataLoader: loader)
        let service = makeService(apiService: apiService)

        let phase = await service.performSearch(query: "99999")

        #expect(phase == .empty("99999"))
    }

    @Test func `Cancelling or superseding search drops stale response`() async throws {
        let inner = MockDataLoader(testName: name)
        inner.mock(data: Fixtures.loadData(file: "stops_for_location_query.json")) { request in
            request.url?.path.contains("stops-for-location") == true
        }
        inner.mock(data: Fixtures.loadData(file: "routes_for_location_query.json")) { request in
            request.url?.path.contains("routes-for-location") == true
        }

        let gatedLoader = GatedDataLoader(
            inner,
            gating: { $0.url?.path.contains("stops-for-location") == true },
            holdsAfterResponse: true
        )

        let apiService = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "test-uuid",
            dataLoader: gatedLoader
        )
        let service = makeService(apiService: apiService)

        service.search(query: "26")
        await gatedLoader.waitForRequest()

        service.cancelSearch()
        #expect(service.phase == .idle)

        gatedLoader.releaseRequest()
        await drainMainActor()

        #expect(service.phase == .idle)
        #expect(service.recentSearches.isEmpty)
    }

    @Test func `Recent searches persist across instances, deduplicate case-insensitively, and respect limit`() {
        let service1 = makeService(apiService: nil)
        for index in 1...10 {
            service1.recordRecentSearch("Route \(index)")
        }
        // Re-record an older query with different casing to verify move-to-front deduplication.
        service1.recordRecentSearch("route 5")

        #expect(service1.recentSearches.count == WatchSearchService.maxRecentSearches)
        #expect(service1.recentSearches.first == "route 5")
        #expect(service1.recentSearches.filter { $0.caseInsensitiveCompare("Route 5") == .orderedSame }.count == 1)

        // New service reading the same UserDefaults restores persisted order.
        let service2 = makeService(apiService: nil)
        #expect(service2.recentSearches == service1.recentSearches)

        service2.removeRecentSearch("ROUTE 5")
        #expect(!service2.recentSearches.contains { $0.caseInsensitiveCompare("route 5") == .orderedSame })

        service2.clearRecentSearches()
        #expect(service2.recentSearches.isEmpty)
        #expect(makeService(apiService: nil).recentSearches.isEmpty)
    }

    @Test func `A search cleared before its task runs leaves no spinner`() async {
        let loader = MockDataLoader(testName: name)
        mockEmptyStopsAndRoutes(on: loader)
        let apiService = buildRESTService(dataLoader: loader)
        let (providerCalls, providerCalled) = AsyncStream.makeStream(of: Void.self)
        let service = WatchSearchService(
            apiServiceProvider: {
                providerCalled.yield()
                return apiService
            },
            regionProvider: { Fixtures.pugetSoundRegion },
            userDefaults: userDefaults
        )

        // `search` only makes the task, which can't run until this test
        // suspends, so the clear lands first, as the clear button or a region
        // change can.
        service.search(query: "26")
        service.clearSearch()

        // The task asks for the API service in the same main-actor turn in which
        // it would show the spinner, so once this resumes that turn is over.
        for await _ in providerCalls { break }

        #expect(service.phase == .idle)
        #expect(service.lastQuery.isEmpty)
    }

    @Test func `A query the server can't parse finds nothing instead of failing`() async {
        // Recorded from api.pugetsound.onebusaway.org on 2026-12-18 for the query
        // "7/8": stops-for-location and routes-for-location both answer HTTP 200,
        // this content type, and the body `null`.
        let loader = MockDataLoader(testName: name)
        loader.mock(data: Data("null".utf8), contentType: "application/json;charset=ISO-8859-1") { request in
            let path = request.url?.path ?? ""
            return path.contains("stops-for-location") || path.contains("routes-for-location")
        }
        let service = makeService(apiService: buildRESTService(dataLoader: loader))

        let phase = await service.performSearch(query: "7/8")

        #expect(phase == .empty("7/8"))
        #expect(service.recentSearches.isEmpty)
    }

    @Test func `A server error on either endpoint is still a failure`() async {
        for failingPath in ["stops-for-location", "routes-for-location"] {
            let loader = MockDataLoader(testName: name)
            // Registered first, so it answers its endpoint; the other finds nothing.
            loader.mock(data: Data(), statusCode: 500) { request in
                request.url?.path.contains(failingPath) == true
            }
            mockEmptyStopsAndRoutes(on: loader)
            let service = makeService(apiService: buildRESTService(dataLoader: loader))

            let phase = await service.performSearch(query: "26")

            if case .failed = phase { continue }
            Issue.record("A 500 from \(failingPath): expected failed phase, got \(phase)")
        }
    }

    @Test func `Watch search keeps stop matches when its route request is cancelled`() async throws {
        let loader = MockDataLoader(testName: name)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) { request in
            request.url?.path.contains("routes-for-location") == true
        })
        loader.mock(data: Data("""
        {"version":2,"code":200,"text":"OK","currentTime":1343587068906,"data":{"list":[
          {"id":"3_26","lat":47.15,"lon":-122.5,"direction":"E","name":"Stop 26","locationType":0,"routeIds":[],"code":"26"}
        ]}}
        """.utf8)) { request in
            request.url?.path.contains("stops-for-location") == true
        }
        let service = makeService(apiService: buildRESTService(dataLoader: loader))

        let phase = await service.performSearch(query: "26")

        guard case .loaded(let matches) = phase else {
            Issue.record("Expected the stop match, got \(phase)")
            return
        }
        #expect(matches.exactStopMatch?.id == "3_26")
        #expect(matches.routes.isEmpty)
    }

    @Test func `Recent searches belong to the region they were made in`() {
        let pugetSound = Fixtures.pugetSoundRegion
        let tampa = Fixtures.tampaRegion
        var region: Region? = pugetSound
        let service = WatchSearchService(
            apiServiceProvider: { nil },
            regionProvider: { region },
            userDefaults: userDefaults
        )

        service.recordRecentSearch("26")
        region = tampa
        service.regionDidChange()
        #expect(service.recentSearches.isEmpty)

        service.recordRecentSearch("44")
        region = pugetSound
        service.regionDidChange()
        #expect(service.recentSearches == ["26"])

        // A new service, as on the next launch, reads only its own region's list.
        #expect(makeService(apiService: nil, region: tampa).recentSearches == ["44"])
    }

    @Test func `A list saved before recents were per region is dropped`() {
        userDefaults.set(["26"], forKey: WatchSearchService.recentSearchesDefaultsKey)

        let service = makeService(apiService: nil)
        #expect(service.recentSearches.isEmpty)

        service.recordRecentSearch("44")
        #expect(makeService(apiService: nil).recentSearches == ["44"])
    }
}
