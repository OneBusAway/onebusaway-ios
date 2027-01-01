//
//  NetworkPathPolicyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct NetworkPathPolicyTests {

    private final class SpyStopsFetcher: StopsForAgencyFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var agencyIDCallCount = 0

        var calls: Int { lock.withLock { agencyIDCallCount } }

        func getAgencyIDs() async throws -> [String] {
            lock.withLock { agencyIDCallCount += 1 }
            return ["1"]
        }

        func isMaglevServer() async throws -> Bool { false }

        func getStopsForAgency(id: String, ifNoneMatch etag: String?, ifModifiedSince lastModified: String?) async throws -> StopsForAgencyResult {
            .stops([], etag: nil, lastModified: nil)
        }

        func getRoutesForAgency(id: String) async throws -> [Route] { [] }
    }

    private func makeAPIService(dataLoader: URLDataLoader) -> RESTAPIService {
        let config = APIServiceConfiguration(
            baseURL: URL(string: "https://api.example.com")!,
            apiKey: "TEST",
            uuid: "test-uuid",
            appVersion: "26.5",
            regionIdentifier: 1
        )
        return RESTAPIService(config, dataLoader: dataLoader)
    }

    @Test func `Constrained and expensive paths scale polling cadence cleanly`() {
        let base = Duration.seconds(30)

        let unconstrained = NetworkPathPolicy.scaledInterval(
            baseInterval: base,
            isLowPower: false,
            constraints: .unconstrained
        )
        #expect(unconstrained == .seconds(30))

        let expensive = NetworkPathPolicy.scaledInterval(
            baseInterval: base,
            isLowPower: false,
            constraints: NetworkPathConstraints(isSatisfied: true, isConstrained: false, isExpensive: true)
        )
        #expect(expensive == .seconds(45))

        let constrained = NetworkPathPolicy.scaledInterval(
            baseInterval: base,
            isLowPower: false,
            constraints: NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: true)
        )
        #expect(constrained == .seconds(60))

        let constrainedLowPower = NetworkPathPolicy.scaledInterval(
            baseInterval: base,
            isLowPower: true,
            lowPowerMultiplier: 2.0,
            constraints: NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: false)
        )
        #expect(constrainedLowPower == .seconds(120))
    }

    @Test func `RegionStopSyncPolicy defers background sync when network is constrained or offline`() {
        let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

        let lowData = NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: true)
        #expect(RegionStopSyncPolicy.decision(for: nil, now: now, appVersion: "26.5", constraints: lowData) == .skip)

        let offline = NetworkPathConstraints(isSatisfied: false, isConstrained: false, isExpensive: false)
        #expect(RegionStopSyncPolicy.decision(for: nil, now: now, appVersion: "26.5", constraints: offline) == .skip)

        #expect(RegionStopSyncPolicy.decision(for: nil, now: now, appVersion: "26.5", constraints: .unconstrained) == .full)

        let policy = NetworkPathPolicy(initialConstraints: lowData)
        #expect(!policy.allowsBackgroundPrefetch)
        policy.updateConstraints(.unconstrained)
        #expect(policy.allowsBackgroundPrefetch)
    }

    @Test func `RegionStopSyncService skips fetch when injected policy flips to constrained and runs once unconstrained`() async throws {
        let db = try StopCacheDatabase(inMemory: true)
        let repo = StopCacheRepository(database: db)
        let policy = NetworkPathPolicy(
            initialConstraints: NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: true)
        )
        let fetcher = SpyStopsFetcher()
        let service = RegionStopSyncService(
            repository: repo,
            appVersion: "26.5",
            networkPathPolicy: policy
        )

        let skipped = await service.sync(regionID: 1, using: fetcher)
        #expect(!skipped)
        #expect(fetcher.calls == 0)

        policy.updateConstraints(.unconstrained)
        _ = await service.sync(regionID: 1, using: fetcher)
        #expect(fetcher.calls == 1)
    }

    @Test func `StopArrivalsPoller doubles interval when injected policy flips to constrained`() async throws {
        let clock = TestClock()
        let policy = NetworkPathPolicy(initialConstraints: .unconstrained)
        let mockLoader = MockDataLoader(testName: #function)
        mockLoader.mock(data: Data("{}".utf8), statusCode: 200) { _ in true }
        let apiService = makeAPIService(dataLoader: mockLoader)

        let poller = StopArrivalsPoller()
        let stream = poller.arrivals(
            for: "1_75403",
            every: .seconds(10),
            using: apiService,
            clock: clock,
            powerStateProvider: { false },
            networkPathPolicy: policy
        )

        let consumer = Task {
            var count = 0
            for await _ in stream {
                count += 1
                if count >= 3 { break }
            }
            return count
        }

        // Initial fetch completes, poller sleeps for unconstrained 10s interval.
        await clock.waitForSleepers(count: 1)
        policy.updateConstraints(NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: true))

        // First sleep finishes at 10s; next poll samples constrained policy and sleeps 20s.
        clock.advance(by: .seconds(10))
        await clock.waitForSleepers(count: 1)

        // Advancing only 10s must NOT wake the 20s constrained sleep.
        clock.advance(by: .seconds(10))
        #expect(clock.sleeperCount == 1)

        // Advancing remaining 10s wakes the constrained poll cycle.
        clock.advance(by: .seconds(10))
        let received = await consumer.value
        #expect(received == 3)
    }

    @Test func `StopArrivalsPoller scales custom cadenceResolver output on constrained networks`() async throws {
        let clock = TestClock()
        let policy = NetworkPathPolicy(
            initialConstraints: NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: false)
        )
        let mockLoader = MockDataLoader(testName: #function)
        mockLoader.mock(data: Data("{}".utf8), statusCode: 200) { _ in true }
        let apiService = makeAPIService(dataLoader: mockLoader)

        let poller = StopArrivalsPoller()
        let stream = poller.arrivals(
            for: "1_75403",
            every: .seconds(10),
            using: apiService,
            clock: clock,
            powerStateProvider: { false },
            cadenceResolver: { _, _, _ in .seconds(15) },
            networkPathPolicy: policy
        )

        let consumer = Task {
            var count = 0
            for await _ in stream {
                count += 1
                if count >= 2 { break }
            }
            return count
        }

        await clock.waitForSleepers(count: 1)
        // Custom 15s interval * 2.0 (constrained) = 30s.
        clock.advance(by: .seconds(15))
        #expect(clock.sleeperCount == 1)

        clock.advance(by: .seconds(15))
        let received = await consumer.value
        #expect(received == 2)
    }
}
