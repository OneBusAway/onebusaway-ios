//
//  FakeStopsForAgencyFetcher.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
@testable import OBAKitCore

/// A region's server for `RegionStopSyncService` tests. Records each call as it
/// starts, answers from `answers`, and can hold one agency's answer until the
/// test releases it, optionally failing it then as a cancelled URLSession
/// request does.
actor FakeStopsForAgencyFetcher: StopsForAgencyFetching {
    private(set) var calls: [String] = []
    private(set) var isHolding = false

    private let agencyIDs: [String]
    private let maglev: Bool
    private var answers: [String: Result<StopsForAgencyResult, any Error>]
    private var routes: [String: Result<[Route], any Error>]
    private var heldRequest: String?
    private var heldFailure: (any Error)?
    private var heldCall: CheckedContinuation<Void, Never>?
    private var holdingWaiters: [CheckedContinuation<Void, Never>] = []

    /// An agency missing from `routes` runs none.
    init(agencyIDs: [String], maglev: Bool = false, answers: [String: Result<StopsForAgencyResult, any Error>], routes: [String: Result<[Route], any Error>] = [:]) {
        self.agencyIDs = agencyIDs
        self.maglev = maglev
        self.answers = answers
        self.routes = routes
    }

    /// Holds `agency`'s answer until `release()`. With `failure`, the held call
    /// then throws it instead of answering.
    func hold(agency: String, failingWith failure: (any Error)? = nil) {
        heldRequest = "stops \(agency)"
        heldFailure = failure
    }

    /// `hold(agency:)` for the agency's routes.
    func holdRoutes(agency: String) {
        heldRequest = "routes \(agency)"
    }

    /// Returns once a call is being held. Pair with a test time limit.
    func waitUntilHolding() async {
        if isHolding { return }
        await withCheckedContinuation { holdingWaiters.append($0) }
    }

    func release() {
        heldCall?.resume()
        heldCall = nil
    }

    func getAgencyIDs() async throws -> [String] {
        calls.append("agencies")
        return agencyIDs
    }

    func isMaglevServer() async throws -> Bool {
        calls.append("config")
        return maglev
    }

    func getStopsForAgency(id: String, ifNoneMatch etag: String?, ifModifiedSince lastModified: String?) async throws -> StopsForAgencyResult {
        var parts = ["stops", id]
        if let etag {
            parts.append("if-none-match \(etag)")
        }
        if let lastModified {
            parts.append("if-modified-since \(lastModified)")
        }
        calls.append(parts.joined(separator: " "))
        try await holdIfAsked("stops \(id)")
        guard let answer = answers[id] else {
            throw APIError.requestNotFound(HTTPURLResponse(url: URL(string: "https://www.example.com")!, statusCode: 404, httpVersion: "2", headerFields: ["Content-Type": "application/json"])!)
        }
        return try answer.get()
    }

    func getRoutesForAgency(id: String) async throws -> [Route] {
        calls.append("routes \(id)")
        try await holdIfAsked("routes \(id)")
        return try routes[id]?.get() ?? []
    }

    private func holdIfAsked(_ request: String) async throws {
        guard heldRequest == request else { return }
        heldRequest = nil
        isHolding = true
        holdingWaiters.forEach { $0.resume() }
        holdingWaiters.removeAll()
        await withCheckedContinuation { heldCall = $0 }
        isHolding = false
        if let heldFailure {
            throw heldFailure
        }
    }
}
