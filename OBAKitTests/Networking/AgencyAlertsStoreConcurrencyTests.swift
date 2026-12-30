//
//  AgencyAlertsStoreConcurrencyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Regression coverage for the `Mutex` synchronization on `AgencyAlertsStore`.
///
/// The store's mutable state (`agencies`, `alerts`, `readAlertIDs`, and the mirrored
/// `readAgencyAlertIDs` UserDefaults key) is touched from several contexts at once:
/// `update()` from a background `Task`, `markAlertRead`/UI reads from `@MainActor`,
/// and region-change clears from `@MainActor`. Removing the mutex or
/// hoisting a mutation out of its critical section should surface here under Thread
/// Sanitizer (preferred CI run) — and without TSan, an unhandled race typically
/// still manifests as a crash or a count mismatch when the fanout is wide enough.
@Suite(.serialized)
final class AgencyAlertsStoreConcurrencyTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func createApplication(dataLoader: MockDataLoader) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )
        return Application(config: config)
    }

    /// Builds N high-severity alerts whose active period starts "now" so they pass
    /// the 8-hour recency filter exercised by `recentHighSeverityAlerts`.
    private func makeRecentHighSeverityAlerts(count: Int) throws -> [AgencyAlert] {
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let agency = try #require(agencies.first)

        var period = TransitRealtime_TimeRange()
        period.start = UInt64(Date().timeIntervalSince1970)

        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = agency.agencyID

        var transitAlert = TransitRealtime_Alert()
        transitAlert.severityLevel = .warning
        transitAlert.informedEntity = [entitySelector]
        transitAlert.activePeriod = [period]

        return try (0..<count).map { index in
            var feedEntity = TransitRealtime_FeedEntity()
            feedEntity.id = "concurrency-test-alert-\(index)"
            feedEntity.alert = transitAlert
            return try AgencyAlert(feedEntity: feedEntity, agency: agency)
        }
    }

    // MARK: - Fanout

    /// Spins up concurrent reads and writes that all funnel through `stateLock`:
    /// `markAlertRead`, `isAlertUnread`, `recentHighSeverityAlerts`, and `agencyAlerts`.
    /// If the lock is missing or held inconsistently, TSan will flag the data race;
    /// without TSan, a corrupted `Set<AgencyAlert>` typically crashes the run.
    @Test @MainActor
    func `Concurrent reads and writes do not crash or corrupt state`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let store = app.alertsStore

        let alerts = try makeRecentHighSeverityAlerts(count: 25)
        store.insertAlerts(alerts)

        // Sanity baseline before the fanout: every seeded alert is present and unread.
        #expect(store.recentHighSeverityAlerts.count == alerts.count)
        #expect(store.recentUnreadHighSeverityAlerts.count == alerts.count)

        // 25 alerts × 4 task groups × ~25 inner iterations is wide enough that an
        // unsynchronized read of `alerts`/`readAlertIDs` races on a real CPU.
        let iterations = 25
        await withTaskGroup(of: Void.self) { group in
            for alert in alerts {
                group.addTask {
                    for _ in 0..<iterations {
                        store.markAlertRead(alert)
                    }
                }
                group.addTask {
                    for _ in 0..<iterations {
                        _ = store.isAlertUnread(alert)
                    }
                }
            }
            group.addTask {
                for _ in 0..<iterations {
                    _ = store.recentHighSeverityAlerts
                }
            }
            group.addTask {
                for _ in 0..<iterations {
                    _ = store.agencyAlerts
                }
            }
        }

        // After the fanout, every alert must be marked read exactly once (idempotent
        // inserts into a `Set`), and the alert set itself must be intact.
        #expect(store.recentHighSeverityAlerts.count == alerts.count)
        #expect(store.recentUnreadHighSeverityAlerts.isEmpty)
        for alert in alerts {
            #expect(!store.isAlertUnread(alert))
        }
    }

    /// #1145: Clearing state on region change is the mutation most likely to
    /// corrupt state during a concurrent read. A missing lock is still only
    /// proven under TSan (#1145).
    @Test @MainActor
    func `Concurrent delete-via-region-change and reads do not corrupt state`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let store = app.alertsStore
        store.suppressLiveAlertFetchesForTesting()

        let alerts = try makeRecentHighSeverityAlerts(count: 20)
        store.insertAlerts(alerts)
        #expect(store.recentHighSeverityAlerts.count == alerts.count)

        let iterations = 30
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                for _ in 0..<iterations {
                    store.insertAlerts(alerts)
                    #expect(store.recentHighSeverityAlerts.count == alerts.count)
                    // `regionsService(_:updatedRegion:)` clears state synchronously under the mutex.
                    store.regionsService(app.regionsService, updatedRegion: Fixtures.tampaRegion)
                    #expect(store.agencyAlerts.isEmpty)
                    #expect(store.recentHighSeverityAlerts.isEmpty)
                }
                store.insertAlerts(alerts)
            }
            group.addTask {
                for _ in 0..<iterations {
                    _ = store.recentHighSeverityAlerts
                    _ = store.agencyAlerts
                    for alert in alerts {
                        _ = store.isAlertUnread(alert)
                    }
                }
            }
            group.addTask {
                for _ in 0..<iterations {
                    for alert in alerts {
                        store.markAlertRead(alert)
                    }
                }
            }
        }

        #expect(store.recentHighSeverityAlerts.count == alerts.count)
        #expect(store.agencyAlerts.count == alerts.count)
        for alert in alerts {
            store.markAlertRead(alert)
            #expect(!store.isAlertUnread(alert))
        }
        #expect(store.recentUnreadHighSeverityAlerts.isEmpty)
    }

    // MARK: - Concurrent Updates, Cancellation & Deadlock Freedom

    private actor AsyncLatch {
        private var isOpen = false
        // Keyed by waiter, so cancelling one wait leaves the others parked.
        private var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
        private var nextWaiterID = 0

        func wait() async throws {
            try Task.checkCancellation()
            if isOpen { return }
            let id = nextWaiterID
            nextWaiterID += 1
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if isOpen {
                        continuation.resume()
                    } else if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        waiters[id] = continuation
                    }
                }
            } onCancel: {
                Task { await self.cancelWaiter(id) }
            }
        }

        func waitUntilEntered() async {
            while waiters.isEmpty && !isOpen {
                await Task.yield()
            }
        }

        func open() {
            isOpen = true
            let pending = waiters.values
            waiters.removeAll()
            for waiter in pending {
                waiter.resume()
            }
        }

        private func cancelWaiter(_ id: Int) {
            waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
        }
    }

    private final class ControlledAlertsLoader: NSObject, URLDataLoader, Sendable {
        private let agenciesData: Data
        private let alertsData: Data
        private let gate: AsyncLatch?
        private let onCancel: (@Sendable () -> Void)?

        init(
            agenciesData: Data,
            alertsData: Data,
            gate: AsyncLatch? = nil,
            onCancel: (@Sendable () -> Void)? = nil
        ) {
            self.agenciesData = agenciesData
            self.alertsData = alertsData
            self.gate = gate
            self.onCancel = onCancel
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let onCancel = self.onCancel
            try await withTaskCancellationHandler {
                try await gate?.wait()
            } onCancel: {
                onCancel?()
            }
            try Task.checkCancellation()

            let isAgencyList = request.url?.path.contains("agencies-with-coverage") == true
            let data = isAgencyList ? agenciesData : alertsData
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "2",
                headerFields: ["Content-Type": isAgencyList ? "application/json" : "application/x-protobuf"]
            )!
            return (data, response)
        }
    }

    private func makeFeedData(alertIDs: [String], agencyID: String = "1") throws -> Data {
        var selector = TransitRealtime_EntitySelector()
        selector.agencyID = agencyID

        var period = TransitRealtime_TimeRange()
        period.start = UInt64(Date().timeIntervalSince1970)

        var message = TransitRealtime_FeedMessage()
        message.header.gtfsRealtimeVersion = "2.0"
        message.entity = alertIDs.map { alertID in
            var entity = TransitRealtime_FeedEntity()
            entity.id = alertID
            entity.alert.severityLevel = .warning
            entity.alert.activePeriod = [period]
            entity.alert.informedEntity = [selector]
            return entity
        }
        return try message.serializedData()
    }

    private func makeRESTService(dataLoader: any URLDataLoader) -> RESTAPIService {
        let configuration = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: pugetSoundRegionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        return RESTAPIService(configuration, dataLoader: dataLoader)
    }

    private func makeStore() -> (store: AgencyAlertsStore, regionsService: RegionsService) {
        let regionsService = RegionsService(
            apiService: nil,
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsPath,
            apiPath: nil,
            fileStorage: MockRegionsFileStorage()
        )
        let store = AgencyAlertsStore(userDefaults: userDefaults, regionsService: regionsService)
        return (store, regionsService)
    }

    @Test @MainActor
    func `Concurrent update calls and property reads maintain race-free state`() async throws {
        let (store, _) = makeStore()

        let agenciesData = Fixtures.loadData(file: "agencies_with_coverage.json")
        let alertsData = try makeFeedData(alertIDs: ["concurrent-alert-1", "concurrent-alert-2"])
        let loader = ControlledAlertsLoader(agenciesData: agenciesData, alertsData: alertsData)
        store.apiService = makeRESTService(dataLoader: loader)
        store.obacoService = nil

        let seedAlerts = try makeRecentHighSeverityAlerts(count: 5)
        let initialRevision = store.alertsRevision
        let revisionsObserved = Mutex<[UInt64]>([])

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    _ = try? await store.update()
                }
            }
            for _ in 0..<8 {
                group.addTask {
                    store.checkForUpdates()
                }
            }
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<25 {
                        let rev = store.alertsRevision
                        revisionsObserved.withLock { $0.append(rev) }
                        let alerts = store.agencyAlerts
                        for alert in alerts {
                            #expect(!alert.id.isEmpty)
                            _ = store.isAlertUnread(alert)
                        }
                        _ = store.recentHighSeverityAlerts
                        _ = store.recentUnreadHighSeverityAlerts
                        _ = store.apiService
                        _ = store.obacoService
                    }
                }
            }
            for alert in seedAlerts {
                group.addTask {
                    for _ in 0..<20 {
                        store.markAlertRead(alert)
                    }
                }
            }
        }

        try await store.update()
        #expect(store.alertsRevision > initialRevision)
        #expect(Set(store.agencyAlerts.map(\.id)) == ["concurrent-alert-1", "concurrent-alert-2"])
    }

    @Test @MainActor
    func `Cancelling in-flight updates under lock contention completes cleanly without deadlock`() async throws {
        let (store, regionsService) = makeStore()

        let agenciesData = Fixtures.loadData(file: "agencies_with_coverage.json")
        let stalledAlertsData = try makeFeedData(alertIDs: ["cancelled-alert"])
        let gate = AsyncLatch()
        let stalledLoader = ControlledAlertsLoader(agenciesData: agenciesData, alertsData: stalledAlertsData, gate: gate)
        store.apiService = makeRESTService(dataLoader: stalledLoader)
        store.obacoService = nil

        let alerts = try makeRecentHighSeverityAlerts(count: 6)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    let task = Task {
                        try await store.update()
                    }
                    await Task.yield()
                    task.cancel()
                    _ = try? await task.value
                }
            }

            group.addTask {
                for _ in 0..<30 {
                    for alert in alerts {
                        store.markAlertRead(alert)
                        _ = store.isAlertUnread(alert)
                    }
                    _ = store.agencyAlerts
                    _ = store.alertsRevision
                }
            }

            let tampaRegion = Fixtures.tampaRegion
            group.addTask {
                for _ in 0..<6 {
                    await MainActor.run {
                        store.regionsService(regionsService, updatedRegion: tampaRegion)
                    }
                    await Task.yield()
                }
            }
        }

        await gate.open()

        let recoveryData = try makeFeedData(alertIDs: ["recovered-alert"])
        let recoveryLoader = ControlledAlertsLoader(agenciesData: agenciesData, alertsData: recoveryData)
        store.apiService = makeRESTService(dataLoader: recoveryLoader)
        try await store.update()

        #expect(store.agencyAlerts.map(\.id) == ["recovered-alert"])
    }

    @Test @MainActor
    func `Re-entrant reads in hooks and task cancellation handlers do not deadlock`() async throws {
        let (store, _) = makeStore()

        let agenciesData = Fixtures.loadData(file: "agencies_with_coverage.json")
        let stalledData = try makeFeedData(alertIDs: ["superseded-alert"])
        let gate = AsyncLatch()

        let cancelHandlerReadRevision = Mutex<Bool>(false)
        let finishHookReadRevision = Mutex<Bool>(false)
        let evaluatedHookReadRevision = Mutex<Bool>(false)

        let gatedLoader = ControlledAlertsLoader(
            agenciesData: agenciesData,
            alertsData: stalledData,
            gate: gate,
            onCancel: {
                // Synchronous re-entry into `store` from `Task.cancel()`'s cancellation handler.
                // Would deadlock if `beginUpdate()` or `regionsService(_:updatedRegion:)`
                // cancelled the previous task while holding the mutex.
                _ = store.alertsRevision
                _ = store.agencyAlerts
                _ = store.apiService
                cancelHandlerReadRevision.withLock { $0 = true }
            }
        )

        store.onUpdateFinishedForTesting = { _ in
            _ = store.alertsRevision
            _ = store.agencyAlerts
            finishHookReadRevision.withLock { $0 = true }
        }
        store.onRecentHighSeverityAlertsEvaluatedForTesting = {
            _ = store.alertsRevision
            _ = store.agencyAlerts
            evaluatedHookReadRevision.withLock { $0 = true }
        }

        store.apiService = makeRESTService(dataLoader: gatedLoader)
        store.obacoService = nil

        store.checkForUpdates()
        await gate.waitUntilEntered()

        // Supersede the blocked update with a fresh one; cancelling the old task triggers `onCancel`.
        let finalData = try makeFeedData(alertIDs: ["final-alert"])
        let finalLoader = ControlledAlertsLoader(agenciesData: agenciesData, alertsData: finalData)
        store.apiService = makeRESTService(dataLoader: finalLoader)
        try await store.update()

        _ = store.recentHighSeverityAlerts
        await gate.open()

        #expect(cancelHandlerReadRevision.withLock { $0 })
        #expect(finishHookReadRevision.withLock { $0 })
        #expect(evaluatedHookReadRevision.withLock { $0 })
        #expect(store.agencyAlerts.map(\.id) == ["final-alert"])
    }

    @Test @MainActor
    func `Store deallocates without retain cycle or deadlock when update is in flight`() async throws {
        let agenciesData = Fixtures.loadData(file: "agencies_with_coverage.json")
        let alertsData = try makeFeedData(alertIDs: ["deinit-alert"])
        let gate = AsyncLatch()
        let finished = AsyncLatch()

        let loader = ControlledAlertsLoader(
            agenciesData: agenciesData,
            alertsData: alertsData,
            gate: gate
        )

        var transientPair: (store: AgencyAlertsStore, regionsService: RegionsService)? = makeStore()
        weak let weakStore = transientPair?.store
        transientPair?.store.onUpdateFinishedForTesting = { _ in
            Task { await finished.open() }
        }
        transientPair?.store.apiService = makeRESTService(dataLoader: loader)
        transientPair?.store.checkForUpdates()
        await gate.waitUntilEntered()

        // Release caller's strong reference while the update task is suspended,
        // then unblock the transport so the task finishes and releases `self`.
        transientPair = nil
        await gate.open()
        try await finished.wait()

        // Give the cooperative task executor a turn to pop the finished task frame.
        for _ in 0..<10 where weakStore != nil {
            await Task.yield()
        }

        #expect(weakStore == nil)
    }

    @Test @MainActor
    func `Concurrent UserDefaults cache hydration, pruning, and read-state updates do not race`() async throws {
        let (store, regionsService) = makeStore()
        let agenciesData = Fixtures.loadData(file: "agencies_with_coverage.json")
        let alertsData = try makeFeedData(alertIDs: ["cached-1", "cached-2"])
        let loader = ControlledAlertsLoader(agenciesData: agenciesData, alertsData: alertsData)
        store.apiService = makeRESTService(dataLoader: loader)
        try await store.update()

        let relaunched = AgencyAlertsStore(userDefaults: userDefaults, regionsService: regionsService)
        let alerts = try makeRecentHighSeverityAlerts(count: 10)
        let service = makeRESTService(dataLoader: loader)
        let pugetSoundRegionID = Fixtures.pugetSoundRegion.regionIdentifier

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for _ in 0..<20 {
                    relaunched.apiService = service
                }
            }
            group.addTask {
                for _ in 0..<20 {
                    relaunched.pruneCachedRegions(retaining: [pugetSoundRegionID])
                }
            }
            group.addTask {
                for _ in 0..<20 {
                    for alert in alerts {
                        relaunched.markAlertRead(alert)
                    }
                }
            }
        }

        for alert in alerts {
            #expect(!relaunched.isAlertUnread(alert))
        }
    }
}
