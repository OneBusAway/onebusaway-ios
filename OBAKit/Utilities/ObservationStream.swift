//
//  ObservationStream.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation

/// Runs `apply` immediately on the main actor and re-runs it whenever any
/// `@Observable` property read during the previous execution changes, until the
/// returned `Task` is cancelled.
@MainActor
@discardableResult
func observeTracking(
    _ apply: @escaping @MainActor () -> Void
) -> Task<Void, Never> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    withObservationTracking {
        apply()
    } onChange: {
        continuation.yield()
    }
    return Task { @MainActor in
        for await _ in stream {
            guard !Task.isCancelled else { break }
            withObservationTracking {
                apply()
            } onChange: {
                continuation.yield()
            }
        }
        continuation.finish()
    }
}

/// Multi-listener `@MainActor` `AsyncStream` broadcaster for one-shot VM events.
@MainActor
final class AsyncEventBroadcaster<Element: Sendable> {
    private var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]

    func stream() -> AsyncStream<Element> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Element>.makeStream()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.continuations.removeValue(forKey: id)
            }
        }
        return stream
    }

    func send(_ element: Element) {
        for continuation in continuations.values {
            continuation.yield(element)
        }
    }

    func finish() {
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }
}
