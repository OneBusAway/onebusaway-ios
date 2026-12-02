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

@MainActor
@objc public protocol AgencyAlertsDelegate: NSObjectProtocol {
    @objc optional func agencyAlertsUpdated()
    @objc optional func agencyAlertsStore(_ store: AgencyAlertsStore, displayError error: Error)
}

// @unchecked Sendable: all mutable state (`agencies`, `alerts`, `_alertsRevision`,
// `readAlertIDs`, the service references, and the test-only hooks/flags) is guarded by
// `stateLock`; the delegate table is confined to the main actor (registration is
// @MainActor and notification reads it from a main-actor task).
public class AgencyAlertsStore: NSObject, @unchecked Sendable {
    public var apiService: RESTAPIService? {
        get { stateLock.withLock { _apiService } }
        set { stateLock.withLock { _apiService = newValue } }
    }
    private var _apiService: RESTAPIService?

    public var obacoService: ObacoAPIService? {
        get { stateLock.withLock { _obacoService } }
        set { stateLock.withLock { _obacoService = newValue } }
    }
    private var _obacoService: ObacoAPIService?

    private let userDefaults: UserDefaults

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
        self.readAlertIDs = Set((userDefaults.array(forKey: UserDefaultKeys.readAgencyAlertIDs) as? [String]) ?? [])

        super.init()

        self.regionsService.addDelegate(self)
    }

    deinit {
        stateLock.withLock {
            invalidateInFlightUpdateLocked()
        }
    }

    // MARK: - Regions Service

    private let regionsService: RegionsService

    // MARK: - Updates

    /// Cancels any in-flight update task and bumps `updateGeneration` so a late
    /// response from a previous update (whether started by `checkForUpdates()` or
    /// `update()`) cannot overwrite state. Caller must hold `stateLock`.
    private func invalidateInFlightUpdateLocked() {
        updateTask?.cancel()
        updateTask = nil
        updateGeneration += 1
    }

    private var agencies = [AgencyWithCoverage]()

    /// Serializes access to this store's mutable state (`agencies`, `alerts`,
    /// `readAlertIDs`). Those are touched from several execution contexts that don't
    /// coordinate on their own: `update()` is `async` and inherits its caller's
    /// context, while region-change clears, `@MainActor` storage methods, and UI
    /// reads run on the main thread. Never hold this lock across an `await`.
    private let stateLock = NSLock()
    /// Monotonically identifies the refresh whose result may update `alerts`.
    /// Guarded by `stateLock`; a cancelled transport may still deliver a late
    /// response, so cancellation alone cannot establish ownership.
    private var updateGeneration = 0
    private var updateTask: Task<Void, Never>?

    public func update() async throws {
        let generation = beginUpdate()
        defer { finishUpdate(generation) }
        try await performUpdate(generation: generation)
    }

    private func performUpdate(generation: Int) async throws {
        guard let apiService else { return }

        // Touch `agencies` only under the lock (never across the network `await`), then
        // hand the concurrent task group an immutable snapshot rather than letting its
        // child tasks read `self.agencies` while another context mutates it.
        if stateLock.withLock({ self.agencies.isEmpty }) {
            let fetched = try await apiService.getAgenciesWithCoverage().list
            try Task.checkCancellation()
            stateLock.withLock {
                guard updateGeneration == generation else { return }
                self.agencies = fetched
            }
        }
        let agenciesSnapshot = stateLock.withLock { self.agencies }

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
        guard !stateLock.withLock({ suppressLiveFetchesForTesting }) else {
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
        stateLock.withLock {
            updateGeneration += 1
            updateTask?.cancel()
            return updateGeneration
        }
    }

    private func installUpdateTask(_ task: Task<Void, Never>, generation: Int) {
        stateLock.withLock {
            guard updateGeneration == generation else {
                task.cancel()
                return
            }
            updateTask = task
        }
    }

    #if DEBUG
    /// Notified whenever an update finishes (including when cancelled, failed, or superseded).
    var onUpdateFinishedForTesting: ((Int) -> Void)?
    #endif

    private func finishUpdate(_ generation: Int) {
        stateLock.withLock {
            if updateGeneration == generation {
                updateTask = nil
            }
        }
        #if DEBUG
        onUpdateFinishedForTesting?(generation)
        #endif
    }

    private func isCurrentUpdate(_ generation: Int) -> Bool {
        stateLock.withLock { updateGeneration == generation }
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
        get { stateLock.withLock { _onRecentHighSeverityAlertsEvaluatedForTesting } }
        set { stateLock.withLock { _onRecentHighSeverityAlertsEvaluatedForTesting = newValue } }
    }
    private var _onRecentHighSeverityAlertsEvaluatedForTesting: (@Sendable () -> Void)?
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

    /// Guarded by `stateLock`; populated eagerly in init (a `lazy var` would be
    /// unsynchronized mutable state).
    private var readAlertIDs: Set<String>

    public func markAlertRead(_ alert: AgencyAlert) {
        stateLock.withLock {
            readAlertIDs.insert(alert.id)
            userDefaults.set(readAlertIDs.allObjects, forKey: UserDefaultKeys.readAgencyAlertIDs)
        }
    }

    public func isAlertUnread(_ alert: AgencyAlert) -> Bool {
        stateLock.withLock { !readAlertIDs.contains(alert.id) }
    }

    // MARK: - Data Storage

    public var agencyAlerts: [AgencyAlert] {
        let now = Date()
        let snapshot = stateLock.withLock { alerts.allObjects }
        return snapshot
            .map { (alert: $0, sortDate: $0.sortStartDate(asOf: now) ?? .distantPast) }
            .sorted { $0.sortDate > $1.sortDate }
            .map(\.alert)
    }

    private var alerts: Set<AgencyAlert> = []

    /// Monotonic counter incremented whenever `alerts` changes; guarded by `stateLock`.
    private var _alertsRevision: UInt64 = 0

    /// Monotonic revision incremented whenever stored alerts change.
    /// Callers caching derived alert snapshots across a render pass can compare
    /// this revision to detect mutations immediately.
    public var alertsRevision: UInt64 {
        stateLock.withLock { _alertsRevision }
    }

    @MainActor
    private func storeAgencyAlerts(_ agencyAlerts: [AgencyAlert], generation: Int) {
        let didStoreAlerts = stateLock.withLock {
            guard updateGeneration == generation else { return false }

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

            self.alerts = Set(deduplicated.values)
            self._alertsRevision &+= 1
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
        stateLock.withLock {
            for alert in newAlerts {
                alerts.insert(alert)
            }
            _alertsRevision &+= 1
        }
    }

    #if DEBUG
    /// Set once a synthetic alert has been seeded, so ``checkForUpdates()`` stops
    /// issuing live network fetches that could surface a competing bulletin.
    /// Guarded by `stateLock`.
    private var suppressLiveFetchesForTesting = false

    /// Stops ``checkForUpdates()`` from refilling the store after a test-driven
    /// region change, so tests can observe the cleared state directly.
    func suppressLiveAlertFetchesForTesting() {
        stateLock.withLock { suppressLiveFetchesForTesting = true }
    }

    /// Seeds a synthetic, unread, high-severity region-wide alert and notifies delegates,
    /// exactly as a live alerts fetch would. Lets UI tests exercise the modal
    /// `AgencyAlertBulletin` presentation without depending on live alert data.
    /// The entity ID is unique per call so the read-state persisted in UserDefaults
    /// by earlier runs never suppresses the bulletin.
    public func seedRegionWideAlertForTesting() {
        stateLock.withLock { suppressLiveFetchesForTesting = true }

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

        stateLock.withLock {
            _ = alerts.insert(agencyAlert)
            _alertsRevision &+= 1
        }
        notifyDelegatesAlertsUpdated()
    }
    #endif

    // MARK: - Delegates

    private let delegates = NSHashTable<AgencyAlertsDelegate>.weakObjects()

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
        let hadAlerts = stateLock.withLock { () -> Bool in
            invalidateInFlightUpdateLocked()

            let hadAlerts = !alerts.isEmpty
            agencies.removeAll()
            readAlertIDs.removeAll()
            alerts.removeAll()
            _alertsRevision &+= 1
            userDefaults.set([], forKey: UserDefaultKeys.readAgencyAlertIDs)
            return hadAlerts
        }

        if hadAlerts {
            notifyDelegatesAlertsUpdated()
        }
        checkForUpdates()
    }
}
