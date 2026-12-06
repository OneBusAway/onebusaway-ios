//
//  BackgroundTaskSchedulerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import BackgroundTasks
import Foundation
import Synchronization
import Testing
@testable import OBAKitCore

// MARK: - Deterministic Mocks

private nonisolated final class MockBackgroundTask: BackgroundTask, Sendable {
    private struct State: @unchecked Sendable {
        var expirationHandler: (() -> Void)?
        var completions: [Bool] = []
    }

    let identifier: String
    private let state = Mutex(State())

    init(identifier: String) {
        self.identifier = identifier
    }

    var expirationHandler: (() -> Void)? {
        get { state.withLock { $0.expirationHandler } }
        set { state.withLock { $0.expirationHandler = newValue } }
    }

    var completions: [Bool] {
        state.withLock { $0.completions }
    }

    func setTaskCompleted(success: Bool) {
        state.withLock {
            $0.completions.append(success)
            // Mirrors BGTask behavior: clearing expirationHandler breaks potential retain cycles.
            $0.expirationHandler = nil
        }
    }

    func simulateExpiration() {
        let handler: (() -> Void)? = state.withLock {
            let current = $0.expirationHandler
            $0.expirationHandler = nil
            return current
        }
        handler?()
    }
}

private nonisolated final class MockBackgroundTaskScheduler: BackgroundTaskScheduling, Sendable {
    private struct Registration: @unchecked Sendable {
        let queue: DispatchQueue?
        let handler: @Sendable (any BackgroundTask) -> Void
    }

    private struct State: @unchecked Sendable {
        var registrations: [String: Registration] = [:]
        var duplicateRegistrationAttemptedIdentifiers: [String] = []
        var submittedRequests: [BGTaskRequest] = []
        var cancelledIdentifiers: [String] = []
        var cancelAllCount = 0
    }

    private let permittedIdentifiers: Set<String>?
    private let state = Mutex(State())

    init(permittedIdentifiers: Set<String>? = nil) {
        self.permittedIdentifiers = permittedIdentifiers
    }

    @discardableResult
    func register(
        forTaskWithIdentifier identifier: String,
        using queue: DispatchQueue?,
        launchHandler: @escaping @Sendable (any BackgroundTask) -> Void
    ) -> Bool {
        if let permittedIdentifiers, !permittedIdentifiers.contains(identifier) {
            return false
        }

        return state.withLock {
            if $0.registrations[identifier] != nil {
                $0.duplicateRegistrationAttemptedIdentifiers.append(identifier)
                return false
            }
            $0.registrations[identifier] = Registration(queue: queue, handler: launchHandler)
            return true
        }
    }

    func submit(_ taskRequest: BGTaskRequest) throws {
        if let permittedIdentifiers, !permittedIdentifiers.contains(taskRequest.identifier) {
            throw BGTaskScheduler.Error(.notPermitted)
        }

        state.withLock {
            $0.submittedRequests.removeAll { $0.identifier == taskRequest.identifier }
            $0.submittedRequests.append(taskRequest)
        }
    }

    func cancel(taskRequestWithIdentifier identifier: String) {
        state.withLock {
            $0.cancelledIdentifiers.append(identifier)
            $0.submittedRequests.removeAll { $0.identifier == identifier }
        }
    }

    func cancelAllTaskRequests() {
        state.withLock {
            $0.cancelAllCount += 1
            $0.submittedRequests.removeAll()
        }
    }

    func pendingTaskRequests() async -> [BGTaskRequest] {
        state.withLock { $0.submittedRequests }
    }

    // MARK: - Test Inspection & Driving

    var registeredIdentifiers: [String] {
        state.withLock { Array($0.registrations.keys).sorted() }
    }

    var duplicateRegistrationAttemptedIdentifiers: [String] {
        state.withLock { $0.duplicateRegistrationAttemptedIdentifiers }
    }

    var cancelledIdentifiers: [String] {
        state.withLock { $0.cancelledIdentifiers }
    }

    var cancelAllCount: Int {
        state.withLock { $0.cancelAllCount }
    }

    @discardableResult
    func simulateLaunch(identifier: String) -> MockBackgroundTask? {
        let registration = state.withLock { $0.registrations[identifier] }
        guard let registration else { return nil }

        let task = MockBackgroundTask(identifier: identifier)
        registration.handler(task)
        return task
    }

    func registeredQueue(for identifier: String) -> DispatchQueue? {
        state.withLock { $0.registrations[identifier]?.queue }
    }
}

// MARK: - Tests

@Suite("Background Task Scheduler Tests")
struct BackgroundTaskSchedulerTests {

    // MARK: - Identifier Constants & Formatting

    @Test func `Default task identifier constants match expected format`() {
        #expect(OBABackgroundTaskIdentifiers.defaultBundleIdentifier == "org.onebusaway.iphone")
        #expect(OBABackgroundTaskIdentifiers.appRefresh == "org.onebusaway.iphone.background.refresh")
        #expect(OBABackgroundTaskIdentifiers.processing == "org.onebusaway.iphone.background.processing")
        #expect(
            OBABackgroundTaskIdentifiers.allDefaultIdentifiers == [
                "org.onebusaway.iphone.background.refresh",
                "org.onebusaway.iphone.background.processing",
            ]
        )
    }

    @Test func `Identifiers format cleanly for white-label bundle identifiers`() {
        let bundleID = "pl.kiedybus.iphone"

        #expect(
            OBABackgroundTaskIdentifiers.identifier(for: .appRefresh, bundleIdentifier: bundleID)
                == "pl.kiedybus.iphone.background.refresh"
        )
        #expect(
            OBABackgroundTaskIdentifiers.identifier(for: .processing, bundleIdentifier: bundleID)
                == "pl.kiedybus.iphone.background.processing"
        )
        #expect(
            OBABackgroundTaskIdentifiers.allIdentifiers(bundleIdentifier: bundleID) == [
                "pl.kiedybus.iphone.background.refresh",
                "pl.kiedybus.iphone.background.processing",
            ]
        )
    }

    @Test func `Identifier formatting trims whitespace and dots and falls back when empty`() {
        #expect(
            OBABackgroundTaskIdentifiers.identifier(suffix: ".custom.sync ", bundleIdentifier: " com.example.app. ")
                == "com.example.app.custom.sync"
        )
        #expect(
            OBABackgroundTaskIdentifiers.identifier(for: .appRefresh, bundleIdentifier: nil)
                == "org.onebusaway.iphone.background.refresh"
        )
        #expect(
            OBABackgroundTaskIdentifiers.identifier(for: .processing, bundleIdentifier: "   ")
                == "org.onebusaway.iphone.background.processing"
        )
        #expect(
            OBABackgroundTaskIdentifiers.identifier(suffix: " . ", bundleIdentifier: "com.example.app")
                == "com.example.app"
        )
    }

    @Test func `Bundle formatting and permitted identifier lookup handle bundles without keys`() {
        let foundationBundle = Bundle(for: NSString.self)
        let bundleID = foundationBundle.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String
        let expectedBase = bundleID ?? OBABackgroundTaskIdentifiers.defaultBundleIdentifier

        #expect(
            OBABackgroundTaskIdentifiers.identifier(for: .appRefresh, bundle: foundationBundle)
                == "\(expectedBase).background.refresh"
        )
        #expect(OBABackgroundTaskIdentifiers.permittedIdentifiers(in: foundationBundle).isEmpty)
        #expect(!OBABackgroundTaskIdentifiers.isPermitted(OBABackgroundTaskIdentifiers.appRefresh, in: foundationBundle))
    }

    // MARK: - Registration & Scheduling

    @Test func `Mock scheduler registers permitted handlers and rejects unpermitted or duplicate identifiers`() {
        let scheduler = MockBackgroundTaskScheduler(
            permittedIdentifiers: [OBABackgroundTaskIdentifiers.appRefresh]
        )
        let customQueue = DispatchQueue(label: "org.onebusaway.tests.bgtask")

        let registeredRefresh = scheduler.register(
            forTaskWithIdentifier: OBABackgroundTaskIdentifiers.appRefresh,
            using: customQueue
        ) { task in
            task.setTaskCompleted(success: true)
        }
        let duplicateRefresh = scheduler.register(
            forTaskWithIdentifier: OBABackgroundTaskIdentifiers.appRefresh
        ) { _ in }
        let unpermittedProcessing = scheduler.register(
            forTaskWithIdentifier: OBABackgroundTaskIdentifiers.processing
        ) { _ in }

        #expect(registeredRefresh)
        #expect(!duplicateRefresh)
        #expect(!unpermittedProcessing)
        #expect(scheduler.registeredIdentifiers == [OBABackgroundTaskIdentifiers.appRefresh])
        #expect(scheduler.duplicateRegistrationAttemptedIdentifiers == [OBABackgroundTaskIdentifiers.appRefresh])
        #expect(scheduler.registeredQueue(for: OBABackgroundTaskIdentifiers.appRefresh) === customQueue)
    }

    @Test func `Submitting, replacing, and cancelling task requests updates pending queue deterministically`() async throws {
        let scheduler = MockBackgroundTaskScheduler(
            permittedIdentifiers: Set(OBABackgroundTaskIdentifiers.allDefaultIdentifiers)
        )

        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        let replacementDate = Date(timeIntervalSince1970: 1_700_000_600)

        let initialRefresh = BGAppRefreshTaskRequest(identifier: OBABackgroundTaskIdentifiers.appRefresh)
        initialRefresh.earliestBeginDate = firstDate
        try scheduler.submit(initialRefresh)

        let replacementRefresh = BGAppRefreshTaskRequest(identifier: OBABackgroundTaskIdentifiers.appRefresh)
        replacementRefresh.earliestBeginDate = replacementDate
        try scheduler.submit(replacementRefresh)

        let processingRequest = BGProcessingTaskRequest(identifier: OBABackgroundTaskIdentifiers.processing)
        processingRequest.requiresNetworkConnectivity = true
        try scheduler.submit(processingRequest)

        let pending = await scheduler.pendingTaskRequests()
        #expect(pending.count == 2)
        let pendingRefresh = try #require(pending.first { $0.identifier == OBABackgroundTaskIdentifiers.appRefresh })
        #expect(pendingRefresh.earliestBeginDate == replacementDate)

        scheduler.cancel(taskRequestWithIdentifier: OBABackgroundTaskIdentifiers.appRefresh)
        #expect(scheduler.cancelledIdentifiers == [OBABackgroundTaskIdentifiers.appRefresh])
        let afterSingleCancel = await scheduler.pendingTaskRequests()
        #expect(afterSingleCancel.map(\.identifier) == [OBABackgroundTaskIdentifiers.processing])

        scheduler.cancelAllTaskRequests()
        #expect(scheduler.cancelAllCount == 1)
        let afterCancelAll = await scheduler.pendingTaskRequests()
        #expect(afterCancelAll.isEmpty)
    }

    @Test func `Submitting unpermitted request throws BGTaskScheduler.Error.notPermitted`() {
        let scheduler = MockBackgroundTaskScheduler(permittedIdentifiers: [OBABackgroundTaskIdentifiers.appRefresh])
        let request = BGProcessingTaskRequest(identifier: OBABackgroundTaskIdentifiers.processing)

        #expect(throws: BGTaskScheduler.Error(.notPermitted)) {
            try scheduler.submit(request)
        }
    }

    // MARK: - Task Launch & Expiration Callback Execution

    @Test func `Launch handler executes expiration callback once and marks task incomplete on expiration`() throws {
        let scheduler = MockBackgroundTaskScheduler()
        let invocationLog = Mutex<[String]>([])

        let registered = scheduler.register(forTaskWithIdentifier: OBABackgroundTaskIdentifiers.appRefresh) { task in
            invocationLog.withLock { $0.append("launched:\(task.identifier)") }
            task.expirationHandler = {
                invocationLog.withLock { $0.append("expired:\(task.identifier)") }
                task.setTaskCompleted(success: false)
            }
        }
        #expect(registered)

        let launchedTask = try #require(scheduler.simulateLaunch(identifier: OBABackgroundTaskIdentifiers.appRefresh))
        #expect(launchedTask.expirationHandler != nil)
        #expect(launchedTask.completions.isEmpty)

        launchedTask.simulateExpiration()
        #expect(launchedTask.expirationHandler == nil)
        #expect(launchedTask.completions == [false])

        // A second expiration call after the handler was cleared is a no-op.
        launchedTask.simulateExpiration()
        #expect(launchedTask.completions == [false])

        let log = invocationLog.withLock { $0 }
        #expect(log == [
            "launched:\(OBABackgroundTaskIdentifiers.appRefresh)",
            "expired:\(OBABackgroundTaskIdentifiers.appRefresh)",
        ])
    }

    @Test func `Completing task clears expiration handler and records success`() throws {
        let scheduler = MockBackgroundTaskScheduler()
        let expirationCalled = Mutex(false)

        scheduler.register(forTaskWithIdentifier: OBABackgroundTaskIdentifiers.processing) { task in
            task.expirationHandler = {
                expirationCalled.withLock { $0 = true }
            }
            task.setTaskCompleted(success: true)
        }

        let task = try #require(scheduler.simulateLaunch(identifier: OBABackgroundTaskIdentifiers.processing))
        #expect(task.completions == [true])
        #expect(task.expirationHandler == nil)

        task.simulateExpiration()
        #expect(!expirationCalled.withLock { $0 })
    }

    // MARK: - Extension Safety & Conformance

    @Test func `System BackgroundTasks types conform to extension-safe abstractions without accessing shared`() {
        let schedulerType: any BackgroundTaskScheduling.Type = BGTaskScheduler.self
        let taskType: any BackgroundTask.Type = BGTask.self

        #expect(ObjectIdentifier(schedulerType) == ObjectIdentifier(BGTaskScheduler.self))
        #expect(ObjectIdentifier(taskType) == ObjectIdentifier(BGTask.self))

        // Protocol-typed consumers can operate solely on injected schedulers and identifiers.
        let injectedScheduler: any BackgroundTaskScheduling = MockBackgroundTaskScheduler()
        #expect(injectedScheduler.register(forTaskWithIdentifier: OBABackgroundTaskIdentifiers.appRefresh) { _ in })
    }
}
