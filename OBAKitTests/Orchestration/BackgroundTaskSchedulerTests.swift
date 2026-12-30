//
//  BackgroundTaskSchedulerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import BackgroundTasks
import CoreLocation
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

private struct InMemoryRegionsFileStorage: RegionsFileStorageProtocol {
    func loadDefaultRegions() throws -> [Region]? { nil }
    func saveDefaultRegions(_ regions: [Region]) throws {}
    func loadCustomRegions() throws -> [Region] { [] }
    func saveCustomRegion(_ region: Region) throws {}
    func deleteCustomRegion(identifier: RegionIdentifier) throws {}
}

// MARK: - Tests

@Suite("Background Task Scheduler Tests")
struct BackgroundTaskSchedulerTests {

    private static let stopSyncID = "org.onebusaway.iphone.background.stopSync"
    private static let maintenanceID = "org.onebusaway.iphone.background.maintenance"

    private func makeStop(_ id: StopID, regionID: Int = 1) -> Stop {
        Stop(
            id: id,
            name: "Stop \(id)",
            code: id,
            location: CLLocation(latitude: 47.6062, longitude: -122.3321),
            regionIdentifier: regionID
        )
    }

    // MARK: - Identifier Formatting

    @Test func `Identifiers format cleanly for white-label bundle identifiers without a hardcoded default`() {
        let obaBundleID = "org.onebusaway.iphone"
        let kiedyBundleID = "pl.kiedybus.iphone"

        #expect(
            OBABackgroundTaskIdentifiers.identifier(for: .stopSync, bundleIdentifier: obaBundleID)
                == "org.onebusaway.iphone.background.stopSync"
        )
        #expect(
            OBABackgroundTaskIdentifiers.allIdentifiers(bundleIdentifier: kiedyBundleID) == [
                "pl.kiedybus.iphone.background.stopSync",
                "pl.kiedybus.iphone.background.maintenance",
            ]
        )
    }

    @Test func `Identifier formatting trims whitespace and dots and returns nil when missing`() {
        #expect(
            OBABackgroundTaskIdentifiers.identifier(suffix: ".custom.sync ", bundleIdentifier: " com.example.app. ")
                == "com.example.app.custom.sync"
        )
        #expect(OBABackgroundTaskIdentifiers.identifier(for: .stopSync, bundleIdentifier: nil) == nil)
        #expect(OBABackgroundTaskIdentifiers.identifier(for: .stopSync, bundleIdentifier: "   ") == nil)
        #expect(OBABackgroundTaskIdentifiers.identifier(for: .stopSync, bundleIdentifier: "...") == nil)
        #expect(OBABackgroundTaskIdentifiers.identifier(suffix: " . ", bundleIdentifier: "com.example.app") == nil)
        #expect(OBABackgroundTaskIdentifiers.allIdentifiers(bundleIdentifier: nil).isEmpty)
        #expect(OBABackgroundTaskIdentifiers.allIdentifiers(bundleIdentifier: "  ").isEmpty)
    }

    @Test func `Host app bundle declares permitted background task identifiers`() {
        let foundationBundle = Bundle(for: NSString.self)
        #expect(OBABackgroundTaskIdentifiers.permittedIdentifiers(in: foundationBundle).isEmpty)
        #expect(!OBABackgroundTaskIdentifiers.isPermitted(Self.stopSyncID, in: foundationBundle))

        // OBAKitTests is hosted inside App.app (OneBusAway), whose Info.plist lists BGTaskSchedulerPermittedIdentifiers.
        let expectedIDs = OBABackgroundTaskIdentifiers.allIdentifiers(bundle: .main)
        #expect(expectedIDs == [Self.stopSyncID, Self.maintenanceID])
        for identifier in expectedIDs {
            #expect(OBABackgroundTaskIdentifiers.isPermitted(identifier, in: .main))
        }
    }

    // MARK: - Registration & Scheduling

    @Test func `Mock scheduler registers permitted handlers and rejects unpermitted or duplicate identifiers`() {
        let scheduler = MockBackgroundTaskScheduler(permittedIdentifiers: [Self.stopSyncID])
        let customQueue = DispatchQueue(label: "org.onebusaway.tests.bgtask")
        let unpermittedID = "org.onebusaway.iphone.background.unpermitted"

        let registered = scheduler.register(
            forTaskWithIdentifier: Self.stopSyncID,
            using: customQueue
        ) { task in
            task.setTaskCompleted(success: true)
        }
        let duplicate = scheduler.register(forTaskWithIdentifier: Self.stopSyncID) { _ in }
        let unpermitted = scheduler.register(forTaskWithIdentifier: unpermittedID) { _ in }

        #expect(registered)
        #expect(!duplicate)
        #expect(!unpermitted)
        #expect(scheduler.registeredIdentifiers == [Self.stopSyncID])
        #expect(scheduler.duplicateRegistrationAttemptedIdentifiers == [Self.stopSyncID])
        #expect(scheduler.registeredQueue(for: Self.stopSyncID) === customQueue)
    }

    @Test func `Submitting, replacing, and cancelling task requests updates pending queue deterministically`() async throws {
        let secondaryID = "org.onebusaway.iphone.background.secondary"
        let scheduler = MockBackgroundTaskScheduler(permittedIdentifiers: [Self.stopSyncID, secondaryID])

        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        let replacementDate = Date(timeIntervalSince1970: 1_700_000_600)

        let initialRequest = BGProcessingTaskRequest(identifier: Self.stopSyncID)
        initialRequest.earliestBeginDate = firstDate
        try scheduler.submit(initialRequest)

        let replacementRequest = BGProcessingTaskRequest(identifier: Self.stopSyncID)
        replacementRequest.earliestBeginDate = replacementDate
        try scheduler.submit(replacementRequest)

        let secondaryRequest = BGProcessingTaskRequest(identifier: secondaryID)
        secondaryRequest.requiresNetworkConnectivity = true
        try scheduler.submit(secondaryRequest)

        let pending = await scheduler.pendingTaskRequests()
        #expect(pending.count == 2)
        let pendingStopSync = try #require(pending.first { $0.identifier == Self.stopSyncID })
        #expect(pendingStopSync.earliestBeginDate == replacementDate)

        scheduler.cancel(taskRequestWithIdentifier: Self.stopSyncID)
        #expect(scheduler.cancelledIdentifiers == [Self.stopSyncID])
        let afterSingleCancel = await scheduler.pendingTaskRequests()
        #expect(afterSingleCancel.map(\.identifier) == [secondaryID])

        scheduler.cancelAllTaskRequests()
        #expect(scheduler.cancelAllCount == 1)
        let afterCancelAll = await scheduler.pendingTaskRequests()
        #expect(afterCancelAll.isEmpty)
    }

    @Test func `Submitting unpermitted request throws BGTaskScheduler.Error.notPermitted`() {
        let scheduler = MockBackgroundTaskScheduler(permittedIdentifiers: [])
        let request = BGProcessingTaskRequest(identifier: Self.stopSyncID)

        #expect(throws: BGTaskScheduler.Error(.notPermitted)) {
            try scheduler.submit(request)
        }
    }

    // MARK: - Real BGTaskScheduler Adapter & Extension Safety

    @Test func `Real BGTaskScheduler adapter delegates to native register without infinite recursion`() {
        let scheduler: any BackgroundTaskScheduling = SystemBackgroundTaskScheduler.shared
        let unpermittedIdentifier = "org.onebusaway.tests.unpermitted.\(UUID().uuidString)"

        // Calling through the protocol adapter must reach BGTaskScheduler's native implementation,
        // returning false for an unpermitted identifier rather than recursing infinitely.
        let registered = scheduler.register(forTaskWithIdentifier: unpermittedIdentifier, using: nil) { task in
            task.setTaskCompleted(success: true)
        }
        #expect(!registered)

        let schedulerType: any BackgroundTaskScheduling.Type = BGTaskScheduler.self
        let taskType: any BackgroundTask.Type = BGTask.self
        #expect(ObjectIdentifier(schedulerType) == ObjectIdentifier(BGTaskScheduler.self))
        #expect(ObjectIdentifier(taskType) == ObjectIdentifier(BGTask.self))
    }

    // MARK: - BackgroundStopSyncHandler Production Consumer

    @Test func `BackgroundStopSyncHandler schedules processing request and syncs stops on launch`() async throws {
        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let fetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1"],
            answers: ["1": .success(.stops([makeStop("1_100"), makeStop("1_200")], etag: nil, lastModified: nil))]
        )
        let writtenRegions = Mutex<[Int]>([])
        let syncDate = Date(timeIntervalSince1970: 1_790_000_000)

        let handler = BackgroundStopSyncHandler(
            taskIdentifier: Self.stopSyncID,
            repository: repository,
            appVersion: "26.5.0",
            now: { syncDate },
            syncTargetProvider: { BackgroundStopSyncHandler.SyncTarget(regionID: 1, fetcher: fetcher) },
            onStopsWritten: { regionID in
                writtenRegions.withLock { $0.append(regionID) }
            }
        )

        let scheduler = MockBackgroundTaskScheduler(permittedIdentifiers: [Self.stopSyncID])
        #expect(handler.register(on: scheduler))

        let earliest = Date(timeIntervalSince1970: 1_790_003_600)
        try handler.schedule(on: scheduler, earliestBeginDate: earliest)

        let pending = await scheduler.pendingTaskRequests()
        let request = try #require(pending.first as? BGProcessingTaskRequest)
        #expect(request.identifier == Self.stopSyncID)
        #expect(request.earliestBeginDate == earliest)
        #expect(request.requiresNetworkConnectivity)
        #expect(!request.requiresExternalPower)

        let task = try #require(scheduler.simulateLaunch(identifier: Self.stopSyncID))
        await handler.activeTask?.value

        #expect(task.completions == [true])
        #expect(task.expirationHandler == nil)
        #expect(writtenRegions.withLock { $0 } == [1])

        let cachedStops = repository.stops(regionId: 1, after: nil, limit: 100).stops
        #expect(cachedStops.map(\.id) == ["1_100", "1_200"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .complete)
    }

    @Test func `BackgroundStopSyncHandler cancels in-flight sync and discards staged stops on expiration`() async throws {
        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let fetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1"],
            answers: ["1": .success(.stops([makeStop("1_100")], etag: nil, lastModified: nil))]
        )
        await fetcher.hold(agency: "1", failingWith: CancellationError())

        let writtenRegions = Mutex<[Int]>([])
        let handler = BackgroundStopSyncHandler(
            taskIdentifier: Self.stopSyncID,
            repository: repository,
            appVersion: "26.5.0",
            syncTargetProvider: { BackgroundStopSyncHandler.SyncTarget(regionID: 1, fetcher: fetcher) },
            onStopsWritten: { regionID in
                writtenRegions.withLock { $0.append(regionID) }
            }
        )

        let scheduler = MockBackgroundTaskScheduler(permittedIdentifiers: [Self.stopSyncID])
        #expect(handler.register(on: scheduler))

        let task = try #require(scheduler.simulateLaunch(identifier: Self.stopSyncID))
        await fetcher.waitUntilHolding()

        // Trigger BGTask expiration while the network fetch is suspended.
        task.simulateExpiration()
        await fetcher.release()
        await handler.activeTask?.value

        // Completed exactly once with success == false, no staged stops leaked, no callback fired.
        #expect(task.completions == [false])
        #expect(task.expirationHandler == nil)
        #expect(writtenRegions.withLock { $0 }.isEmpty)
        #expect(repository.stops(regionId: 1, after: nil, limit: 100).stops.isEmpty)
    }

    @Test func `BackgroundStopSyncHandler reports failure when sync fails and success when no target exists`() async throws {
        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)

        let response = HTTPURLResponse(
            url: URL(string: "https://example.com")!,
            statusCode: 500,
            httpVersion: "2",
            headerFields: ["Content-Type": "application/json"]
        )!
        let failingFetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1"],
            answers: ["1": .failure(APIError.requestFailure(response))]
        )

        let failingHandler = BackgroundStopSyncHandler(
            taskIdentifier: Self.stopSyncID,
            repository: repository,
            appVersion: "26.5.0",
            syncTargetProvider: { BackgroundStopSyncHandler.SyncTarget(regionID: 1, fetcher: failingFetcher) }
        )

        let scheduler = MockBackgroundTaskScheduler()
        #expect(failingHandler.register(on: scheduler))
        let failedTask = try #require(scheduler.simulateLaunch(identifier: Self.stopSyncID))
        await failingHandler.activeTask?.value
        #expect(failedTask.completions == [false])
        #expect(try repository.syncState(regionId: 1)?.outcome == .failed)

        let idleID = "org.onebusaway.iphone.background.idle"
        let idleHandler = BackgroundStopSyncHandler(
            taskIdentifier: idleID,
            repository: repository,
            appVersion: "26.5.0",
            syncTargetProvider: { nil }
        )
        #expect(idleHandler.register(on: scheduler))
        let idleTask = try #require(scheduler.simulateLaunch(identifier: idleID))
        await idleHandler.activeTask?.value
        #expect(idleTask.completions == [true])
    }

    @Test(.timeLimit(.minutes(1)))
    func `Overlapping foreground RegionStopSyncScheduler and BackgroundStopSyncHandler syncs serialize without wiping staged stops`() async throws {
        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let syncDate = Date(timeIntervalSince1970: 1_790_000_000)

        let foregroundFetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2"],
            answers: [
                "1": .success(.stops([makeStop("1_fg_1")], etag: nil, lastModified: nil)),
                "2": .success(.stops([makeStop("2_fg_2")], etag: nil, lastModified: nil)),
            ]
        )
        // Hold foreground sync after agency 1's rows are staged and agency 2 is waiting,
        // right where an unserialized overlapping sync's purgeSupersededStagedStops would wipe them.
        await foregroundFetcher.hold(agency: "2")

        let foregroundWrites = Mutex<[Int]>([])
        let foregroundScheduler = RegionStopSyncScheduler(
            service: RegionStopSyncService(repository: repository, appVersion: "26.5.0", now: { syncDate }),
            delay: .zero,
            onStopsWritten: { regionID in foregroundWrites.withLock { $0.append(regionID) } }
        )
        foregroundScheduler.schedule(regionID: 1, using: foregroundFetcher)
        let foregroundTask = foregroundScheduler.pendingSync
        await foregroundFetcher.waitUntilHolding()

        let backgroundFetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1"],
            answers: ["1": .success(.stops([makeStop("1_bg_1")], etag: nil, lastModified: nil))]
        )
        let backgroundWrites = Mutex<[Int]>([])
        let handler = BackgroundStopSyncHandler(
            taskIdentifier: Self.stopSyncID,
            repository: repository,
            appVersion: "26.5.0",
            now: { syncDate },
            syncTargetProvider: { BackgroundStopSyncHandler.SyncTarget(regionID: 1, fetcher: backgroundFetcher) },
            onStopsWritten: { regionID in backgroundWrites.withLock { $0.append(regionID) } }
        )

        let bgScheduler = MockBackgroundTaskScheduler(permittedIdentifiers: [Self.stopSyncID])
        #expect(handler.register(on: bgScheduler))
        let bgTask = try #require(bgScheduler.simulateLaunch(identifier: Self.stopSyncID))

        // Give the background task time to hit the serialization gate if it were unguarded.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await backgroundFetcher.calls.isEmpty)

        // Release foreground sync: foreground publishes both agencies cleanly, then background
        // acquires the gate, observes the fresh complete sync via policy, and skips without wiping.
        await foregroundFetcher.release()
        await foregroundTask?.value
        await handler.activeTask?.value

        #expect(await backgroundFetcher.calls.isEmpty)
        #expect(bgTask.completions == [true])
        #expect(foregroundWrites.withLock { $0 } == [1])
        #expect(backgroundWrites.withLock { $0 }.isEmpty)
        #expect(repository.stops(regionId: 1, after: nil, limit: 100).stops.map(\.id) == ["1_fg_1", "2_fg_2"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .complete)
    }

    @Test(.timeLimit(.minutes(1)))
    func `Expiring BackgroundStopSyncHandler while waiting on serialized foreground sync aborts cleanly`() async throws {
        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let syncDate = Date(timeIntervalSince1970: 1_790_000_000)

        let foregroundFetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1"],
            answers: ["1": .success(.stops([makeStop("1_fg_1")], etag: nil, lastModified: nil))]
        )
        await foregroundFetcher.hold(agency: "1")

        let foregroundScheduler = RegionStopSyncScheduler(
            service: RegionStopSyncService(repository: repository, appVersion: "26.5.0", now: { syncDate }),
            delay: .zero,
            onStopsWritten: { _ in }
        )
        foregroundScheduler.schedule(regionID: 1, using: foregroundFetcher)
        let foregroundTask = foregroundScheduler.pendingSync
        await foregroundFetcher.waitUntilHolding()

        let backgroundFetcher = FakeStopsForAgencyFetcher(
            agencyIDs: ["1"],
            answers: ["1": .success(.stops([makeStop("1_bg_1")], etag: nil, lastModified: nil))]
        )
        let handler = BackgroundStopSyncHandler(
            taskIdentifier: Self.stopSyncID,
            repository: repository,
            appVersion: "26.5.0",
            now: { syncDate },
            syncTargetProvider: { BackgroundStopSyncHandler.SyncTarget(regionID: 1, fetcher: backgroundFetcher) }
        )

        let bgScheduler = MockBackgroundTaskScheduler(permittedIdentifiers: [Self.stopSyncID])
        #expect(handler.register(on: bgScheduler))
        let bgTask = try #require(bgScheduler.simulateLaunch(identifier: Self.stopSyncID))

        try? await Task.sleep(for: .milliseconds(50))
        bgTask.simulateExpiration()
        await handler.activeTask?.value

        #expect(bgTask.completions == [false])
        #expect(await backgroundFetcher.calls.isEmpty)

        await foregroundFetcher.release()
        await foregroundTask?.value
        #expect(repository.stops(regionId: 1, after: nil, limit: 100).stops.map(\.id) == ["1_fg_1"])
    }

    @Test @MainActor func `CoreApplication registers and schedules background stop sync using bundle identifier`() async throws {
        let database = try StopCacheDatabase(inMemory: true)
        let suiteName = "org.onebusaway.tests.bgtasks.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let config = CoreAppConfig(
            regionsBaseURL: nil,
            apiKey: "TEST",
            appVersion: "26.5.0",
            userDefaults: userDefaults,
            queue: OperationQueue(),
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            regionsAPIPath: nil,
            dataLoader: MockDataLoader(testName: "CoreApplicationBackgroundTasks"),
            stopCacheDatabase: database,
            regionsFileStorage: InMemoryRegionsFileStorage()
        )
        let app = CoreApplication(config: config)
        let scheduler = MockBackgroundTaskScheduler()

        let expectedID = try #require(OBABackgroundTaskIdentifiers.identifier(for: .stopSync, bundle: .main))
        let expectedMaintenanceID = try #require(OBABackgroundTaskIdentifiers.identifier(for: .maintenance, bundle: .main))
        #expect(app.registerBackgroundTasks(using: scheduler, bundle: .main))
        #expect(scheduler.registeredIdentifiers == [expectedMaintenanceID, expectedID].sorted())

        let earliest = Date(timeIntervalSinceNow: 1_800)
        try app.scheduleBackgroundStopSync(using: scheduler, earliestBeginDate: earliest, bundle: .main)
        let pending = await scheduler.pendingTaskRequests()
        let request = try #require(pending.first as? BGProcessingTaskRequest)
        #expect(pending.count == 1)
        #expect(request.identifier == expectedID)
        #expect(request.earliestBeginDate == earliest)
        #expect(request.requiresNetworkConnectivity)
        #expect(!request.requiresExternalPower)

        // Calling scheduleBackgroundStopSyncIfPossible before system registration must be a safe no-op
        // rather than throwing BGTaskScheduler's Objective-C NSInternalInconsistencyException.
        app.scheduleBackgroundStopSyncIfPossible(earliestBeginDate: earliest, bundle: .main)
    }
}
