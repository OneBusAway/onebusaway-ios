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
        set {
            state.withLock { $0.apiService = newValue }
            if let regionID = newValue?.regionIdentifier {
                hydrateFromCacheIfInitial(regionID: regionID)
            }
        }
    }

    public var obacoService: ObacoAPIService? {
        get { state.withLock { $0.obacoService } }
        set { state.withLock { $0.obacoService = newValue } }
    }

    /// `UserDefaults` is `@_nonSendable` in Foundation, so storing a caller-shared
    /// instance on a `Sendable` type requires `nonisolated(unsafe)`. Keeping it
    /// inside `State` ensures every read and write goes through `state.withLock`.

    public struct UserDefaultKeys {
        public static let displayRegionalTestAlerts = "displayRegionalTestAlerts"
        /// Human-readable name identifying this test device to OBACloud admins. Written by
        /// the Test Device Name field in Settings > Debug; read by push registration (OBAKit's
        /// `PushRegistrationManager`) and by ``AgencyAlertsStore/shouldDisplayTestAlerts(userDefaults:)``.
        /// The literal string predates this key living here — changing it would orphan saved names.
        public static let testDeviceDescription = "PushRegistrationManager.testDeviceDescription"
        static let readAgencyAlertIDs = "readAgencyAlertIDs"
        static let cachedRegionAlerts = "AgencyAlertsStore.cachedRegionAlerts"
    }

    /// Default cache lifetime for persisted regional alerts (24 hours).
    public static let defaultCacheTTL: TimeInterval = 86_400

    private let cacheTTL: TimeInterval
    private let now: @Sendable () -> Date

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
    public init(
        userDefaults: UserDefaults,
        regionsService: RegionsService,
        cacheTTL: TimeInterval = AgencyAlertsStore.defaultCacheTTL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        userDefaults.register(defaults: [
            UserDefaultKeys.displayRegionalTestAlerts: false
        ])

        self.regionsService = regionsService
        self.cacheTTL = cacheTTL
        self.now = now
        let initialReadIDs = Set((userDefaults.array(forKey: UserDefaultKeys.readAgencyAlertIDs) as? [String]) ?? [])
        let hydrated = Self.loadInitialCache(
            from: userDefaults,
            regionID: regionsService.currentRegion?.regionIdentifier,
            ttl: cacheTTL,
            now: now()
        )
        self.state = Mutex(State(
            userDefaults: userDefaults,
            agencies: hydrated.agencies,
            readAlertIDs: initialReadIDs,
            alerts: hydrated.alerts,
            regionalAlertsByAgency: hydrated.regionalAlertsByAgency,
            regionalAgencyLastSuccessAt: hydrated.regionalAgencyLastSuccessAt
        ))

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
        /// Confined inside `State` so every `UserDefaults` access is serialized
        /// by `AgencyAlertsStore.state`'s `Mutex`.
        nonisolated(unsafe) let userDefaults: UserDefaults
        var apiService: RESTAPIService?
        var obacoService: ObacoAPIService?
        var agencies = [AgencyWithCoverage]()
        /// True only after `getAgenciesWithCoverage()` succeeds in this session
        /// for the current region. Hydrating cached agencies populates `agencies`
        /// so alerts render with agency metadata immediately, while still forcing
        /// the first live update after launch to refresh the agencies list.
        var hasLiveAgencies = false
        /// Monotonically identifies the refresh whose result may update `alerts`.
        /// A cancelled transport may still deliver a late response, so cancellation
        /// alone cannot establish ownership.
        var updateGeneration = 0
        var updateTask: Task<Void, Never>?
        /// Populated eagerly in `init` so read-state queries never touch
        /// `UserDefaults` lazily without synchronization.
        var readAlertIDs: Set<String>
        var alerts: Set<AgencyAlert> = []
        /// Last known regional REST alerts keyed by agency ID so a failed agency
        /// fetch after launch retains hydrated disk-cache alerts rather than treating
        /// an empty fallback as an all-clear.
        var regionalAlertsByAgency: [String: [AgencyAlert]] = [:]
        /// Timestamp of the last successful regional fetch for each agency ID.
        /// Preserved across failed fetches so cached alerts still expire after `cacheTTL`.
        var regionalAgencyLastSuccessAt: [String: Date] = [:]
        /// Monotonic counter incremented whenever `alerts` changes.
        var alertsRevision: UInt64 = 0
        /// `alertIndex`'s last result, rebuilt once `alertsRevision` moves past it.
        var alertIndex: AgencyAlertIndex?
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
        if state.withLock({ $0.agencies.isEmpty || !$0.hasLiveAgencies }) {
            let fetched = try await apiService.getAgenciesWithCoverage().list
            try Task.checkCancellation()
            state.withLock { state in
                guard state.updateGeneration == generation else { return }
                state.agencies = fetched
                state.hasLiveAgencies = true
            }
        }
        let agenciesSnapshot = state.withLock { $0.agencies }

        // Keep the concurrent regional fetch alive if Obaco throws so REST still caches its result.
        let (regionalResult, obacoResult) = await withTaskGroup(of: FeedFetchOutcome.self) { group -> (RESTAPIService.RegionalAlertsFetchResult, Result<[AgencyAlert], any Error>) in
            group.addTask {
                .regional(await self.fetchRegionalAlerts(service: apiService, agencies: agenciesSnapshot))
            }

            group.addTask {
                do {
                    return .obaco(.success(try await self.fetchObacoAlerts(agencies: agenciesSnapshot)))
                } catch {
                    return .obaco(.failure(error))
                }
            }

            var regional = RESTAPIService.RegionalAlertsFetchResult(alertsByAgency: [:], failedAgencyIDs: [], inMemoryCachedAgencyIDs: [])
            var obaco: Result<[AgencyAlert], any Error> = .success([])
            for await outcome in group {
                switch outcome {
                case .regional(let result):
                    regional = result
                case .obaco(let result):
                    obaco = result
                }
            }

            return (regional, obaco)
        }

        try Task.checkCancellation()
        let obacoAlerts = try obacoResult.get()
        await storeAgencyAlerts(regionalResult: regionalResult, obacoAlerts: obacoAlerts, generation: generation)
    }

    private enum FeedFetchOutcome: Sendable {
        case regional(RESTAPIService.RegionalAlertsFetchResult)
        case obaco(Result<[AgencyAlert], any Error>)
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
    private func fetchRegionalAlerts(
        service: RESTAPIService,
        agencies: [AgencyWithCoverage]
    ) async -> RESTAPIService.RegionalAlertsFetchResult {
        return await service.getAlertsWithFailureTracking(agencies: agencies)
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
            state.userDefaults.set(state.readAlertIDs.allObjects, forKey: UserDefaultKeys.readAgencyAlertIDs)
        }
    }

    public func isAlertUnread(_ alert: AgencyAlert) -> Bool {
        state.withLock { !$0.readAlertIDs.contains(alert.id) }
    }

    // MARK: - Data Storage

    /// Newest first. Alerts that start together go by ID, so each read, and
    /// each row marked from `alertIndex`, lists them in the same order.
    public var agencyAlerts: [AgencyAlert] {
        let now = Date()
        let snapshot = state.withLock { $0.alerts.allObjects }
        let dated: [(alert: AgencyAlert, sortDate: Date)] = snapshot.map { alert in
            (alert: alert, sortDate: alert.sortStartDate(asOf: now) ?? .distantPast)
        }
        return dated
            .sorted { lhs, rhs in
                if lhs.sortDate != rhs.sortDate { return lhs.sortDate > rhs.sortDate }
                return lhs.alert.id < rhs.alert.id
            }
            .map(\.alert)
    }

    /// Monotonic revision incremented whenever stored alerts change.
    /// Callers caching derived alert snapshots across a render pass can compare
    /// this revision to detect mutations immediately.
    public var alertsRevision: UInt64 {
        state.withLock { $0.alertsRevision }
    }

    /// `agencyAlerts` filed under the routes and stops they name, for lists that
    /// mark each row with its alerts. Built again only after the alerts change,
    /// so a list's refresh costs a lookup per row.
    public var alertIndex: AgencyAlertIndex {
        // The revision is read before the alerts: an index built from alerts
        // newer than its revision is only rebuilt, never kept past a change.
        let (revision, cached) = state.withLock { ($0.alertsRevision, $0.alertIndex) }
        if let cached, cached.revision == revision {
            return cached
        }
        let index = AgencyAlertIndex(alerts: agencyAlerts, revision: revision)
        state.withLock { state in
            if state.alertsRevision == revision {
                state.alertIndex = index
            }
        }
        return index
    }

    @MainActor
    private func storeAgencyAlerts(
        regionalResult: RESTAPIService.RegionalAlertsFetchResult,
        obacoAlerts: [AgencyAlert],
        generation: Int
    ) {
        let updateNow = now()
        let regionID = regionsService.currentRegion?.regionIdentifier ?? apiService?.regionIdentifier
        let snapshotToPersist: PersistSnapshot? = state.withLock { state in
            guard state.updateGeneration == generation else { return nil }

            applyRegionalResult(regionalResult, to: &state, at: updateNow)
            let combined = Self.combineAlerts(from: state.regionalAlertsByAgency, obacoAlerts: obacoAlerts)
            state.alerts = Set(combined.alerts)
            state.alertsRevision &+= 1
            return PersistSnapshot(
                alerts: combined.alerts,
                agencies: state.agencies,
                regionalAgencyIDsByAlertID: combined.regionalAgencyIDsByAlertID,
                obacoAlertIDs: Set(obacoAlerts.map(\.id)),
                regionalAgencyLastSuccessAt: state.regionalAgencyLastSuccessAt.filter { updateNow.timeIntervalSince($0.value) < cacheTTL },
                savedAt: updateNow
            )
        }

        if let snapshotToPersist {
            if let regionID { persistCache(snapshotToPersist, regionID: regionID) }
            self.notifyDelegatesAlertsUpdated()
        }
    }

    private func applyRegionalResult(_ regionalResult: RESTAPIService.RegionalAlertsFetchResult, to state: inout State, at updateNow: Date) {
        let activeAgencyIDs = Set(state.agencies.map(\.agencyID))
        state.regionalAlertsByAgency = state.regionalAlertsByAgency.filter { activeAgencyIDs.contains($0.key) }
        state.regionalAgencyLastSuccessAt = state.regionalAgencyLastSuccessAt.filter { activeAgencyIDs.contains($0.key) }

        for (agencyID, fetchedAlerts) in regionalResult.alertsByAgency {
            guard regionalResult.failedAgencyIDs.contains(agencyID) else {
                state.regionalAlertsByAgency[agencyID] = fetchedAlerts
                state.regionalAgencyLastSuccessAt[agencyID] = updateNow
                continue
            }

            let hasInMemoryCache = regionalResult.inMemoryCachedAgencyIDs.contains(agencyID)
            let lastSuccess = state.regionalAgencyLastSuccessAt[agencyID]
            if let lastSuccess {
                if updateNow.timeIntervalSince(lastSuccess) < cacheTTL {
                    if hasInMemoryCache || !fetchedAlerts.isEmpty {
                        state.regionalAlertsByAgency[agencyID] = fetchedAlerts
                    }
                } else {
                    state.regionalAlertsByAgency.removeValue(forKey: agencyID)
                }
            } else if hasInMemoryCache {
                state.regionalAlertsByAgency[agencyID] = fetchedAlerts
                state.regionalAgencyLastSuccessAt[agencyID] = updateNow
            } else {
                state.regionalAlertsByAgency.removeValue(forKey: agencyID)
            }
        }
    }

    private static func combineAlerts(
        from regionalAlertsByAgency: [String: [AgencyAlert]],
        obacoAlerts: [AgencyAlert]
    ) -> (alerts: [AgencyAlert], regionalAgencyIDsByAlertID: [String: [String]]) {
        var sourceIDsByAlertID: [String: Set<String>] = [:]
        var combinedAlerts: [AgencyAlert] = []
        for (agencyID, agencyAlerts) in regionalAlertsByAgency {
            for alert in agencyAlerts {
                sourceIDsByAlertID[alert.id, default: []].insert(agencyID)
                combinedAlerts.append(alert)
            }
        }
        combinedAlerts.append(contentsOf: obacoAlerts)

        var deduplicated: [String: AgencyAlert] = [:]
        for alert in combinedAlerts {
            guard let existing = deduplicated[alert.id] else {
                deduplicated[alert.id] = alert
                continue
            }
            // Prefer agency-specific alert over region-wide (agency == nil) if available.
            if existing.agency != nil && alert.agency == nil { continue }
            deduplicated[alert.id] = alert
        }
        return (Array(deduplicated.values), sourceIDsByAlertID.mapValues { $0.sorted() })
    }

    /// Removes persisted alert caches for regions that are no longer in `validRegionIDs`.
    public func pruneCachedRegions(retaining validRegionIDs: Set<Int>) {
        state.withLock { state in
            var store = Self.readCacheMap(from: state.userDefaults)
            let beforeCount = store.count
            store = store.filter { key, _ in
                guard let regionID = Int(key) else { return false }
                return validRegionIDs.contains(regionID)
            }
            if store.count != beforeCount {
                Self.writeCacheMap(store, to: state.userDefaults)
            }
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
    public func regionsService(_ service: RegionsService, updatedRegionsList _: [Region]) {
        guard let knownIDs = service.trustedKnownRegionIDs else { return }
        pruneCachedRegions(retaining: knownIDs)
    }

    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        let (hadAlerts, taskToCancel) = state.withLock { state -> (Bool, Task<Void, Never>?) in
            let task = state.invalidateInFlightUpdate()

            let hadAlerts = !state.alerts.isEmpty
            state.agencies.removeAll()
            state.hasLiveAgencies = false
            state.readAlertIDs.removeAll()
            state.alerts.removeAll()
            state.regionalAlertsByAgency.removeAll()
            state.regionalAgencyLastSuccessAt.removeAll()
            state.alertsRevision &+= 1
            state.userDefaults.set([], forKey: UserDefaultKeys.readAgencyAlertIDs)
            return (hadAlerts, task)
        }
        taskToCancel?.cancel()

        if hadAlerts {
            notifyDelegatesAlertsUpdated()
        }
        checkForUpdates()
    }
}

// MARK: - Persistent Region Cache

private extension AgencyAlertsStore {
    struct HydratedCache: Sendable {
        let agencies: [AgencyWithCoverage]
        let alerts: Set<AgencyAlert>
        let regionalAlertsByAgency: [String: [AgencyAlert]]
        let regionalAgencyLastSuccessAt: [String: Date]
        static let empty = HydratedCache(agencies: [], alerts: [], regionalAlertsByAgency: [:], regionalAgencyLastSuccessAt: [:])
    }

    struct PersistSnapshot: Sendable {
        let alerts: [AgencyAlert]
        let agencies: [AgencyWithCoverage]
        let regionalAgencyIDsByAlertID: [String: [String]]
        let obacoAlertIDs: Set<String>
        let regionalAgencyLastSuccessAt: [String: Date]
        let savedAt: Date
    }

    struct PersistedAlert: Codable, Sendable {
        let feedEntityData: Data
        let isRegionWide: Bool
        /// Regional agency feed IDs that supplied this alert (`[]` for Obaco-only; `nil` in legacy caches).
        let regionalAgencyIDs: [String]?
        /// Whether Obaco also supplied this alert (`nil` falls back to `regionalAgencyIDs == []`).
        let hasObacoSource: Bool?

        init(feedEntityData: Data, isRegionWide: Bool, regionalAgencyIDs: [String]? = nil, hasObacoSource: Bool? = nil) {
            self.feedEntityData = feedEntityData
            self.isRegionWide = isRegionWide
            self.regionalAgencyIDs = regionalAgencyIDs
            self.hasObacoSource = hasObacoSource
        }
    }

    struct PersistedAgency: Codable, Sendable {
        let agencyID: String
        let lat: Double
        let lon: Double
        let latSpan: Double
        let lonSpan: Double
        let agency: Agency?
    }

    struct CachedRegionAlerts: Codable, Sendable {
        let regionID: Int
        let savedAt: Date
        let agencies: [PersistedAgency]
        let alerts: [PersistedAlert]
        /// Per-agency last successful fetch timestamps (`nil` in legacy caches falls back to `savedAt`).
        let regionalAgencyLastSuccessAt: [String: Date]?
        /// Last time Obaco alerts were persisted (`nil` falls back to `savedAt`).
        let obacoLastSuccessAt: Date?

        init(regionID: Int, savedAt: Date, agencies: [PersistedAgency], alerts: [PersistedAlert], regionalAgencyLastSuccessAt: [String: Date]? = nil, obacoLastSuccessAt: Date? = nil) {
            self.regionID = regionID
            self.savedAt = savedAt
            self.agencies = agencies
            self.alerts = alerts
            self.regionalAgencyLastSuccessAt = regionalAgencyLastSuccessAt
            self.obacoLastSuccessAt = obacoLastSuccessAt
        }

        func isFresh(timestamp: Date?, ttl: TimeInterval, now: Date) -> Bool {
            now.timeIntervalSince(timestamp ?? savedAt) < ttl
        }

        func hasFreshAlerts(ttl: TimeInterval, now: Date) -> Bool {
            alerts.contains { attribution(for: $0, ttl: ttl, now: now).keep }
        }

        func attribution(for item: PersistedAlert, ttl: TimeInterval, now: Date) -> (keep: Bool, freshRegionalAgencyIDs: [String]) {
            guard let sourceIDs = item.regionalAgencyIDs else {
                return (isFresh(timestamp: savedAt, ttl: ttl, now: now), [])
            }
            let obacoFresh = (item.hasObacoSource ?? sourceIDs.isEmpty) && isFresh(timestamp: obacoLastSuccessAt, ttl: ttl, now: now)
            let freshRegional = sourceIDs.filter { isFresh(timestamp: regionalAgencyLastSuccessAt?[$0], ttl: ttl, now: now) }
            return (obacoFresh || !freshRegional.isEmpty, freshRegional)
        }
    }

    func hydrateFromCacheIfInitial(regionID: Int) {
        let nowDate = now()
        let ttl = cacheTTL
        state.withLock { state in
            guard state.alerts.isEmpty && state.updateGeneration == 0 else { return }
            let hydrated = Self.loadInitialCache(from: state.userDefaults, regionID: regionID, ttl: ttl, now: nowDate)
            guard !hydrated.alerts.isEmpty else { return }
            state.agencies = hydrated.agencies
            state.alerts = hydrated.alerts
            state.regionalAlertsByAgency = hydrated.regionalAlertsByAgency
            state.regionalAgencyLastSuccessAt = hydrated.regionalAgencyLastSuccessAt
            state.alertsRevision &+= 1
        }
    }

    private func persistCache(_ snapshot: PersistSnapshot, regionID: Int) {
        let persistedAgencies = snapshot.agencies.map { coverage in
            PersistedAgency(
                agencyID: coverage.agencyID,
                lat: coverage.region.center.latitude,
                lon: coverage.region.center.longitude,
                latSpan: coverage.region.span.latitudeDelta,
                lonSpan: coverage.region.span.longitudeDelta,
                agency: coverage.agency
            )
        }
        let persistedAlerts = snapshot.alerts.compactMap { alert -> PersistedAlert? in
            guard let data = try? alert.serializedFeedEntityData() else { return nil }
            return PersistedAlert(
                feedEntityData: data,
                isRegionWide: alert.isRegionWide,
                regionalAgencyIDs: snapshot.regionalAgencyIDsByAlertID[alert.id] ?? [],
                hasObacoSource: snapshot.obacoAlertIDs.contains(alert.id)
            )
        }

        state.withLock { state in
            var map = Self.readCacheMap(from: state.userDefaults)
            // Purge expired entries opportunistically on write.
            map = map.filter { _, entry in
                entry.hasFreshAlerts(ttl: cacheTTL, now: snapshot.savedAt)
            }
            if persistedAlerts.isEmpty {
                map.removeValue(forKey: String(regionID))
            } else {
                map[String(regionID)] = CachedRegionAlerts(
                    regionID: regionID,
                    savedAt: snapshot.savedAt,
                    agencies: persistedAgencies,
                    alerts: persistedAlerts,
                    regionalAgencyLastSuccessAt: snapshot.regionalAgencyLastSuccessAt,
                    obacoLastSuccessAt: snapshot.savedAt
                )
            }
            Self.writeCacheMap(map, to: state.userDefaults)
        }
    }

    private static func loadInitialCache(from userDefaults: UserDefaults, regionID: Int?, ttl: TimeInterval, now: Date) -> HydratedCache {
        var map = readCacheMap(from: userDefaults)
        let validMap = map.filter { $0.value.hasFreshAlerts(ttl: ttl, now: now) }
        if validMap.count != map.count {
            writeCacheMap(validMap, to: userDefaults)
            map = validMap
        }
        guard let regionID, let entry = map[String(regionID)] else { return .empty }

        let reconstructedAgencies = decodeAgencies(entry.agencies, regionID: regionID)
        var restoredAlerts: Set<AgencyAlert> = []
        var regionalAlertsByAgency: [String: [AgencyAlert]] = [:]
        var lastSuccessAt = (entry.regionalAgencyLastSuccessAt ?? [:]).filter { now.timeIntervalSince($0.value) < ttl }

        for item in entry.alerts {
            guard let alert = decodePersistedAlert(item, agencies: reconstructedAgencies) else { continue }
            let attr = entry.attribution(for: item, ttl: ttl, now: now)
            guard attr.keep else { continue }
            restoredAlerts.insert(alert)
            recordRestoredAttribution(
                alert: alert,
                item: item,
                freshAgencyIDs: attr.freshRegionalAgencyIDs,
                entry: entry,
                regionalAlertsByAgency: &regionalAlertsByAgency,
                lastSuccessAt: &lastSuccessAt
            )
        }
        return HydratedCache(
            agencies: reconstructedAgencies,
            alerts: restoredAlerts,
            regionalAlertsByAgency: regionalAlertsByAgency,
            regionalAgencyLastSuccessAt: lastSuccessAt
        )
    }

    private static func decodePersistedAlert(_ item: PersistedAlert, agencies: [AgencyWithCoverage]) -> AgencyAlert? {
        guard let feedEntity = try? TransitRealtime_FeedEntity(serializedBytes: item.feedEntityData) else { return nil }
        return item.isRegionWide
            ? (try? AgencyAlert(feedEntity: feedEntity, agency: nil))
            : (try? AgencyAlert(feedEntity: feedEntity, agencies: agencies))
    }

    private static func recordRestoredAttribution(
        alert: AgencyAlert,
        item: PersistedAlert,
        freshAgencyIDs: [String],
        entry: CachedRegionAlerts,
        regionalAlertsByAgency: inout [String: [AgencyAlert]],
        lastSuccessAt: inout [String: Date]
    ) {
        if item.regionalAgencyIDs != nil {
            for agencyID in freshAgencyIDs {
                regionalAlertsByAgency[agencyID, default: []].append(alert)
                lastSuccessAt[agencyID] = entry.regionalAgencyLastSuccessAt?[agencyID] ?? entry.savedAt
            }
        } else if !item.isRegionWide && !alert.agencyID.isEmpty {
            regionalAlertsByAgency[alert.agencyID, default: []].append(alert)
            lastSuccessAt[alert.agencyID] = lastSuccessAt[alert.agencyID] ?? entry.savedAt
        }
    }

    static func decodeAgencies(_ persisted: [PersistedAgency], regionID: Int) -> [AgencyWithCoverage] {
        guard !persisted.isEmpty else { return [] }

        let agencies = persisted.compactMap(\.agency)
        guard
            let agenciesJSON = try? JSONEncoder().encode(["agencies": agencies]),
            let references = try? JSONDecoder().decode(References.self, from: agenciesJSON)
        else {
            return []
        }

        struct RawCoverage: Encodable {
            let agencyId: String
            let lat: Double
            let latSpan: Double
            let lon: Double
            let lonSpan: Double
        }

        return persisted.compactMap { item in
            let raw = RawCoverage(
                agencyId: item.agencyID,
                lat: item.lat,
                latSpan: item.latSpan,
                lon: item.lon,
                lonSpan: item.lonSpan
            )
            guard
                let data = try? JSONEncoder().encode(raw),
                let coverage = try? JSONDecoder().decode(AgencyWithCoverage.self, from: data)
            else {
                return nil
            }
            coverage.loadReferences(references, regionIdentifier: regionID)
            return coverage
        }
    }

    static func readCacheMap(from userDefaults: UserDefaults) -> [String: CachedRegionAlerts] {
        guard let data = userDefaults.data(forKey: UserDefaultKeys.cachedRegionAlerts) else {
            return [:]
        }
        return (try? JSONDecoder().decode([String: CachedRegionAlerts].self, from: data)) ?? [:]
    }

    static func writeCacheMap(_ map: [String: CachedRegionAlerts], to userDefaults: UserDefaults) {
        if map.isEmpty {
            userDefaults.removeObject(forKey: UserDefaultKeys.cachedRegionAlerts)
            return
        }
        if let data = try? JSONEncoder().encode(map) {
            userDefaults.set(data, forKey: UserDefaultKeys.cachedRegionAlerts)
        }
    }
}
