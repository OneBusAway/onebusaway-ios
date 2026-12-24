//
//  OnDemandGeometryCacheTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class OnDemandGeometryCacheTests: OBATestCase {

    @Test func `Cancelled fetch cannot re-populate cache after cancellation`() async throws {
        let gate = AreaFetchGate()
        let cache = OnDemandGeometryCache { _, _ in
            try await gate.request()
        }

        let request = Task {
            try await cache.areas(
                deployment: "https://example.com",
                serviceID: "service-1",
                apiService: restService
            )
        }

        await gate.waitForRequest()
        await cache.cancelAll()
        await gate.release(returning: [])

        _ = try await request.value

        #expect(await cache.cachedAreas(deployment: "https://example.com", serviceID: "service-1") == nil)
    }
}

private actor AreaFetchGate {
    private var started = false
    private var requestContinuation: CheckedContinuation<[ServiceArea], Error>?
    private var startedContinuations: [CheckedContinuation<Void, Never>] = []

    func request() async throws -> [ServiceArea] {
        started = true
        let waiters = startedContinuations
        startedContinuations = []
        for waiter in waiters { waiter.resume() }

        return try await withCheckedThrowingContinuation { continuation in
            requestContinuation = continuation
        }
    }

    func waitForRequest() async {
        guard !started else { return }
        await withCheckedContinuation { continuation in
            startedContinuations.append(continuation)
        }
    }

    func release(returning areas: [ServiceArea]) {
        requestContinuation?.resume(returning: areas)
        requestContinuation = nil
    }
}
