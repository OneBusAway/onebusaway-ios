//
//  StopArrivalsPoller.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

/// Tracks consecutive fetch failures and recent success/failure oscillations so
/// pollers throttle flapping connections and back off exponentially on errors.
struct PollingStabilityTracker: Equatable, Sendable {
    private(set) var consecutiveErrors: Int = 0
    private var recentOutcomes: [Bool] = []

    var isFlapping: Bool {
        guard recentOutcomes.count >= 3 else { return false }
        if recentOutcomes.suffix(3).allSatisfy({ $0 }) {
            return false
        }
        var transitions = 0
        for idx in 1..<recentOutcomes.count where recentOutcomes[idx] != recentOutcomes[idx - 1] {
            transitions += 1
        }
        return transitions >= 2
    }

    mutating func recordSuccess() {
        consecutiveErrors = 0
        appendOutcome(true)
    }

    mutating func recordFailure() {
        consecutiveErrors += 1
        appendOutcome(false)
    }

    mutating func resetConsecutiveErrors() {
        consecutiveErrors = 0
    }

    private mutating func appendOutcome(_ succeeded: Bool) {
        recentOutcomes.append(succeeded)
        if recentOutcomes.count > 6 {
            recentOutcomes.removeFirst(recentOutcomes.count - 6)
        }
    }
}

/// Scene lifecycle phases for adapting poller cadence.
public enum PollerScenePhase: Sendable {
    case active
    case inactive
    case background

    var isForeground: Bool {
        switch self {
        case .active:
            return true
        case .inactive, .background:
            return false
        }
    }
}

/// A periodic arrivals stream for a single stop, built atop `BookmarkArrivalsLoader`.
///
/// Designed to drive a stop details screen: emits an initial fetch immediately on subscription,
/// then fetches again on every tick of `clock`.
///
/// Supports power-aware and lifecycle-adaptive polling:
/// - Scales cadence interval by `lowPowerMultiplier` when Low Power Mode is active.
/// - Pauses polling when the scene transitions to background and resumes with an immediate fetch on foregrounding.
/// - Supports an external pull-to-refresh signal to trigger an immediate fetch without waiting for the timer.
public struct StopArrivalsPoller: Sendable {

    public let minutesAfter: UInt
    private let savedArrivals: SavedArrivalsStore?
    private let agencyTimeZoneProvider: AgencyTimeZoneProvider?
    private let maxSavedArrivalsAge: TimeInterval?
    private let maxSavedScheduleAge: TimeInterval?
    private let now: @Sendable () -> Date

    public static let watchDefault = StopArrivalsPoller(
        savedArrivals: .appDefault,
        agencyTimeZoneProvider: .shared,
        maxSavedArrivalsAge: SavedArrivalsStore.defaultMaxArrivalsAge,
        maxSavedScheduleAge: SavedArrivalsStore.defaultMaxScheduleAge
    )

    /// Test-only hook, called with the coordinator `arrivals(for:...)` creates.
    /// A test can use it to observe the coordinator the poller actually built —
    /// for example, waiting for it to reach its background wait — without
    /// bypassing the `initialScenePhase` seeding the coordinator is created
    /// with. Production code never sets it.
    var onCoordinatorCreated: (@Sendable (PollerCoordinator) -> Void)?

    public init(
        minutesAfter: UInt = 60,
        savedArrivals: SavedArrivalsStore? = nil,
        agencyTimeZoneProvider: AgencyTimeZoneProvider? = nil,
        maxSavedArrivalsAge: TimeInterval? = nil,
        maxSavedScheduleAge: TimeInterval? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.minutesAfter = minutesAfter
        self.savedArrivals = savedArrivals
        self.agencyTimeZoneProvider = agencyTimeZoneProvider
        self.maxSavedArrivalsAge = maxSavedArrivalsAge
        self.maxSavedScheduleAge = maxSavedScheduleAge
        self.now = now
        self.onCoordinatorCreated = nil
    }

    private func makeLoader() -> BookmarkArrivalsLoader {
        BookmarkArrivalsLoader(
            minutesAfter: minutesAfter,
            savedArrivals: savedArrivals,
            agencyTimeZoneProvider: agencyTimeZoneProvider,
            maxSavedArrivalsAge: maxSavedArrivalsAge,
            maxSavedScheduleAge: maxSavedScheduleAge,
            now: now
        )
    }

    /// Returns an `AsyncStream` delivering arrivals updates on every tick of `clock`.
    ///
    /// `initialScenePhase` seeds the coordinator so a poll started while
    /// backgrounded begins paused instead of racing the first forwarded phase
    /// value and fetching once while backgrounded.
    ///
    /// Pass fresh `scenePhaseStream` / `refreshSignal` streams on every call:
    /// cancelling the poller ends the iteration of the streams it was given,
    /// and an `AsyncStream` whose iteration was cancelled cannot be iterated
    /// again, so a stream must never be reused across a retry().
    public func arrivals(
        for stopID: StopID,
        every interval: Duration,
        using apiService: RESTAPIService,
        clock: any Clock<Duration> & Sendable = ContinuousClock(),
        powerStateProvider: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        lowPowerMultiplier: Double = 2.0,
        scenePhaseStream: AsyncStream<PollerScenePhase>? = nil,
        refreshSignal: AsyncStream<Void>? = nil,
        notificationCenter: NotificationCenter = .default,
        initialScenePhase: PollerScenePhase = .active,
        cadenceResolver: (@Sendable (_ isLowPower: Bool, _ consecutiveErrors: Int, _ isFlapping: Bool) -> Duration)? = nil,
        recomputesSleepOnPowerChange: Bool = false,
        networkPathPolicy: NetworkPathPolicy? = nil
    ) -> AsyncStream<Result<[ArrivalDeparture], Error>> {
        let coordinator = PollerCoordinator(
            initialForeground: initialScenePhase.isForeground,
            isLowPower: powerStateProvider()
        )
        onCoordinatorCreated?(coordinator)
        return arrivals(
            for: stopID,
            every: interval,
            using: apiService,
            clock: clock,
            powerStateProvider: powerStateProvider,
            lowPowerMultiplier: lowPowerMultiplier,
            scenePhaseStream: scenePhaseStream,
            refreshSignal: refreshSignal,
            notificationCenter: notificationCenter,
            coordinator: coordinator,
            cadenceResolver: cadenceResolver,
            recomputesSleepOnPowerChange: recomputesSleepOnPowerChange,
            networkPathPolicy: networkPathPolicy
        )
    }

    func arrivals(
        for stopID: StopID,
        every interval: Duration,
        using apiService: RESTAPIService,
        clock: any Clock<Duration> & Sendable,
        powerStateProvider: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        lowPowerMultiplier: Double = 2.0,
        scenePhaseStream: AsyncStream<PollerScenePhase>? = nil,
        refreshSignal: AsyncStream<Void>? = nil,
        notificationCenter: NotificationCenter = .default,
        coordinator: PollerCoordinator,
        cadenceResolver: (@Sendable (_ isLowPower: Bool, _ consecutiveErrors: Int, _ isFlapping: Bool) -> Duration)? = nil,
        recomputesSleepOnPowerChange: Bool = false,
        networkPathPolicy: NetworkPathPolicy? = nil
    ) -> AsyncStream<Result<[ArrivalDeparture], Error>> {
        let loader = makeLoader()
        let request = BookmarkArrivalsRequest(stopID: stopID)

        let (stream, continuation) = AsyncStream<Result<[ArrivalDeparture], Error>>.makeStream()

        let task = Task {
            let (powerChanges, powerChangeContinuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            let observer = notificationCenter.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { _ in
                powerChangeContinuation.yield()
            }
            defer { notificationCenter.removeObserver(observer) }

            let subtasks = Self.startEventForwardingTasks(
                scenePhaseStream: scenePhaseStream,
                refreshSignal: refreshSignal,
                powerChanges: powerChanges,
                coordinator: coordinator,
                powerStateProvider: powerStateProvider,
                recomputesSleepOnPowerChange: recomputesSleepOnPowerChange
            )
            defer { subtasks.cancel() }

            var stability = PollingStabilityTracker()
            let scheduleDrainState = ScheduleDrainState()
            var scheduleDrainTask: Task<Void, Never>?
            defer { scheduleDrainTask?.cancel() }

            while !Task.isCancelled {
                do {
                    try await coordinator.waitUntilActive()
                } catch {
                    break
                }
                guard !Task.isCancelled else { break }

                let (mapped, drainTask) = await Self.fetchFirstResultAndDrain(
                    loader: loader,
                    request: request,
                    apiService: apiService,
                    now: now,
                    scheduleDrainState: scheduleDrainState
                )
                if let drainTask {
                    scheduleDrainTask = drainTask
                }
                if let mapped, !Task.isCancelled {
                    switch mapped {
                    case .success:
                        stability.recordSuccess()
                    case .failure:
                        stability.recordFailure()
                    }
                    continuation.yield(mapped)
                }

                guard !Task.isCancelled else { break }

                let stopwatch = clock.pollerStopwatch()

                do {
                    while !Task.isCancelled {
                        let isLowPower = recomputesSleepOnPowerChange ? powerStateProvider() : await coordinator.currentLowPower()
                        // Network constraints are sampled once per poll cycle; a network change
                        // mid-sleep takes effect on the next cycle rather than waking the sleeper.
                        let targetInterval = Self.resolveTargetInterval(
                            baseInterval: interval,
                            isLowPower: isLowPower,
                            lowPowerMultiplier: lowPowerMultiplier,
                            constraints: networkPathPolicy?.currentConstraints ?? .unconstrained,
                            consecutiveErrors: stability.consecutiveErrors,
                            isFlapping: stability.isFlapping,
                            cadenceResolver: cadenceResolver
                        )

                        let wakeReason: PollerCoordinator.SleepWakeReason
                        if recomputesSleepOnPowerChange {
                            let elapsed = stopwatch.elapsed()
                            let remaining = targetInterval - elapsed
                            if remaining <= .zero {
                                if await coordinator.consumeManualRefresh() {
                                    stability.resetConsecutiveErrors()
                                }
                                break
                            }
                            wakeReason = try await coordinator.sleepRecomputable(for: remaining, clock: clock)
                        } else {
                            wakeReason = try await coordinator.sleep(for: targetInterval, clock: clock)
                        }

                        switch wakeReason {
                        case .elapsed:
                            break
                        case .powerChanged:
                            continue
                        case .manualRefresh:
                            stability.resetConsecutiveErrors()
                        }
                        break
                    }
                } catch {
                    break
                }
            }
            continuation.finish()
        }

        continuation.onTermination = { _ in task.cancel() }

        return stream
    }

    /// Forwards scene-phase, manual-refresh, and power-state streams to `coordinator`.
    private static func startEventForwardingTasks(
        scenePhaseStream: AsyncStream<PollerScenePhase>?,
        refreshSignal: AsyncStream<Void>?,
        powerChanges: AsyncStream<Void>,
        coordinator: PollerCoordinator,
        powerStateProvider: @escaping @Sendable () -> Bool,
        recomputesSleepOnPowerChange: Bool
    ) -> Task<Void, Never> {
        Task {
            await withTaskGroup(of: Void.self) { group in
                if let scenePhaseStream {
                    group.addTask {
                        for await phase in scenePhaseStream {
                            await coordinator.setScenePhase(phase.isForeground)
                        }
                    }
                }
                if let refreshSignal {
                    group.addTask {
                        for await _ in refreshSignal {
                            await coordinator.triggerRefresh()
                        }
                    }
                }
                group.addTask {
                    for await _ in powerChanges {
                        await coordinator.setLowPower(powerStateProvider(), wakeSleepers: recomputesSleepOnPowerChange)
                    }
                }
            }
        }
    }

    private final class ScheduleDrainState: Sendable {
        private let isDraining = Mutex(false)

        func tryBegin() -> Bool {
            isDraining.withLock { active in
                if active { return false }
                active = true
                return true
            }
        }

        func finish() {
            isDraining.withLock { $0 = false }
        }
    }

    /// Returns the first arrivals result immediately while allowing the underlying
    /// stream to finish `saveTodaysScheduleIfNeeded` in a single background drain task.
    private static func fetchFirstResultAndDrain(
        loader: BookmarkArrivalsLoader,
        request: BookmarkArrivalsRequest,
        apiService: RESTAPIService,
        now: @escaping @Sendable () -> Date,
        scheduleDrainState: ScheduleDrainState
    ) async -> (result: Result<[ArrivalDeparture], Error>?, drainTask: Task<Void, Never>?) {
        let (firstResultStream, firstResultContinuation) = AsyncStream<Result<[ArrivalDeparture], Error>>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let fetchTask = Task {
            defer { firstResultContinuation.finish() }
            var yieldedFirst = false
            for await (_, result) in loader.arrivals(for: [request], using: apiService) {
                guard !Task.isCancelled else { break }
                if !yieldedFirst {
                    yieldedFirst = true
                    firstResultContinuation.yield(result.map { request.matching($0, at: now()) })
                }
            }
        }

        var firstResult: Result<[ArrivalDeparture], Error>?
        for await mapped in firstResultStream {
            firstResult = mapped
            break
        }

        if Task.isCancelled {
            fetchTask.cancel()
            return (nil, nil)
        }

        guard scheduleDrainState.tryBegin() else {
            fetchTask.cancel()
            return (firstResult, nil)
        }

        let drainTask = Task {
            defer { scheduleDrainState.finish() }
            await withTaskCancellationHandler {
                await fetchTask.value
            } onCancel: {
                fetchTask.cancel()
            }
        }
        return (firstResult, drainTask)
    }

    private static func resolveTargetInterval(
        baseInterval: Duration,
        isLowPower: Bool,
        lowPowerMultiplier: Double,
        constraints: NetworkPathConstraints,
        consecutiveErrors: Int,
        isFlapping: Bool,
        cadenceResolver: (@Sendable (_ isLowPower: Bool, _ consecutiveErrors: Int, _ isFlapping: Bool) -> Duration)?
    ) -> Duration {
        if let cadenceResolver {
            let resolved = cadenceResolver(isLowPower, consecutiveErrors, isFlapping)
            let networkMultiplier = NetworkPathPolicy.cadenceMultiplier(
                isLowPower: false,
                lowPowerMultiplier: 1.0,
                constraints: constraints
            )
            return networkMultiplier == 1.0 ? resolved : resolved * networkMultiplier
        }
        return NetworkPathPolicy.scaledInterval(
            baseInterval: baseInterval,
            isLowPower: isLowPower,
            lowPowerMultiplier: lowPowerMultiplier,
            constraints: constraints
        )
    }
}

// MARK: - PollerCoordinator

actor PollerCoordinator {
    private var isForeground: Bool
    private var isLowPower: Bool
    private var refreshTriggered: Bool = false
    private var powerStateChanged: Bool = false
    private var wakeGeneration: UInt64 = 0
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// Whether the poll started in the foreground, as seeded at creation.
    /// Immutable after creation, so a test can assert the seeding even after
    /// later phase changes — unlike `isForeground`, which the scene-phase
    /// stream may already have flipped.
    let initialForeground: Bool

    init(initialForeground: Bool = true, isLowPower: Bool = false) {
        self.isForeground = initialForeground
        self.isLowPower = isLowPower
        self.initialForeground = initialForeground
    }

    var waiterCount: Int {
        waiters.count
    }

    /// Suspends until `waiterCount` reaches `target`. Cancellation-aware:
    /// `Task.yield()` never throws, so without the check the loop would spin
    /// forever after the waiting test is cancelled (e.g. by a `@Test` time
    /// limit) and the test task would never finish.
    func waitForWaiters(count target: Int) async {
        while waiters.count < target {
            guard !Task.isCancelled else { return }
            await Task.yield()
        }
    }

    func setScenePhase(_ isForeground: Bool) {
        let changed = self.isForeground != isForeground
        self.isForeground = isForeground
        if changed {
            wakeAll()
        }
    }

    func triggerRefresh() {
        refreshTriggered = true
        wakeAll()
    }

    func setLowPower(_ lowPower: Bool, wakeSleepers: Bool = false) {
        let changed = isLowPower != lowPower
        isLowPower = lowPower
        if wakeSleepers && changed {
            powerStateChanged = true
            wakeAll()
        }
    }

    func consumeManualRefresh() -> Bool {
        guard refreshTriggered else { return false }
        refreshTriggered = false
        return true
    }

    func currentLowPower() -> Bool {
        isLowPower
    }

    private func wakeAll() {
        wakeGeneration &+= 1
        let currentWaiters = waiters
        waiters.removeAll()
        for (_, continuation) in currentWaiters {
            continuation.resume()
        }
    }

    func waitForWake(after generation: UInt64) async {
        if self.wakeGeneration != generation {
            return
        }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || self.wakeGeneration != generation {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: id)
            }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let cont = waiters.removeValue(forKey: id) {
            cont.resume()
        }
    }

    func waitUntilActive() async throws {
        while !isForeground {
            try Task.checkCancellation()
            let generation = wakeGeneration
            await waitForWake(after: generation)
        }
        // A refresh that arrived while backgrounded is consumed by the fetch
        // that follows immediately: clear it here so sleep() doesn't see the
        // stale flag and fetch a second time.
        refreshTriggered = false
    }

    enum SleepWakeReason: Sendable {
        case elapsed
        case powerChanged
        case manualRefresh
    }

    @discardableResult
    func sleep(for interval: Duration, clock: any Clock<Duration> & Sendable) async throws -> SleepWakeReason {
        if refreshTriggered {
            refreshTriggered = false
            return .manualRefresh
        }

        let generation = self.wakeGeneration

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await clock.sleep(for: interval)
            }
            group.addTask {
                await self.waitForWake(after: generation)
            }

            try await group.next()
            group.cancelAll()
        }

        if refreshTriggered {
            refreshTriggered = false
            return .manualRefresh
        }
        return .elapsed
    }

    /// Sleeps for `interval`, returning why the sleep woke so callers can
    /// recompute the remaining sleep on `.powerChanged` or reset backoff on `.manualRefresh`.
    func sleepRecomputable(for interval: Duration, clock: any Clock<Duration> & Sendable) async throws -> SleepWakeReason {
        if refreshTriggered {
            refreshTriggered = false
            powerStateChanged = false
            return .manualRefresh
        }
        if powerStateChanged {
            powerStateChanged = false
            return .powerChanged
        }

        let generation = self.wakeGeneration

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await clock.sleep(for: interval)
            }
            group.addTask {
                await self.waitForWake(after: generation)
            }

            try await group.next()
            group.cancelAll()
        }

        if refreshTriggered {
            powerStateChanged = false
            refreshTriggered = false
            return .manualRefresh
        }
        if powerStateChanged && isForeground {
            powerStateChanged = false
            return .powerChanged
        }
        powerStateChanged = false
        return .elapsed
    }
}

private struct PollerStopwatch: Sendable {
    let elapsed: @Sendable () -> Duration
}

private extension Clock where Duration == Swift.Duration {
    func pollerStopwatch() -> PollerStopwatch {
        let start = now
        return PollerStopwatch(elapsed: { start.duration(to: self.now) })
    }
}
