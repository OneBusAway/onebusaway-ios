//
//  LiveActivityReconciliationTests.swift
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
struct LiveActivityReconciliationTests {

    private final class CountingDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
        private let inner: URLDataLoader
        private let lock = NSLock()
        private var deleteRequests = 0

        var deleteRequestCount: Int { lock.withLock { deleteRequests } }

        init(_ inner: URLDataLoader) {
            self.inner = inner
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            if request.httpMethod == "DELETE" {
                lock.withLock { deleteRequests += 1 }
            }
            return try await inner.data(for: request)
        }
    }

    private func makeObacoService(dataLoader: URLDataLoader) -> ObacoAPIService {
        let config = APIServiceConfiguration(
            baseURL: URL(string: "https://alerts.example.com")!,
            apiKey: "TEST",
            uuid: "test-uuid",
            appVersion: "1.0",
            regionIdentifier: 1
        )
        return ObacoAPIService(config, dataLoader: dataLoader)
    }

    @Test func `Concurrent reconcile sweeps deduplicate in-flight DELETE for same activity ID`() async {
        let suiteName = "org.onebusaway.tests.reconcile.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }

        defaults.set(
            [
                "dead-entry": "https://alerts.example.com/api/v1/live-activities/dead-entry",
                "bad-entry": "",
                "live-entry": "https://alerts.example.com/api/v1/live-activities/live-entry"
            ],
            forKey: LiveActivityRegistry.deleteURLsDefaultsKey
        )

        let mockLoader = MockDataLoader(testName: #function)
        mockLoader.mock(data: Data(), statusCode: 204) { request in
            request.httpMethod == "DELETE" && request.url?.path.contains("dead-entry") == true
        }
        let gatedLoader = GatedDataLoader(mockLoader) { request in
            request.httpMethod == "DELETE" && request.url?.path.contains("dead-entry") == true
        }
        let countingLoader = CountingDataLoader(gatedLoader)
        let obacoService = makeObacoService(dataLoader: countingLoader)

        let registry = LiveActivityRegistry(
            userDefaults: defaults,
            obacoServiceProvider: { obacoService },
            liveActivityIDs: { ["live-entry"] }
        )

        let firstSweep = Task { await registry.reconcile() }
        await gatedLoader.waitForRequest()

        // Second overlapping reconcile runs while dead-entry's DELETE is suspended.
        // It must skip dead-entry because inFlightDeletions already holds it.
        let secondSweep = Task { await registry.reconcile() }
        await secondSweep.value
        #expect(countingLoader.deleteRequestCount == 1)

        gatedLoader.releaseRequest()
        await firstSweep.value

        #expect(countingLoader.deleteRequestCount == 1)
        let remaining = registry.persistedDeleteURLs
        #expect(remaining["dead-entry"] == nil)
        #expect(remaining["bad-entry"] == nil)
        #expect(remaining["live-entry"] == "https://alerts.example.com/api/v1/live-activities/live-entry")
    }
}
