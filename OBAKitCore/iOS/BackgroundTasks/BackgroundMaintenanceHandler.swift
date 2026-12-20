//
//  BackgroundMaintenanceHandler.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import BackgroundTasks
import Foundation
import Synchronization

/// Coordinates periodic background SQLite stop-cache pruning and incremental vacuuming
/// for `BGProcessingTask` launches, keeping heavy cleanup off the app-launch path.
public final class BackgroundMaintenanceHandler: Sendable {
    /// Captures the active region and trusted known region IDs used to safely
    /// prune expired stops and retired region caches without touching unknown regions.
    public struct MaintenanceTarget: Sendable {
        public let activeRegionID: Int?
        public let knownRegionIDs: Set<Int>?

        public init(activeRegionID: Int?, knownRegionIDs: Set<Int>?) {
            self.activeRegionID = activeRegionID
            self.knownRegionIDs = knownRegionIDs
        }
    }

    /// Outcome flags exposed for diagnostics and testing.
    public struct Result: Sendable, Equatable {
        public let didRunVacuum: Bool
        public let cancelled: Bool
    }

    /// Default minimum delay between periodic background database maintenance runs (24 hours).
    public static let defaultEarliestBeginInterval: TimeInterval = StopCacheMaintenancePolicy.maintenanceInterval

    /// The `BGTaskScheduler` identifier registered and scheduled by this handler.
    public let taskIdentifier: String

    private struct ActiveTaskState: Sendable {
        var generation: UInt64 = 0
        var task: Task<Void, Never>?
    }

    private let repository: StopCacheRepository
    // `UserDefaults` is thread-safe per Apple documentation.
    nonisolated(unsafe) private let userDefaults: UserDefaults
    private let expirationInterval: TimeInterval
    private let freelistPageThreshold: Int
    private let now: @Sendable () -> Date
    private let targetProvider: @Sendable () async -> MaintenanceTarget
    private let onMaintenanceCompleted: (@Sendable (Result) async -> Void)?
    private let activeTaskState = Mutex(ActiveTaskState())

    /// Creates a maintenance handler targeting `repository`.
    public convenience init(
        taskIdentifier: String,
        repository: StopCacheRepository,
        userDefaults: UserDefaults = .standard,
        expirationInterval: TimeInterval = StopCacheFreshnessPolicy.expirationInterval,
        targetProvider: @escaping @Sendable () async -> MaintenanceTarget,
        onMaintenanceCompleted: (@Sendable (Result) async -> Void)? = nil
    ) {
        self.init(
            taskIdentifier: taskIdentifier,
            repository: repository,
            userDefaults: userDefaults,
            expirationInterval: expirationInterval,
            freelistPageThreshold: StopCacheDatabase.defaultFreelistThreshold,
            now: { Date() },
            targetProvider: targetProvider,
            onMaintenanceCompleted: onMaintenanceCompleted
        )
    }

    init(
        taskIdentifier: String,
        repository: StopCacheRepository,
        userDefaults: UserDefaults = .standard,
        expirationInterval: TimeInterval = StopCacheFreshnessPolicy.expirationInterval,
        freelistPageThreshold: Int = StopCacheDatabase.defaultFreelistThreshold,
        now: @escaping @Sendable () -> Date = { Date() },
        targetProvider: @escaping @Sendable () async -> MaintenanceTarget,
        onMaintenanceCompleted: (@Sendable (Result) async -> Void)? = nil
    ) {
        self.taskIdentifier = taskIdentifier
        self.repository = repository
        self.userDefaults = userDefaults
        self.expirationInterval = expirationInterval
        self.freelistPageThreshold = freelistPageThreshold
        self.now = now
        self.targetProvider = targetProvider
        self.onMaintenanceCompleted = onMaintenanceCompleted
    }

    /// The currently running maintenance task, if any. Exposed internally so tests can await completion.
    var activeTask: Task<Void, Never>? {
        activeTaskState.withLock { $0.task }
    }

    /// Registers this handler's ``taskIdentifier`` on `scheduler`.
    @discardableResult
    public func register(
        on scheduler: any BackgroundTaskScheduling,
        using queue: DispatchQueue? = nil
    ) -> Bool {
        scheduler.register(forTaskWithIdentifier: taskIdentifier, using: queue) { [self] task in
            self.handle(task)
        }
    }

    /// Submits a `BGProcessingTaskRequest` for ``taskIdentifier`` to `scheduler`.
    ///
    /// When `earliestBeginDate` is `nil`, uses ``StopCacheMaintenancePolicy/nextEarliestBeginDate(in:now:)``
    /// (`lastRun + 24 hours`, or a latched initial `now` when maintenance has never run)
    /// so repeated background transitions do not push the earliest start date out.
    public func schedule(
        on scheduler: any BackgroundTaskScheduling,
        earliestBeginDate: Date? = nil,
        requiresNetworkConnectivity: Bool = false,
        requiresExternalPower: Bool = true
    ) throws {
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = earliestBeginDate
            ?? StopCacheMaintenancePolicy.nextEarliestBeginDate(in: userDefaults, now: now())
        request.requiresNetworkConnectivity = requiresNetworkConnectivity
        request.requiresExternalPower = requiresExternalPower
        try scheduler.submit(request)
    }

    /// Executes a launched maintenance task off the caller's thread, wiring
    /// `expirationHandler` to cancel remaining pruning/vacuum batches cleanly.
    public func handle(_ task: any BackgroundTask) {
        let coordinator = BackgroundTaskRunCoordinator(task: task)
        task.expirationHandler = {
            coordinator.expire()
        }

        let generation = activeTaskState.withLock { state -> UInt64 in
            state.generation &+= 1
            return state.generation
        }

        let workTask = Task.detached(priority: .utility) { [self] in
            defer {
                self.activeTaskState.withLock { state in
                    if state.generation == generation {
                        state.task = nil
                    }
                }
            }

            guard !Task.isCancelled else {
                coordinator.complete(success: false)
                await self.onMaintenanceCompleted?(Result(didRunVacuum: false, cancelled: true))
                return
            }

            let target = await self.targetProvider()
            guard !Task.isCancelled else {
                coordinator.complete(success: false)
                await self.onMaintenanceCompleted?(Result(didRunVacuum: false, cancelled: true))
                return
            }

            let cutoffDate = self.now().addingTimeInterval(-self.expirationInterval)
            let didRunVacuum = self.repository.pruneExpiredStops(
                activeRegionID: target.activeRegionID,
                olderThan: cutoffDate,
                knownRegionIDs: target.knownRegionIDs,
                freelistPageThreshold: self.freelistPageThreshold,
                shouldContinue: { !Task.isCancelled }
            )

            let cancelled = Task.isCancelled
            if !cancelled {
                StopCacheMaintenancePolicy.recordSuccessfulRun(at: self.now(), in: self.userDefaults)
            }
            coordinator.complete(success: !cancelled)
            await self.onMaintenanceCompleted?(Result(didRunVacuum: didRunVacuum, cancelled: cancelled))
        }

        let previousTask = activeTaskState.withLock { state -> Task<Void, Never>? in
            guard state.generation == generation else {
                return workTask
            }
            let previous = state.task
            state.task = workTask
            return previous
        }
        previousTask?.cancel()
        coordinator.attach(workTask)
    }
}

// MARK: - CoreApplication Integration

@MainActor
private enum SystemBackgroundMaintenanceRegistry {
    private static let handlers = NSMapTable<CoreApplication, BackgroundMaintenanceHandler>.weakToStrongObjects()

    static func handler(for app: CoreApplication) -> BackgroundMaintenanceHandler? {
        handlers.object(forKey: app)
    }

    static func setHandler(_ handler: BackgroundMaintenanceHandler?, for app: CoreApplication) {
        if let handler {
            handlers.setObject(handler, forKey: app)
        } else {
            handlers.removeObject(forKey: app)
        }
    }
}

extension CoreApplication {
    /// Builds a ``BackgroundMaintenanceHandler`` for the current `stopCacheRepository`
    /// and `bundle`, or `nil` when either is unavailable.
    public func makeBackgroundMaintenanceHandler(bundle: Bundle = .main) -> BackgroundMaintenanceHandler? {
        guard let identifier = OBABackgroundTaskIdentifiers.identifier(for: .maintenance, bundle: bundle),
              let repository = stopCacheRepository else {
            return nil
        }

        return BackgroundMaintenanceHandler(
            taskIdentifier: identifier,
            repository: repository,
            userDefaults: userDefaults,
            targetProvider: { [weak self] in
                await self?.backgroundMaintenanceTarget() ?? BackgroundMaintenanceHandler.MaintenanceTarget(
                    activeRegionID: nil,
                    knownRegionIDs: nil
                )
            }
        )
    }

    /// Submits a background database maintenance request to `scheduler`.
    public func scheduleBackgroundMaintenance(
        using scheduler: any BackgroundTaskScheduling,
        earliestBeginDate: Date? = nil,
        bundle: Bundle = .main
    ) throws {
        guard let handler = makeBackgroundMaintenanceHandler(bundle: bundle) else {
            return
        }
        try handler.schedule(on: scheduler, earliestBeginDate: earliestBeginDate)
    }

    /// Schedules background database maintenance on the host app's `BGTaskScheduler.shared`,
    /// skipping unregistered apps and logging expected simulator/system unavailability without throwing.
    @available(iOSApplicationExtension, unavailable, message: "BGTaskScheduler.shared is unavailable in application extensions.")
    public func scheduleBackgroundMaintenanceIfPossible(
        earliestBeginDate: Date? = nil,
        bundle: Bundle = .main
    ) {
        guard let handler = SystemBackgroundMaintenanceRegistry.handler(for: self) else {
            return
        }
        do {
            try handler.schedule(on: SystemBackgroundTaskScheduler.shared, earliestBeginDate: earliestBeginDate)
        } catch let error as BGTaskScheduler.Error where error.code == .unavailable {
            Logger.info("Background database maintenance unavailable in current environment: \(error)")
        } catch {
            Logger.warn("Failed to schedule background database maintenance: \(error)")
        }
    }

    func setSystemBackgroundMaintenanceHandler(_ handler: BackgroundMaintenanceHandler?) {
        SystemBackgroundMaintenanceRegistry.setHandler(handler, for: self)
    }

    private func backgroundMaintenanceTarget() -> BackgroundMaintenanceHandler.MaintenanceTarget {
        BackgroundMaintenanceHandler.MaintenanceTarget(
            activeRegionID: currentRegion?.regionIdentifier,
            knownRegionIDs: regionsService.trustedKnownRegionIDs
        )
    }
}

#endif // os(iOS)
