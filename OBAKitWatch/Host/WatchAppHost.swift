//
//  WatchAppHost.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import Observation
import UserNotifications
import OBAKitCore
import WatchKit

/// The watch app's service graph. Built once by the `@main` struct and passed
/// down with `.environment(host)`; screens read `@Environment(WatchAppHost.self)`.
///
/// Deliberately not a `CoreApplication`: that initializer starts a regions
/// fetch, builds Obaco and survey services, opens and purges the GRDB stop
/// cache, and bumps the launch counter that survey gating reads. The watch
/// needs none of it. Never read `\.coreApplication` from watch code — its
/// default value builds one.
@MainActor
@Observable
public final class WatchAppHost: NSObject, LocationServiceDelegate {
    public let locationService: LocationService
    public let regionsService: RegionsService
    public let formatters: Formatters
    public let bookmarkStore: WatchBookmarkStore
    public let alightingMonitor: WatchAlightingMonitor
    public let savedArrivalsStore: SavedArrivalsStore
    /// The stops opened on this watch, for the Search tab.
    public let recentStops: WatchRecentStopsStore
    public let userDefaults: UserDefaults
    /// Monitors network path constraints for adaptive stop-arrivals polling on watchOS.
    public let networkPathPolicy: NetworkPathPolicy
    @ObservationIgnored nonisolated private let ownedNetworkPathPolicy: NetworkPathPolicy?

    /// Follows `regionsService.currentRegion`; nil until a region is known.
    public var apiService: RESTAPIService? { apiServiceProvider.apiService }

    /// Mirrors `regionsService.currentRegion` so views can react to region changes.
    public private(set) var currentRegion: Region?

    /// Mirrors `regionsService.allRegions` so the region picker updates as lists refresh.
    public private(set) var availableRegions: [Region]

    /// True while `refreshRegionsList(force:)` is actively fetching.
    public private(set) var isRefreshingRegionsList = false

    /// Whether the watch automatically selects a region from location fixes or companion sync.
    public private(set) var isAutomaticRegionSelection: Bool

    /// Mirrors `locationService.authorizationStatus` so views can react to a grant.
    public private(set) var authorizationStatus: CLAuthorizationStatus

    /// Mirrors the WatchConnectivity session activation and companion reachability state.
    public private(set) var sessionConnectionState: WatchSessionConnectionState

    /// Whether the companion iPhone app is currently reachable via WatchConnectivity.
    public var isCompanionReachable: Bool { sessionConnectionState.isReachable }

    /// Cached bookmarks received from the companion iPhone app.
    public var bookmarks: [WatchBookmark] { bookmarkStore.bookmarks }

    /// Cached bookmark groups received from the companion iPhone app.
    public var bookmarkGroups: [WatchBookmarkGroup] { bookmarkStore.groups }

    /// Cached active service alerts synced from the companion iPhone app for the active watch region.
    public var alerts: [WatchServiceAlert] {
        bookmarkStore.alerts(forRegionIdentifier: currentRegion?.regionIdentifier)
    }

    /// Returns active synced service alerts matching the given bookmark.
    public func alerts(for bookmark: WatchBookmark) -> [WatchServiceAlert] {
        bookmarkStore.alerts(for: bookmark, currentRegionIdentifier: currentRegion?.regionIdentifier)
    }

    /// Returns active synced service alerts matching the given stop or its arrivals.
    public func alerts(for stop: Stop, arrivals: [ArrivalDeparture] = []) -> [WatchServiceAlert] {
        bookmarkStore.alerts(for: stop, arrivals: arrivals, currentRegionIdentifier: currentRegion?.regionIdentifier)
    }

    /// Resolved deep-link stop awaiting presentation by `WatchRootView`.
    public private(set) var pendingStopRoute: WatchStopRouteTarget?

    /// Bookmark matched by the most recent incoming deep link, if any.
    public private(set) var selectedBookmarkID: UUID?

    /// Monotonically increments each time a bookmark-matched deep link is consumed so
    /// repeat links to the same bookmark still trigger a scroll into view.
    public private(set) var selectedBookmarkScrollRevision: UInt64 = 0

    // `RegionsService` holds its delegates weakly; the host retains both.
    @ObservationIgnored private let apiServiceProvider: StandaloneAPIServiceProvider
    @ObservationIgnored private let regionCoordinator: WatchRegionCoordinator
    @ObservationIgnored private let resolvedRegionPersister: ResolvedRegionPersister
    @ObservationIgnored private let sessionBridge: WatchSessionBridge
    @ObservationIgnored private let notificationDelegate = WatchAlightingNotificationDelegate()
    @ObservationIgnored private let backgroundRefreshCoordinator: WatchBackgroundRefreshCoordinator
    @ObservationIgnored private let urlSchemeRouter: URLSchemeRouter
    @ObservationIgnored private let deepLinkResolver = WatchDeepLinkResolver()
    @ObservationIgnored private let apiKey: String
    @ObservationIgnored private let appVersion: String
    @ObservationIgnored private let uuid: String
    @ObservationIgnored private let dataLoader: URLDataLoader
    @ObservationIgnored private let reloadComplicationTimelines: @MainActor () -> Void
    @ObservationIgnored private var syncObserverTask: Task<Void, Never>?
    @ObservationIgnored private var sessionObserverTask: Task<Void, Never>?
    @ObservationIgnored private var deepLinkTask: Task<Void, Never>?

    public init(
        userDefaults: UserDefaults,
        locationService: LocationService,
        bundledRegionsFilePath: String,
        regionsServerBaseURL: URL?,
        regionsAPIPath: String?,
        apiKey: String,
        appVersion: String,
        appGroupIdentifier: String? = nil,
        extensionURLScheme: String? = nil,
        dataLoader: URLDataLoader = URLSession.shared,
        sessionBridge: WatchSessionBridge = .shared,
        networkPathPolicy: NetworkPathPolicy? = nil,
        reloadComplicationTimelines: @escaping @MainActor () -> Void = {}
    ) {
        self.locationService = locationService
        self.userDefaults = userDefaults
        self.reloadComplicationTimelines = reloadComplicationTimelines
        if let injected = networkPathPolicy {
            self.networkPathPolicy = injected
            self.ownedNetworkPathPolicy = nil
        } else {
            let owned = NetworkPathPolicy.live()
            owned.startMonitoring()
            self.networkPathPolicy = owned
            self.ownedNetworkPathPolicy = owned
        }
        self.formatters = Formatters(locale: .current, calendar: .current, themeColors: .shared)

        // The watch has its own client identity, shared with its widget through
        // the app-group suite. The phone's UUID is never synced.
        let uuid = UserUUID.value(in: userDefaults)
        self.apiKey = apiKey
        self.appVersion = appVersion
        self.uuid = uuid
        self.dataLoader = dataLoader

        let regionsAPIService = regionsServerBaseURL.map {
            RegionsAPIService.standalone(baseURL: $0, apiKey: apiKey, appVersion: appVersion, uuid: uuid, dataLoader: dataLoader)
        }
        let regionsService = RegionsService(
            apiService: regionsAPIService,
            locationService: locationService,
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsFilePath,
            apiPath: regionsAPIPath,
            customRegionProbeConfiguration: RegionsService.CustomRegionProbeConfiguration(
                apiKey: apiKey,
                appVersion: appVersion,
                dataLoader: dataLoader
            )
        )
        self.regionsService = regionsService

        let provider = StandaloneAPIServiceProvider(
            regionsService: regionsService,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: uuid,
            dataLoader: dataLoader,
            // `WatchRegionCoordinator` is the single owner of provider state.
            observesRegionChanges: false
        )
        self.apiServiceProvider = provider

        // The step 6 watch widget reads the resolved region from the suite.
        self.resolvedRegionPersister = ResolvedRegionPersister(
            regionsService: regionsService,
            store: ResolvedRegionStore(userDefaults: userDefaults)
        )

        let bookmarkStore = WatchBookmarkStore(userDefaults: userDefaults)
        self.bookmarkStore = bookmarkStore
        self.alightingMonitor = WatchAlightingMonitor(
            locationService: locationService,
            notificationCopy: .watchLocalized
        )
        self.recentStops = WatchRecentStopsStore(userDefaults: userDefaults)
        self.sessionBridge = sessionBridge
        self.urlSchemeRouter = URLSchemeRouter(scheme: extensionURLScheme ?? "")

        let coordinator = WatchRegionCoordinator(
            regionsService: regionsService,
            apiServiceProvider: provider,
            bookmarkStore: bookmarkStore,
            userDefaults: userDefaults
        )
        self.regionCoordinator = coordinator

        self.currentRegion = coordinator.currentRegion
        self.availableRegions = regionsService.allRegions
        self.isAutomaticRegionSelection = regionsService.automaticallySelectRegion
        self.authorizationStatus = locationService.authorizationStatus
        self.sessionConnectionState = sessionBridge.connectionState

        let savedArrivalsStore = SavedArrivalsStore.appGroup(identifier: appGroupIdentifier) ?? .appDefault
        self.savedArrivalsStore = savedArrivalsStore
        self.backgroundRefreshCoordinator = Self.makeBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            savedArrivals: savedArrivalsStore
        )

        super.init()

        coordinator.onCurrentRegionChanged = { [weak self] region in
            guard let self else { return }
            let changed = self.currentRegion?.regionIdentifier != region?.regionIdentifier
            self.currentRegion = region
            if changed {
                self.reloadComplicationTimelines()
            }
        }
        coordinator.onRegionsListChanged = { [weak self] regions in
            self?.availableRegions = regions
        }
        coordinator.onAutomaticSelectionChanged = { [weak self] value in
            self?.isAutomaticRegionSelection = value
        }
        locationService.addDelegate(self)

        startWatchSessionSync()
    }

    private static func makeBackgroundRefreshCoordinator(
        userDefaults: UserDefaults,
        savedArrivals: SavedArrivalsStore
    ) -> WatchBackgroundRefreshCoordinator {
        WatchBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            savedArrivals: savedArrivals,
            scheduleRefresh: { preferredDate, taskIdentifier in
                Task { @MainActor in
                    // WatchKit routes `.backgroundTask(.appRefresh(id))` only when `userInfo`
                    // carries the exact identifier string registered on the `App` scene.
                    WKApplication.shared().scheduleBackgroundRefresh(
                        withPreferredDate: preferredDate,
                        userInfo: taskIdentifier as NSString
                    ) { error in
                        if let error {
                            Logger.warn("WatchAppHost: Failed to schedule background refresh: \(error.localizedDescription)")
                        }
                    }
                }
            }
        )
    }

    deinit {
        syncObserverTask?.cancel()
        sessionObserverTask?.cancel()
        deepLinkTask?.cancel()
        ownedNetworkPathPolicy?.stopMonitoring()
    }

    /// Applies the latest payload synced from the phone, then follows later ones
    /// and recovers state as the WatchConnectivity session activates or reconnects.
    private func startWatchSessionSync() {
        sessionBridge.activate()

        if let latest = sessionBridge.latestReceivedPayload {
            applySyncedPayload(latest)
        }

        if regionCoordinator.currentRegion == nil, let region = bookmarkStore.syncedRegion {
            regionCoordinator.applySyncedRegionIfNeeded(region)
        }

        self.syncObserverTask = Task { @MainActor [weak self, sessionBridge] in
            for await payload in sessionBridge.payloads {
                guard let self else { break }
                self.applySyncedPayload(payload)
            }
        }

        self.sessionObserverTask = Task { @MainActor [weak self, sessionBridge] in
            for await state in sessionBridge.connectionStates {
                guard let self else { break }
                self.sessionConnectionState = state
                if state.isActivated, let latest = sessionBridge.latestReceivedPayload {
                    self.applySyncedPayload(latest)
                }
            }
        }
    }

    /// Requests a payload refresh from the companion iPhone app when reachable.
    public func requestCompanionPayloadRefresh() {
        sessionBridge.requestCompanionPayloadRefresh(reason: .manual)
    }

    private func applySyncedPayload(_ payload: WatchSyncPayload) {
        let previousRegionID = currentRegion?.regionIdentifier
        let didUpdateBookmarks = regionCoordinator.applySyncedPayload(payload)
        if didUpdateBookmarks && currentRegion?.regionIdentifier == previousRegionID {
            reloadComplicationTimelines()
        }
    }

    /// Builds the host from `Bundle.main`'s `OBAKitConfig`, the way an app's
    /// `watch.yml` configures it.
    public static func fromMainBundle(
        reloadComplicationTimelines: @escaping @MainActor () -> Void = {}
    ) -> WatchAppHost {
        let bundle = Bundle.main
        guard
            let appGroup = bundle.appGroup,
            let userDefaults = UserDefaults(suiteName: appGroup),
            let bundledRegionsFilePath = bundle.bundledRegionsFilePath,
            let apiKey = bundle.restServerAPIKey
        else {
            fatalError("The watch app's Info.plist needs an OBAKitConfig dictionary with AppGroup, BundledRegionsFileName, and RESTServerAPIKey; see Apps/<App>/watch.yml.")
        }

        let locationService = LocationService(
            userDefaults: userDefaults,
            locationManager: CLLocationManager(),
            startsUpdatesOnAuthorization: false
        )

        let host = WatchAppHost(
            userDefaults: userDefaults,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsFilePath,
            regionsServerBaseURL: bundle.regionsServerBaseAddress,
            regionsAPIPath: bundle.regionsServerAPIPath,
            apiKey: apiKey,
            appVersion: bundle.appVersion,
            appGroupIdentifier: appGroup,
            extensionURLScheme: bundle.extensionURLScheme,
            reloadComplicationTimelines: reloadComplicationTimelines
        )
        UNUserNotificationCenter.current().delegate = host.notificationDelegate
        return host
    }

    /// Schedules the next watchOS `.appRefresh` background task via `WKApplication`.
    public func scheduleBackgroundRefresh(preferredDate: Date? = nil) {
        backgroundRefreshCoordinator.scheduleNextRefresh(preferredDate: preferredDate)
    }

    /// Handles a `.backgroundTask(.appRefresh)` wakeup by pre-fetching top favorite
    /// departures into the App Group store within the 7.5-second bounded budget.
    @discardableResult
    public func handleBackgroundRefresh() async -> WatchBackgroundRefreshCoordinator.RefreshOutcome {
        await backgroundRefreshCoordinator.performRefresh(
            bookmarks: bookmarkStore.bookmarks,
            region: currentRegion,
            apiService: apiService
        )
    }

    /// Handles an incoming custom-scheme URL (`<scheme>://stop?stop_id=...&region_id=...`)
    /// or universal link (`/regions/<id>/stops/<stopID>`).
    @discardableResult
    public func handleIncomingURL(_ url: URL) -> Bool {
        guard deepLinkResolver.enqueue(url: url, router: urlSchemeRouter) else {
            return false
        }
        resolvePendingDeepLinkIfReady()
        return true
    }

    /// Resolves any queued cold-launch deep link once a region or matching bookmark is available.
    public func resolvePendingDeepLinkIfReady() {
        guard deepLinkResolver.pendingStopData != nil else { return }
        deepLinkTask?.cancel()
        deepLinkTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let target = await self.deepLinkResolver.resolvePending(
                regionsService: self.regionsService,
                bookmarkStore: self.bookmarkStore,
                currentRegion: self.currentRegion,
                activateRegion: { [weak self] region in
                    self?.regionCoordinator.applyDeepLinkRegion(region)
                },
                apiServiceForRegion: { [weak self] region in
                    guard let self else { return nil }
                    if self.currentRegion?.regionIdentifier == region.regionIdentifier,
                       let active = self.apiService {
                        return active
                    }
                    return RESTAPIService.standalone(
                        region: region,
                        apiKey: self.apiKey,
                        appVersion: self.appVersion,
                        uuid: self.uuid,
                        dataLoader: self.dataLoader
                    )
                }
            )
            guard let target, !Task.isCancelled else { return }
            self.pendingStopRoute = target
        }
    }

    /// Returns and clears the pending deep-link stop route after navigation consumes it.
    public func consumePendingStopRoute() -> WatchStopRouteTarget? {
        defer { pendingStopRoute = nil }
        if let target = pendingStopRoute {
            selectedBookmarkID = target.matchedBookmarkID
            if target.matchedBookmarkID != nil {
                selectedBookmarkScrollRevision &+= 1
            }
        }
        return pendingStopRoute
    }

    /// Selects a region manually for standalone watch operation and persists it
    /// in the watch app-group container.
    public func selectRegion(_ region: Region) {
        regionCoordinator.selectRegionManually(region)
        isAutomaticRegionSelection = regionsService.automaticallySelectRegion
        availableRegions = regionsService.allRegions
    }

    /// Re-enables location-based and companion-synced automatic region selection.
    public func enableAutomaticRegionSelection() {
        regionCoordinator.enableAutomaticRegionSelection()
        isAutomaticRegionSelection = regionsService.automaticallySelectRegion
        availableRegions = regionsService.allRegions
    }

    /// Once per launch unless `force` is true. `RegionsService` gates non-forced refreshes to once a day.
    public func refreshRegionsList(force: Bool = false) {
        guard !isRefreshingRegionsList else { return }
        isRefreshingRegionsList = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isRefreshingRegionsList = false
                self.availableRegions = self.regionsService.allRegions
            }
            await self.regionsService.updateRegionsList(forceUpdate: force)
        }
    }

    /// Creates and returns an `AsyncStream<CLLocation>` from the host's location service.
    public func locationStream(
        bufferingPolicy: AsyncStream<CLLocation>.Continuation.BufferingPolicy = .bufferingNewest(1)
    ) -> AsyncStream<CLLocation> {
        locationService.locationStream(bufferingPolicy: bufferingPolicy)
    }

    // MARK: - LocationServiceDelegate

    public func locationService(_ service: LocationService, authorizationStatusChanged status: CLAuthorizationStatus) {
        authorizationStatus = status
    }
}

private extension WatchAlightingNotificationCopy {
    static var watchLocalized: WatchAlightingNotificationCopy {
        let approachingBodyFormat = OBALoc(
            "alighting.notification.approaching.body_fmt",
            value: "Almost at %@. Get ready to get off.",
            comment: "Local notification body when nearing the alighting stop. %@ is the stop name."
        )
        let arrivedBodyFormat = OBALoc(
            "alighting.notification.arrived.body_fmt",
            value: "You have arrived at %@.",
            comment: "Local notification body when arriving at the alighting stop. %@ is the stop name."
        )
        return WatchAlightingNotificationCopy(
            approachingTitle: OBALoc(
                "alighting.notification.approaching.title",
                value: "Approaching Your Stop",
                comment: "Local notification title when nearing the alighting stop on Apple Watch"
            ),
            approachingBody: { stopName in
                String(format: approachingBodyFormat, stopName)
            },
            arrivedTitle: OBALoc(
                "alighting.notification.arrived.title",
                value: "Get Off Now",
                comment: "Local notification title when arriving at the alighting stop on Apple Watch"
            ),
            arrivedBody: { stopName in
                String(format: arrivedBodyFormat, stopName)
            }
        )
    }
}
