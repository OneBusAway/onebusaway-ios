//
//  MemoizingCacheTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit

private actor CallCounter {
    private(set) var count = 0

    func increment() -> Int {
        count += 1
        return count
    }
}

private actor FetchGate<Value: Sendable> {
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Value, Error>?
    private var hasStarted = false
    private var pendingResult: Result<Value, Error>?

    func signalStartedAndWait() async throws -> Value {
        hasStarted = true
        startedContinuation?.resume()
        startedContinuation = nil

        if let pendingResult {
            self.pendingResult = nil
            return try pendingResult.get()
        }
        return try await withCheckedThrowingContinuation { continuation in
            releaseContinuation = continuation
        }
    }

    func waitUntilStarted() async {
        if hasStarted { return }
        await withCheckedContinuation { continuation in
            startedContinuation = continuation
        }
    }

    func resume(returning value: Value) {
        if let releaseContinuation {
            self.releaseContinuation = nil
            releaseContinuation.resume(returning: value)
        } else {
            pendingResult = .success(value)
        }
    }

    func resume(throwing error: Error) {
        if let releaseContinuation {
            self.releaseContinuation = nil
            releaseContinuation.resume(throwing: error)
        } else {
            pendingResult = .failure(error)
        }
    }
}

private struct StubFetchError: Error, Equatable {}

@Suite(.serialized)
struct MemoizingCacheTests {

    @Test func `Caches value after first fetch`() async throws {
        let cache = MemoizingCache<String, Int>()
        let counter = CallCounter()

        let first = try await cache.value(for: "route-40") {
            await counter.increment()
        }
        let second = try await cache.value(for: "route-40") {
            await counter.increment()
        }

        #expect(first == 1)
        #expect(second == 1)
        #expect(await counter.count == 1)
    }

    @Test func `Deduplicates concurrent in-flight fetches for the same key`() async throws {
        let cache = MemoizingCache<String, String>()
        let counter = CallCounter()
        let gate = FetchGate<String>()

        let firstTask = Task {
            try await cache.value(for: "shape-1") {
                _ = await counter.increment()
                return try await gate.signalStartedAndWait()
            }
        }
        await gate.waitUntilStarted()

        let secondTask = Task {
            try await cache.value(for: "shape-1") {
                _ = await counter.increment()
                return "unexpected"
            }
        }

        // Let the second caller suspend on the shared in-flight box before releasing.
        await Task.yield()
        await gate.resume(returning: "resolved-shape")

        let first = try await firstTask.value
        let second = try await secondTask.value

        #expect(first == "resolved-shape")
        #expect(second == "resolved-shape")
        #expect(await counter.count == 1)
    }

    @Test func `Does not cache failed fetch and allows retry`() async throws {
        let cache = MemoizingCache<String, String>()
        let counter = CallCounter()

        await #expect(throws: StubFetchError.self) {
            try await cache.value(for: "trip-1") {
                _ = await counter.increment()
                throw StubFetchError()
            }
        }

        let retried = try await cache.value(for: "trip-1") {
            _ = await counter.increment()
            return "recovered"
        }

        #expect(retried == "recovered")
        #expect(await counter.count == 2)
    }

    @Test func `Evicts least recently inserted entries beyond capacity`() async throws {
        let cache = MemoizingCache<String, Int>(capacity: 2)
        let counter = CallCounter()

        _ = try await cache.value(for: "a") { await counter.increment() }
        _ = try await cache.value(for: "b") { await counter.increment() }
        // Reading "a" does not change insertion order, so "a" is evicted when "c" is inserted.
        _ = try await cache.value(for: "a") { await counter.increment() }
        _ = try await cache.value(for: "c") { await counter.increment() }

        let bValue = try await cache.value(for: "b") { await counter.increment() }
        let cValue = try await cache.value(for: "c") { await counter.increment() }
        let refetchedA = try await cache.value(for: "a") { await counter.increment() }

        #expect(bValue == 2)
        #expect(cValue == 3)
        #expect(refetchedA == 4)
        #expect(await counter.count == 4)
    }

    @Test func `removeAll drops in-flight result so it cannot repopulate cache`() async throws {
        let cache = MemoizingCache<String, String>()
        let gate = FetchGate<String>()
        let counter = CallCounter()

        let staleTask = Task {
            try await cache.value(for: "k") {
                _ = await counter.increment()
                return try await gate.signalStartedAndWait()
            }
        }
        await gate.waitUntilStarted()

        await cache.removeAll()
        await gate.resume(returning: "stale")

        let staleValue = try await staleTask.value
        #expect(staleValue == "stale")

        let freshValue = try await cache.value(for: "k") {
            _ = await counter.increment()
            return "fresh"
        }
        #expect(freshValue == "fresh")
        #expect(await counter.count == 2)
    }

    @Test func `Superseded failing fetch does not clear newer in-flight entry`() async throws {
        let cache = MemoizingCache<String, String>()
        let staleGate = FetchGate<String>()
        let freshGate = FetchGate<String>()
        let counter = CallCounter()

        let staleTask = Task {
            try await cache.value(for: "k") {
                _ = await counter.increment()
                return try await staleGate.signalStartedAndWait()
            }
        }
        await staleGate.waitUntilStarted()

        await cache.removeAll()

        let freshTask = Task {
            try await cache.value(for: "k") {
                _ = await counter.increment()
                return try await freshGate.signalStartedAndWait()
            }
        }
        await freshGate.waitUntilStarted()

        await staleGate.resume(throwing: StubFetchError())
        await #expect(throws: StubFetchError.self) {
            try await staleTask.value
        }

        // Joining the key should still attach to freshTask rather than starting a third fetch.
        let joinedTask = Task {
            try await cache.value(for: "k") {
                _ = await counter.increment()
                return "unexpected-third"
            }
        }
        await Task.yield()
        await freshGate.resume(returning: "fresh")

        #expect(try await freshTask.value == "fresh")
        #expect(try await joinedTask.value == "fresh")
        #expect(await counter.count == 2)
    }

    @Test func `Zero capacity returns value without caching`() async throws {
        let cache = MemoizingCache<String, Int>(capacity: 0)
        let counter = CallCounter()

        let first = try await cache.value(for: "x") { await counter.increment() }
        let second = try await cache.value(for: "x") { await counter.increment() }

        #expect(first == 1)
        #expect(second == 2)
        #expect(await counter.count == 2)
    }
}
