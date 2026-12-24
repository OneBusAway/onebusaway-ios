//
//  NetworkChaosResilienceTests.swift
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
final class NetworkChaosResilienceTests: OBATestCase {

    private func makeChaosService(_ chaos: ChaosURLDataLoader, retryPolicy: RetryPolicy = .disabled) -> RESTAPIService {
        let config = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: pugetSoundRegionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        return RESTAPIService(config, dataLoader: chaos, onDemandSupport: OnDemandSupport(), retryPolicy: retryPolicy)
    }

    @Test func `Truncated JSON payload surfaces DecodingError without crashing`() async {
        let mock = MockDataLoader(testName: name)
        stubAgenciesWithCoverage(dataLoader: mock)
        let chaos = ChaosURLDataLoader(inner: mock)
        chaos.addRule(.init(faults: [.truncatedBody(keepBytes: 12)]))

        let service = makeChaosService(chaos)
        await #expect(throws: DecodingError.self) {
            _ = try await service.getAgenciesWithCoverage()
        }
    }

    @Test func `Intermittent transport drop recovers on subsequent retry`() async throws {
        let mock = MockDataLoader(testName: name)
        stubAgenciesWithCoverage(dataLoader: mock)
        let chaos = ChaosURLDataLoader(inner: mock)
        chaos.addRule(.init(faults: [.networkError(.networkConnectionLost), .httpError(statusCode: 503)]))

        let zeroDelayRetry = RetryPolicy(maxAttempts: 3, initialDelay: 0, maxDelay: 0, jitter: false)
        let service = makeChaosService(chaos, retryPolicy: zeroDelayRetry)

        let response = try await service.getAgenciesWithCoverage()
        #expect(!response.list.isEmpty)
        #expect(chaos.attempts.count == 3)
    }

    @Test func `HTTP 429 rate limit surfaces requestFailure cleanly`() async {
        let mock = MockDataLoader(testName: name)
        stubAgenciesWithCoverage(dataLoader: mock)
        let chaos = ChaosURLDataLoader(inner: mock)
        chaos.addRule(.init(faults: [.httpError(statusCode: 429, headers: ["Retry-After": "30"])]))

        let service = makeChaosService(chaos)
        await #expect {
            _ = try await service.getAgenciesWithCoverage()
        } throws: { error in
            guard case APIError.requestFailure(let response) = error else { return false }
            return response.statusCode == 429 && response.value(forHTTPHeaderField: "Retry-After") == "30"
        }
    }

    @Test func `Injected delay uses TestClock without wall-clock sleep`() async throws {
        let clock = TestClock()
        let mock = MockDataLoader(testName: name)
        stubAgenciesWithCoverage(dataLoader: mock)
        let chaos = ChaosURLDataLoader(inner: mock, clock: clock)
        chaos.addRule(.init(faults: [.delay(.seconds(5))]))

        let service = makeChaosService(chaos)
        let task = Task {
            try await service.getAgenciesWithCoverage()
        }

        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(5))

        let result = try await task.value
        #expect(!result.list.isEmpty)
    }
}
