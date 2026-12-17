//
//  BackgroundMaintenanceHandlerTests.swift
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

// MARK: - Test Mocks

private nonisolated final class MaintenanceMockTask: BackgroundTask, Sendable {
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

private nonisolated final class MaintenanceMockScheduler: BackgroundTaskScheduling, Sendable {
    private struct Registration: @unchecked Sendable {
        let queue: DispatchQueue?
        let handler: @Sendable (any BackgroundTask) -> Void
    }

    private struct State: @unchecked Sendable {
        var registrations: [String: Registration] = [:]
        var submittedRequests: [BGTaskRequest] = []
    }

    private let state = Mutex(State())

    @discardableResult
    func register(
        forTaskWithIdentifier identifier: String,
        using queue: DispatchQueue?,
        launchHandler: @escaping @Sendable (any BackgroundTask) -> Void
    ) -> Bool {
        state.withLock {
            $0.registrations[identifier] = Registration(queue: queue, handler: launchHandler)
            return true
        }
    }

    func submit(_ taskRequest: BGTaskRequest) throws {
        state.withLock {
            $0.submittedRequests.removeAll { $0.identifier == taskRequest.identifier }
            $0.submittedRequests.append(taskRequest)
        }
    }

    func cancel(taskRequestWithIdentifier identifier: String) {
        state.withLock {
            $0.submittedRequests.removeAll { $0.identifier == identifier }
        }
    }

    func cancelAllTaskRequests() {
        state.withLock { $0.submittedRequests.removeAll() }
    }

    func pendingTaskRequests() async -> [BGTaskRequest] {
        state.withLock { $0.submittedRequests }
    }

    var registeredIdentifiers: [String] {
        state.withLock { Array($0.registrations.keys).sorted() }
    }

    @discardableResult
    func simulateLaunch(identifier: String) -> MaintenanceMockTask? {
        guard let registration = state.withLock({ $0.registrations[identifier] }) else { return nil }
        let task = MaintenanceMockTask(identifier: identifier)
        registration.handler(task)
        return task
    }
}

private struct MaintenanceInMemoryRegionsStorage: RegionsFileStorageProtocol {
    func loadDefaultRegions() throws -> [Region]? { nil }
    func saveDefaultRegions(_ regions: [Region]) throws {}
    func loadCustomRegions() throws -> [Region] { [] }
    func saveCustomRegion(_ region: Region) throws {}
    func deleteCustomRegion(identifier: RegionIdentifier) throws {}
}

// MARK: - Tests

@Suite("Background Maintenance Handler Tests")
struct BackgroundMaintenanceHandlerTests {

    private static let maintenanceID = "org.onebusaway.iphone.background.maintenance"

    nonisolated private func makeStop(_ id: StopID, regionID: Int) -> Stop {
        Stop(
            id: id,
            name: "Stop \(id)",
            code: id,
            location: CLLocation(latitude: 47.6062, longitude: -122.3321),
            regionIdentifier: regionID
        )
    }

    @Test func `Periodic maintenance prunes expired stops, clears retired regions, and runs vacuum`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaintenanceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("stop_cache.sqlite").path
        let suiteName = "org.onebusaway.tests.maintenance.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let database = try StopCacheDatabase(databasePath: dbPath, userDefaults: userDefaults)
        let repository = StopCacheRepository(database: database)

        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let fortyDaysAgo = now.addingTimeInterval(-40 * 86_400)
        let fiveDaysAgo = now.addingTimeInterval(-5 * 86_400)

        // Active region 1: one expired batch + one fresh stop.
        let expiredBatch = (1...120).map { makeStop("1_exp_\($0)", regionID: 1) }
        try repository.writeSyncedStops(expiredBatch, regionId: 1, syncedAt: fortyDaysAgo)
        try repository.writeSyncedStops([makeStop("1_fresh", regionID: 1)], regionId: 1, syncedAt: fiveDaysAgo)

        // Retired region 999 (even with fresh timestamp) should be cleared completely when excluded from knownRegionIDs.
        try repository.writeSyncedStops([makeStop("999_retired", regionID: 999)], regionId: 999, syncedAt: fiveDaysAgo)

        let results = Mutex<[BackgroundMaintenanceHandler.Result]>([])
        let handler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            expirationInterval: StopCacheFreshnessPolicy.expirationInterval,
            freelistPageThreshold: 1,
            now: { now },
            targetProvider: {
                BackgroundMaintenanceHandler.MaintenanceTarget(
                    activeRegionID: 1,
                    knownRegionIDs: [1, 2]
                )
            },
            onMaintenanceCompleted: { result in
                results.withLock { $0.append(result) }
            }
        )

        let scheduler = MaintenanceMockScheduler()
        #expect(handler.register(on: scheduler))
        let earliest = now.addingTimeInterval(3_600)
        try handler.schedule(on: scheduler, earliestBeginDate: earliest)

        let pending = await scheduler.pendingTaskRequests()
        let request = try #require(pending.first as? BGProcessingTaskRequest)
        #expect(request.identifier == Self.maintenanceID)
        #expect(request.earliestBeginDate == earliest)
        #expect(!request.requiresNetworkConnectivity)
        #expect(request.requiresExternalPower)

        let bgTask = try #require(scheduler.simulateLaunch(identifier: Self.maintenanceID))
        await handler.activeTask?.value

        #expect(bgTask.completions == [true])
        #expect(results.withLock { $0 } == [BackgroundMaintenanceHandler.Result(didRunVacuum: true, cancelled: false)])

        let region1Remaining = repository.stops(regionId: 1, after: nil, limit: 200).stops
        #expect(region1Remaining.map(\.id) == ["1_fresh"])
        #expect(repository.stops(regionId: 999, after: nil, limit: 10).stops.isEmpty)
        #expect(database.freelistCount == 0)
    }

    @Test func `Budget expiration cancels maintenance cleanly and reports failure`() async throws {
        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let gateStarted = Mutex(false)
        let gate = AsyncStream<Void>.makeStream()

        let handler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            targetProvider: {
                gateStarted.withLock { $0 = true }
                gate.continuation.yield()
                try? await Task.sleep(for: .seconds(5))
                return BackgroundMaintenanceHandler.MaintenanceTarget(activeRegionID: 1, knownRegionIDs: [1])
            }
        )

        let scheduler = MaintenanceMockScheduler()
        #expect(handler.register(on: scheduler))
        let bgTask = try #require(scheduler.simulateLaunch(identifier: Self.maintenanceID))

        var iterator = gate.stream.makeAsyncIterator()
        await iterator.next()
        #expect(gateStarted.withLock { $0 })

        bgTask.simulateExpiration()
        await handler.activeTask?.value

        #expect(bgTask.completions == [false])
    }

    @Test func `Maintenance interleaves with concurrent foreground stop reads and writes`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaintenanceConcurrency-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let database = try StopCacheDatabase(databasePath: tempDir.appendingPathComponent("stop_cache.sqlite").path)
        let repository = StopCacheRepository(database: database)

        let now = Date()
        let oldDate = now.addingTimeInterval(-45 * 86_400)
        let staleStops = (1...1_500).map { makeStop("1_stale_\($0)", regionID: 1) }
        try repository.writeSyncedStops(staleStops, regionId: 1, syncedAt: oldDate)

        let fgSeed = makeStop("1_fg_seed", regionID: 1)
        repository.saveStops([fgSeed], regionId: 1)

        let handler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            now: { now },
            targetProvider: {
                BackgroundMaintenanceHandler.MaintenanceTarget(activeRegionID: 1, knownRegionIDs: [1])
            }
        )
        let bgTask = MaintenanceMockTask(identifier: Self.maintenanceID)
        handler.handle(bgTask)

        // Concurrent foreground writes and reads must complete cleanly while maintenance runs.
        let foregroundWritesAndReadsSucceeded = await withTaskGroup(of: Bool.self) { group in
            for idx in 1...10 {
                group.addTask {
                    let fgStop = self.makeStop("1_fg_\(idx)", regionID: 1)
                    repository.saveStops([fgStop], regionId: 1)
                    let readBack = repository.stop(stopID: fgStop.id, regionId: 1)
                    let seedRead = repository.stop(stopID: fgSeed.id, regionId: 1)
                    return readBack?.id == fgStop.id && seedRead?.id == fgSeed.id
                }
            }

            var allPassed = true
            for await passed in group {
                if !passed { allPassed = false }
            }
            return allPassed
        }

        await handler.activeTask?.value

        #expect(foregroundWritesAndReadsSucceeded)
        #expect(bgTask.completions == [true])
        #expect(repository.stop(stopID: "1_stale_1", regionId: 1) == nil)
        #expect(repository.stop(stopID: "1_fg_10", regionId: 1) != nil)
    }

    @Test @MainActor func `CoreApplication launch and refreshServices do not prune expired stops synchronously or on launch`() async throws {
        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let expiredDate = Date(timeIntervalSince1970: 1_000_000_000)
        try repository.writeSyncedStops([makeStop("1_expired_on_launch", regionID: 1)], regionId: 1, syncedAt: expiredDate)

        let suiteName = "org.onebusaway.tests.launch.\(UUID().uuidString)"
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
            dataLoader: MockDataLoader(testName: "BackgroundMaintenanceLaunch"),
            stopCacheDatabase: database,
            regionsFileStorage: MaintenanceInMemoryRegionsStorage()
        )
        let app = CoreApplication(config: config)
        app.refreshServices()

        // Allow any utility tasks to settle; expired rows must stay untouched until background maintenance runs.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(repository.stop(stopID: "1_expired_on_launch", regionId: 1) != nil)

        // Scheduling via CoreApplication submits a maintenance BGProcessingTaskRequest.
        let scheduler = MaintenanceMockScheduler()
        #expect(app.registerBackgroundTasks(using: scheduler, bundle: .main))
        #expect(scheduler.registeredIdentifiers.contains(Self.maintenanceID))

        let earliest = Date(timeIntervalSinceNow: 3_600)
        try app.scheduleBackgroundMaintenance(using: scheduler, earliestBeginDate: earliest, bundle: .main)

        let pending = await scheduler.pendingTaskRequests()
        let maintenanceRequest = try #require(pending.first { $0.identifier == Self.maintenanceID } as? BGProcessingTaskRequest)
        #expect(maintenanceRequest.earliestBeginDate == earliest)
        #expect(!maintenanceRequest.requiresNetworkConnectivity)
        #expect(maintenanceRequest.requiresExternalPower)
    }
}
