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
    observeTracking(track: apply, apply: { _ in })
}

/// Tracks only the `@Observable` properties read inside `track` and applies
/// the returned snapshot inside `apply` outside observation tracking, so
/// incidental property reads during UI updates do not create hidden subscriptions.
///
/// - Parameter appliesInitial: `false` to apply only changes, for a caller that
///   has already used the current value.
@MainActor
@discardableResult
func observeTracking<Value>(
    appliesInitial: Bool = true,
    track: @escaping @MainActor () -> Value,
    apply: @escaping @MainActor (Value) -> Void
) -> Task<Void, Never> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let initial = withObservationTracking {
        track()
    } onChange: {
        continuation.yield()
    }
    if appliesInitial {
        apply(initial)
    }
    return Task { @MainActor in
        for await _ in stream {
            guard !Task.isCancelled else { break }
            let next = withObservationTracking {
                track()
            } onChange: {
                continuation.yield()
            }
            apply(next)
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

extension NotificationCenter {
    /// Observes `name` scoped to `object` and runs `handler` on the main actor
    /// until the returned `Task` is cancelled.
    ///
    /// Uses `addObserver(forName:object:queue:using:)` so non-`Sendable` poster
    /// objects (such as `Formatters` and `UserDefaults`) can still be filtered by
    /// identity without requiring `Sendable`.
    @MainActor
    func observeOnMainActor(
        named name: Notification.Name,
        object: AnyObject?,
        handler: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let observer = addObserver(forName: name, object: object, queue: nil) { _ in
            continuation.yield()
        }
        return Task { @MainActor in
            defer { self.removeObserver(observer) }
            for await _ in stream {
                guard !Task.isCancelled else { break }
                handler()
            }
        }
    }
}
