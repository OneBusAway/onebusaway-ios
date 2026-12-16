//
//  PathGatedMockDataLoader.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// A `MockDataLoader` that holds each request whose path contains `pathSubstring`
/// at `gate`, with its response already loaded, until the test releases it. Gating
/// can be switched off and on, so a test can let some requests to the same path
/// through and hold others.
nonisolated final class PathGatedMockDataLoader: MockDataLoader, @unchecked Sendable {
    let gate = PathRequestGate()
    private let lock = NSLock()
    private let gatedPathSubstring: String
    private var gatingEnabled: Bool

    init(testName: String, gating pathSubstring: String, gateInitially: Bool) {
        self.gatedPathSubstring = pathSubstring
        self.gatingEnabled = gateInitially
        super.init(testName: testName)
    }

    func setGatingEnabled(_ enabled: Bool) {
        lock.withLock { gatingEnabled = enabled }
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let result = try await super.data(for: request)
        let shouldGate = lock.withLock { gatingEnabled }
        if shouldGate, request.url?.path.contains(gatedPathSubstring) == true {
            await gate.enterAndWait()
        }
        return result
    }
}

/// Holds callers of `enterAndWait()` until `release()`, and lets a test wait until
/// the first one arrives. Once released, it stays open.
nonisolated final class PathRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if released { return true }
                releaseWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if entered { return true }
                enteredWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func release() {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }
    }
}
