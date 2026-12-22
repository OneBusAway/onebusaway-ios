//
//  LiveActivityCompletionTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct LiveActivityCompletionTests {
    private let baseTime = Date(timeIntervalSince1970: 1_700_000_000)

    private func arrival(offset: Int) -> TripAttributes.ContentState.ArrivalInfo {
        TripAttributes.ContentState.ArrivalInfo(
            departureTime: Int(baseTime.timeIntervalSince1970) + offset,
            scheduleStatus: .onTime,
            scheduleDeviation: 0,
            isArrival: false
        )
    }

    @Test func `Lifecycle policy transitions active to stale to completed`() {
        let policy = LiveActivityLifecyclePolicy(
            completionGraceInterval: 120,
            dismissalDelay: 300,
            maxStaleDuration: 1800
        )
        let state = TripAttributes.ContentState(arrivals: [arrival(offset: 60)])

        #expect(policy.evaluate(contentState: state, lastUpdateAt: baseTime, now: baseTime) == .active)

        // 30s after departure: inside 120s grace -> stale
        let at90 = baseTime.addingTimeInterval(90)
        #expect(policy.evaluate(contentState: state, lastUpdateAt: baseTime, now: at90) == .stale(staleSince: baseTime.addingTimeInterval(60)))

        // 120s after departure -> completed with dismissal delay
        let at180 = baseTime.addingTimeInterval(180)
        #expect(policy.evaluate(contentState: state, lastUpdateAt: baseTime, now: at180) == .completed(dismissAt: at180.addingTimeInterval(300)))
    }

    @Test func `Auto-end fires onEnd after dismissalDelay via TestClock and cancels on fresh arrival`() async throws {
        let clock = TestClock()
        let policy = LiveActivityLifecyclePolicy(completionGraceInterval: 60, dismissalDelay: 300, maxStaleDuration: 1800)

        let appliedStates = Mutex<[TripAttributes.ContentState]>([])
        let endedIDs = Mutex<[String]>([])

        let coalescer = LiveActivityUpdateCoalescer(clock: clock, lifecyclePolicy: policy) { _, state in
            appliedStates.withLock { $0.append(state) }
        }

        let elapsed = TripAttributes.ContentState(arrivals: [arrival(offset: -120)])
        let decision = await coalescer.evaluateAndScheduleAutoEnd(
            activityID: "act-1",
            contentState: elapsed,
            lastUpdateAt: baseTime.addingTimeInterval(-120),
            now: baseTime
        ) { id in
            endedIDs.withLock { $0.append(id) }
        }

        #expect(decision == .completed(dismissAt: baseTime.addingTimeInterval(300)))
        await poll(until: { !appliedStates.withLock { $0.isEmpty } }, timeout: .seconds(5), "Completion state never applied")
        await clock.waitForSleepers(count: 1)
        #expect(endedIDs.withLock { $0.isEmpty })

        clock.advance(by: .seconds(300))
        await poll(until: { endedIDs.withLock { $0 == ["act-1"] } }, timeout: .seconds(5), "Auto-end callback never fired")
        var cleanedUp = false
        for _ in 0..<200 {
            if !(await coalescer.hasScheduledAutoEnd(activityID: "act-1")) {
                cleanedUp = true
                break
            }
            await Task.yield()
        }
        #expect(cleanedUp, "Finished auto-end task was not removed")

        // Scheduling active arrival cancels pending auto-end.
        let decision2 = await coalescer.evaluateAndScheduleAutoEnd(
            activityID: "act-2",
            contentState: elapsed,
            lastUpdateAt: baseTime.addingTimeInterval(-120),
            now: baseTime
        ) { id in
            endedIDs.withLock { $0.append(id) }
        }
        #expect(decision2 == .completed(dismissAt: baseTime.addingTimeInterval(300)))
        await clock.waitForSleepers(count: 1)

        let active = TripAttributes.ContentState(arrivals: [arrival(offset: 600)])
        await coalescer.schedule(activityID: "act-2", state: active, now: baseTime)
        #expect(!(await coalescer.hasScheduledAutoEnd(activityID: "act-2")))
        await clock.waitForSleepers(count: 0)

        clock.advance(by: .seconds(400))
        // Let any erroneously resumed task execute before asserting.
        await poll(until: { appliedStates.withLock { $0.last == active } }, timeout: .seconds(5), "Active state never applied")
        #expect(endedIDs.withLock { $0 == ["act-1"] })
    }

    @Test func `Queued completion state is superseded by newer active state in same drain`() async {
        let clock = TestClock()
        let policy = LiveActivityLifecyclePolicy(completionGraceInterval: 60, dismissalDelay: 300, maxStaleDuration: 1800)
        let appliedStates = Mutex<[TripAttributes.ContentState]>([])

        let coalescer = LiveActivityUpdateCoalescer(clock: clock, lifecyclePolicy: policy) { _, state in
            appliedStates.withLock { $0.append(state) }
        }

        let elapsed = TripAttributes.ContentState(arrivals: [arrival(offset: -120)])
        let active = TripAttributes.ContentState(arrivals: [arrival(offset: 600)])

        await coalescer.evaluateAndScheduleAutoEnd(
            activityID: "act-serial",
            contentState: elapsed,
            lastUpdateAt: baseTime.addingTimeInterval(-120),
            now: baseTime
        ) { _ in }
        await coalescer.schedule(activityID: "act-serial", state: active, now: baseTime)

        await poll(until: { appliedStates.withLock { $0.last == active } }, timeout: .seconds(5), "Active state did not finish as latest applied state")
        #expect(!(await coalescer.hasScheduledAutoEnd(activityID: "act-serial")))
    }

    @Test func `Repeated completed evaluation keeps original auto-end deadline and completion state`() async throws {
        let clock = TestClock()
        let policy = LiveActivityLifecyclePolicy(completionGraceInterval: 60, dismissalDelay: 300, maxStaleDuration: 1800)

        let appliedStates = Mutex<[TripAttributes.ContentState]>([])
        let endedIDs = Mutex<[String]>([])

        let coalescer = LiveActivityUpdateCoalescer(clock: clock, lifecyclePolicy: policy) { _, state in
            appliedStates.withLock { $0.append(state) }
        }

        let elapsed = TripAttributes.ContentState(arrivals: [arrival(offset: -120)])
        let firstDecision = await coalescer.evaluateAndScheduleAutoEnd(
            activityID: "act-repeat",
            contentState: elapsed,
            lastUpdateAt: baseTime.addingTimeInterval(-120),
            now: baseTime
        ) { id in
            endedIDs.withLock { $0.append(id) }
        }

        #expect(firstDecision == .completed(dismissAt: baseTime.addingTimeInterval(300)))
        await poll(until: { !appliedStates.withLock { $0.isEmpty } }, timeout: .seconds(5), "Completion state never applied")
        await clock.waitForSleepers(count: 1)

        clock.advance(by: .seconds(100))

        let secondDecision = await coalescer.evaluateAndScheduleAutoEnd(
            activityID: "act-repeat",
            contentState: elapsed,
            lastUpdateAt: baseTime.addingTimeInterval(-120),
            now: baseTime.addingTimeInterval(100)
        ) { id in
            endedIDs.withLock { $0.append(id) }
        }

        #expect(secondDecision == .completed(dismissAt: baseTime.addingTimeInterval(400)))
        await clock.waitForSleepers(count: 1)
        #expect(endedIDs.withLock { $0.isEmpty })

        // Advance the remaining 200s (300s total from the first call, 200s from the second).
        clock.advance(by: .seconds(200))
        await poll(until: { endedIDs.withLock { $0 == ["act-repeat"] } }, timeout: .seconds(5), "Original auto-end deadline did not fire")
        #expect(appliedStates.withLock { $0 == [policy.completionContentState()] })

        var cleanedUp = false
        for _ in 0..<200 {
            if !(await coalescer.hasScheduledAutoEnd(activityID: "act-repeat")) {
                cleanedUp = true
                break
            }
            await Task.yield()
        }
        #expect(cleanedUp, "Finished auto-end task was not removed")
    }

    @Test func `Stale refresh while auto-end is armed restores completion state without resetting deadline`() async throws {
        let clock = TestClock()
        let policy = LiveActivityLifecyclePolicy(completionGraceInterval: 60, dismissalDelay: 300, maxStaleDuration: 1800)
        let completion = policy.completionContentState()
        let appliedStates = Mutex<[TripAttributes.ContentState]>([])
        let endedIDs = Mutex<[String]>([])
        let coalescer = LiveActivityUpdateCoalescer(clock: clock, lifecyclePolicy: policy) { _, state in
            appliedStates.withLock { $0.append(state) }
        }
        let elapsed = TripAttributes.ContentState(arrivals: [arrival(offset: -120)])
        let stale = TripAttributes.ContentState(arrivals: [arrival(offset: -30)])
        let lastUpdate = baseTime.addingTimeInterval(-120)
        let onEnd: LiveActivityUpdateCoalescer.EndActivity = { id in endedIDs.withLock { $0.append(id) } }

        await coalescer.evaluateAndScheduleAutoEnd(activityID: "act-stale-reapply", contentState: elapsed, lastUpdateAt: lastUpdate, now: baseTime, onEnd: onEnd)
        await poll(until: { appliedStates.withLock { $0 == [completion] } }, timeout: .seconds(5), "Initial completion state never applied")
        await clock.waitForSleepers(count: 1)

        // A stale refresh keeps the timer armed but overwrites the displayed content.
        clock.advance(by: .seconds(60))
        await coalescer.schedule(activityID: "act-stale-reapply", state: stale, now: baseTime)
        await poll(until: { appliedStates.withLock { $0 == [completion, stale] } }, timeout: .seconds(5), "Stale state never applied")
        #expect(await coalescer.hasScheduledAutoEnd(activityID: "act-stale-reapply"))

        // Next completed evaluation restores completion content without resetting the deadline.
        clock.advance(by: .seconds(40))
        await coalescer.evaluateAndScheduleAutoEnd(activityID: "act-stale-reapply", contentState: elapsed, lastUpdateAt: lastUpdate, now: baseTime.addingTimeInterval(100), onEnd: onEnd)
        await poll(until: { appliedStates.withLock { $0 == [completion, stale, completion] } }, timeout: .seconds(5), "Completion state was not restored")
        await clock.waitForSleepers(count: 1)

        // Another completed evaluation right after should not re-enqueue completion again.
        clock.advance(by: .seconds(50))
        await coalescer.evaluateAndScheduleAutoEnd(activityID: "act-stale-reapply", contentState: elapsed, lastUpdateAt: lastUpdate, now: baseTime.addingTimeInterval(150), onEnd: onEnd)
        #expect(endedIDs.withLock { $0.isEmpty })

        // Remaining 150s reaches the original 300s deadline from the first call.
        clock.advance(by: .seconds(150))
        await poll(until: { endedIDs.withLock { $0 == ["act-stale-reapply"] } }, timeout: .seconds(5), "Original auto-end deadline did not fire")
        #expect(appliedStates.withLock { $0 == [completion, stale, completion] })

        var cleanedUp = false
        for _ in 0..<200 {
            if !(await coalescer.hasScheduledAutoEnd(activityID: "act-stale-reapply")) {
                cleanedUp = true
                break
            }
            await Task.yield()
        }
        #expect(cleanedUp, "Finished auto-end task was not removed")
    }

    @Test func `Stale promote keeps armed auto-end and clears completion marker`() async throws {
        let clock = TestClock()
        let policy = LiveActivityLifecyclePolicy(completionGraceInterval: 60, dismissalDelay: 300, maxStaleDuration: 1800)
        let completion = policy.completionContentState()
        let appliedStates = Mutex<[TripAttributes.ContentState]>([])
        let promotedStates = Mutex<[TripAttributes.ContentState]>([])
        let endedIDs = Mutex<[String]>([])
        let coalescer = LiveActivityUpdateCoalescer(
            clock: clock,
            lifecyclePolicy: policy,
            promote: { _, state in promotedStates.withLock { $0.append(state) } },
            apply: { _, state in appliedStates.withLock { $0.append(state) } }
        )
        let elapsed = TripAttributes.ContentState(arrivals: [arrival(offset: -120)])
        let stale = TripAttributes.ContentState(arrivals: [arrival(offset: -30)])
        let lastUpdate = baseTime.addingTimeInterval(-120)
        let onEnd: LiveActivityUpdateCoalescer.EndActivity = { id in endedIDs.withLock { $0.append(id) } }

        await coalescer.evaluateAndScheduleAutoEnd(activityID: "act-promo", contentState: elapsed, lastUpdateAt: lastUpdate, now: baseTime, onEnd: onEnd)
        await poll(until: { appliedStates.withLock { $0 == [completion] } }, timeout: .seconds(5), "Initial completion state never applied")
        await clock.waitForSleepers(count: 1)

        clock.advance(by: .seconds(60))
        await coalescer.promote(activityID: "act-promo", state: stale, now: baseTime)
        await poll(until: { promotedStates.withLock { $0 == [stale] } }, timeout: .seconds(5), "Stale promote never applied")
        #expect(await coalescer.hasScheduledAutoEnd(activityID: "act-promo"))

        await coalescer.evaluateAndScheduleAutoEnd(activityID: "act-promo", contentState: elapsed, lastUpdateAt: lastUpdate, now: baseTime.addingTimeInterval(60), onEnd: onEnd)
        await poll(until: { appliedStates.withLock { $0 == [completion, completion] } }, timeout: .seconds(5), "Completion state was not restored after stale promote")

        clock.advance(by: .seconds(240))
        await poll(until: { endedIDs.withLock { $0 == ["act-promo"] } }, timeout: .seconds(5), "Original auto-end deadline did not fire")
    }

    @Test(.timeLimit(.minutes(1))) func `Active promote cancels auto-end and supersedes queued completion in same drain`() async throws {
        let clock = TestClock()
        let policy = LiveActivityLifecyclePolicy(completionGraceInterval: 60, dismissalDelay: 300, maxStaleDuration: 1800)
        let appliedStates = Mutex<[TripAttributes.ContentState]>([])
        let promotedStates = Mutex<[TripAttributes.ContentState]>([])
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let coalescer = LiveActivityUpdateCoalescer(
            clock: clock,
            lifecyclePolicy: policy,
            promote: { _, state in promotedStates.withLock { $0.append(state) } },
            apply: { _, state in
                appliedStates.withLock { $0.append(state) }
                started.continuation.yield()
                for await _ in gate.stream { break }
            }
        )
        let stale = TripAttributes.ContentState(arrivals: [arrival(offset: -30)])
        let elapsed = TripAttributes.ContentState(arrivals: [arrival(offset: -120)])
        let active = TripAttributes.ContentState(arrivals: [arrival(offset: 600)])

        await coalescer.schedule(activityID: "act-promo-active", state: stale, now: baseTime)
        for await _ in started.stream { break }

        await coalescer.evaluateAndScheduleAutoEnd(activityID: "act-promo-active", contentState: elapsed, lastUpdateAt: baseTime.addingTimeInterval(-120), now: baseTime) { _ in }
        await coalescer.promote(activityID: "act-promo-active", state: active, now: baseTime)
        gate.continuation.yield()
        gate.continuation.finish()

        await poll(until: { promotedStates.withLock { $0 == [active] } }, timeout: .seconds(5), "Active promote never applied")
        #expect(appliedStates.withLock { $0 == [stale] })
        #expect(!(await coalescer.hasScheduledAutoEnd(activityID: "act-promo-active")))
    }

    @Test func `Scheduled completion state while auto-end is armed prevents duplicate enqueue`() async throws {
        let clock = TestClock()
        let policy = LiveActivityLifecyclePolicy(completionGraceInterval: 60, dismissalDelay: 300, maxStaleDuration: 1800)
        let completion = policy.completionContentState()
        let appliedStates = Mutex<[TripAttributes.ContentState]>([])
        let endedIDs = Mutex<[String]>([])
        let coalescer = LiveActivityUpdateCoalescer(clock: clock, lifecyclePolicy: policy) { _, state in
            appliedStates.withLock { $0.append(state) }
        }
        let elapsed = TripAttributes.ContentState(arrivals: [arrival(offset: -120)])
        let stale = TripAttributes.ContentState(arrivals: [arrival(offset: -30)])
        let lastUpdate = baseTime.addingTimeInterval(-120)
        let onEnd: LiveActivityUpdateCoalescer.EndActivity = { id in endedIDs.withLock { $0.append(id) } }

        await coalescer.evaluateAndScheduleAutoEnd(activityID: "act-empty", contentState: elapsed, lastUpdateAt: lastUpdate, now: baseTime, onEnd: onEnd)
        await poll(until: { appliedStates.withLock { $0 == [completion] } }, timeout: .seconds(5), "Initial completion state never applied")
        await clock.waitForSleepers(count: 1)

        await coalescer.schedule(activityID: "act-empty", state: stale, now: baseTime)
        await poll(until: { appliedStates.withLock { $0 == [completion, stale] } }, timeout: .seconds(5), "Stale state never applied")

        // Scheduling empty completion state sets the marker so the next .completed check skips re-enqueue.
        await coalescer.schedule(activityID: "act-empty", state: completion, now: baseTime)
        await poll(until: { appliedStates.withLock { $0 == [completion, stale, completion] } }, timeout: .seconds(5), "Scheduled completion state never applied")

        await coalescer.evaluateAndScheduleAutoEnd(activityID: "act-empty", contentState: elapsed, lastUpdateAt: lastUpdate, now: baseTime.addingTimeInterval(60), onEnd: onEnd)
        clock.advance(by: .seconds(300))
        await poll(until: { endedIDs.withLock { $0 == ["act-empty"] } }, timeout: .seconds(5), "Auto-end deadline did not fire")
        #expect(appliedStates.withLock { $0 == [completion, stale, completion] })
    }
}
