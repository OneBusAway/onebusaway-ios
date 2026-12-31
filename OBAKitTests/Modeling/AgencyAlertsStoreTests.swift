//
//  AgencyAlertsStoreTests.swift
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

/// Hears how a `checkForUpdates()` call ended. The store reports through its
/// delegates from an unstructured task, so the test waits on the callback.
@MainActor
private final class AlertsOutcomeDelegate: NSObject, AgencyAlertsDelegate {
    enum Outcome {
        case updated
        case failed(Error)
    }

    private var continuation: CheckedContinuation<Outcome, Never>?

    /// A cancelled wait, such as a test past its time limit, ends as
    /// `.failed(CancellationError())`: `withCheckedContinuation` ignores
    /// cancellation, and would otherwise wait for a callback that never comes.
    func wait(for action: () -> Void) async -> Outcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.continuation = continuation
                action()
            }
        } onCancel: {
            Task { @MainActor in self.resume(with: .failed(CancellationError())) }
        }
    }

    private func resume(with outcome: Outcome) {
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    func agencyAlertsUpdated() {
        resume(with: .updated)
    }

    func agencyAlertsStore(_ store: AgencyAlertsStore, displayError error: Error) {
        resume(with: .failed(error))
    }
}

private actor UpdateFinishWaiter {
    private var finishedGenerations: [Int] = []
    private var waiters: [CheckedContinuation<Int, Never>] = []

    func recordFinished(_ generation: Int) {
        finishedGenerations.append(generation)
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume(returning: generation)
        }
    }

    func waitForFinish(otherThan excludedGeneration: Int? = nil) async -> Int {
        if let generation = finishedGenerations.first(where: { $0 != excludedGeneration }) {
            return generation
        }
        while true {
            let generation = await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
            if generation != excludedGeneration {
                return generation
            }
        }
    }

    func waitForCount(_ expectedCount: Int) async {
        while finishedGenerations.count < expectedCount {
            _ = await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
    }
}

private actor ReleaseGate {
    private var isReleased = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isReleased { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isReleased = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }

    func waitUntilBlocked() async {
        while waiters.isEmpty && !isReleased {
            await Task.yield()
        }
    }
}

private final class AgencyAlertsDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
    let agenciesData: Data
    let alertsData: Data
    let gate: ReleaseGate?

    init(agenciesData: Data, alertsData: Data, gate: ReleaseGate? = nil) {
        self.agenciesData = agenciesData
        self.alertsData = alertsData
        self.gate = gate
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        await gate?.wait()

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

@Suite(.serialized, .timeLimit(.minutes(1)))
final class AgencyAlertsStoreTests: OBATestCase {
    private var dataLoader: MockDataLoader!
    private var regionsService: RegionsService!
    private var store: AgencyAlertsStore!
    private var outcomeDelegate: AlertsOutcomeDelegate!

    override init() async throws {
        try await super.init()

        dataLoader = MockDataLoader(testName: name)
        regionsService = RegionsService(
            apiService: nil,
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsPath,
            apiPath: nil,
            fileStorage: MockRegionsFileStorage()
        )
        store = AgencyAlertsStore(userDefaults: userDefaults, regionsService: regionsService)
        store.apiService = buildRESTService(dataLoader: dataLoader)
        store.obacoService = buildObacoService(dataLoader: dataLoader)

        outcomeDelegate = AlertsOutcomeDelegate()
        store.addDelegate(outcomeDelegate)
    }

    private func checkForUpdates() async -> AlertsOutcomeDelegate.Outcome {
        await outcomeDelegate.wait { store.checkForUpdates() }
    }

    // MARK: - Stubs

    /// A feed holding an agency-wide alert for King County Metro (agency `1`)
    /// with each of `alertIDs`.
    private func feed(alertIDs: [String], agencyID: String = "1") throws -> Data {
        var selector = TransitRealtime_EntitySelector()
        selector.agencyID = agencyID

        var message = TransitRealtime_FeedMessage()
        message.header.gtfsRealtimeVersion = "2.0"
        message.entity = alertIDs.map { alertID in
            var entity = TransitRealtime_FeedEntity()
            entity.id = alertID
            entity.alert.informedEntity = [selector]
            return entity
        }
        return try message.serializedData()
    }

    private func feed(entities: [(id: String, agencyID: String, title: String)]) throws -> Data {
        var message = TransitRealtime_FeedMessage()
        message.header.gtfsRealtimeVersion = "2.0"
        message.entity = entities.map { item in
            var entity = TransitRealtime_FeedEntity()
            entity.id = item.id
            if !item.agencyID.isEmpty {
                var selector = TransitRealtime_EntitySelector()
                selector.agencyID = item.agencyID
                entity.alert.informedEntity = [selector]
            }
            var title = TransitRealtime_TranslatedString.Translation()
            title.language = "en"
            title.text = item.title
            entity.alert.headerText.translation = [title]
            return entity
        }
        return try message.serializedData()
    }

    /// Agency `1`'s REST feed and the Obaco regional feed each carry an alert
    /// of their own; every other agency's REST feed is empty.
    private func stubAlertFeeds() throws {
        dataLoader.mock(data: try feed(alertIDs: ["regional-alert"])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: ["obaco-alert"])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }
    }

    /// Answers a URL whose path ends with `suffix` with an empty 500. The first
    /// matching stub wins, so call this before the stubs it should override.
    private func failRequests(endingWith suffix: String) {
        dataLoader.mock(data: Data(), statusCode: 500) { $0.url?.path.hasSuffix(suffix) ?? false }
    }

    private func makeAgencyAlertsDataLoader(alertID: String, gate: ReleaseGate? = nil) throws -> AgencyAlertsDataLoader {
        let agenciesData = Fixtures.loadData(file: "agencies_with_coverage.json")
        return AgencyAlertsDataLoader(
            agenciesData: agenciesData,
            alertsData: try feed(alertIDs: [alertID]),
            gate: gate
        )
    }

    private func makeRESTService(dataLoader: URLDataLoader) -> RESTAPIService {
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

    private func expectServerError(_ outcome: AlertsOutcomeDelegate.Outcome, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .failed(let error) = outcome, case .requestFailure(let response)? = error as? APIError else {
            Issue.record("Expected the 500 to reach delegates as APIError.requestFailure, got \(outcome)", sourceLocation: sourceLocation)
            return
        }
        #expect(response.statusCode == 500, sourceLocation: sourceLocation)
    }

    // MARK: - checkForUpdates

    @Test func `Check for updates stores the alerts from both feeds and tells delegates`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()

        let outcome = await checkForUpdates()

        guard case .updated = outcome else {
            Issue.record("Expected an update, got \(outcome)")
            return
        }
        #expect(Set(store.agencyAlerts.map(\.id)) == ["regional-alert", "obaco-alert"])
    }

    @Test func `A failed agency list fetch reaches delegates as an error`() async {
        failRequests(endingWith: "/api/where/agencies-with-coverage.json")

        expectServerError(await checkForUpdates())
    }

    @Test func `A failed Obaco alerts fetch reaches delegates as an error`() async throws {
        failRequests(endingWith: "/alerts.pb")
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()

        expectServerError(await checkForUpdates())
    }

    @Test func `A failed refresh can be retried and recover`() async throws {
        failRequests(endingWith: "/api/where/agencies-with-coverage.json")
        expectServerError(await checkForUpdates())

        dataLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()

        let outcome = await checkForUpdates()
        guard case .updated = outcome else {
            Issue.record("Expected the retry to update, got \(outcome)")
            return
        }
        #expect(Set(store.agencyAlerts.map(\.id)) == ["regional-alert", "obaco-alert"])
    }

    @Test func `An empty alert response completes without storing alerts`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        let emptyFeed = try feed(alertIDs: [])
        dataLoader.mock(data: emptyFeed) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        store.obacoService = nil

        let outcome = await checkForUpdates()
        guard case .updated = outcome else {
            Issue.record("Expected an empty response to complete, got \(outcome)")
            return
        }
        #expect(store.agencyAlerts.isEmpty)
    }

    @Test func `A late cancelled refresh cannot overwrite the latest refresh`() async throws {
        let firstGate = ReleaseGate()
        let firstLoader = try makeAgencyAlertsDataLoader(alertID: "old-alert", gate: firstGate)
        let latestLoader = try makeAgencyAlertsDataLoader(alertID: "new-alert")
        let firstService = makeRESTService(dataLoader: firstLoader)
        let latestService = makeRESTService(dataLoader: latestLoader)
        store.apiService = firstService
        store.obacoService = nil

        let finishWaiter = UpdateFinishWaiter()
        store.onUpdateFinishedForTesting = { gen in
            Task { await finishWaiter.recordFinished(gen) }
        }

        let staleTask = Task { try await store.update() }
        await firstGate.waitUntilBlocked()

        store.apiService = latestService
        let latestOutcome = await outcomeDelegate.wait { store.checkForUpdates() }
        guard case .updated = latestOutcome else {
            Issue.record("Expected the latest refresh to update, got \(latestOutcome)")
            return
        }

        let latestGeneration = await finishWaiter.waitForFinish()
        await firstGate.release()
        _ = await finishWaiter.waitForFinish(otherThan: latestGeneration)
        _ = try await staleTask.value

        #expect(store.agencyAlerts.map(\.id) == ["new-alert"])
    }

    @Test func `Duplicate alert IDs across overlapping feeds are deduplicated`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)

        let sharedID = "duplicate-alert-id"
        dataLoader.mock(data: try feed(alertIDs: [sharedID])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [sharedID], agencyID: "")) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let outcome = await checkForUpdates()
        guard case .updated = outcome else {
            Issue.record("Expected an update, got \(outcome)")
            return
        }

        #expect(store.agencyAlerts.count == 1)
        #expect(store.agencyAlerts.first?.id == sharedID)
        #expect(store.agencyAlerts.first?.agency != nil)
    }

    @Test func `Duplicate alert IDs within the same feed entity list are deduplicated`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)

        let duplicateID = "same-feed-dup-id"
        // Feed carries two entities with the same ID but updated title
        let feedData = try feed(entities: [
            (id: duplicateID, agencyID: "1", title: "Original Title"),
            (id: duplicateID, agencyID: "1", title: "Updated Title")
        ])
        dataLoader.mock(data: feedData) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let outcome = await checkForUpdates()
        guard case .updated = outcome else {
            Issue.record("Expected an update, got \(outcome)")
            return
        }

        #expect(store.agencyAlerts.count == 1)
        #expect(store.agencyAlerts.first?.id == duplicateID)
        #expect(store.agencyAlerts.first?.title(preferredLanguages: ["en"]) == "Updated Title")
    }

    @Test func `Edited alert with same ID replaces existing stored alert on subsequent refresh`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)

        let alertID = "in-place-edited-alert"
        dataLoader.mock(data: try feed(entities: [(id: alertID, agencyID: "1", title: "Version 1")])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let firstOutcome = await checkForUpdates()
        guard case .updated = firstOutcome else {
            Issue.record("Expected first update, got \(firstOutcome)")
            return
        }

        #expect(store.agencyAlerts.count == 1)
        #expect(store.agencyAlerts.first?.title(preferredLanguages: ["en"]) == "Version 1")

        // Feed updates alert in place with new text
        dataLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: try feed(entities: [(id: alertID, agencyID: "1", title: "Version 2 (Extended)")])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let secondOutcome = await checkForUpdates()
        guard case .updated = secondOutcome else {
            Issue.record("Expected second update, got \(secondOutcome)")
            return
        }

        #expect(store.agencyAlerts.count == 1)
        #expect(store.agencyAlerts.first?.id == alertID)
        #expect(store.agencyAlerts.first?.title(preferredLanguages: ["en"]) == "Version 2 (Extended)")
    }

    @Test func `Alert dropped from feed disappears on subsequent refresh`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)

        let alertID = "transient-alert"
        dataLoader.mock(data: try feed(alertIDs: [alertID])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let firstOutcome = await checkForUpdates()
        guard case .updated = firstOutcome else {
            Issue.record("Expected first update, got \(firstOutcome)")
            return
        }
        #expect(store.agencyAlerts.count == 1)

        // Feed drops the alert on next check
        dataLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let secondOutcome = await checkForUpdates()
        guard case .updated = secondOutcome else {
            Issue.record("Expected second update, got \(secondOutcome)")
            return
        }
        #expect(store.agencyAlerts.isEmpty)
    }

    @Test func `Agency alerts preserved when agency fetch fails`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)

        let alertID = "cached-alert"
        dataLoader.mock(data: try feed(alertIDs: [alertID])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let firstOutcome = await checkForUpdates()
        guard case .updated = firstOutcome else {
            Issue.record("Expected first update, got \(firstOutcome)")
            return
        }
        #expect(store.agencyAlerts.count == 1)
        #expect(store.agencyAlerts.first?.id == alertID)

        // Subsequent check: agency 1 fetch fails with network error
        dataLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false })
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let secondOutcome = await checkForUpdates()
        guard case .updated = secondOutcome else {
            Issue.record("Expected second update, got \(secondOutcome)")
            return
        }
        #expect(store.agencyAlerts.count == 1)
        #expect(store.agencyAlerts.first?.id == alertID)
    }

    // MARK: - Active Period Filtering & Sorting

    private func makeHighSeverityAlert(
        id: String,
        periods: [(start: TimeInterval, end: TimeInterval?)]
    ) throws -> AgencyAlert {
        var selector = TransitRealtime_EntitySelector()
        selector.agencyID = ""

        var transitAlert = TransitRealtime_Alert()
        transitAlert.severityLevel = .warning
        transitAlert.informedEntity = [selector]
        transitAlert.activePeriod = periods.map { entry in
            var range = TransitRealtime_TimeRange()
            range.start = UInt64(entry.start)
            if let end = entry.end {
                range.end = UInt64(end)
            }
            return range
        }

        var entity = TransitRealtime_FeedEntity()
        entity.id = id
        entity.alert = transitAlert
        return try AgencyAlert(feedEntity: entity, agency: nil)
    }

    @Test @MainActor
    func `Recent high severity alerts excludes expired and future alerts`() throws {
        let now = floor(Date().timeIntervalSince1970)

        let expired = try makeHighSeverityAlert(id: "expired", periods: [(now - 7200, now - 3600)])
        let upcoming = try makeHighSeverityAlert(id: "upcoming", periods: [(now + 3600, now + 14400)])
        let corrupt = try makeHighSeverityAlert(id: "corrupt", periods: [(now + 3600, now - 3600)])
        let active = try makeHighSeverityAlert(id: "active", periods: [(now - 1800, now + 3600)])
        let openEndedZero = try makeHighSeverityAlert(id: "open-zero", periods: [(now - 1800, 0)])

        store.insertAlerts([expired, upcoming, corrupt, active, openEndedZero])

        #expect(Set(store.recentHighSeverityAlerts.map(\.id)) == ["active", "open-zero"])
    }

    @Test @MainActor
    func `Recent high severity alerts includes multi period alert active now`() throws {
        let now = floor(Date().timeIntervalSince1970)

        let multiPeriod = try makeHighSeverityAlert(
            id: "multi-period-active",
            periods: [
                (now - 259_200, now - 255_600), // expired 3 days ago
                (now - 1800, now + 3600)        // active right now
            ]
        )
        store.insertAlerts([multiPeriod])

        #expect(store.recentHighSeverityAlerts.map(\.id) == ["multi-period-active"])
    }

    @Test @MainActor
    func `Agency alerts sorts multi period alert by active period start date`() throws {
        let now = floor(Date().timeIntervalSince1970)

        let olderSingle = try makeHighSeverityAlert(id: "older-single", periods: [(now - 3600, now + 7200)])
        let newerActiveMulti = try makeHighSeverityAlert(
            id: "newer-active-multi",
            periods: [
                (now - 259_200, now - 255_600), // expired 3 days ago
                (now - 600, now + 7200)         // active window started 10 min ago
            ]
        )
        store.insertAlerts([olderSingle, newerActiveMulti])

        #expect(store.agencyAlerts.map(\.id) == ["newer-active-multi", "older-single"])
    }

    // MARK: - Region Change Clearing & Invalidation

    @MainActor
    private final class UpdateCountingDelegate: NSObject, AgencyAlertsDelegate {
        var updateCount = 0
        private var updateWaiter: CheckedContinuation<Void, Never>?

        func agencyAlertsUpdated() {
            updateCount += 1
            updateWaiter?.resume()
            updateWaiter = nil
        }

        func waitForUpdate() async {
            if updateCount > 0 { return }
            await withCheckedContinuation { continuation in
                updateWaiter = continuation
            }
        }
    }

    @Test @MainActor
    func `Region change clears stored alerts and read state synchronously`() throws {
        let now = floor(Date().timeIntervalSince1970)
        let alert = try makeHighSeverityAlert(id: "region-a-alert", periods: [(now - 1800, now + 3600)])
        store.insertAlerts([alert])
        store.markAlertRead(alert)
        store.suppressLiveAlertFetchesForTesting()

        #expect(store.agencyAlerts.map(\.id) == ["region-a-alert"])
        #expect(!store.isAlertUnread(alert))

        store.regionsService(regionsService, updatedRegion: Fixtures.tampaRegion)

        #expect(store.agencyAlerts.isEmpty)
        #expect(store.recentHighSeverityAlerts.isEmpty)
        #expect(store.isAlertUnread(alert))
        let persistedReadIDs = userDefaults.array(forKey: AgencyAlertsStore.UserDefaultKeys.readAgencyAlertIDs) as? [String]
        #expect(persistedReadIDs == [])
    }

    @Test @MainActor
    func `Region change notifies delegates and clears cached HomeAlertsSectionModel when new fetch fails`() async throws {
        let now = floor(Date().timeIntervalSince1970)
        let alert = try makeHighSeverityAlert(id: "region-a-alert", periods: [(now - 1800, now + 3600)])
        store.insertAlerts([alert])

        let spy = UpdateCountingDelegate()
        store.addDelegate(spy)

        let homeAlerts = HomeAlertsSectionModel(alertsStore: store)
        #expect(homeAlerts.alerts.map(\.id) == ["region-a-alert"])

        let failingLoader = MockDataLoader(testName: "\(name)-failing")
        failingLoader.mock(data: Data(), statusCode: 404) { _ in true }
        store.apiService = makeRESTService(dataLoader: failingLoader)
        store.obacoService = nil

        let finishWaiter = UpdateFinishWaiter()
        store.onUpdateFinishedForTesting = { gen in
            Task { await finishWaiter.recordFinished(gen) }
        }

        store.regionsService(regionsService, updatedRegion: Fixtures.tampaRegion)

        await spy.waitForUpdate()
        _ = await finishWaiter.waitForFinish()

        #expect(spy.updateCount == 1)
        #expect(store.agencyAlerts.isEmpty)
        #expect(homeAlerts.alerts.isEmpty)
    }

    @Test @MainActor
    func `Region change does not notify delegates when store was already empty`() async throws {
        let spy = UpdateCountingDelegate()
        store.addDelegate(spy)
        store.suppressLiveAlertFetchesForTesting()

        #expect(store.agencyAlerts.isEmpty)

        store.regionsService(regionsService, updatedRegion: Fixtures.tampaRegion)
        // Allow any async Task { @MainActor in } notification to run if one were scheduled.
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))

        #expect(spy.updateCount == 0)
    }

    @Test @MainActor
    func `Region change invalidates cached agencies so next fetch queries the new region`() async throws {
        let loaderA = MockDataLoader(testName: "\(name)-regionA")
        stubAgenciesWithCoverage(dataLoader: loaderA)
        loaderA.mock(data: try feed(alertIDs: ["region-a-alert"])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        loaderA.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }

        store.apiService = makeRESTService(dataLoader: loaderA)
        store.obacoService = nil

        try await store.update()
        #expect(store.agencyAlerts.map(\.id) == ["region-a-alert"])
        #expect(loaderA.recordedRequestURLs.contains { $0.path.contains("agencies-with-coverage") })

        let loaderB = MockDataLoader(testName: "\(name)-regionB")
        stubAgenciesWithCoverage(dataLoader: loaderB)
        loaderB.mock(data: try feed(alertIDs: ["region-b-alert"])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        loaderB.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }

        let finishWaiter = UpdateFinishWaiter()
        store.onUpdateFinishedForTesting = { gen in
            Task { await finishWaiter.recordFinished(gen) }
        }

        store.apiService = makeRESTService(dataLoader: loaderB)
        store.regionsService(regionsService, updatedRegion: Fixtures.tampaRegion)
        _ = await finishWaiter.waitForFinish()

        #expect(loaderB.recordedRequestURLs.contains { $0.path.contains("agencies-with-coverage") })
        #expect(store.agencyAlerts.map(\.id) == ["region-b-alert"])
    }

    @Test @MainActor
    func `In-flight update completing late after region change cannot repopulate alerts`() async throws {
        let gateA = ReleaseGate()
        let loaderA = try makeAgencyAlertsDataLoader(alertID: "stale-update-alert", gate: gateA)
        store.apiService = makeRESTService(dataLoader: loaderA)
        store.obacoService = nil

        let finishWaiter = UpdateFinishWaiter()
        store.onUpdateFinishedForTesting = { gen in
            Task { await finishWaiter.recordFinished(gen) }
        }

        let inFlightUpdate = Task { try await store.update() }
        await gateA.waitUntilBlocked()

        store.suppressLiveAlertFetchesForTesting()
        store.regionsService(regionsService, updatedRegion: Fixtures.tampaRegion)

        await gateA.release()
        _ = await finishWaiter.waitForFinish()
        _ = try? await inFlightUpdate.value

        #expect(store.agencyAlerts.isEmpty)

        // Verify the stale update also did not repopulate the cached agencies list.
        let freshLoader = MockDataLoader(testName: "\(name)-fresh")
        stubAgenciesWithCoverage(dataLoader: freshLoader)
        freshLoader.mock(data: try feed(alertIDs: ["fresh-alert"])) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        freshLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        store.apiService = makeRESTService(dataLoader: freshLoader)

        try await store.update()
        #expect(freshLoader.recordedRequestURLs.contains { $0.path.contains("agencies-with-coverage") })
        #expect(store.agencyAlerts.map(\.id) == ["fresh-alert"])
    }

    @Test @MainActor
    func `In-flight checkForUpdates completing late after region change cannot repopulate alerts`() async throws {
        let gateA = ReleaseGate()
        let loaderA = try makeAgencyAlertsDataLoader(alertID: "stale-check-alert", gate: gateA)
        store.apiService = makeRESTService(dataLoader: loaderA)
        store.obacoService = nil

        let finishWaiter = UpdateFinishWaiter()
        store.onUpdateFinishedForTesting = { gen in
            Task { await finishWaiter.recordFinished(gen) }
        }

        store.checkForUpdates()
        await gateA.waitUntilBlocked()

        store.suppressLiveAlertFetchesForTesting()
        store.regionsService(regionsService, updatedRegion: Fixtures.tampaRegion)

        await gateA.release()
        _ = await finishWaiter.waitForFinish()

        #expect(store.agencyAlerts.isEmpty)
    }

    @Test @MainActor
    func `Rapid A to B to C region switches end with only region C alerts`() async throws {
        let gateA = ReleaseGate()
        let gateB = ReleaseGate()
        let loaderA = try makeAgencyAlertsDataLoader(alertID: "region-a-alert", gate: gateA)
        let loaderB = try makeAgencyAlertsDataLoader(alertID: "region-b-alert", gate: gateB)
        let loaderC = try makeAgencyAlertsDataLoader(alertID: "region-c-alert")

        store.obacoService = nil

        let finishWaiter = UpdateFinishWaiter()
        store.onUpdateFinishedForTesting = { gen in
            Task { await finishWaiter.recordFinished(gen) }
        }

        // Start Region A fetch and pause it mid-flight.
        store.apiService = makeRESTService(dataLoader: loaderA)
        store.checkForUpdates()
        await gateA.waitUntilBlocked()

        // Switch to Region B and pause its fetch mid-flight.
        store.apiService = makeRESTService(dataLoader: loaderB)
        store.regionsService(regionsService, updatedRegion: Fixtures.tampaRegion)
        await gateB.waitUntilBlocked()

        // Switch to Region C and let it complete.
        store.apiService = makeRESTService(dataLoader: loaderC)
        store.regionsService(regionsService, updatedRegion: Fixtures.pugetSoundRegion)
        _ = await finishWaiter.waitForFinish()

        #expect(store.agencyAlerts.map(\.id) == ["region-c-alert"])

        // Release both earlier fetches and wait for all 3 generations to finish.
        await gateA.release()
        await gateB.release()
        await finishWaiter.waitForCount(3)

        #expect(store.agencyAlerts.map(\.id) == ["region-c-alert"])
    }

    // MARK: - Persistence & TTL Hydration

    @Test @MainActor
    func `Persisted alerts and read state hydrate immediately on relaunch within TTL`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()
        regionsService.currentRegion = Fixtures.pugetSoundRegion

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let firstStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 3600,
            now: { baseTime }
        )
        firstStore.apiService = buildRESTService(dataLoader: dataLoader)
        firstStore.obacoService = buildObacoService(dataLoader: dataLoader)

        try await firstStore.update()
        #expect(Set(firstStore.agencyAlerts.map(\.id)) == ["regional-alert", "obaco-alert"])

        let regional = try #require(firstStore.agencyAlerts.first { $0.id == "regional-alert" })
        firstStore.markAlertRead(regional)
        #expect(!firstStore.isAlertUnread(regional))

        // Simulate cold relaunch 10 minutes later before any network request runs.
        let relaunchedStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 3600,
            now: { baseTime.addingTimeInterval(600) }
        )
        #expect(Set(relaunchedStore.agencyAlerts.map(\.id)) == ["regional-alert", "obaco-alert"])
        let restoredRegional = try #require(relaunchedStore.agencyAlerts.first { $0.id == "regional-alert" })
        #expect(restoredRegional.agency?.agency.name != nil)
        #expect(!relaunchedStore.isAlertUnread(restoredRegional))
    }

    @Test @MainActor
    func `Expired alert cache is purged on relaunch`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let firstStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 3600,
            now: { baseTime }
        )
        firstStore.apiService = buildRESTService(dataLoader: dataLoader)
        firstStore.obacoService = buildObacoService(dataLoader: dataLoader)
        try await firstStore.update()
        #expect(!firstStore.agencyAlerts.isEmpty)

        // Relaunch past TTL -> cache should be ignored and cleared.
        let expiredStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 3600,
            now: { baseTime.addingTimeInterval(3601) }
        )
        #expect(expiredStore.agencyAlerts.isEmpty)
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) == nil)
    }

    @Test @MainActor
    func `Empty update clears persisted cache and pruneCachedRegions drops retired regions`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()

        try await store.update()
        #expect(!store.agencyAlerts.isEmpty)
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) != nil)

        // Pruning to an unrelated region removes Puget Sound's cached alerts.
        store.pruneCachedRegions(retaining: [Fixtures.tampaRegion.regionIdentifier])
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) == nil)

        // Refill, then verify an empty response removes the cached entry.
        try await store.update()
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) != nil)

        dataLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        try await store.update()
        #expect(store.agencyAlerts.isEmpty)
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) == nil)
    }

    @Test @MainActor
    func `Corrupted cached alerts payload in UserDefaults degrades gracefully`() {
        userDefaults.set(Data("not-valid-json".utf8), forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts)
        let resilientStore = AgencyAlertsStore(userDefaults: userDefaults, regionsService: regionsService)
        #expect(resilientStore.agencyAlerts.isEmpty)
    }

    @Test @MainActor
    func `Hydrating from cache still fetches agencies with coverage on first update after launch`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()
        regionsService.currentRegion = Fixtures.pugetSoundRegion

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let firstStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 86_400,
            now: { baseTime }
        )
        firstStore.apiService = buildRESTService(dataLoader: dataLoader)
        firstStore.obacoService = buildObacoService(dataLoader: dataLoader)
        try await firstStore.update()
        #expect(!firstStore.agencyAlerts.isEmpty)

        let recordedPaths = RecordingDataLoader(dataLoader)
        // Simulate relaunch 10 minutes later (well inside 24h TTL).
        let relaunchedStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 86_400,
            now: { baseTime.addingTimeInterval(600) }
        )
        // Cached alerts + agency metadata are available immediately before any fetch.
        #expect(Set(relaunchedStore.agencyAlerts.map(\.id)) == ["regional-alert", "obaco-alert"])
        #expect(relaunchedStore.agencyAlerts.first { $0.id == "regional-alert" }?.agency?.agency.name != nil)

        let config = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: pugetSoundRegionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        let obacoConfig = APIServiceConfiguration(
            baseURL: obacoURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: obacoRegionID
        )
        relaunchedStore.apiService = RESTAPIService(config, dataLoader: recordedPaths)
        relaunchedStore.obacoService = ObacoAPIService(regionID: obacoRegionID, delegate: nil, configuration: obacoConfig, dataLoader: recordedPaths)
        try await relaunchedStore.update()

        let agenciesRequests = recordedPaths.paths.filter { $0.contains("agencies-with-coverage") }
        #expect(agenciesRequests.count == 1)
    }

    private final class RecordingDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
        private let inner: URLDataLoader
        private let lock = NSLock()
        private var recordedPaths: [String] = []

        var paths: [String] { lock.withLock { recordedPaths } }

        init(_ inner: URLDataLoader) {
            self.inner = inner
        }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            if let path = request.url?.path {
                lock.withLock { recordedPaths.append(path) }
            }
            return try await inner.data(for: request)
        }
    }

    @Test @MainActor
    func `updatedRegionsList skips pruning when regions list is untrusted or custom regions fail completeness`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()
        regionsService.currentRegion = Fixtures.pugetSoundRegion

        try await store.update()
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) != nil)

        // Default regionsService has not completed a network refresh (untrusted list).
        #expect(regionsService.trustedKnownRegionIDs == nil)
        store.regionsService(regionsService, updatedRegionsList: [Fixtures.tampaRegion])
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) != nil)

        // Trusted server list, but partial custom-regions read -> trustedKnownRegionIDs is nil -> skip prune.
        let fileStorage = MockRegionsFileStorage()
        stubRegionsJustPugetSound(dataLoader: dataLoader)
        let partialService = RegionsService(
            apiService: buildRegionsAPIService(dataLoader: dataLoader),
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsPath,
            apiPath: regionsAPIPath,
            fileStorage: fileStorage
        )
        await partialService.updateRegionsList(forceUpdate: true)
        #expect(partialService.trustedKnownRegionIDs != nil)

        let customRegion = Fixtures.customMinneapolisRegion
        try await partialService.add(customRegion: customRegion)
        partialService.currentRegion = customRegion
        let partialStore = AgencyAlertsStore(userDefaults: userDefaults, regionsService: partialService)
        let customConfig = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: customRegion.regionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        partialStore.apiService = RESTAPIService(customConfig, dataLoader: dataLoader)
        partialStore.obacoService = buildObacoService(dataLoader: dataLoader)
        try await partialStore.update()

        fileStorage.partialCustomRegionsLoad = true
        #expect(partialService.trustedKnownRegionIDs == nil)

        partialStore.regionsService(partialService, updatedRegionsList: [Fixtures.pugetSoundRegion])
        let relaunchedCustom = AgencyAlertsStore(userDefaults: userDefaults, regionsService: partialService)
        #expect(!relaunchedCustom.agencyAlerts.isEmpty)
    }

    @Test @MainActor
    func `updatedRegionsList prunes retired regions while preserving custom regions`() async throws {
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        try stubAlertFeeds()
        stubRegionsJustPugetSound(dataLoader: dataLoader)

        let fileStorage = MockRegionsFileStorage()
        let customService = RegionsService(
            apiService: buildRegionsAPIService(dataLoader: dataLoader),
            locationService: LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock()),
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsPath,
            apiPath: regionsAPIPath,
            fileStorage: fileStorage
        )
        let customRegion = Fixtures.customMinneapolisRegion
        try await customService.add(customRegion: customRegion)

        let managedStore = AgencyAlertsStore(userDefaults: userDefaults, regionsService: customService)
        managedStore.obacoService = buildObacoService(dataLoader: dataLoader)

        // Populate cache for Tampa (will be absent from regions-just-puget-sound.json).
        customService.currentRegion = Fixtures.tampaRegion
        let tampaConfig = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: Fixtures.tampaRegion.regionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        managedStore.apiService = RESTAPIService(tampaConfig, dataLoader: dataLoader)
        try await managedStore.update()

        // Populate cache for the custom region.
        customService.currentRegion = customRegion
        let customConfig = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: customRegion.regionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        managedStore.apiService = RESTAPIService(customConfig, dataLoader: dataLoader)
        try await managedStore.update()

        // Refresh regions list from network -> notifies updatedRegionsList with Puget Sound only.
        await customService.updateRegionsList(forceUpdate: true)

        // Custom region's cached alerts must survive the regions-list refresh.
        customService.currentRegion = customRegion
        let relaunchedCustom = AgencyAlertsStore(userDefaults: userDefaults, regionsService: customService)
        #expect(Set(relaunchedCustom.agencyAlerts.map(\.id)) == ["regional-alert", "obaco-alert"])

        // Retired region (Tampa, omitted from regions-just-puget-sound.json) must be pruned.
        customService.currentRegion = Fixtures.tampaRegion
        let relaunchedTampa = AgencyAlertsStore(userDefaults: userDefaults, regionsService: customService)
        #expect(relaunchedTampa.agencyAlerts.isEmpty)
    }

    @Test @MainActor
    func `Cold relaunch preserves failed regional agency alerts and disk cache while clearing succeeded feeds`() async throws {
        store.suppressLiveAlertFetchesForTesting()
        regionsService.removeDelegate(store)
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: try feed(alertIDs: ["regional-alert"], agencyID: "1")) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: ["agency-3-alert"], agencyID: "3")) { $0.url?.path.hasSuffix("/alerts-for-agency/3.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: ["obaco-alert"], agencyID: "1")) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }
        regionsService.currentRegion = Fixtures.pugetSoundRegion

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let firstStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 86_400,
            now: { baseTime }
        )
        firstStore.apiService = buildRESTService(dataLoader: dataLoader)
        firstStore.obacoService = buildObacoService(dataLoader: dataLoader)
        try await firstStore.update()
        #expect(Set(firstStore.agencyAlerts.map(\.id)) == ["regional-alert", "agency-3-alert", "obaco-alert"])

        // Simulate cold relaunch with fresh service instances (empty in-memory REST cache):
        // agency 1 fails, agency 3 and Obaco genuinely return empty 200 responses.
        let relaunchLoader = MockDataLoader(testName: "\(name)-cold-partial-failure")
        stubAgenciesWithCoverage(dataLoader: relaunchLoader)
        relaunchLoader.mock(
            response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) {
                $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false
            }
        )
        relaunchLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        relaunchLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let relaunchedStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 86_400,
            now: { baseTime.addingTimeInterval(600) }
        )
        #expect(Set(relaunchedStore.agencyAlerts.map(\.id)) == ["regional-alert", "agency-3-alert", "obaco-alert"])

        relaunchedStore.apiService = buildRESTService(dataLoader: relaunchLoader)
        relaunchedStore.obacoService = buildObacoService(dataLoader: relaunchLoader)
        try await relaunchedStore.update()

        // Failed agency 1 keeps its hydrated alert; succeeded agency 3 and Obaco (even with agencyID "1") clear.
        #expect(relaunchedStore.agencyAlerts.map(\.id) == ["regional-alert"])
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) != nil)

        // A second cold relaunch still hydrates the surviving regional alert from disk.
        let thirdStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 86_400,
            now: { baseTime.addingTimeInterval(900) }
        )
        #expect(thirdStore.agencyAlerts.map(\.id) == ["regional-alert"])

        // Once all agencies and Obaco succeed with empty feeds, the alert and disk cache clear cleanly.
        let clearedLoader = MockDataLoader(testName: "\(name)-cold-cleared")
        stubAgenciesWithCoverage(dataLoader: clearedLoader)
        clearedLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        clearedLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }
        thirdStore.apiService = buildRESTService(dataLoader: clearedLoader)
        thirdStore.obacoService = buildObacoService(dataLoader: clearedLoader)
        try await thirdStore.update()

        #expect(thirdStore.agencyAlerts.isEmpty)
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) == nil)
    }

    @Test @MainActor
    func `Cold relaunch preserves cached regional alert when obacoService is nil and regional fetch fails`() async throws {
        store.suppressLiveAlertFetchesForTesting()
        regionsService.removeDelegate(store)
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: try feed(alertIDs: ["regional-alert"], agencyID: "1")) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        regionsService.currentRegion = Fixtures.pugetSoundRegion

        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)
        let firstStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 86_400,
            now: { baseTime }
        )
        firstStore.apiService = buildRESTService(dataLoader: dataLoader)
        firstStore.obacoService = nil
        try await firstStore.update()
        #expect(firstStore.agencyAlerts.map(\.id) == ["regional-alert"])

        let failingLoader = MockDataLoader(testName: "\(name)-cold-http-500")
        stubAgenciesWithCoverage(dataLoader: failingLoader)
        failingLoader.mock(data: Data(), statusCode: 500) { $0.url?.path.contains("/alerts-for-agency/") ?? false }

        let relaunchedStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: 86_400,
            now: { baseTime.addingTimeInterval(600) }
        )
        relaunchedStore.apiService = buildRESTService(dataLoader: failingLoader)
        relaunchedStore.obacoService = nil
        try await relaunchedStore.update()

        #expect(relaunchedStore.agencyAlerts.map(\.id) == ["regional-alert"])
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) != nil)
    }

    @Test @MainActor
    func `Repeated failures across launches expire stale regional agency alerts after cacheTTL while fresher agencies survive`() async throws {
        store.suppressLiveAlertFetchesForTesting()
        regionsService.removeDelegate(store)
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: try feed(alertIDs: ["agency-1-alert"], agencyID: "1")) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: ["agency-3-initial"], agencyID: "3")) { $0.url?.path.hasSuffix("/alerts-for-agency/3.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        regionsService.currentRegion = Fixtures.pugetSoundRegion

        let ttl: TimeInterval = 86_400
        let baseTime = Date(timeIntervalSince1970: 1_800_000_000)

        let firstStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: ttl,
            now: { baseTime }
        )
        firstStore.apiService = buildRESTService(dataLoader: dataLoader)
        firstStore.obacoService = nil
        try await firstStore.update()
        #expect(Set(firstStore.agencyAlerts.map(\.id)) == ["agency-1-alert", "agency-3-initial"])

        // 12 hours later: agency 1 fails (within TTL -> preserved at t0 timestamp),
        // while agency 3 succeeds with a newer alert (refreshes agency 3 timestamp to t0 + 12h).
        let midLoader = MockDataLoader(testName: "\(name)-mid-partial-failure")
        stubAgenciesWithCoverage(dataLoader: midLoader)
        midLoader.mock(data: Data(), statusCode: 500) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        midLoader.mock(data: try feed(alertIDs: ["agency-3-refreshed"], agencyID: "3")) { $0.url?.path.hasSuffix("/alerts-for-agency/3.pb") ?? false }
        midLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }

        let midStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: ttl,
            now: { baseTime.addingTimeInterval(43_200) }
        )
        midStore.apiService = buildRESTService(dataLoader: midLoader)
        midStore.obacoService = nil
        try await midStore.update()
        #expect(Set(midStore.agencyAlerts.map(\.id)) == ["agency-1-alert", "agency-3-refreshed"])

        // 24h + 1s after initial fetch (only 12h + 1s after midStore persisted):
        // both agency 1 and agency 3 fail. Agency 1 has exceeded TTL since its last success (t0)
        // and must be dropped, while agency 3 (refreshed at t0 + 12h) remains within TTL.
        let allFailingLoader = MockDataLoader(testName: "\(name)-past-ttl-failure")
        stubAgenciesWithCoverage(dataLoader: allFailingLoader)
        allFailingLoader.mock(data: Data(), statusCode: 500) { $0.url?.path.contains("/alerts-for-agency/") ?? false }

        let pastAgencyOneTTLStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: ttl,
            now: { baseTime.addingTimeInterval(ttl + 1) }
        )
        #expect(pastAgencyOneTTLStore.agencyAlerts.map(\.id) == ["agency-3-refreshed"])

        pastAgencyOneTTLStore.apiService = buildRESTService(dataLoader: allFailingLoader)
        pastAgencyOneTTLStore.obacoService = nil
        try await pastAgencyOneTTLStore.update()
        #expect(pastAgencyOneTTLStore.agencyAlerts.map(\.id) == ["agency-3-refreshed"])

        // 36h + 1s after t0 (24h + 1s after agency 3's refresh): agency 3 now exceeds TTL too,
        // leaving zero alerts and clearing the cached region entry on disk.
        let pastAllTTLStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: ttl,
            now: { baseTime.addingTimeInterval(43_200 + ttl + 1) }
        )
        #expect(pastAllTTLStore.agencyAlerts.isEmpty)
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) == nil)

        pastAllTTLStore.apiService = buildRESTService(dataLoader: allFailingLoader)
        pastAllTTLStore.obacoService = nil
        try await pastAllTTLStore.update()
        #expect(pastAllTTLStore.agencyAlerts.isEmpty)
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) == nil)

        // Same store & RESTAPIService instance: once a cached agency expires, a subsequent
        // failure must not renew its in-memory REST cache with a fresh timestamp.
        let currentTime = Mutex(baseTime.addingTimeInterval(43_200))
        let sameSessionStore = AgencyAlertsStore(
            userDefaults: userDefaults,
            regionsService: regionsService,
            cacheTTL: ttl,
            now: { currentTime.withLock { $0 } }
        )
        sameSessionStore.apiService = buildRESTService(dataLoader: midLoader)
        sameSessionStore.obacoService = nil
        try await sameSessionStore.update()
        #expect(sameSessionStore.agencyAlerts.map(\.id) == ["agency-3-refreshed"])

        midLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: midLoader)
        midLoader.mock(data: Data(), statusCode: 500) { $0.url?.path.contains("/alerts-for-agency/") ?? false }

        currentTime.withLock { $0 = baseTime.addingTimeInterval(43_200 + ttl + 1) }
        try await sameSessionStore.update()
        #expect(sameSessionStore.agencyAlerts.isEmpty)
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) == nil)

        currentTime.withLock { $0 = baseTime.addingTimeInterval(43_200 + ttl + 60) }
        try await sameSessionStore.update()
        #expect(sameSessionStore.agencyAlerts.isEmpty)
        #expect(userDefaults.data(forKey: AgencyAlertsStore.UserDefaultKeys.cachedRegionAlerts) == nil)
    }

    @Test @MainActor
    func `In-memory REST empty clear and non-empty cache survive prior Obaco failure on next regional failure`() async throws {
        // Case 1: Initial store has regional alert A. Next refresh gets REST [] (confirmed empty)
        // while Obaco fails. Following refresh fails REST and succeeds Obaco -> A must be cleared.
        regionsService.removeDelegate(store)
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: try feed(alertIDs: ["agency-1-alert"], agencyID: "1")) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }
        regionsService.currentRegion = Fixtures.pugetSoundRegion

        try await store.update()
        #expect(store.agencyAlerts.map(\.id) == ["agency-1-alert"])

        dataLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        failRequests(endingWith: "/alerts.pb")
        do {
            try await store.update()
            Issue.record("Expected Obaco failure to throw")
        } catch {}
        #expect(store.agencyAlerts.map(\.id) == ["agency-1-alert"])

        dataLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: dataLoader)
        dataLoader.mock(data: Data(), statusCode: 500) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        dataLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        try await store.update()
        #expect(store.agencyAlerts.isEmpty)

        // Case 2: Cold store starts empty. First update gets REST [fresh-alert] while Obaco fails.
        // Next update fails REST and succeeds Obaco -> fresh-alert from REST's memory cache is published.
        let coldLoader = MockDataLoader(testName: "\(name)-fresh-obaco-fail")
        stubAgenciesWithCoverage(dataLoader: coldLoader)
        coldLoader.mock(data: try feed(alertIDs: ["fresh-alert"], agencyID: "1")) { $0.url?.path.hasSuffix("/alerts-for-agency/1.pb") ?? false }
        coldLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        coldLoader.mock(data: Data(), statusCode: 500) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        let suiteName = "\(name)-cold-case"
        let coldDefaults = try #require(UserDefaults(suiteName: suiteName))
        coldDefaults.removePersistentDomain(forName: suiteName)
        defer { coldDefaults.removePersistentDomain(forName: suiteName) }
        let coldStore = AgencyAlertsStore(userDefaults: coldDefaults, regionsService: regionsService)
        coldStore.apiService = buildRESTService(dataLoader: coldLoader)
        coldStore.obacoService = buildObacoService(dataLoader: coldLoader)

        do {
            try await coldStore.update()
            Issue.record("Expected Obaco failure to throw")
        } catch {}
        #expect(coldStore.agencyAlerts.isEmpty)

        coldLoader.removeMappedResponses()
        stubAgenciesWithCoverage(dataLoader: coldLoader)
        coldLoader.mock(data: Data(), statusCode: 500) { $0.url?.path.contains("/alerts-for-agency/") ?? false }
        coldLoader.mock(data: try feed(alertIDs: [])) { $0.url?.path.hasSuffix("/alerts.pb") ?? false }

        try await coldStore.update()
        #expect(coldStore.agencyAlerts.map(\.id) == ["fresh-alert"])
    }
}
