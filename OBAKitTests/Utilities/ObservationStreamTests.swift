//
//  ObservationStreamTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import Testing
@testable import OBAKit

@MainActor
@Observable
private final class ObservedBox {
    var tracked: Int = 0
    var sideEffectOnly: Int = 0
}

@MainActor
@Suite(.serialized)
struct ObservationStreamTests {

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<500 {
            if condition() { return }
            await Task.yield()
        }
    }

    @Test func `observeTracking applies initial value by default and reacts to changes`() async {
        let model = ObservedBox()
        var received: [Int] = []

        let task = observeTracking(
            track: { model.tracked },
            apply: { value in received.append(value) }
        )
        defer { task.cancel() }

        #expect(received == [0])

        model.tracked = 1
        await waitUntil { received.count == 2 }
        #expect(received == [0, 1])

        model.tracked = 2
        await waitUntil { received.count == 3 }
        #expect(received == [0, 1, 2])
    }

    @Test func `observeTracking skips initial apply when appliesInitial is false`() async {
        let model = ObservedBox()
        var received: [Int] = []

        let task = observeTracking(
            appliesInitial: false,
            track: { model.tracked },
            apply: { value in received.append(value) }
        )
        defer { task.cancel() }

        #expect(received.isEmpty)

        model.tracked = 5
        await waitUntil { received == [5] }
        #expect(received == [5])
    }

    @Test func `observeTracking ignores properties read only inside apply`() async {
        let model = ObservedBox()
        var trackedSnapshots: [Int] = []
        var applyCount = 0

        let task = observeTracking(
            track: { model.tracked },
            apply: { value in
                _ = model.sideEffectOnly
                applyCount += 1
                trackedSnapshots.append(value)
            }
        )
        defer { task.cancel() }

        #expect(applyCount == 1)

        // Mutating an untracked property read only in apply must not re-fire observation.
        model.sideEffectOnly = 99
        for _ in 0..<20 { await Task.yield() }
        #expect(applyCount == 1)

        model.tracked = 7
        await waitUntil { applyCount == 2 }
        #expect(trackedSnapshots == [0, 7])
    }

    @Test func `observeTracking stops applying after cancellation`() async {
        let model = ObservedBox()
        var received: [Int] = []

        let task = observeTracking {
            received.append(model.tracked)
        }

        #expect(received == [0])
        task.cancel()
        for _ in 0..<10 { await Task.yield() }

        model.tracked = 42
        for _ in 0..<20 { await Task.yield() }
        #expect(received == [0])
    }

    @Test func `AsyncEventBroadcaster delivers events to multiple listeners in order`() async {
        let broadcaster = AsyncEventBroadcaster<String>()
        let firstStream = broadcaster.stream()
        let secondStream = broadcaster.stream()

        let firstTask = Task {
            var values: [String] = []
            for await value in firstStream { values.append(value) }
            return values
        }
        let secondTask = Task {
            var values: [String] = []
            for await value in secondStream { values.append(value) }
            return values
        }

        await Task.yield()
        broadcaster.send("first")
        broadcaster.send("second")
        broadcaster.finish()

        #expect(await firstTask.value == ["first", "second"])
        #expect(await secondTask.value == ["first", "second"])
    }

    @Test func `AsyncEventBroadcaster ignores sends after finish and isolates cancelled listeners`() async {
        let broadcaster = AsyncEventBroadcaster<Int>()
        let cancelledStream = broadcaster.stream()
        let activeStream = broadcaster.stream()

        let cancelledTask = Task {
            var values: [Int] = []
            for await value in cancelledStream { values.append(value) }
            return values
        }
        let activeTask = Task {
            var values: [Int] = []
            for await value in activeStream { values.append(value) }
            return values
        }

        await Task.yield()
        cancelledTask.cancel()
        for _ in 0..<10 { await Task.yield() }

        broadcaster.send(1)
        broadcaster.send(2)
        broadcaster.finish()
        broadcaster.send(3)

        #expect(await activeTask.value == [1, 2])
        _ = await cancelledTask.value
    }

    @Test func `observeOnMainActor filters by poster identity and stops after cancellation`() async {
        let center = NotificationCenter()
        let name = Notification.Name("ObservationStreamTests.observeOnMainActor")
        let target = NSObject()
        let other = NSObject()
        var received = 0

        let task = center.observeOnMainActor(named: name, object: target) {
            received += 1
        }

        center.post(name: name, object: other)
        center.post(name: name, object: nil)
        for _ in 0..<20 { await Task.yield() }
        #expect(received == 0)

        center.post(name: name, object: target)
        await waitUntil { received == 1 }
        #expect(received == 1)

        task.cancel()
        await task.value

        center.post(name: name, object: target)
        for _ in 0..<20 { await Task.yield() }
        #expect(received == 1)
    }
}
