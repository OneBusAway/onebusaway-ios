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

private nonisolated final class PrefetchRecordingDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
    private let responseData: Data
    private let shouldGateFirstRequest: Bool
    private let gateStarted = AsyncStream<Void>.makeStream()
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var firstContinuation: CheckedContinuation<(Data, URLResponse), Error>?

    init(responseData: Data, gateFirstRequest: Bool = false) {
        self.responseData = responseData
        self.shouldGateFirstRequest = gateFirstRequest
    }

    var recordedRequests: [URLRequest] {
        lock.withLock { requests }
    }

    func waitForFirstRequest() async {
        var iterator = gateStarted.stream.makeAsyncIterator()
        await iterator.next()
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let isFirst = lock.withLock { () -> Bool in
            requests.append(request)
            return requests.count == 1
        }

        if shouldGateFirstRequest, isFirst {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let alreadyCancelled = lock.withLock { () -> Bool in
                        if Task.isCancelled {
                            return true
                        }
                        firstContinuation = continuation
                        return false
                    }
                    gateStarted.continuation.yield()
                    if alreadyCancelled {
                        continuation.resume(throwing: CancellationError())
                    }
                }
            } onCancel: {
                let continuation = lock.withLock { () -> CheckedContinuation<(Data, URLResponse), Error>? in
                    defer { firstContinuation = nil }
                    return firstContinuation
                }
                continuation?.resume(throwing: CancellationError())
            }
        }

        try Task.checkCancellation()
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (responseData, response)
    }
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

    @Test func `Repeated background scheduling preserves earliestBeginDate before and after successful maintenance`() async throws {
        let suiteName = "org.onebusaway.tests.maintenance.schedule.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let database = try StopCacheDatabase(inMemory: true, userDefaults: userDefaults)
        let repository = StopCacheRepository(database: database)

        let t0 = Date(timeIntervalSince1970: 2_000_000_000)
        let currentNow = Mutex(t0)

        let handler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            userDefaults: userDefaults,
            now: { currentNow.withLock { $0 } },
            targetProvider: {
                BackgroundMaintenanceHandler.MaintenanceTarget(activeRegionID: 1, knownRegionIDs: [1])
            }
        )

        let scheduler = MaintenanceMockScheduler()
        #expect(handler.register(on: scheduler))

        // First backgrounding before any run latches `now` (t0) rather than deferring 24h.
        try handler.schedule(on: scheduler)
        let firstPending = try #require((await scheduler.pendingTaskRequests()).first as? BGProcessingTaskRequest)
        #expect(firstPending.earliestBeginDate == t0)

        // Backgrounding again 4 hours later must not push earliestBeginDate forward.
        currentNow.withLock { $0 = t0.addingTimeInterval(4 * 3_600) }
        try handler.schedule(on: scheduler)
        let secondPending = try #require((await scheduler.pendingTaskRequests()).first as? BGProcessingTaskRequest)
        #expect(secondPending.earliestBeginDate == t0)

        // Simulate successful overnight execution at T1 = t0 + 10h.
        let t1 = t0.addingTimeInterval(10 * 3_600)
        currentNow.withLock { $0 = t1 }
        _ = try #require(scheduler.simulateLaunch(identifier: Self.maintenanceID))
        await handler.activeTask?.value
        #expect(StopCacheMaintenancePolicy.lastRunDate(in: userDefaults) == t1)

        // Next day backgroundings anchor on T1 + 24h and do not slide forward.
        let expectedNext = t1.addingTimeInterval(BackgroundMaintenanceHandler.defaultEarliestBeginInterval)
        currentNow.withLock { $0 = t1.addingTimeInterval(2 * 3_600) }
        try handler.schedule(on: scheduler)
        let thirdPending = try #require((await scheduler.pendingTaskRequests()).first as? BGProcessingTaskRequest)
        #expect(thirdPending.earliestBeginDate == expectedNext)

        currentNow.withLock { $0 = t1.addingTimeInterval(12 * 3_600) }
        try handler.schedule(on: scheduler)
        let fourthPending = try #require((await scheduler.pendingTaskRequests()).first as? BGProcessingTaskRequest)
        #expect(fourthPending.earliestBeginDate == expectedNext)

        // A cancelled maintenance task does not advance the recorded last-run timestamp.
        let cancelledHandler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            userDefaults: userDefaults,
            now: { t1.addingTimeInterval(20 * 3_600) },
            targetProvider: {
                try? await Task.sleep(for: .seconds(5))
                return BackgroundMaintenanceHandler.MaintenanceTarget(activeRegionID: 1, knownRegionIDs: [1])
            }
        )
        #expect(cancelledHandler.register(on: scheduler))
        let expiringTask = try #require(scheduler.simulateLaunch(identifier: Self.maintenanceID))
        expiringTask.simulateExpiration()
        await cancelledHandler.activeTask?.value
        #expect(StopCacheMaintenancePolicy.lastRunDate(in: userDefaults) == t1)
    }

    @Test @MainActor func `CoreApplication launch fallback prunes expired stops only when overdue`() async throws {
        let expiredDate = Date(timeIntervalSince1970: 1_000_000_000)

        // Recent maintenance (2 days ago): launch does not prune.
        let recentSuite = "org.onebusaway.tests.fallback.recent.\(UUID().uuidString)"
        let recentDefaults = UserDefaults(suiteName: recentSuite)!
        defer { recentDefaults.removePersistentDomain(forName: recentSuite) }

        let twoDaysAgo = Date().addingTimeInterval(-2 * 86_400)
        StopCacheMaintenancePolicy.recordSuccessfulRun(at: twoDaysAgo, in: recentDefaults)

        let recentDB = try StopCacheDatabase(inMemory: true, userDefaults: recentDefaults)
        let recentRepo = StopCacheRepository(database: recentDB)
        try recentRepo.writeSyncedStops([makeStop("1_recent_skip", regionID: 1)], regionId: 1, syncedAt: expiredDate)

        let recentConfig = CoreAppConfig(
            regionsBaseURL: nil,
            apiKey: "TEST",
            appVersion: "26.5.0",
            userDefaults: recentDefaults,
            queue: OperationQueue(),
            locationService: LocationService(userDefaults: recentDefaults, locationManager: LocationManagerMock()),
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            regionsAPIPath: nil,
            dataLoader: MockDataLoader(testName: "FallbackRecent"),
            stopCacheDatabase: recentDB,
            regionsFileStorage: MaintenanceInMemoryRegionsStorage()
        )
        let recentApp = CoreApplication(config: recentConfig)
        #expect(recentApp.stopCacheFallbackPruneTask == nil)
        #expect(recentRepo.stop(stopID: "1_recent_skip", regionId: 1) != nil)

        // Overdue maintenance (8 days ago): launch fallback prunes expired rows and updates lastRunDate.
        let overdueSuite = "org.onebusaway.tests.fallback.overdue.\(UUID().uuidString)"
        let overdueDefaults = UserDefaults(suiteName: overdueSuite)!
        defer { overdueDefaults.removePersistentDomain(forName: overdueSuite) }

        let eightDaysAgo = Date().addingTimeInterval(-8 * 86_400)
        StopCacheMaintenancePolicy.recordSuccessfulRun(at: eightDaysAgo, in: overdueDefaults)

        let overdueDB = try StopCacheDatabase(inMemory: true, userDefaults: overdueDefaults)
        let overdueRepo = StopCacheRepository(database: overdueDB)
        try overdueRepo.writeSyncedStops([makeStop("1_overdue_pruned", regionID: 1)], regionId: 1, syncedAt: expiredDate)

        let overdueConfig = CoreAppConfig(
            regionsBaseURL: nil,
            apiKey: "TEST",
            appVersion: "26.5.0",
            userDefaults: overdueDefaults,
            queue: OperationQueue(),
            locationService: LocationService(userDefaults: overdueDefaults, locationManager: LocationManagerMock()),
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            regionsAPIPath: nil,
            dataLoader: MockDataLoader(testName: "FallbackOverdue"),
            stopCacheDatabase: overdueDB,
            regionsFileStorage: MaintenanceInMemoryRegionsStorage()
        )
        let overdueApp = CoreApplication(config: overdueConfig)
        await overdueApp.stopCacheFallbackPruneTask?.value

        #expect(overdueRepo.stop(stopID: "1_overdue_pruned", regionId: 1) == nil)
        let updatedRun = try #require(StopCacheMaintenancePolicy.lastRunDate(in: overdueDefaults))
        #expect(updatedRun > eightDaysAgo)
    }

    @Test func `pruneExpiredStops reports false when cancelled after first incremental vacuum chunk`() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaintenanceVacuumCancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "org.onebusaway.tests.vacuum.cancel.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let database = try StopCacheDatabase(
            databasePath: tempDir.appendingPathComponent("stop_cache.sqlite").path,
            userDefaults: userDefaults
        )
        let repository = StopCacheRepository(database: database)

        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let expiredDate = now.addingTimeInterval(-40 * 86_400)
        let expiredStops = (1...2_500).map { makeStop("1_vac_\($0)", regionID: 1) }
        try repository.writeSyncedStops(expiredStops, regionId: 1, syncedAt: expiredDate)

        // Cancel as soon as incremental vacuum shrinks the freelist after its first chunk.
        let peakFreelist = Mutex<Int?>(nil)
        let didRunVacuum = repository.pruneExpiredStops(
            activeRegionID: 1,
            olderThan: now.addingTimeInterval(-30 * 86_400),
            knownRegionIDs: [1],
            freelistPageThreshold: 1,
            shouldContinue: {
                let currentFreelist = database.freelistCount
                return peakFreelist.withLock { peak in
                    if let seen = peak {
                        if currentFreelist < seen {
                            return false
                        }
                        if currentFreelist > seen {
                            peak = currentFreelist
                        }
                    } else if currentFreelist > 0 {
                        peak = currentFreelist
                    }
                    return true
                }
            }
        )

        #expect(!didRunVacuum)
    }

    // MARK: - Background Arrival Prefetching

    private func makeArrivalsTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MaintenanceArrivals-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePrefetchAPIService(dataLoader: any URLDataLoader) -> RESTAPIService {
        RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: "TEST",
            appVersion: "26.5.0",
            uuid: "12345",
            dataLoader: dataLoader,
            retryPolicy: .disabled
        )
    }

    @Test func `Maintenance prefetches arrivals with allowsConstrainedNetworkAccess disabled and records fresh timestamps`() async throws {
        let arrivalsDir = try makeArrivalsTempDirectory()
        defer { try? FileManager.default.removeItem(at: arrivalsDir) }
        let savedArrivals = SavedArrivalsStore(directory: arrivalsDir)

        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let payload = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        let dataLoader = PrefetchRecordingDataLoader(responseData: payload)
        let apiService = makePrefetchAPIService(dataLoader: dataLoader)
        let fixedNow = Date(timeIntervalSince1970: 2_100_000_000)
        let policy = NetworkPathPolicy(initialConstraints: .unconstrained)
        let results = Mutex<[BackgroundMaintenanceHandler.Result]>([])

        let handler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            now: { fixedNow },
            networkPathPolicy: policy,
            powerStateProvider: { false },
            targetProvider: {
                BackgroundMaintenanceHandler.MaintenanceTarget(
                    activeRegionID: 1,
                    knownRegionIDs: [1],
                    arrivalsPrefetch: BackgroundMaintenanceHandler.ArrivalsPrefetchTarget(
                        regionID: 1,
                        stopIDs: ["1_10914", "1_75414"],
                        apiService: apiService,
                        savedArrivals: savedArrivals
                    )
                )
            },
            onMaintenanceCompleted: { result in
                results.withLock { $0.append(result) }
            }
        )

        let bgTask = MaintenanceMockTask(identifier: Self.maintenanceID)
        handler.handle(bgTask)
        await handler.activeTask?.value

        #expect(bgTask.completions == [true])
        #expect(results.withLock { $0 } == [BackgroundMaintenanceHandler.Result(didRunVacuum: false, cancelled: false, prefetchedStopCount: 2)])

        let requests = dataLoader.recordedRequests
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { !$0.allowsConstrainedNetworkAccess })

        for stopID in ["1_10914", "1_75414"] {
            let fresh = try #require(savedArrivals.load(
                kind: .arrivals,
                stopID: stopID,
                regionID: 1,
                maxAge: 60,
                now: fixedNow.addingTimeInterval(30)
            ))
            #expect(fresh.savedAt == fixedNow)
            #expect(fresh.body == payload)

            let expired = savedArrivals.load(
                kind: .arrivals,
                stopID: stopID,
                regionID: 1,
                maxAge: 60,
                now: fixedNow.addingTimeInterval(61)
            )
            #expect(expired == nil)
        }
    }

    @Test func `Low Power Mode opts out of background arrival prefetch while completing maintenance`() async throws {
        let arrivalsDir = try makeArrivalsTempDirectory()
        defer { try? FileManager.default.removeItem(at: arrivalsDir) }
        let savedArrivals = SavedArrivalsStore(directory: arrivalsDir)

        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let dataLoader = PrefetchRecordingDataLoader(responseData: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json"))
        let apiService = makePrefetchAPIService(dataLoader: dataLoader)
        let policy = NetworkPathPolicy(initialConstraints: .unconstrained)
        let results = Mutex<[BackgroundMaintenanceHandler.Result]>([])

        let handler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            networkPathPolicy: policy,
            powerStateProvider: { true },
            targetProvider: {
                BackgroundMaintenanceHandler.MaintenanceTarget(
                    activeRegionID: 1,
                    knownRegionIDs: [1],
                    arrivalsPrefetch: BackgroundMaintenanceHandler.ArrivalsPrefetchTarget(
                        regionID: 1,
                        stopIDs: ["1_10914"],
                        apiService: apiService,
                        savedArrivals: savedArrivals
                    )
                )
            },
            onMaintenanceCompleted: { result in
                results.withLock { $0.append(result) }
            }
        )

        let bgTask = MaintenanceMockTask(identifier: Self.maintenanceID)
        handler.handle(bgTask)
        await handler.activeTask?.value

        #expect(bgTask.completions == [true])
        #expect(results.withLock { $0 } == [BackgroundMaintenanceHandler.Result(didRunVacuum: false, cancelled: false, prefetchedStopCount: 0)])
        #expect(dataLoader.recordedRequests.isEmpty)
        #expect(savedArrivals.load(kind: .arrivals, stopID: "1_10914", regionID: 1) == nil)
    }

    @Test func `Constrained network policy opts out of background arrival prefetch`() async throws {
        let arrivalsDir = try makeArrivalsTempDirectory()
        defer { try? FileManager.default.removeItem(at: arrivalsDir) }
        let savedArrivals = SavedArrivalsStore(directory: arrivalsDir)

        let database = try StopCacheDatabase(inMemory: true)
        let repository = StopCacheRepository(database: database)
        let dataLoader = PrefetchRecordingDataLoader(responseData: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json"))
        let apiService = makePrefetchAPIService(dataLoader: dataLoader)
        let constrainedPolicy = NetworkPathPolicy(
            initialConstraints: NetworkPathConstraints(isSatisfied: true, isConstrained: true, isExpensive: true)
        )
        let results = Mutex<[BackgroundMaintenanceHandler.Result]>([])

        let handler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            networkPathPolicy: constrainedPolicy,
            powerStateProvider: { false },
            targetProvider: {
                BackgroundMaintenanceHandler.MaintenanceTarget(
                    activeRegionID: 1,
                    knownRegionIDs: [1],
                    arrivalsPrefetch: BackgroundMaintenanceHandler.ArrivalsPrefetchTarget(
                        regionID: 1,
                        stopIDs: ["1_10914"],
                        apiService: apiService,
                        savedArrivals: savedArrivals
                    )
                )
            },
            onMaintenanceCompleted: { result in
                results.withLock { $0.append(result) }
            }
        )

        let bgTask = MaintenanceMockTask(identifier: Self.maintenanceID)
        handler.handle(bgTask)
        await handler.activeTask?.value

        #expect(bgTask.completions == [true])
        #expect(results.withLock { $0 } == [BackgroundMaintenanceHandler.Result(didRunVacuum: false, cancelled: false, prefetchedStopCount: 0)])
        #expect(dataLoader.recordedRequests.isEmpty)
        #expect(savedArrivals.load(kind: .arrivals, stopID: "1_10914", regionID: 1) == nil)
    }

    @Test func `Early BGTask expiration cancels in-flight arrival prefetch without saving partial response`() async throws {
        let suiteName = "org.onebusaway.tests.maintenance.prefetch-cancel.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let arrivalsDir = try makeArrivalsTempDirectory()
        defer { try? FileManager.default.removeItem(at: arrivalsDir) }
        let savedArrivals = SavedArrivalsStore(directory: arrivalsDir)

        let database = try StopCacheDatabase(inMemory: true, userDefaults: userDefaults)
        let repository = StopCacheRepository(database: database)
        let dataLoader = PrefetchRecordingDataLoader(
            responseData: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json"),
            gateFirstRequest: true
        )
        let apiService = makePrefetchAPIService(dataLoader: dataLoader)
        let results = Mutex<[BackgroundMaintenanceHandler.Result]>([])

        let handler = BackgroundMaintenanceHandler(
            taskIdentifier: Self.maintenanceID,
            repository: repository,
            userDefaults: userDefaults,
            networkPathPolicy: NetworkPathPolicy(initialConstraints: .unconstrained),
            powerStateProvider: { false },
            targetProvider: {
                BackgroundMaintenanceHandler.MaintenanceTarget(
                    activeRegionID: 1,
                    knownRegionIDs: [1],
                    arrivalsPrefetch: BackgroundMaintenanceHandler.ArrivalsPrefetchTarget(
                        regionID: 1,
                        stopIDs: ["1_10914", "1_75414"],
                        apiService: apiService,
                        savedArrivals: savedArrivals
                    )
                )
            },
            onMaintenanceCompleted: { result in
                results.withLock { $0.append(result) }
            }
        )

        let bgTask = MaintenanceMockTask(identifier: Self.maintenanceID)
        handler.handle(bgTask)

        await dataLoader.waitForFirstRequest()
        bgTask.simulateExpiration()
        await handler.activeTask?.value

        #expect(bgTask.completions == [false])
        #expect(results.withLock { $0 } == [BackgroundMaintenanceHandler.Result(didRunVacuum: false, cancelled: true, prefetchedStopCount: 0)])
        #expect(dataLoader.recordedRequests.count == 1)
        #expect(savedArrivals.load(kind: .arrivals, stopID: "1_10914", regionID: 1) == nil)
        #expect(savedArrivals.load(kind: .arrivals, stopID: "1_75414", regionID: 1) == nil)
        #expect(StopCacheMaintenancePolicy.lastRunDate(in: userDefaults) == nil)
    }

    @Test @MainActor func `CoreApplication wires top 5 favorite and recent stops into BackgroundMaintenanceHandler`() async throws {
        let suiteName = "org.onebusaway.tests.maintenance.app-prefetch.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName)!
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let arrivalsDir = try makeArrivalsTempDirectory()
        defer { try? FileManager.default.removeItem(at: arrivalsDir) }
        let savedArrivals = SavedArrivalsStore(directory: arrivalsDir)

        let database = try StopCacheDatabase(inMemory: true, userDefaults: userDefaults)
        let dataLoader = PrefetchRecordingDataLoader(
            responseData: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        )
        let policy = NetworkPathPolicy(initialConstraints: .unconstrained)

        let config = CoreAppConfig(
            regionsBaseURL: nil,
            apiKey: "TEST",
            appVersion: "26.5.0",
            userDefaults: userDefaults,
            queue: OperationQueue(),
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            regionsAPIPath: nil,
            dataLoader: dataLoader,
            stopCacheDatabase: database,
            savedArrivals: savedArrivals,
            regionsFileStorage: MaintenanceInMemoryRegionsStorage(),
            networkPathPolicy: policy
        )
        let app = CoreApplication(config: config)
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        let region = try #require(app.currentRegion)
        let regionID = region.regionIdentifier

        let favUnpinned = Bookmark(name: "Fav Unpinned", regionIdentifier: regionID, stop: makeStop("1_fav_1", regionID: regionID))
        favUnpinned.isFavorite = true
        let favPinned = Bookmark(name: "Fav Pinned", regionIdentifier: regionID, stop: makeStop("1_fav_pinned", regionID: regionID))
        favPinned.isFavorite = true
        favPinned.isPinned = true
        let nonFav = Bookmark(name: "Not Fav", regionIdentifier: regionID, stop: makeStop("1_non_fav", regionID: regionID))
        let otherRegionFav = Bookmark(name: "Other Region", regionIdentifier: regionID + 1, stop: makeStop("2_other", regionID: regionID + 1))
        otherRegionFav.isFavorite = true

        app.userDataStore.add(favUnpinned, to: nil)
        app.userDataStore.add(favPinned, to: nil)
        app.userDataStore.add(nonFav, to: nil)
        app.userDataStore.add(otherRegionFav, to: nil)

        // Add recents (oldest first so newest stays at index 0), including a duplicate of `1_fav_1`.
        app.userDataStore.addRecentStop(makeStop("1_recent_4", regionID: regionID), region: region)
        app.userDataStore.addRecentStop(makeStop("1_recent_3", regionID: regionID), region: region)
        app.userDataStore.addRecentStop(makeStop("1_recent_2", regionID: regionID), region: region)
        app.userDataStore.addRecentStop(makeStop("1_fav_1", regionID: regionID), region: region)
        app.userDataStore.addRecentStop(makeStop("1_recent_1", regionID: regionID), region: region)

        let selectedStopIDs = app.backgroundArrivalPrefetchStopIDs(limit: BackgroundMaintenanceHandler.defaultMaxPrefetchStops)
        #expect(selectedStopIDs == ["1_fav_pinned", "1_fav_1", "1_recent_1", "1_recent_2", "1_recent_3"])

        let handler = try #require(app.makeBackgroundMaintenanceHandler(bundle: .main))
        let bgTask = MaintenanceMockTask(identifier: handler.taskIdentifier)
        handler.handle(bgTask)
        await handler.activeTask?.value

        #expect(bgTask.completions == [true])
        let arrivalRequests = dataLoader.recordedRequests.filter {
            $0.url?.path.contains("arrivals-and-departures-for-stop") == true
        }
        #expect(arrivalRequests.count == 5)
        #expect(arrivalRequests.allSatisfy { !$0.allowsConstrainedNetworkAccess })
        for stopID in selectedStopIDs {
            #expect(savedArrivals.load(kind: .arrivals, stopID: stopID, regionID: regionID) != nil)
        }
        #expect(savedArrivals.load(kind: .arrivals, stopID: "1_recent_4", regionID: regionID) == nil)
    }
}
