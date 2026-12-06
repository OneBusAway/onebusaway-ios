//
//  AgencyAlertsStore.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import os.log
import Synchronization

@MainActor
@objc public protocol AgencyAlertsDelegate: NSObjectProtocol {
    @objc optional func agencyAlertsUpdated()
    @objc optional func agencyAlertsStore(_ store: AgencyAlertsStore, displayError error: Error)
}

/// Thread-safe store for regional and Obaco agency alerts.
///
/// Mutable store state is serialized through `Mutex<State>` so Swift 6 checks
/// `Sendable` conformance at compile time; the delegate table is isolated to
/// `@MainActor` because `AgencyAlertsDelegate` is `@MainActor`-isolated.
public final class AgencyAlertsStore: NSObject, Sendable {
    public var apiService: RESTAPIService? {
        get { state.withLock { $0.apiService } }
        set { state.withLock { $0.apiService = newValue } }
    }

    public var obacoService: ObacoAPIService? {
        get { state.withLock { $0.obacoService } }
        set { state.withLock { $0.obacoService = newValue } }
    }

    /// `UserDefaults` is thread-safe by design; writes to `readAgencyAlertIDs`
    /// still occur under `state.withLock` so `readAlertIDs` and persisted defaults
    /// cannot diverge across concurrent updates.
    nonisolated(unsafe) private let userDefaults: UserDefaults

    public struct UserDefaultKeys {
        public static let displayRegionalTestAlerts = "displayRegionalTestAlerts"
        /// Human-readable name identifying this test device to OBACloud admins. Written by
        /// the Test Device Name field in Settings > Debug; read by push registration (OBAKit's
        /// `PushRegistrationManager`) and by ``AgencyAlertsStore/shouldDisplayTestAlerts(userDefaults:)``.
        /// The literal string predates this key living here — changing it would orphan saved names.
        public static let testDeviceDescription = "PushRegistrationManager.testDeviceDescription"
        static let readAgencyAlertIDs = "readAgencyAlertIDs"
    }

    /// Whether regional test alerts should be shown: the "Display test alerts" switch must be
    /// on *and* a Test Device Name must be set. Test alerts are a preview channel for named
    /// test devices, mirroring how push registration only sends `test_device=true` once the
    /// device is named.
    public static func shouldDisplayTestAlerts(userDefaults: UserDefaults) -> Bool {
        guard userDefaults.bool(forKey: UserDefaultKeys.displayRegionalTestAlerts) else { return false }
        let name = userDefaults.string(forKey: UserDefaultKeys.testDeviceDescription)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !(name?.isEmpty ?? true)
    }

    @MainActor
    public init(userDefaults: UserDefaults, regionsService: RegionsService) {
        self.userDefaults = userDefaults
        self.userDefaults.register(defaults: [
            UserDefaultKeys.displayRegionalTestAlerts: false
        ])

        self.regionsService = regionsService
        let initialReadIDs = Set((userDefaults.array(forKey: UserDefaultKeys.readAgencyAlertIDs) as? [String]) ?? [])
        self.state = Mutex(State(readAlertIDs: initialReadIDs))

        super.init()

        self.regionsService.addDelegate(self)
    }

    deinit {
        let taskToCancel = state.withLock { $0.invalidateInFlightUpdate() }
        taskToCancel?.cancel()
    }

    // MARK: - Regions Service

    private let regionsService: RegionsService

    // MARK: - Updates

    private struct State {
        var apiService: RESTAPIService?
        var obacoService: ObacoAPIService?
        var agencies = [AgencyWithCoverage]()
        /// Monotonically identifies the refresh whose result may update `alerts`.
        /// A cancelled transport may still deliver a late response, so cancellation
        /// alone cannot establish ownership.
        var updateGeneration = 0
        var updateTask: Task<Void, Never>?
        /// Populated eagerly in `init` so read-state queries never touch
        /// `UserDefaults` lazily without synchronization.
        var readAlertIDs: Set<String>
        var alerts: Set<AgencyAlert> = []
        /// Monotonic counter incremented whenever `alerts` changes.
        var alertsRevision: UInt64 = 0
        #if DEBUG
        var onUpdateFinishedForTesting: (@Sendable (Int) -> Void)?
        var onRecentHighSeverityAlertsEvaluatedForTesting: (@Sendable () -> Void)?
        /// Set once a synthetic alert has been seeded, so ``checkForUpdates()`` stops
        /// issuing live network fetches that could surface a competing bulletin.
        var suppressLiveFetchesForTesting = false
        #endif

        /// Clears `updateTask` and bumps `updateGeneration` so a late response from a
        /// previous update (whether started by `checkForUpdates()` or `update()`)
        /// cannot overwrite state. Returns the previous task so the caller can
        /// cancel it after releasing the mutex.
        mutating func invalidateInFlightUpdate() -> Task<Void, Never>? {
            let task = updateTask
            updateTask = nil
            updateGeneration += 1
            return task
        }
    }

    /// Serializes access to this store's mutable state (`agencies`, `alerts`,
    /// `readAlertIDs`). Those are touched from several execution contexts that don't
    /// coordinate on their own: `update()` is `async` and inherits its caller's
    /// context, while region-change clears, `@MainActor` storage methods, and UI
    /// reads run on the main thread. Never hold this mutex across an `await` or
    /// while cancelling a `Task`.
    private let state: Mutex<State>

    public func update() async throws {
        let generation = beginUpdate()
        defer { finishUpdate(generation) }
        try await performUpdate(generation: generation)
    }

    private func performUpdate(generation: Int) async throws {
        guard let apiService else { return }

        // Touch `agencies` only under the mutex (never across the network `await`), then
        // hand the concurrent task group an immutable snapshot rather than letting its
        // child tasks read `agencies` while another context mutates it.
        if state.withLock({ $0.agencies.isEmpty }) {
            let fetched = try await apiService.getAgenciesWithCoverage().list
            try Task.checkCancellation()
            state.withLock { state in
                guard state.updateGeneration == generation else { return }
                state.agencies = fetched
            }
        }
        let agenciesSnapshot = state.withLock { $0.agencies }

        // Get agency alerts from OBA and Obaco.
        let agencyAlerts = try await withThrowingTaskGroup(of: [AgencyAlert].self) { group -> [AgencyAlert] in
            group.addTask {
                await self.fetchRegionalAlerts(service: apiService, agencies: agenciesSnapshot)
            }

            group.addTask {
                try await self.fetchObacoAlerts(agencies: agenciesSnapshot)
            }

            var alerts: [AgencyAlert] = []
            for try await value in group {
                alerts.append(contentsOf: value)
            }

            return alerts
        }

        try Task.checkCancellation()
        guard isCurrentUpdate(generation) else { return }
        await storeAgencyAlerts(agencyAlerts, generation: generation)
    }

    /// Convenience wrapper for ``update()``. Errors are reported via ``AgencyAlertsDelegate``.
    public func checkForUpdates() {
        #if DEBUG
        // Once a UI test has injected a synthetic alert (`seedRegionWideAlertForTesting()`),
        // skip live fetches entirely so the seeded alert is the only bulletin the
        // test can encounter.
        guard !state.withLock({ $0.suppressLiveFetchesForTesting }) else {
            return
        }
        #endif

        let generation = beginUpdate()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.finishUpdate(generation) }
            do {
                try await performUpdate(generation: generation)
            } catch is CancellationError {
                return
            } catch {
                guard self.isCurrentUpdate(generation), !Task.isCancelled else { return }
                self.notifyDelegates(error: error)
            }
        }
        installUpdateTask(task, generation: generation)
    }

    // MARK: - REST API
    private func fetchRegionalAlerts(service: RESTAPIService, agencies: [AgencyWithCoverage]) async -> [AgencyAlert] {
        return await service.getAlerts(agencies: agencies)
    }

    private func beginUpdate() -> Int {
        let (generation, previousTask) = state.withLock { state -> (Int, Task<Void, Never>?) in
            let previous = state.invalidateInFlightUpdate()
            return (state.updateGeneration, previous)
        }
        previousTask?.cancel()
        return generation
    }

    private func installUpdateTask(_ task: Task<Void, Never>, generation: Int) {
        let shouldCancel = state.withLock { state -> Bool in
            guard state.updateGeneration == generation else {
                return true
            }
            state.updateTask = task
            return false
        }
        if shouldCancel {
            task.cancel()
        }
    }

    #if DEBUG
    /// Notified whenever an update finishes (including when cancelled, failed, or superseded).
    var onUpdateFinishedForTesting: (@Sendable (Int) -> Void)? {
        get { state.withLock { $0.onUpdateFinishedForTesting } }
        set { state.withLock { $0.onUpdateFinishedForTesting = newValue } }
    }
    #endif

    private func finishUpdate(_ generation: Int) {
        #if DEBUG
        let onUpdateFinished = state.withLock { state -> (@Sendable (Int) -> Void)? in
            if state.updateGeneration == generation {
                state.updateTask = nil
            }
            return state.onUpdateFinishedForTesting
        }
        onUpdateFinished?(generation)
        #else
        state.withLock { state in
            if state.updateGeneration == generation {
                state.updateTask = nil
            }
        }
        #endif
    }

    private func isCurrentUpdate(_ generation: Int) -> Bool {
        state.withLock { $0.updateGeneration == generation }
    }

    // MARK: - Obaco
    private func fetchObacoAlerts(agencies: [AgencyWithCoverage]) async throws -> [AgencyAlert] {
        guard let obacoService else {
            return []
        }

        return try await obacoService.getAlerts(agencies: agencies)
    }

    // MARK: - High Severity Alerts

    /// Filters the contents of `recentHighSeverityAlerts` to just the items that are unread.
    public var recentUnreadHighSeverityAlerts: [AgencyAlert] {
        recentHighSeverityAlerts.filter { isAlertUnread($0) }
    }

    #if DEBUG
    /// Called each time `recentHighSeverityAlerts` computes its result, so tests
    /// can assert that callers coalesce repeated per-pin lookups into one pass.
    var onRecentHighSeverityAlertsEvaluatedForTesting: (@Sendable () -> Void)? {
        get { state.withLock { $0.onRecentHighSeverityAlertsEvaluatedForTesting } }
        set { state.withLock { $0.onRecentHighSeverityAlertsEvaluatedForTesting = newValue } }
    }
    #endif

    /// This property returns all currently active `AgencyAlert`s whose active
    /// period began within the last eight hours and that have a GTFS-RT
    /// `SeverityLevel` of `WARNING` or `SEVERE`.
    public var recentHighSeverityAlerts: [AgencyAlert] {
        #if DEBUG
        onRecentHighSeverityAlertsEvaluatedForTesting?()
        #endif
        let now = Date()
        return agencyAlerts.filter { alert in
            guard
                alert.isHighSeverity,
                alert.isActive(at: now),
                let startDate = alert.activeStartDate(at: now),
                // Did this active period start less than 8 hours ago?
                now.timeIntervalSince(startDate) < 60 * 60 * 8
            else {
                return false
            }

            return true
        }
    }

    // MARK: - Read State

    public func markAlertRead(_ alert: AgencyAlert) {
        state.withLock { state in
            state.readAlertIDs.insert(alert.id)
            userDefaults.set(state.readAlertIDs.allObjects, forKey: UserDefaultKeys.readAgencyAlertIDs)
        }
    }

    public func isAlertUnread(_ alert: AgencyAlert) -> Bool {
        state.withLock { !$0.readAlertIDs.contains(alert.id) }
    }

    // MARK: - Data Storage

    public var agencyAlerts: [AgencyAlert] {
        let now = Date()
        let snapshot = state.withLock { $0.alerts.allObjects }
        return snapshot
            .map { (alert: $0, sortDate: $0.sortStartDate(asOf: now) ?? .distantPast) }
            .sorted { $0.sortDate > $1.sortDate }
            .map(\.alert)
    }

    /// Monotonic revision incremented whenever stored alerts change.
    /// Callers caching derived alert snapshots across a render pass can compare
    /// this revision to detect mutations immediately.
    public var alertsRevision: UInt64 {
        state.withLock { $0.alertsRevision }
    }

    @MainActor
    private func storeAgencyAlerts(_ agencyAlerts: [AgencyAlert], generation: Int) {
        let didStoreAlerts = state.withLock { state -> Bool in
            guard state.updateGeneration == generation else { return false }

            var deduplicated: [String: AgencyAlert] = [:]
            for alert in agencyAlerts {
                if let existing = deduplicated[alert.id] {
                    // Prefer agency-specific alert over region-wide (agency == nil) if available.
                    if existing.agency == nil && alert.agency != nil {
                        deduplicated[alert.id] = alert
                    } else if existing.agency != nil && alert.agency == nil {
                        // Keep the agency-specific copy
                        continue
                    } else {
                        // Same specificity level: incoming alert replaces existing
                        deduplicated[alert.id] = alert
                    }
                } else {
                    deduplicated[alert.id] = alert
                }
            }

            state.alerts = Set(deduplicated.values)
            state.alertsRevision &+= 1
            return true
        }

        if didStoreAlerts {
            self.notifyDelegatesAlertsUpdated()
        }
    }

    /// Injects alerts directly without the network fetch cycle.
    /// Internal so `@testable` imports can populate the store with fixtures.
    @MainActor
    func insertAlerts(_ newAlerts: [AgencyAlert]) {
        guard !newAlerts.isEmpty else { return }
        state.withLock { state in
            for alert in newAlerts {
                state.alerts.insert(alert)
            }
            state.alertsRevision &+= 1
        }
    }

    #if DEBUG
    /// Stops ``checkForUpdates()`` from refilling the store after a test-driven
    /// region change, so tests can observe the cleared state directly.
    func suppressLiveAlertFetchesForTesting() {
        state.withLock { $0.suppressLiveFetchesForTesting = true }
    }

    /// Seeds a synthetic, unread, high-severity region-wide alert and notifies delegates,
    /// exactly as a live alerts fetch would. Lets UI tests exercise the modal
    /// `AgencyAlertBulletin` presentation without depending on live alert data.
    /// The entity ID is unique per call so the read-state persisted in UserDefaults
    /// by earlier runs never suppresses the bulletin.
    public func seedRegionWideAlertForTesting() {
        state.withLock { $0.suppressLiveFetchesForTesting = true }

        var period = TransitRealtime_TimeRange()
        period.start = UInt64(Date().timeIntervalSince1970)

        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = ""

        var title = TransitRealtime_TranslatedString.Translation()
        title.text = "Test Region-Wide Alert"
        title.language = "en"

        var body = TransitRealtime_TranslatedString.Translation()
        body.text = "This synthetic alert exists to test bulletin presentation."
        body.language = "en"

        var transitAlert = TransitRealtime_Alert()
        transitAlert.severityLevel = .warning
        transitAlert.activePeriod = [period]
        transitAlert.informedEntity = [entitySelector]
        transitAlert.headerText.translation = [title]
        transitAlert.descriptionText.translation = [body]

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = "ui-test-region-wide-alert-\(UUID().uuidString)"
        feedEntity.alert = transitAlert

        let agencyAlert: AgencyAlert
        do {
            agencyAlert = try AgencyAlert(feedEntity: feedEntity, agency: nil)
        } catch {
            // This entity is constructed right here to satisfy AgencyAlert's invariants,
            // so a failure means the model changed out from under the test hook. Fail
            // loudly rather than letting the UI test time out waiting for a bulletin
            // that was never seeded.
            assertionFailure("seedRegionWideAlertForTesting failed to construct an AgencyAlert: \(error)")
            return
        }

        state.withLock { state in
            _ = state.alerts.insert(agencyAlert)
            state.alertsRevision &+= 1
        }
        notifyDelegatesAlertsUpdated()
    }
    #endif

    // MARK: - Delegates

    @MainActor private let delegates = NSHashTable<AgencyAlertsDelegate>.weakObjects()

    @MainActor public func addDelegate(_ delegate: AgencyAlertsDelegate) {
        delegates.add(delegate)
    }

    @MainActor public func removeDelegate(_ delegate: AgencyAlertsDelegate) {
        delegates.remove(delegate)
    }

    private func notifyDelegatesAlertsUpdated() {
        Task { @MainActor in
            for d in self.delegates.allObjects {
                d.agencyAlertsUpdated?()
            }
        }
    }

    private func notifyDelegates(error: Error) {
        Task { @MainActor in
            for d in self.delegates.allObjects {
                d.agencyAlertsStore?(self, displayError: error)
            }
        }
    }
}

// MARK: - RegionsServiceDelegate

// Conformance lives in an extension so the @MainActor protocol's isolation applies
// to this witness only, not (via inference) to the whole class.
extension AgencyAlertsStore: RegionsServiceDelegate {
    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        let (hadAlerts, taskToCancel) = state.withLock { state -> (Bool, Task<Void, Never>?) in
            let task = state.invalidateInFlightUpdate()

            let hadAlerts = !state.alerts.isEmpty
            state.agencies.removeAll()
            state.readAlertIDs.removeAll()
            state.alerts.removeAll()
            state.alertsRevision &+= 1
            userDefaults.set([], forKey: UserDefaultKeys.readAgencyAlertIDs)
            return (hadAlerts, task)
        }
        taskToCancel?.cancel()

        if hadAlerts {
            notifyDelegatesAlertsUpdated()
        }
        checkForUpdates()
    }
}
