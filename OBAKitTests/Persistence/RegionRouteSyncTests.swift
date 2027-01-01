//
//  RegionRouteSyncTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// What a region sync caches from a server that can't list an agency's stops.
@Suite(.serialized)
@MainActor
final class RegionRouteSyncTests {
    private let repository: StopCacheRepository
    private let clock = SendableBox(Date(timeIntervalSince1970: 1_790_000_000))

    init() throws {
        repository = StopCacheRepository(database: try StopCacheDatabase(inMemory: true))
    }

    private func makeService(networkPathPolicy: NetworkPathPolicy? = nil) -> RegionStopSyncService {
        let clock = clock
        return RegionStopSyncService(repository: repository, appVersion: "26.5", now: { clock.value }, networkPathPolicy: networkPathPolicy)
    }

    private func routes(_ ids: RouteID...) throws -> Result<[Route], any Error> {
        .success(try ids.map { try Fixtures.createRoute(id: $0) })
    }

    private func error(_ statusCode: Int, _ contentType: String) -> Result<StopsForAgencyResult, any Error> {
        let response = HTTPURLResponse(url: URL(string: "https://www.example.com")!, statusCode: statusCode, httpVersion: "2", headerFields: ["Content-Type": contentType])!
        return .failure(statusCode == 404 ? APIError.requestNotFound(response) : APIError.requestFailure(response))
    }

    private var noEndpoint: [String: Result<StopsForAgencyResult, any Error>] {
        ["1": error(404, "text/html;charset=utf-8")]
    }

    private var cachedRouteIDs: [RouteID] {
        repository.routes(regionId: 1, after: nil, limit: 1_000).routes.map(\.id)
    }

    @Test func `A server that can't list stops has every agency's routes cached`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2", "3"],
            answers: noEndpoint,
            routes: ["1": try routes("1_44", "1_40"), "3": try routes("3_510")]
        )

        let wroteRoutes = await makeService().sync(regionID: 1, using: fetcher)

        #expect(wroteRoutes)
        #expect(cachedRouteIDs == ["1_40", "1_44", "3_510"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .unsupported)
        #expect(await fetcher.calls == ["agencies", "config", "stops 1", "routes 1", "routes 2", "routes 3"])
    }

    @Test func `The routes are read again after a week`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: noEndpoint, routes: ["1": try routes("1_44")])
        let service = makeService()
        await service.sync(regionID: 1, using: fetcher)

        clock.value += 6 * 86_400
        #expect(await !service.sync(regionID: 1, using: fetcher))

        clock.value += 86_400
        #expect(await service.sync(regionID: 1, using: fetcher))
        #expect(await fetcher.calls.filter { $0 == "routes 1" }.count == 2)
    }

    /// A server with many agencies can refuse some of them for asking too often.
    @Test func `An agency whose routes fail is tried again in an hour, and the others are kept`() async throws {
        let refused = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2"],
            answers: noEndpoint,
            routes: ["1": .failure(URLError(.timedOut)), "2": try routes("2_7")]
        )
        let service = makeService()

        #expect(await service.sync(regionID: 1, using: refused))
        #expect(cachedRouteIDs == ["2_7"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .failed)

        let answering = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2"],
            answers: noEndpoint,
            routes: ["1": try routes("1_44"), "2": try routes("2_7")]
        )
        clock.value += 3_600
        #expect(await service.sync(regionID: 1, using: answering))
        #expect(cachedRouteIDs == ["1_44", "2_7"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .unsupported)
    }

    @Test(.timeLimit(.minutes(1))) func `Low Data Mode turned on partway leaves the rest of the routes for later`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2"],
            answers: noEndpoint,
            routes: ["1": try routes("1_44"), "2": try routes("2_7")]
        )
        await fetcher.holdRoutes(agency: "1")
        let policy = NetworkPathPolicy()
        let service = makeService(networkPathPolicy: policy)
        let sync = Task { await service.sync(regionID: 1, using: fetcher) }

        await fetcher.waitUntilHolding()
        policy.updateConstraints(NetworkPathConstraints(isConstrained: true))
        await fetcher.release()

        #expect(await sync.value)
        #expect(cachedRouteIDs == ["1_44"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .failed)
        #expect(await fetcher.calls.last == "routes 1")
    }

    /// The request never leaves the device, and the next agency would be refused the same way.
    @Test func `A route request that Low Data Mode refuses ends the sync until later`() async throws {
        let constrained = URLError(.notConnectedToInternet, userInfo: [NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained.rawValue])
        let fetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2", "3"],
            answers: noEndpoint,
            routes: ["1": try routes("1_44"), "2": .failure(constrained), "3": try routes("3_510")]
        )

        #expect(await makeService().sync(regionID: 1, using: fetcher))

        #expect(cachedRouteIDs == ["1_44"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .failed)
        #expect(await fetcher.calls.last == "routes 2")
    }

    @Test func `A server that lists no routes either reports nothing written`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: noEndpoint)

        #expect(await !makeService().sync(regionID: 1, using: fetcher))
        #expect(try repository.syncState(regionId: 1)?.outcome == .unsupported)
    }

    /// The rider switched regions. Nothing is recorded, so the next visit starts over.
    @Test(.timeLimit(.minutes(1))) func `A sync cancelled while it reads routes stops there and records nothing`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2", "3"],
            answers: noEndpoint,
            routes: ["1": try routes("1_44"), "2": try routes("2_late"), "3": try routes("3_late")]
        )
        await fetcher.holdRoutes(agency: "2")
        let service = makeService()
        let sync = Task { await service.sync(regionID: 1, using: fetcher) }

        await fetcher.waitUntilHolding()
        sync.cancel()
        await fetcher.release()

        #expect(await !sync.value)
        #expect(cachedRouteIDs == ["1_44"])
        #expect(try repository.syncState(regionId: 1) == nil)
        #expect(await fetcher.calls.last == "routes 2")
    }

    @Test func `A server that does list stops isn't asked for its routes`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": error(429, "application/json")])

        await makeService().sync(regionID: 1, using: fetcher)

        #expect(await fetcher.calls == ["agencies", "config", "stops 1"])
    }

    /// The real requests, and routes that keep their agency's name in the cache.
    @Test func `Routes from a server's own list keep their agency`() async throws {
        let dataLoader = MockDataLoader(testName: "region-route-sync")
        func mock(_ path: String, file: String) {
            dataLoader.mock(data: Fixtures.loadData(file: file)) { $0.url?.path.hasSuffix(path) ?? false }
        }
        mock("/api/where/agencies-with-coverage.json", file: "agencies_with_coverage.json")
        mock("/api/where/config.json", file: "config-java.json")
        let notFound = HTTPURLResponse(url: URL(string: "https://www.example.com")!, statusCode: 404, httpVersion: "2", headerFields: ["Content-Type": "text/html;charset=utf-8"])!
        dataLoader.mock(response: MockDataResponse(data: Data("<html></html>".utf8), urlResponse: notFound, error: nil) {
            $0.url?.path.contains("/api/where/stops-for-agency/") ?? false
        })
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_agency_40.json")) {
            $0.url?.path.contains("/api/where/routes-for-agency/") ?? false
        }
        let configuration = APIServiceConfiguration(
            baseURL: URL(string: "https://www.example.com")!,
            apiKey: "TEST",
            uuid: "test-uuid",
            appVersion: "26.5",
            regionIdentifier: 1
        )

        #expect(await makeService().sync(regionID: 1, using: RESTAPIService(configuration, dataLoader: dataLoader, retryPolicy: .disabled)))

        let expected = try Fixtures.loadRESTAPIPayload(type: [Route].self, fileName: "routes_for_agency_40.json")
        #expect(cachedRouteIDs == expected.map(\.id).sorted())
        let cached = repository.routes(regionId: 1, after: nil, limit: 1_000).routes
        #expect(cached.allSatisfy { $0.agency?.name == "Sound Transit" })
    }
}
