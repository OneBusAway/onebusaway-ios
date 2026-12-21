//
//  BackgroundStopSyncHandler.swift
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

/// Coordinates background stop-cache synchronization for `BGProcessingTask` launches.
///
/// Runs `RegionStopSyncService` inside a cancellable Swift `Task`, cancels it
/// immediately when the system invokes `expirationHandler`, and guarantees
/// `setTaskCompleted(success:)` is delivered at most once per launch.
public final class BackgroundStopSyncHandler: Sendable {
    /// Captures the region ID and fetcher needed for a single background sync pass.
    struct SyncTarget: Sendable {
        let regionID: Int
        let fetcher: any StopsForAgencyFetching
    }

    /// Default minimum delay before the system runs a scheduled background stop sync.
    public static let defaultEarliestBeginInterval: TimeInterval = 60 * 60

    /// The `BGTaskScheduler` identifier registered and scheduled by this handler.
    public let taskIdentifier: String

    private struct ActiveTaskState: Sendable {
        var generation: UInt64 = 0
        var task: Task<Void, Never>?
    }

    private let repository: StopCacheRepository
    private let service: RegionStopSyncService
    private let syncTargetProvider: @Sendable () async -> SyncTarget?
    private let onStopsWritten: (@Sendable (Int) async -> Void)?
    private let activeTaskState = Mutex(ActiveTaskState())

    /// Creates a handler wired to `RESTAPIService` for production app callers.
    public convenience init(
        taskIdentifier: String,
        repository: StopCacheRepository,
        appVersion: String,
        networkPathPolicy: NetworkPathPolicy? = nil,
        targetProvider: @escaping @Sendable () async -> (regionID: Int, apiService: RESTAPIService)?,
        onStopsWritten: (@Sendable (Int) async -> Void)? = nil
    ) {
        self.init(
            taskIdentifier: taskIdentifier,
            repository: repository,
            appVersion: appVersion,
            networkPathPolicy: networkPathPolicy,
            syncTargetProvider: {
                guard let target = await targetProvider() else { return nil }
                return SyncTarget(regionID: target.regionID, fetcher: target.apiService)
            },
            onStopsWritten: onStopsWritten
        )
    }

    init(
        taskIdentifier: String,
        repository: StopCacheRepository,
        appVersion: String,
        now: @escaping @Sendable () -> Date = { Date() },
        networkPathPolicy: NetworkPathPolicy? = nil,
        syncTargetProvider: @escaping @Sendable () async -> SyncTarget?,
        onStopsWritten: (@Sendable (Int) async -> Void)? = nil
    ) {
        self.taskIdentifier = taskIdentifier
        self.repository = repository
        self.service = RegionStopSyncService(
            repository: repository,
            appVersion: appVersion,
            now: now,
            networkPathPolicy: networkPathPolicy
        )
        self.syncTargetProvider = syncTargetProvider
        self.onStopsWritten = onStopsWritten
    }

    /// The currently running sync task, if any. Exposed internally so tests can await completion.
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
    public func schedule(
        on scheduler: any BackgroundTaskScheduling,
        earliestBeginDate: Date? = Date(timeIntervalSinceNow: defaultEarliestBeginInterval),
        requiresNetworkConnectivity: Bool = true,
        requiresExternalPower: Bool = false
    ) throws {
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = earliestBeginDate
        request.requiresNetworkConnectivity = requiresNetworkConnectivity
        request.requiresExternalPower = requiresExternalPower
        try scheduler.submit(request)
    }

    /// Executes a launched background task, wiring `expirationHandler` to cancel
    /// in-flight stop sync work and complete the task with `success: false`.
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
                return
            }

            guard let target = await self.syncTargetProvider() else {
                coordinator.complete(success: !Task.isCancelled)
                return
            }

            let wroteStops = await self.service.sync(regionID: target.regionID, using: target.fetcher)
            if wroteStops, !Task.isCancelled {
                await self.onStopsWritten?(target.regionID)
            }

            guard !Task.isCancelled else {
                coordinator.complete(success: false)
                return
            }

            let outcome = try? self.repository.syncState(regionId: target.regionID)?.outcome
            coordinator.complete(success: outcome != .failed)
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
private enum SystemBackgroundStopSyncRegistry {
    private static let handlers = NSMapTable<CoreApplication, BackgroundStopSyncHandler>.weakToStrongObjects()

    static func handler(for app: CoreApplication) -> BackgroundStopSyncHandler? {
        handlers.object(forKey: app)
    }

    static func setHandler(_ handler: BackgroundStopSyncHandler?, for app: CoreApplication) {
        if let handler {
            handlers.setObject(handler, forKey: app)
        } else {
            handlers.removeObject(forKey: app)
        }
    }
}

extension CoreApplication {
    /// Builds a ``BackgroundStopSyncHandler`` for the current `stopCacheRepository`
    /// and `bundle`, or `nil` when either is unavailable.
    public func makeBackgroundStopSyncHandler(bundle: Bundle = .main) -> BackgroundStopSyncHandler? {
        guard let identifier = OBABackgroundTaskIdentifiers.identifier(for: .stopSync, bundle: bundle),
              let repository = stopCacheRepository else {
            return nil
        }

        return BackgroundStopSyncHandler(
            taskIdentifier: identifier,
            repository: repository,
            appVersion: appVersion,
            networkPathPolicy: networkPathPolicy,
            targetProvider: { [weak self] in
                await self?.backgroundStopSyncTarget()
            },
            onStopsWritten: { [weak self] regionID in
                await self?.regionStopSyncWroteStops(regionID: regionID)
            }
        )
    }

    /// Registers the app's background task launch handlers with `scheduler`.
    @discardableResult
    public func registerBackgroundTasks(
        using scheduler: any BackgroundTaskScheduling,
        bundle: Bundle = .main
    ) -> Bool {
        let stopSyncRegistered = makeBackgroundStopSyncHandler(bundle: bundle)?.register(on: scheduler) ?? false
        let maintenanceRegistered = makeBackgroundMaintenanceHandler(bundle: bundle)?.register(on: scheduler) ?? false
        return stopSyncRegistered && maintenanceRegistered
    }

    /// Submits a background stop-sync request to `scheduler`.
    public func scheduleBackgroundStopSync(
        using scheduler: any BackgroundTaskScheduling,
        earliestBeginDate: Date? = Date(timeIntervalSinceNow: BackgroundStopSyncHandler.defaultEarliestBeginInterval),
        bundle: Bundle = .main
    ) throws {
        guard let handler = makeBackgroundStopSyncHandler(bundle: bundle) else {
            return
        }
        try handler.schedule(on: scheduler, earliestBeginDate: earliestBeginDate)
    }

    /// Registers background task launch handlers with the host app's `BGTaskScheduler.shared`.
    @available(iOSApplicationExtension, unavailable, message: "BGTaskScheduler.shared is unavailable in application extensions.")
    @discardableResult
    public func registerBackgroundTasks(bundle: Bundle = .main) -> Bool {
        let stopSyncHandler = makeBackgroundStopSyncHandler(bundle: bundle)
        let stopSyncRegistered = stopSyncHandler?.register(on: SystemBackgroundTaskScheduler.shared) ?? false
        SystemBackgroundStopSyncRegistry.setHandler(stopSyncRegistered ? stopSyncHandler : nil, for: self)

        let maintenanceHandler = makeBackgroundMaintenanceHandler(bundle: bundle)
        let maintenanceRegistered = maintenanceHandler?.register(on: SystemBackgroundTaskScheduler.shared) ?? false
        setSystemBackgroundMaintenanceHandler(maintenanceRegistered ? maintenanceHandler : nil)

        return stopSyncRegistered && maintenanceRegistered
    }

    /// Schedules background stop-sync work on the host app's `BGTaskScheduler.shared`,
    /// skipping unregistered apps and logging expected simulator/system unavailability without throwing.
    @available(iOSApplicationExtension, unavailable, message: "BGTaskScheduler.shared is unavailable in application extensions.")
    public func scheduleBackgroundStopSyncIfPossible(
        earliestBeginDate: Date? = Date(timeIntervalSinceNow: BackgroundStopSyncHandler.defaultEarliestBeginInterval),
        bundle: Bundle = .main
    ) {
        guard let handler = SystemBackgroundStopSyncRegistry.handler(for: self) else {
            return
        }
        do {
            try handler.schedule(on: SystemBackgroundTaskScheduler.shared, earliestBeginDate: earliestBeginDate)
        } catch let error as BGTaskScheduler.Error where error.code == .unavailable {
            Logger.info("Background stop sync unavailable in current environment: \(error)")
        } catch {
            Logger.warn("Failed to schedule background stop sync: \(error)")
        }
    }

    private func backgroundStopSyncTarget() -> (regionID: Int, apiService: RESTAPIService)? {
        guard let regionID = currentRegion?.regionIdentifier,
              let apiService else {
            return nil
        }
        return (regionID, apiService)
    }
}

#endif // os(iOS)
