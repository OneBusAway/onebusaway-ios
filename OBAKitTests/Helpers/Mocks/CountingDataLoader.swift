//
//  CountingDataLoader.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Wraps a `MockDataLoader`, counts how many times `data(for:)` is called, and inserts a
/// `Task.yield()` before forwarding so that concurrent tasks can interleave on `@MainActor`.
///
/// Used to assert how many requests a call made, such as a failed request not being retried.
/// A yield doesn't guarantee that a second call starts while the first is in flight, so a
/// test of an in-flight-load guard should hold the first request with `GatedDataLoader`.
// @unchecked Sendable: `callCount` is guarded by `callCountLock`.
class CountingDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
    let inner: MockDataLoader
    private var _callCount = 0
    private let callCountLock = NSLock()
    var callCount: Int { callCountLock.withLock { _callCount } }

    init(_ inner: MockDataLoader) { self.inner = inner }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        callCountLock.withLock { _callCount += 1 }
        await Task.yield()
        return try await inner.data(for: request)
    }
}
