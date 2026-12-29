//
//  CoreApplication.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation

/// Responsible for creating the base application 'stack': API service, regions, and everything else that makes the app run.
///
/// - Note: See `OBAKit.Application` for a richer version of this class suitable for use in an iOS app.
@objc(OBACoreApplication)
@MainActor
open class CoreApplication: NSObject,
    AgencyAlertsDelegate,
    DataMigrationDelegate,
    LocationServiceDelegate,
    ObacoServiceDelegate,
    RegionsServiceDelegate {

    /// App configuration parameters: API keys, region server, user UUID, and other
    /// configuration values.
    private let config: CoreAppConfig

    /// The configured app version string.
    public var appVersion: String { config.appVersion }

    /// Shared user defaults
    @objc public let userDefaults: UserDefaults

    /// The underlying implementation of our data stores.
    private let userDefaultsStore: UserDefaultsStore

    /// The data store for information like bookmarks, groups, and recent stops.
    @objc public var userDataStore: UserDataStore {
        return userDefaultsStore
    }

    /// Swift-only preference backed by the same store as the Objective-C user data API.
    public var tripDelayThresholds: TripDelayThresholds {
        get { userDefaultsStore.tripDelayThresholds }
        set { userDefaultsStore.tripDelayThresholds = newValue }
    }

    /// The data store for `StopPreference` data.
    public var stopPreferencesDataStore: StopPreferencesStore {
        return userDefaultsStore
    }

    /// The default arrival/departure filter configured by the white-label app.
    public var defaultArrivalDepartureFilter: ArrivalDepartureFilter {
        return config.defaultArrivalDepartureFilter
    }

    /// The arrival/departure filter currently in effect: the rider's saved
    /// choice when one exists, or `defaultArrivalDepartureFilter` when nothing
    /// valid is saved. The single resolution point for every consumer — the
    /// stop pages and Settings must not re-derive this from `UserDefaults`.
    public var effectiveArrivalDepartureFilter: ArrivalDepartureFilter {
        ArrivalDepartureFilter.effective(in: userDefaults, brandDefault: defaultArrivalDepartureFilter)
    }

    /// Persists the rider's arrival/departure filter choice, the write half of
    /// `effectiveArrivalDepartureFilter`.
    public func setArrivalDepartureFilter(_ filter: ArrivalDepartureFilter) {
        userDefaults.set(filter.rawValue, forKey: CoreAppConfig.arrivalDepartureFilterUserDefaultsKey)
    }

    @objc public let notificationCenter: NotificationCenter

    /// Provides access to the user's location and heading.
    @objc public let locationService: LocationService

    /// Responsible for managing `Region`s and determining the correct `Region` for the user.
    @objc public lazy var regionsService = RegionsService(
        apiService: regionsAPIService,
        locationService: locationService,
        userDefaults: userDefaults,
        bundledRegionsFilePath: self.config.bundledRegionsFilePath,
        apiPath: self.config.regionsAPIPath,
        fileStorage: self.config.regionsFileStorage,
        fixedRegionName: self.config.fixedRegionName,
        fixedRegionOBABaseURL: self.config.fixedRegionOBABaseURL,
        customRegionProbeConfiguration: RegionsService.CustomRegionProbeConfiguration(
            apiKey: self.config.apiKey,
            appVersion: self.config.appVersion,
            dataLoader: self.config.dataLoader
        )
    )

    /// Helper property that returns `regionsService.currentRegion`.
    @objc public var currentRegion: Region? {
        return regionsService.currentRegion
    }

    /// The display name of the current region, suitable for use in user-facing error messages.
    ///
    /// Returns `nil` when no region is selected.
    public var currentRegionName: String? {
        return currentRegion?.name
    }

    /// Provides access to the OneBusAway REST API
    ///
    /// - Note: See [develop.onebusaway.org](http://developer.onebusaway.org/modules/onebusaway-application-modules/current/api/where/index.html)
    ///         for more information on the REST API.
    public private(set) var apiService: RESTAPIService? {
        didSet {
            alertsStore.apiService = apiService
        }
    }

    /// Commonly used formatters configured with the user's current, auto-updating locale and calendar, and the app's theme colors.
    @objc public lazy var formatters = Formatters(locale: Locale.autoupdatingCurrent, calendar: Calendar.autoupdatingCurrent, themeColors: ThemeColors.shared)

    @objc public let locale = Locale.autoupdatingCurrent

    /// Task running `regionsService.updateRegionsList()` from `init`.
    nonisolated(unsafe) private var regionsUpdateTask: Task<Void, Never>?

    /// Tracks overdue launch-fallback stop-cache pruning so `deinit` can cancel pending work.
    nonisolated(unsafe) private(set) var stopCacheFallbackPruneTask: Task<Void, Never>?

    /// Monitors network path constraints for adaptive polling and stop-sync deferral.
    public let networkPathPolicy: NetworkPathPolicy

    /// Non-nil when this instance created `networkPathPolicy` and owns its monitor lifecycle.
    nonisolated(unsafe) private let ownedNetworkPathPolicy: NetworkPathPolicy?

    public init(config: CoreAppConfig) {
        self.config = config
        if let injected = config.networkPathPolicy {
            self.networkPathPolicy = injected
            self.ownedNetworkPathPolicy = nil
        } else {
            let owned = NetworkPathPolicy.live()
            self.networkPathPolicy = owned
            self.ownedNetworkPathPolicy = owned
        }

        userDefaults = config.userDefaults
        userDefaultsStore = UserDefaultsStore(userDefaults: userDefaults)

        locationService = config.locationService
        notificationCenter = NotificationCenter.default

        super.init()

        locationService.addDelegate(self)
        regionsService.addDelegate(self)
        alertsStore.addDelegate(self)

        regionsUpdateTask = Task { [weak self] in
            await self?.regionsService.updateRegionsList()
        }
        refreshServices()

        /// Updates the app launch count
        userDataStore.incrementAppLaunchCount()
    }

    deinit {
        regionsUpdateTask?.cancel()
        stopCacheFallbackPruneTask?.cancel()
        ownedNetworkPathPolicy?.stopMonitoring()
    }

    /// This function reloads the REST API, Obaco Services, and Survey Services.
    ///
    /// Stop-cache pruning and incremental vacuuming normally run out-of-band via
    /// ``BackgroundMaintenanceHandler``, with a launch-time fallback when overdue
    /// (> ``StopCacheMaintenancePolicy/launchFallbackInterval``).
    public func refreshServices() {
        refreshRESTAPIService()
        refreshObacoService()
        refreshSurveysService()
        purgeStaleStopCacheIfOverdue()
        apiServicesRefreshed()
    }

    /// Runs stop-cache pruning off the main actor only when background maintenance has
    /// not completed within ``StopCacheMaintenancePolicy/launchFallbackInterval``.
    private func purgeStaleStopCacheIfOverdue(now: Date = Date()) {
        guard StopCacheMaintenancePolicy.shouldRunLaunchFallback(in: userDefaults, now: now),
              let repository = stopCacheRepository else {
            return
        }

        let currentRegionID = currentRegion?.regionIdentifier
        let knownRegionIDs = regionsService.trustedKnownRegionIDs
        nonisolated(unsafe) let defaults = userDefaults

        stopCacheFallbackPruneTask?.cancel()
        stopCacheFallbackPruneTask = Task.detached(priority: .utility) { [weak repository] in
            guard !Task.isCancelled, let repository else { return }
            _ = repository.pruneExpiredStops(
                activeRegionID: currentRegionID,
                knownRegionIDs: knownRegionIDs,
                shouldContinue: { !Task.isCancelled }
            )
            if !Task.isCancelled {
                StopCacheMaintenancePolicy.recordSuccessfulRun(at: Date(), in: defaults)
            }
        }
    }

    /// Called after the REST API and Obaco Services have been reloaded.
    /// The default implementation is a no-op.
    open func apiServicesRefreshed() {
        // nop
    }

    // MARK: - Agency Alerts

    public var shouldDisplayRegionalTestAlerts: Bool {
        return AgencyAlertsStore.shouldDisplayTestAlerts(userDefaults: userDefaults)
    }

    public lazy var alertsStore = AgencyAlertsStore(userDefaults: userDefaults, regionsService: regionsService)

    /// Where bookmarked stops' departures and timetables are saved for
    /// offline use; `nil` when this app doesn't save them.
    public var savedArrivals: SavedArrivalsStore? { config.savedArrivals }

    /// Returns up to `limit` unique stop IDs in the active region (favorited bookmarks
    /// first, then recent stops) for background arrivals prefetching.
    func backgroundArrivalPrefetchStopIDs(limit: Int = 5) -> [StopID] {
        guard limit > 0, let region = currentRegion else { return [] }
        var seen = Set<StopID>()
        var stopIDs: [StopID] = []
        stopIDs.reserveCapacity(limit)

        let favorites = userDataStore.bookmarks
            .filter { $0.regionIdentifier == region.regionIdentifier && $0.isFavorite }
            .sorted { lhs, rhs in
                lhs.isPinned && !rhs.isPinned
            }
        for bookmark in favorites where seen.insert(bookmark.stopID).inserted {
            stopIDs.append(bookmark.stopID)
            if stopIDs.count == limit { return stopIDs }
        }

        for stop in userDataStore.recentStops(in: region) where seen.insert(stop.id).inserted {
            stopIDs.append(stop.id)
            if stopIDs.count == limit { return stopIDs }
        }

        return stopIDs
    }

    // MARK: - Stop Cache

    /// The SQLite database for caching transit stops.
    /// Initialized lazily; if database creation fails, the app falls back to direct API calls.
    public private(set) lazy var stopCacheDatabase: StopCacheDatabase? = {
        if let database = config.stopCacheDatabase { return database }
        do {
            return try StopCacheDatabase()
        } catch {
            Logger.error("Failed to initialize stop cache database: \(error)")
            return nil
        }
    }()

    /// Repository for reading/writing cached stops.
    public private(set) lazy var stopCacheRepository: StopCacheRepository? = {
        guard let database = stopCacheDatabase else { return nil }
        return StopCacheRepository(database: database)
    }()

    // MARK: - Region Stop Sync

    /// Keeps a copy of every stop in the current region in the stop cache (#1555).
    /// Nil until `startRegionStopSync()`, which only a launched app calls, so the
    /// unit-test host's many `Application`s never fetch a region.
    private(set) var regionStopSyncScheduler: RegionStopSyncScheduler?

    /// Starts syncing the current region's stops, beginning with one sync now.
    public func startRegionStopSync() {
        // Without a repository, `stopCacheDatabase` has already logged why.
        guard regionStopSyncScheduler == nil, let repository = stopCacheRepository else { return }
        ownedNetworkPathPolicy?.startMonitoring()
        regionStopSyncScheduler = RegionStopSyncScheduler(
            service: RegionStopSyncService(
                repository: repository,
                appVersion: config.appVersion,
                networkPathPolicy: networkPathPolicy
            ),
            onStopsWritten: { [weak self] regionID in
                await self?.regionStopSyncWroteStops(regionID: regionID)
            }
        )
        scheduleRegionStopSync()
    }

    /// Called after a sync of `regionID` wrote stops to the cache. Does nothing
    /// here; `Application` indexes the synced stops in Spotlight.
    open func regionStopSyncWroteStops(regionID: Int) {}

    /// Asks for a sync of the current region after a short pause. Does nothing
    /// before `startRegionStopSync()`, or before a region is chosen, when
    /// `regionsService(_:updatedRegion:)` asks instead.
    public func scheduleRegionStopSync() {
        guard let scheduler = regionStopSyncScheduler,
              let regionID = currentRegion?.regionIdentifier,
              let apiService else { return }
        scheduler.schedule(regionID: regionID, using: apiService)
    }

    // MARK: - LocationServiceDelegate

    public func locationService(_ service: LocationService, authorizationStatusChanged status: CLAuthorizationStatus) {
        // nop?
    }

    // MARK: - REST API

    /// Recreates the `restAPIService` from the current region. This is
    /// called when the app launches and when the current region changes.
    private func refreshRESTAPIService() {
        guard let region = regionsService.currentRegion else {
            return
        }

        self.apiService = RESTAPIService(
            APIServiceConfiguration(baseURL: region.OBABaseURL, apiKey: config.apiKey, uuid: userUUID, appVersion: config.appVersion, regionIdentifier: region.regionIdentifier, surveyBaseURL: region.sidecarBaseURL),
            dataLoader: config.dataLoader,
            onDemandSupport: config.onDemandSupport,
            retryPolicy: config.retryPolicy
        )
        refreshFormattersTimeZone()
    }

    /// Applies or clears region-zone clock display from the Settings toggle.
    /// Default is off (#1102 / #332): device zone, no badge.
    public func setShowRegionTimeZone(_ enabled: Bool) {
        userDefaultsStore.showRegionTimeZone = enabled
        refreshFormattersTimeZone()
    }

    /// Points `formatters` at the region's dominant agency zone when the rider
    /// has opted in; otherwise keeps (or resets to) the device zone.
    ///
    /// Opt-in always resets to the device zone first. A failed / empty
    /// agencies-with-coverage lookup must not leave the *previous* region's
    /// zone stuck (and mis-badged) for the rest of the session.
    private func refreshFormattersTimeZone() {
        regionTimeZoneTask?.cancel()
        regionTimeZoneTask = nil
        formatters.timeZone = .autoupdatingCurrent

        guard userDefaultsStore.showRegionTimeZone, let apiService else { return }

        regionTimeZoneTask = Task { [weak self] in
            do {
                let agencies = try await apiService.getAgenciesWithCoverage().list
                guard let self, !Task.isCancelled else { return }
                let identifiers = agencies.compactMap { $0.agency?.timeZone }
                if let timeZone = TimeZone.preferredScheduleTimeZone(identifiers: identifiers) {
                    self.formatters.timeZone = timeZone
                }
            } catch {
                guard !Task.isCancelled else { return }
                Logger.info("Unable to resolve region time zone from agencies-with-coverage: \(error)")
            }
        }
    }

    /// The lookup for the latest schedule clock setting and API service.
    private(set) var regionTimeZoneTask: Task<Void, Never>?

    // MARK: - Obaco

    public private(set) var obacoService: ObacoAPIService? {
        didSet {
            notificationCenter.post(name: obacoServiceUpdatedNotification, object: obacoService)
            alertsStore.obacoService = obacoService
        }
    }

    private var obacoNetworkQueue = OperationQueue()

    public let obacoServiceUpdatedNotification = NSNotification.Name("ObacoServiceUpdatedNotification")

    // ActivityKit is iOS/iPadOS only, and `import ActivityKit` fails watchOS
    // dependency scanning outright, so `LiveActivityRegistry` and
    // `LiveActivityTracker` are not compiled for the watch. These are stored
    // lazy properties and cannot move to an extension — hence the one
    // conditional this file carries.
    #if canImport(ActivityKit)
    // MARK: - Live Activities

    /// Owns the Live Activity push subscriptions registered with OBACloud: registration,
    /// unregistration, and the launch-time reconciliation sweep that cleans up activities the
    /// user dismissed while the app wasn't running.
    ///
    /// `obacoService` is resolved lazily on each call because it's recreated when the region
    /// changes, and is nil until a region is available and in regions without a sidecar.
    public private(set) lazy var liveActivityRegistry = LiveActivityRegistry(
        userDefaults: userDefaults,
        obacoServiceProvider: { [weak self] in self?.obacoService }
    )

    /// Owns the ActivityKit observers that feed `liveActivityRegistry`. App-scoped rather than
    /// per-screen on purpose: a Live Activity outlives the view controller that started it, and
    /// so must the observer that unregisters it. See `LiveActivityTracker`.
    public private(set) lazy var liveActivityTracker = LiveActivityTracker(registry: liveActivityRegistry)

    /// Applies Live Activity content refreshes, one activity at a time. App-scoped
    /// like `liveActivityTracker`, so every refresh of an activity queues on the
    /// same mailbox. See `LiveActivityUpdateCoalescer`.
    public private(set) lazy var liveActivityUpdateCoalescer = LiveActivityUpdateCoalescer()
    #endif

    /// Reloads the Obaco Service stack, including the network queue, api service manager, and model service manager.
    /// This must be called when the region changes.
    private func refreshObacoService() {
        obacoService = regionsService.currentRegion.flatMap(makeObacoService(for:))
    }

    /// A new Obaco service for the region with `regionID`, bundled or custom, or nil
    /// when the app doesn't know that region or it has no sidecar. For work that
    /// belongs to another region than the current one, like deleting an alarm set
    /// there.
    public func obacoService(forRegionID regionID: Int) -> ObacoAPIService? {
        regionsService.find(id: regionID).flatMap(makeObacoService(for:))
    }

    private func makeObacoService(for region: Region) -> ObacoAPIService? {
        guard let baseURL = region.sidecarBaseURL else { return nil }

        let configuration = APIServiceConfiguration(baseURL: baseURL, apiKey: config.apiKey, uuid: userUUID, appVersion: config.appVersion, regionIdentifier: region.regionIdentifier)
        return ObacoAPIService(regionID: region.regionIdentifier, delegate: self, configuration: configuration, dataLoader: config.dataLoader)
    }

    // MARK: - UUID

    /// A unique (but not personally-identifying) identifier for the current user that is used
    /// to correlate crash logs and other events to a single person.
    @objc public var userUUID: String {
        UserUUID.value(in: userDefaults)
    }

    // MARK: - Regions Service

    private lazy var regionsAPIService: RegionsAPIService? = {
        guard let regionsBaseURL = config.regionsBaseURL else {
            return nil
        }

        let configuration = APIServiceConfiguration(
            baseURL: regionsBaseURL,
            apiKey: config.apiKey,
            uuid: userUUID,
            appVersion: config.appVersion,
            regionIdentifier: nil
        )

        return RegionsAPIService(configuration, dataLoader: config.dataLoader)
    }()

    open func regionsService(_ service: RegionsService, willUpdateToRegion region: Region) {
        refreshServices()
    }

    open func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        // `willUpdateToRegion` has already rebuilt `apiService` for this region.
        scheduleRegionStopSync()
    }

    // MARK: - Migration

    public func migrate(userID: String) {
        userDefaults.set(userID, forKey: UserUUID.defaultsKey)
    }

    public func migrate(region: MigrationRegion) {
        if let newRegion = regionsService.find(id: region.identifier) {
            regionsService.currentRegion = newRegion
        }
    }

    public func migrate(recentStop: Stop) {
        guard let currentRegion = currentRegion else { return }
        userDataStore.addRecentStop(recentStop, region: currentRegion)
    }

    public func migrate(bookmark: Bookmark, group: BookmarkGroup?) {
        userDataStore.add(bookmark, to: group)
    }

    // MARK: - Error Handling

    /// Displays an error to the user. Subclasses should override to provide UI.
    @MainActor
    open func displayError(_ error: Error) async {
        Logger.error("Error: \(error.localizedDescription)")
    }

    // MARK: - Surveys

    public private(set) lazy var surveyService = SurveyService(apiService: apiService, userDataStore: userDefaultsStore, application: self)

    /// Recreates the survey service when the API service changes (region refresh/change).
    ///
    /// `CoreApplication` is `@MainActor`, so assign synchronously — *not* inside
    /// a deferred `Task`. A `Task { @MainActor in … }` here would run on a later
    /// main-actor turn: callers reading `surveyService` synchronously right
    /// after `refreshServices()`, inside `apiServicesRefreshed()`, or in
    /// `regionsService(_:willUpdateToRegion:)`, would capture the previous
    /// `SurveyService` (old `apiService`, cached `allSurveys`, cooldown state).
    /// `refreshServices()` calls this before `apiServicesRefreshed()`.
    private func refreshSurveysService() {
        self.surveyService = SurveyService(apiService: self.apiService, userDataStore: self.userDefaultsStore, application: self)
    }
}

// MARK: - SurveyURLApplicationContext

extension CoreApplication: SurveyURLApplicationContext {
    public var currentRegionIdentifier: Int? {
        regionsService.currentRegion?.regionIdentifier
    }

    public var currentCoordinate: CLLocationCoordinate2D? {
        locationService.currentLocation?.coordinate
    }
}
