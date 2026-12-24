//
//  ChaosURLDataLoader.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import OBAKitCore

/// Deterministic network fault-injection wrapper around a `URLDataLoader`.
///
/// Injects latency, truncated payloads, HTTP error codes (including 429 `Retry-After`),
/// skewed `Date` headers, and transport errors in a repeatable sequence for
/// resilience testing of `RESTAPIService`, `ObacoAPIService`, and sync pipelines.
nonisolated final class ChaosURLDataLoader: NSObject, URLDataLoader, Sendable {

    enum Fault: Sendable {
        case delay(Duration)
        case httpError(statusCode: Int, headers: [String: String] = [:], body: Data = Data())
        case truncatedBody(keepBytes: Int)
        case overrideHeaders([String: String])
        case networkError(URLError.Code)
    }

    struct Rule: Sendable {
        let matcher: @Sendable (URLRequest) -> Bool
        let faults: [Fault]
        let repeatLastFault: Bool

        init(
            matcher: @escaping @Sendable (URLRequest) -> Bool = { _ in true },
            faults: [Fault],
            repeatLastFault: Bool = false
        ) {
            self.matcher = matcher
            self.faults = faults
            self.repeatLastFault = repeatLastFault
        }
    }

    struct Attempt: Sendable, Equatable {
        let url: URL?
        let attemptNumber: Int
    }

    private struct State: Sendable {
        var rules: [Rule] = []
        var attemptsPerURL: [String: Int] = [:]
        var recordedAttempts: [Attempt] = []
    }

    private let inner: URLDataLoader
    private let clock: any Clock<Duration>
    private let state = Mutex(State())

    init(inner: URLDataLoader, clock: any Clock<Duration> = ContinuousClock()) {
        self.inner = inner
        self.clock = clock
        super.init()
    }

    func addRule(_ rule: Rule) {
        state.withLock { $0.rules.append(rule) }
    }

    var attempts: [Attempt] {
        state.withLock { $0.recordedAttempts }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if Task.isCancelled {
            throw URLError(.cancelled)
        }

        let matchingFault = state.withLock { state -> Fault? in
            let key = request.url?.absoluteString ?? "<nil>"
            let nextCount = (state.attemptsPerURL[key] ?? 0) + 1
            state.attemptsPerURL[key] = nextCount
            state.recordedAttempts.append(Attempt(url: request.url, attemptNumber: nextCount))

            let matchedRule = state.rules.first { $0.matcher(request) }
            guard let rule = matchedRule, !rule.faults.isEmpty else {
                return nil
            }
            let faultIndex = nextCount - 1
            if faultIndex < rule.faults.count {
                return rule.faults[faultIndex]
            }
            return rule.repeatLastFault ? rule.faults.last : nil
        }

        if let fault = matchingFault {
            switch fault {
            case .delay(let duration):
                try await clock.sleep(for: duration)
                return try await inner.data(for: request)

            case .httpError(let statusCode, let headers, let body):
                let url = request.url ?? URL(string: "https://chaos.example.com")!
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
                return (body, response)

            case .networkError(let code):
                throw URLError(code)

            case .truncatedBody(let keepBytes):
                let (data, response) = try await inner.data(for: request)
                return (Data(data.prefix(max(0, keepBytes))), response)

            case .overrideHeaders(let overrides):
                let (data, response) = try await inner.data(for: request)
                guard let http = response as? HTTPURLResponse, let url = http.url ?? request.url else {
                    return (data, response)
                }
                var merged: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    if let keyStr = k as? String, let valStr = v as? String {
                        merged[keyStr] = valStr
                    }
                }
                for (k, v) in overrides {
                    merged[k] = v
                }
                let updated = HTTPURLResponse(
                    url: url,
                    statusCode: http.statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: merged
                )!
                return (data, updated)
            }
        }

        return try await inner.data(for: request)
    }
}
