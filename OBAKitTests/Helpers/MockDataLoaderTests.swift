//
//  MockDataLoaderTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite
struct MockDataLoaderTests {

    // MARK: - Request Recording & Cancellation

    @Test func `Records requests and URLs in order and clears them on reset`() async throws {
        let loader = MockDataLoader(testName: #function)
        let firstURL = try #require(URL(string: "https://api.example.com/api/where/stop/1_100.json"))
        let secondURL = try #require(URL(string: "https://api.example.com/api/where/routes.json?key=abc"))

        loader.mock(url: firstURL, with: Data("first".utf8))
        loader.mock(url: secondURL, with: Data("second".utf8))

        var firstRequest = URLRequest(url: firstURL)
        firstRequest.httpMethod = "GET"
        var secondRequest = URLRequest(url: secondURL)
        secondRequest.httpMethod = "POST"

        let (firstData, _) = try await loader.data(for: firstRequest)
        let (secondData, _) = try await loader.data(for: secondRequest)

        #expect(String(data: firstData, encoding: .utf8) == "first")
        #expect(String(data: secondData, encoding: .utf8) == "second")
        #expect(loader.recordedRequestURLs == [firstURL, secondURL])
        #expect(loader.recordedRequests.map(\.httpMethod) == ["GET", "POST"])

        loader.resetRecordedRequestURLs()
        #expect(loader.recordedRequestURLs.isEmpty)
        #expect(loader.recordedRequests.isEmpty)
    }

    @Test func `Cancelled task throws URLError cancelled without recording the request`() async throws {
        let loader = MockDataLoader(testName: #function)
        let url = try #require(URL(string: "https://api.example.com/api/where/stop/1_100.json"))
        loader.mock(url: url, with: Data("ok".utf8))

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await loader.data(for: URLRequest(url: url))
        }

        let result = await task.result
        #expect(throws: URLError(.cancelled)) {
            _ = try result.get()
        }
        #expect(loader.recordedRequests.isEmpty)
        #expect(loader.recordedRequestURLs.isEmpty)
    }

    @Test func `Concurrent requests are recorded safely without data loss`() async throws {
        let loader = MockDataLoader(testName: #function)
        let baseURL = try #require(URL(string: "https://api.example.com/api/where/stops.json"))
        loader.mock(url: baseURL, with: Data("ok".utf8))

        let totalRequests = 40
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<totalRequests {
                group.addTask {
                    let url = try #require(URL(string: "https://api.example.com/api/where/stops.json?i=\(index)"))
                    _ = try await loader.data(for: URLRequest(url: url))
                }
            }
            try await group.waitForAll()
        }

        #expect(loader.recordedRequests.count == totalRequests)
        #expect(loader.recordedRequestURLs.count == totalRequests)
    }

    // MARK: - Query Parameter Matching

    @Test func `Backwards-compatible mock(url:with:headers:) ignores query items`() async throws {
        let loader = MockDataLoader(testName: #function)
        let stubURL = try #require(URL(string: "https://api.example.com/api/where/agencies-with-coverage.json"))
        loader.mock(url: stubURL, with: Data("agencies".utf8), headers: ["X-Custom": "1"])

        let requestURL = try #require(URL(string: "https://api.example.com/api/where/agencies-with-coverage.json?key=test&version=2"))
        let (data, response) = try await loader.data(for: URLRequest(url: requestURL))
        let httpResponse = try #require(response as? HTTPURLResponse)

        #expect(String(data: data, encoding: .utf8) == "agencies")
        #expect(httpResponse.value(forHTTPHeaderField: "X-Custom") == "1")
    }

    @Test func `Order-independent query matching accepts permuted query items`() async throws {
        let loader = MockDataLoader(testName: #function, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        let stubURL = try #require(URL(string: "https://api.example.com/api/where/arrivals.json?stop=1_100&minutesAfter=30&include=a&include=b"))
        loader.mock(url: stubURL, with: Data("arrivals".utf8), matchQueryParameters: true, label: "Arrivals stub")

        let permutedURL = try #require(URL(string: "https://api.example.com/api/where/arrivals.json?include=b&minutesAfter=30&stop=1_100&include=a"))
        let (data, _) = try await loader.data(for: URLRequest(url: permutedURL))
        #expect(String(data: data, encoding: .utf8) == "arrivals")
    }

    @Test func `Query-aware overload rejects mismatched query parameter values`() async throws {
        let loader = MockDataLoader(testName: #function, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        let baseURL = try #require(URL(string: "https://api.example.com/api/where/arrivals.json"))
        loader.mock(
            url: baseURL,
            queryItems: [
                URLQueryItem(name: "stop", value: "1_100"),
                URLQueryItem(name: "minutesAfter", value: "30")
            ],
            with: Data("arrivals".utf8),
            label: "Arrivals for 1_100"
        )

        let matchingURL = try #require(URL(string: "https://api.example.com/api/where/arrivals.json?minutesAfter=30&stop=1_100"))
        let (matchedData, _) = try await loader.data(for: URLRequest(url: matchingURL))
        #expect(String(data: matchedData, encoding: .utf8) == "arrivals")

        let mismatchedURL = try #require(URL(string: "https://api.example.com/api/where/arrivals.json?stop=1_100&minutesAfter=60"))
        await #expect(throws: UnmatchedMockRequestError.self) {
            _ = try await loader.data(for: URLRequest(url: mismatchedURL))
        }
    }

    // MARK: - Actionable Diagnostics

    @Test func `Unmatched request diagnostic reports URL, query diff, nearest stubs, and history`() async throws {
        let capturedDiagnostic = SendableBox<String?>(nil)
        let loader = MockDataLoader(testName: "DiagnosticSuite") { _, diagnostic in
            capturedDiagnostic.value = diagnostic
        }

        let regionsURL = try #require(URL(string: "https://regions.example.com/regions-v3.json"))
        let arrivalsBaseURL = try #require(URL(string: "https://api.example.com/api/where/arrivals.json"))
        let stopURL = try #require(URL(string: "https://api.example.com/api/where/stop/1_100.json"))

        loader.mock(url: regionsURL, with: Data("regions".utf8), label: "Regions list")
        loader.mock(url: stopURL, with: Data("stop".utf8), label: "Stop metadata")
        loader.mock(
            url: arrivalsBaseURL,
            queryItems: [
                URLQueryItem(name: "stop", value: "1_100"),
                URLQueryItem(name: "minutesAfter", value: "30"),
                URLQueryItem(name: "minutesBefore", value: "5")
            ],
            with: Data("arrivals".utf8),
            label: "Stop arrivals"
        )

        // Issue one valid request first so recorded request history is non-empty.
        _ = try await loader.data(for: URLRequest(url: regionsURL))

        let failingURL = try #require(URL(string: "https://api.example.com/api/where/arrivals.json?stop=1_100&minutesAfter=60&extra=yes"))
        var failingRequest = URLRequest(url: failingURL)
        failingRequest.httpMethod = "POST"

        do {
            _ = try await loader.data(for: failingRequest)
            Issue.record("Expected UnmatchedMockRequestError to be thrown")
        } catch let error as UnmatchedMockRequestError {
            let diagnostic = try #require(capturedDiagnostic.value)
            #expect(error.diagnostic == diagnostic)

            // Exact unhandled method + URL + components
            #expect(diagnostic.contains("[DiagnosticSuite] Unmocked request: POST \(failingURL.absoluteString)"))
            #expect(diagnostic.contains("scheme=https, host=api.example.com, path=/api/where/arrivals.json, query=stop=1_100&minutesAfter=60&extra=yes"))

            // Query parameter diff against same-path stub
            #expect(diagnostic.contains("Query parameter mismatches (same host & path):"))
            #expect(diagnostic.contains("Stop arrivals"))
            #expect(diagnostic.contains("missing: minutesBefore=5"))
            #expect(diagnostic.contains("extra: extra=yes"))
            #expect(diagnostic.contains("differing: minutesAfter (expected: 30, got: 60)"))

            // Nearest registered stubs (same host+path ranked first, labels shown)
            #expect(diagnostic.contains("Registered stubs (3):"))
            #expect(diagnostic.contains("1. Stop arrivals"))
            #expect(diagnostic.contains("Regions list (\(regionsURL.absoluteString))"))

            // Recent recorded request history
            #expect(diagnostic.contains("Recent recorded requests (2 total, showing last 2):"))
            #expect(diagnostic.contains("GET \(regionsURL.absoluteString)"))
            #expect(diagnostic.contains("POST \(failingURL.absoluteString)"))
        }
    }

    // MARK: - replaceMappedResponses

    @Test func `replaceMappedResponses swaps stubs atomically without exposing an empty gap`() async throws {
        let loader = MockDataLoader(testName: #function, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        let endpointURL = try #require(URL(string: "https://api.example.com/api/where/status.json"))
        let legacyURL = try #require(URL(string: "https://api.example.com/api/where/legacy.json"))

        loader.mock(url: endpointURL, with: Data("v1".utf8), label: "Status v1")
        loader.mock(url: legacyURL, with: Data("legacy".utf8), label: "Legacy")

        // Detached, so the reader runs off the main actor alongside the swaps
        // below instead of only between them.
        let readerTask = Task.detached {
            var seenPayloads = Set<String>()
            for _ in 0..<200 {
                let (data, _) = try await loader.data(for: URLRequest(url: endpointURL))
                seenPayloads.insert(String(bytes: data, encoding: .utf8) ?? "<not UTF-8>")
                await Task.yield()
            }
            return seenPayloads
        }

        for iteration in 0..<50 {
            let payload = iteration.isMultiple(of: 2) ? "v2" : "v1"
            loader.replaceMappedResponses { staging in
                staging.mock(url: endpointURL, with: Data(payload.utf8), label: "Status \(payload)")
            }
            await Task.yield()
        }

        let observed = try await readerTask.value
        #expect(!observed.isEmpty)
        #expect(observed.isSubset(of: ["v1", "v2"]))

        // Legacy stub was removed during replacement.
        await #expect(throws: UnmatchedMockRequestError.self) {
            _ = try await loader.data(for: URLRequest(url: legacyURL))
        }
    }
}
