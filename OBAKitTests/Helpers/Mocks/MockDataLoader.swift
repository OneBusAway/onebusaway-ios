//
//  MockDataLoader.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// `@Sendable` on purpose. Matchers run wherever the request is issued — which,
/// for the Live Activity cleanup paths, is a detached task — so a matcher that
/// closes over main-actor state is a data race. Without `@Sendable` the compiler
/// cannot see that capture, and the mistake surfaces only as a runtime isolation
/// trap that kills the test process (it did: see DeleteRecorder in
/// LiveActivityRegistryTests). With it, the same mistake is a build error.
typealias MockDataLoaderMatcher = @Sendable (URLRequest) -> Bool

/// Error thrown by `MockDataLoader` when configured with a throwing unmatched-request
/// handler instead of terminating the process with `fatalError`.
nonisolated struct UnmatchedMockRequestError: Error, Sendable, CustomStringConvertible {
    let request: URLRequest
    let diagnostic: String

    var description: String { diagnostic }
}

// `nonisolated`: built and matched from `URLDataLoader`'s nonisolated methods,
// which run on whatever task the app's background work happens to be on. The
// test target defaults to main-actor isolation, which would be wrong here.
nonisolated struct MockDataResponse: Sendable {
    let data: Data?
    let urlResponse: URLResponse?
    let error: Error?
    let matcher: MockDataLoaderMatcher
    /// The server never answers: `data(for:)` suspends until the caller's task
    /// is cancelled, like a request that hangs before its timeout.
    var hangs: Bool = false
    /// Optional human-readable description shown in unmatched-request diagnostics.
    var label: String?
    /// Optional expected URL used for query diffing and diagnostic summaries.
    var expectedURL: URL?

    var diagnosticDescription: String {
        switch (label, expectedURL) {
        case let (label?, url?):
            return "\(label) (\(url.absoluteString))"
        case let (label?, nil):
            return label
        case let (nil, url?):
            return url.absoluteString
        case (nil, nil):
            return "<custom matcher>"
        }
    }
}

// @unchecked Sendable: all mutable state is guarded by the locks below.
// `nonisolated` for the same reason the locks exist — this is read concurrently
// by background tasks, so it must not pick up the target's main-actor default.
nonisolated class MockDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
    /// Guarded by `mockResponsesLock`: tests mutate the response table from the main
    /// thread while `Application` background tasks (regions refresh, agency alerts)
    /// concurrently match requests against it.
    private var mockResponses = [MockDataResponse]()
    private let mockResponsesLock = NSLock()

    /// URLs of every request seen by `data(for:)`.
    /// Lets tests assert that no network call was made (e.g. when a fetch should be
    /// short-circuited by cached/preloaded data). Reads/writes go through
    /// `recordedRequestURLsLock` because real callers fan out across multiple
    /// concurrent tasks (e.g. `AgencyAlertsStore.update()`'s alerts task group).
    private var _recordedRequests = [URLRequest]()
    private let recordedRequestURLsLock = NSLock()
    var recordedRequestURLs: [URL] {
        recordedRequestURLsLock.withLock { _recordedRequests.compactMap(\.url) }
    }
    /// Every request seen by `data(for:)`, for tests that assert on more than the URL
    /// (a cache policy, a header).
    var recordedRequests: [URLRequest] {
        recordedRequestURLsLock.withLock { _recordedRequests }
    }
    private func recordRequest(_ request: URLRequest) {
        guard request.url != nil else { return }
        recordedRequestURLsLock.withLock { _recordedRequests.append(request) }
    }

    /// Clears recorded request URLs. Useful in tests that need to ignore the
    /// requests made during `Application` startup and only assert about calls
    /// that happen after a specific action.
    func resetRecordedRequestURLs() {
        recordedRequestURLsLock.withLock { _recordedRequests.removeAll() }
    }

    typealias UnmatchedRequestHandler = @Sendable (URLRequest, String) throws -> Void

    /// An unmatched-request handler that throws `UnmatchedMockRequestError` with
    /// the formatted diagnostic instead of crashing the test process. Pass it as
    /// `onUnmatchedRequest`; the default (`nil`) crashes.
    static let throwOnUnmatchedRequest: UnmatchedRequestHandler = { request, diagnostic in
        throw UnmatchedMockRequestError(request: request, diagnostic: diagnostic)
    }

    let testName: String

    private let unmatchedRequestHandlerLock = NSLock()
    private var _onUnmatchedRequest: UnmatchedRequestHandler?

    /// Optional hook invoked when `data(for:)` receives an unmocked request.
    /// When `nil` (the default), `MockDataLoader` calls `fatalError` with the
    /// structured diagnostic so unexpected network requests fail CI loudly.
    var onUnmatchedRequest: UnmatchedRequestHandler? {
        get { unmatchedRequestHandlerLock.withLock { _onUnmatchedRequest } }
        set { unmatchedRequestHandlerLock.withLock { _onUnmatchedRequest = newValue } }
    }

    init(testName: String, onUnmatchedRequest: UnmatchedRequestHandler? = nil) {
        self.testName = testName
        self._onUnmatchedRequest = onUnmatchedRequest
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        // `URLSession.data(for:)` checks task cancellation before it sends anything: called from
        // an already-cancelled Task it throws `URLError.cancelled` (-999) and the request never
        // leaves the device. A mock that answers happily regardless is not a faster network, it's
        // a *different* one — and the difference hides an entire class of bug, in which cleanup
        // work is issued from a task that the cleanup itself just cancelled. Exactly that bug
        // shipped in the Live Activity unregister path (see `LiveActivityRegistry`) and the suite
        // was green throughout, because this line wasn't here.
        //
        // Deliberately ahead of `recordRequest`: a cancelled request is one the server never saw,
        // so a test asserting "the DELETE went out" must not be able to see it either.
        //
        // `URLError.cancelled`, not `CancellationError`: -999 is what production code actually
        // catches and branches on (`LiveActivityRegistry.serverConfirmedSubscriptionIsGone`
        // classifies it as transient), so throwing the tidier Swift error would let a test
        // disagree with the device about what happens next.
        if Task.isCancelled {
            throw URLError(.cancelled)
        }

        recordRequest(request)
        guard let response = matchResponse(to: request) else {
            let diagnostic = unmatchedRequestDiagnostic(for: request)
            if let handler = onUnmatchedRequest {
                try handler(request, diagnostic)
                throw UnmatchedMockRequestError(request: request, diagnostic: diagnostic)
            }
            fatalError(diagnostic)
        }

        if response.hangs {
            // The server never answers: suspend until the caller gives up and
            // cancels, the way a hung request does before its timeout, so a
            // test can hold one fetch hostage while the rest keep flowing.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
            }
            throw URLError(.cancelled)
        }

        if let error = response.error {
            throw error
        }

        let requestURLDescription = request.url?.absoluteString ?? "<nil URL>"

        guard let data = response.data else {
            fatalError("\(testName): Missing data to URL: \(requestURLDescription)")
        }

        guard let urlResponse = response.urlResponse else {
            fatalError("\(testName): Missing urlResponse to URL: \(requestURLDescription)")
        }

        return (data, urlResponse)
    }

    // MARK: - Response Mapping

    func matchResponse(to request: URLRequest) -> MockDataResponse? {
        let responses = mockResponsesLock.withLock { mockResponses }
        return responses.first { $0.matcher(request) }
    }

    func mock(
        data: Data,
        statusCode: Int = 200,
        contentType: String = "application/json",
        label: String? = nil,
        matcher: @escaping MockDataLoaderMatcher
    ) {
        let urlResponse = buildURLResponse(URL: URL(string: "https://mockdataloader.example.com")!, statusCode: statusCode, contentLength: data.count, contentType: contentType)
        let mockResponse = MockDataResponse(data: data, urlResponse: urlResponse, error: nil, matcher: matcher, label: label)
        mock(response: mockResponse)
    }

    func mock(
        URLString: String,
        with data: Data,
        headers: [String: String] = [:],
        matchQueryParameters: Bool = false,
        label: String? = nil
    ) {
        mock(
            url: URL(string: URLString)!,
            with: data,
            headers: headers,
            matchQueryParameters: matchQueryParameters,
            label: label
        )
    }

    func mock(
        url: URL,
        with data: Data,
        headers: [String: String] = [:],
        matchQueryParameters: Bool = false,
        label: String? = nil
    ) {
        let urlResponse = buildURLResponse(URL: url, statusCode: 200, contentLength: data.count, headers: headers)
        let mockResponse = MockDataResponse(
            data: data,
            urlResponse: urlResponse,
            error: nil,
            matcher: { request in
                Self.matches(request, expectedURL: url, matchQueryParameters: matchQueryParameters)
            },
            label: label,
            expectedURL: url
        )
        mock(response: mockResponse)
    }

    func mock(
        url: URL,
        queryItems: [URLQueryItem],
        with data: Data,
        statusCode: Int = 200,
        contentType: String = "application/json",
        headers: [String: String] = [:],
        label: String? = nil
    ) {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let mergedItems = (components?.queryItems ?? []) + queryItems
        components?.queryItems = mergedItems.isEmpty ? nil : mergedItems
        let expectedURL = components?.url ?? url

        let urlResponse = buildURLResponse(
            URL: expectedURL,
            statusCode: statusCode,
            contentLength: data.count,
            contentType: contentType,
            headers: headers
        )
        let mockResponse = MockDataResponse(
            data: data,
            urlResponse: urlResponse,
            error: nil,
            matcher: { request in
                Self.matches(request, expectedURL: expectedURL, matchQueryParameters: true)
            },
            label: label,
            expectedURL: expectedURL
        )
        mock(response: mockResponse)
    }

    func mock(response: MockDataResponse) {
        mockResponsesLock.withLock { mockResponses.append(response) }
    }

    /// Registers a request the mock never answers. `data(for:)` suspends until
    /// the caller cancels, like a download that hangs until its timeout.
    func mock(hangs matcher: @escaping MockDataLoaderMatcher, label: String? = nil) {
        mock(response: MockDataResponse(data: nil, urlResponse: nil, error: nil, matcher: matcher, hangs: true, label: label))
    }

    static func matches(_ request: URLRequest, expectedURL: URL, matchQueryParameters: Bool) -> Bool {
        guard let requestURL = request.url else { return false }
        guard requestURL.host?.lowercased() == expectedURL.host?.lowercased(),
              requestURL.path == expectedURL.path else {
            return false
        }
        guard matchQueryParameters else { return true }
        return normalizedQueryItems(from: requestURL) == normalizedQueryItems(from: expectedURL)
    }

    private static func normalizedQueryItems(from url: URL) -> [URLQueryItem] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.sorted { lhs, rhs in
            if lhs.name != rhs.name {
                return lhs.name < rhs.name
            }
            switch (lhs.value, rhs.value) {
            case (nil, .some):
                return true
            case (.some, nil):
                return false
            case (nil, nil):
                return false
            case let (l?, r?):
                return l < r
            }
        }
    }

    func removeMappedResponses() {
        mockResponsesLock.withLock { mockResponses.removeAll() }
    }

    /// Atomically replaces every mocked response with the ones registered in `register`.
    ///
    /// Use this instead of `removeMappedResponses()` + re-mocking when the test's
    /// `Application` may have background requests in flight: a separate clear-then-mock
    /// sequence leaves a window with no registered responses, and any request landing
    /// in that window hits `fatalError` and takes down the whole suite.
    func replaceMappedResponses(_ register: (MockDataLoader) -> Void) {
        let staging = MockDataLoader(testName: testName)
        register(staging)
        let newResponses = staging.mockResponsesLock.withLock { staging.mockResponses }
        mockResponsesLock.withLock { mockResponses = newResponses }
    }

    // MARK: - URL Response

    /// - parameter contentLength: Populates `Content-Length`, and therefore
    /// `HTTPURLResponse.expectedContentLength`. Omitting it leaves the header off and
    /// `expectedContentLength` at `NSURLResponseUnknownLength`, which no real server does —
    /// pass the mocked body's `count` so response-length checks in `APIService` see what
    /// they'd see in production.
    func buildURLResponse(URL: URL, statusCode: Int, contentLength: Int? = nil, contentType: String = "application/json", headers: [String: String] = [:]) -> HTTPURLResponse {
        var headerFields = headers.merging(["Content-Type": contentType]) { _, new in new }

        if let contentLength {
            headerFields["Content-Length"] = String(contentLength)
        }

        return HTTPURLResponse(url: URL, statusCode: statusCode, httpVersion: "2", headerFields: headerFields)!
    }

    // MARK: - Diagnostics

    /// Builds a structured diagnostic report for an unhandled request, including
    /// URL components, query parameter diffs against same-path stubs, nearest
    /// registered stubs, and recent recorded request history.
    func unmatchedRequestDiagnostic(for request: URLRequest) -> String {
        let responses = mockResponsesLock.withLock { mockResponses }
        let recorded = recordedRequestURLsLock.withLock { _recordedRequests }

        let method = request.httpMethod ?? "GET"
        let urlString = request.url?.absoluteString ?? "<nil URL>"
        var lines = [
            "[\(testName)] Unmocked request: \(method) \(urlString)",
            formatComponentsLine(for: request.url)
        ]

        let mismatchLines = formatQueryMismatchSection(for: request.url, responses: responses)
        if !mismatchLines.isEmpty {
            lines.append(contentsOf: mismatchLines)
        }

        lines.append(contentsOf: formatNearestStubsSection(for: request.url, responses: responses))
        lines.append(contentsOf: formatRecentRequestsSection(from: recorded))
        return lines.joined(separator: "\n")
    }

    private func formatComponentsLine(for url: URL?) -> String {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "Components: <unavailable>"
        }
        let scheme = components.scheme ?? "(none)"
        let host = components.host ?? "(none)"
        let path = components.path.isEmpty ? "(empty)" : components.path
        let query = components.query ?? "(none)"
        return "Components: scheme=\(scheme), host=\(host), path=\(path), query=\(query)"
    }

    private func formatQueryMismatchSection(for requestURL: URL?, responses: [MockDataResponse]) -> [String] {
        guard let requestURL else { return [] }
        let sameEndpointStubs = responses.filter { stub in
            guard let expectedURL = stub.expectedURL else { return false }
            return expectedURL.host?.lowercased() == requestURL.host?.lowercased()
                && expectedURL.path == requestURL.path
        }
        guard !sameEndpointStubs.isEmpty else { return [] }

        var lines = ["Query parameter mismatches (same host & path):"]
        for stub in sameEndpointStubs {
            guard let expectedURL = stub.expectedURL else { continue }
            lines.append("  - Stub: \(stub.diagnosticDescription)")
            let diffs = Self.queryParameterDiffs(expectedURL: expectedURL, actualURL: requestURL)
            if diffs.isEmpty {
                lines.append("      no query parameter differences (matcher rejected request)")
            } else {
                lines.append(contentsOf: diffs.map { "      \($0)" })
            }
        }
        return lines
    }

    private func formatNearestStubsSection(for requestURL: URL?, responses: [MockDataResponse]) -> [String] {
        guard !responses.isEmpty else {
            return ["Registered stubs (0): (none)"]
        }

        let ranked = responses.enumerated().sorted { lhs, rhs in
            let leftScore = Self.stubSimilarityScore(expectedURL: lhs.element.expectedURL, to: requestURL)
            let rightScore = Self.stubSimilarityScore(expectedURL: rhs.element.expectedURL, to: requestURL)
            if leftScore != rightScore {
                return leftScore > rightScore
            }
            return lhs.offset < rhs.offset
        }

        let maxDisplayed = 10
        var lines = ["Registered stubs (\(responses.count)):"]
        for (index, entry) in ranked.prefix(maxDisplayed).enumerated() {
            lines.append("  \(index + 1). \(entry.element.diagnosticDescription)")
        }
        if ranked.count > maxDisplayed {
            lines.append("  ... and \(ranked.count - maxDisplayed) more")
        }
        return lines
    }

    private func formatRecentRequestsSection(from recorded: [URLRequest]) -> [String] {
        guard !recorded.isEmpty else {
            return ["Recent recorded requests (0): (none)"]
        }

        let recent = Array(recorded.suffix(10))
        var lines = ["Recent recorded requests (\(recorded.count) total, showing last \(recent.count)):"]
        for (index, req) in recent.enumerated() {
            let method = req.httpMethod ?? "GET"
            let url = req.url?.absoluteString ?? "<nil URL>"
            lines.append("  \(index + 1). \(method) \(url)")
        }
        return lines
    }

    private static func queryParameterDiffs(expectedURL: URL, actualURL: URL) -> [String] {
        let expectedByName = groupedQueryValues(from: expectedURL)
        let actualByName = groupedQueryValues(from: actualURL)
        let allNames = Set(expectedByName.keys).union(actualByName.keys).sorted()

        var missing = [String]()
        var extra = [String]()
        var differing = [String]()

        for name in allNames {
            let expectedValues = expectedByName[name]
            let actualValues = actualByName[name]

            switch (expectedValues, actualValues) {
            case let (exp?, nil):
                missing.append(exp.map { "\(name)=\($0 ?? "<nil>")" }.joined(separator: ", "))
            case let (nil, act?):
                extra.append(act.map { "\(name)=\($0 ?? "<nil>")" }.joined(separator: ", "))
            case let (exp?, act?):
                if sortOptionalStrings(exp) != sortOptionalStrings(act) {
                    let expDesc = exp.map { $0 ?? "<nil>" }.joined(separator: ", ")
                    let actDesc = act.map { $0 ?? "<nil>" }.joined(separator: ", ")
                    differing.append("\(name) (expected: \(expDesc), got: \(actDesc))")
                }
            case (nil, nil):
                break
            }
        }

        var result = [String]()
        if !missing.isEmpty { result.append("missing: \(missing.joined(separator: ", "))") }
        if !extra.isEmpty { result.append("extra: \(extra.joined(separator: ", "))") }
        if !differing.isEmpty { result.append("differing: \(differing.joined(separator: ", "))") }
        return result
    }

    private static func groupedQueryValues(from url: URL) -> [String: [String?]] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var grouped = [String: [String?]]()
        for item in items {
            grouped[item.name, default: []].append(item.value)
        }
        return grouped
    }

    private static func sortOptionalStrings(_ values: [String?]) -> [String] {
        values.map { $0 ?? "\u{0}" }.sorted()
    }

    private static func stubSimilarityScore(expectedURL: URL?, to requestURL: URL?) -> Int {
        guard let expectedURL, let requestURL else { return 0 }
        var score = 0
        if expectedURL.host?.lowercased() == requestURL.host?.lowercased() {
            score += 4
        }
        if expectedURL.path == requestURL.path {
            score += 4
        } else {
            let expectedParts = expectedURL.pathComponents
            let actualParts = requestURL.pathComponents
            let sharedPrefix = zip(expectedParts, actualParts).prefix(while: { $0 == $1 }).count
            score += min(sharedPrefix, 3)
        }
        if expectedURL.scheme?.lowercased() == requestURL.scheme?.lowercased() {
            score += 1
        }
        return score
    }

    // MARK: - Description

    override var debugDescription: String {
        var descriptionBuilder = DebugDescriptionBuilder(baseDescription: super.debugDescription)
        descriptionBuilder.add(key: "mockResponses", value: mockResponsesLock.withLock { mockResponses })
        return descriptionBuilder.description
    }
}
