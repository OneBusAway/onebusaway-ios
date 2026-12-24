//
//  BackgroundTaskScheduling.swift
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

/// Bridges `BGTask` completion and expiration callbacks to an async `Task`, ensuring
/// `expirationHandler` cancels work immediately and `setTaskCompleted(success:)` runs at most once.
final class BackgroundTaskRunCoordinator: Sendable {
    private struct State: @unchecked Sendable {
        var task: (any BackgroundTask)?
        var runningTask: Task<Void, Never>?
        var isExpired = false
        var isCompleted = false
    }

    private let state: Mutex<State>

    init(task: any BackgroundTask) {
        self.state = Mutex(State(task: task))
    }

    func attach(_ runningTask: Task<Void, Never>) {
        let shouldCancelImmediately = state.withLock { state -> Bool in
            if state.isExpired || state.isCompleted {
                return state.isExpired
            }
            state.runningTask = runningTask
            return false
        }
        if shouldCancelImmediately {
            runningTask.cancel()
        }
    }

    func expire() {
        let result = state.withLock { state -> (Task<Void, Never>?, (any BackgroundTask)?) in
            state.isExpired = true
            let runningTask = state.runningTask
            state.runningTask = nil
            guard !state.isCompleted else {
                return (runningTask, nil)
            }
            state.isCompleted = true
            let task = state.task
            state.task = nil
            return (runningTask, task)
        }
        result.0?.cancel()
        result.1?.setTaskCompleted(success: false)
    }

    func complete(success: Bool) {
        let taskToComplete = state.withLock { state -> (any BackgroundTask)? in
            state.runningTask = nil
            guard !state.isCompleted, !state.isExpired else {
                return nil
            }
            state.isCompleted = true
            let task = state.task
            state.task = nil
            return task
        }
        taskToComplete?.setTaskCompleted(success: success)
    }
}

/// Abstraction over `BGTask` enabling deterministic unit testing of launch and
/// expiration handling without instantiating system-created `BGTask` subclasses.
public protocol BackgroundTask: AnyObject {
    /// The registered identifier of the background task.
    var identifier: String { get }

    /// A handler called shortly before the task's allocated background time expires.
    var expirationHandler: (() -> Void)? { get set }

    /// Informs the scheduler that the background work has finished.
    func setTaskCompleted(success: Bool)
}

extension BGTask: BackgroundTask {}

/// Extension-safe abstraction over `BGTaskScheduler` for registering, submitting,
/// inspecting, and cancelling background task requests.
///
/// Protocols and request types remain available to `OBAKitCore` and app
/// extensions (`APPLICATION_EXTENSION_API_ONLY=YES`), while access to the
/// host-app-only `BGTaskScheduler.shared` singleton is isolated behind
/// ``SystemBackgroundTaskScheduler``.
public protocol BackgroundTaskScheduling: AnyObject {
    /// Registers a launch handler for `identifier` executed on `queue` (or a default
    /// background queue when `nil`).
    @discardableResult
    func register(
        forTaskWithIdentifier identifier: String,
        using queue: DispatchQueue?,
        launchHandler: @escaping @Sendable (any BackgroundTask) -> Void
    ) -> Bool

    /// Submits a previously registered background task request for execution.
    func submit(_ taskRequest: BGTaskRequest) throws

    /// Cancels a previously submitted task request matching `identifier`.
    func cancel(taskRequestWithIdentifier identifier: String)

    /// Cancels all previously submitted task requests.
    func cancelAllTaskRequests()

    /// Returns a snapshot of all submitted task requests that have not yet completed.
    func pendingTaskRequests() async -> [BGTaskRequest]
}

public extension BackgroundTaskScheduling {
    /// Registers a launch handler for `identifier` on the system's default background queue.
    @discardableResult
    func register(
        forTaskWithIdentifier identifier: String,
        launchHandler: @escaping @Sendable (any BackgroundTask) -> Void
    ) -> Bool {
        register(forTaskWithIdentifier: identifier, using: nil, launchHandler: launchHandler)
    }
}

extension BGTaskScheduler: BackgroundTaskScheduling {
    @discardableResult
    public func register(
        forTaskWithIdentifier identifier: String,
        using queue: DispatchQueue?,
        launchHandler: @escaping @Sendable (any BackgroundTask) -> Void
    ) -> Bool {
        register(forTaskWithIdentifier: identifier, using: queue) { (task: BGTask) in
            launchHandler(task)
        }
    }
}

/// Host-application-only entry point for the system `BGTaskScheduler` singleton.
///
/// Marked unavailable in application extensions so extension targets such as
/// `OBAWidget` cannot accidentally reference `BGTaskScheduler.shared`.
@available(iOSApplicationExtension, unavailable, message: "BGTaskScheduler.shared is unavailable in application extensions.")
public enum SystemBackgroundTaskScheduler {
    /// Returns the shared `BGTaskScheduler` conforming to ``BackgroundTaskScheduling``.
    public static var shared: any BackgroundTaskScheduling {
        BGTaskScheduler.shared
    }
}

#endif // os(iOS)
