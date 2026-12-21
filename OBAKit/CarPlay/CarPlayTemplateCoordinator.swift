//
//  CarPlayTemplateCoordinator.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if canImport(CarPlay)
import CarPlay
import CoreLocation
import Foundation
import OBAKitCore
import UIKit

/// Abstraction over `CPInterfaceController` so template navigation can be tested deterministically.
protocol CarPlayInterfaceControlling: AnyObject {
    var delegate: (any CPInterfaceControllerDelegate)? { get set }
    var templates: [CPTemplate] { get }
    var topTemplate: CPTemplate? { get }

    func setRootTemplate(_ rootTemplate: CPTemplate, animated: Bool)
    func pushTemplate(_ templateToPush: CPTemplate, animated: Bool)
    func popToRootTemplate(animated: Bool)
}

extension CPInterfaceController: CarPlayInterfaceControlling {
    func setRootTemplate(_ rootTemplate: CPTemplate, animated: Bool) {
        setRootTemplate(rootTemplate, animated: animated, completion: nil)
    }

    func pushTemplate(_ templateToPush: CPTemplate, animated: Bool) {
        pushTemplate(templateToPush, animated: animated, completion: nil)
    }

    func popToRootTemplate(animated: Bool) {
        popToRootTemplate(animated: animated, completion: nil)
    }
}

/// Coordinates the CarPlay template hierarchy for Favorites/Bookmarks, Nearby Stops,
/// and Live Stop Departures, including offline `SavedArrivalsStore` fallback, region
/// transitions, and periodic live departure updates.
public final class CarPlayTemplateCoordinator: NSObject {
    /// Default interval between periodic live departure updates while viewing a stop.
    public static let defaultRefreshInterval: TimeInterval = 30.0

    /// Minimum distance change (in meters) before location updates re-fetch nearby stops.
    private static let minimumLocationRefreshDistance: CLLocationDistance = 50.0

    private let application: Application
    private let interfaceController: any CarPlayInterfaceControlling
    private let dataService: CarPlayDataService
    private let listBuilder: CarPlayListBuilder
    private let refreshInterval: TimeInterval
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date

    /// Root tab bar template hosting Favorites and Nearby Stops.
    public let tabBarTemplate: CPTabBarTemplate

    /// List template for the Favorites/Bookmarks tab.
    public let favoritesTemplate: CPListTemplate

    /// List template for the Nearby Stops tab.
    public let nearbyStopsTemplate: CPListTemplate

    /// Currently pushed stop departures template, if a stop is open.
    public private(set) var activeStopTemplate: CPListTemplate?

    /// Stop currently displayed in `activeStopTemplate`.
    public private(set) var activeStop: Stop?

    private var isStarted = false
    private var isFavoritesTabSelected = true
    private var lastNearbyRefreshLocation: CLLocation?
    private var inFlightNearbyOrigin: CLLocation?
    private var latestObservedLocation: CLLocation?
    private var lastFavoritesRowStates: [UUID: CarPlayBookmarkRowState] = [:]

    nonisolated(unsafe) private var favoritesRefreshTask: Task<Void, Never>?
    nonisolated(unsafe) private var favoritesRefreshLoopTask: Task<Void, Never>?
    nonisolated(unsafe) private var nearbyStopsRefreshTask: Task<Void, Never>?
    nonisolated(unsafe) private var activeStopRefreshTask: Task<Void, Never>?
    nonisolated(unsafe) private var activeStopDrainTask: Task<Void, Never>?

    /// Creates a coordinator attached to a real CarPlay `CPInterfaceController`.
    public convenience init(application: Application, interfaceController: CPInterfaceController) {
        self.init(
            application: application,
            interfaceController: interfaceController as any CarPlayInterfaceControlling,
            refreshInterval: Self.defaultRefreshInterval
        )
    }

    init(
        application: Application,
        interfaceController: any CarPlayInterfaceControlling,
        refreshInterval: TimeInterval = CarPlayTemplateCoordinator.defaultRefreshInterval,
        timetableAllowance: Duration = .seconds(2),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.application = application
        self.interfaceController = interfaceController
        self.refreshInterval = refreshInterval
        self.sleep = sleep
        self.now = now
        self.dataService = CarPlayDataService(
            application: application,
            timetableAllowance: timetableAllowance,
            now: now
        )
        let formatter = CarPlayFormatter(formatters: application.formatters, now: now)
        self.listBuilder = CarPlayListBuilder(formatter: formatter)

        let favorites = CPListTemplate(title: CarPlayStrings.bookmarksTitle, sections: [])
        favorites.tabTitle = CarPlayStrings.bookmarksTitle
        favorites.tabImage = UIImage(systemName: Icons.bookmarksTabSymbolName)
        self.favoritesTemplate = favorites

        let nearby = CPListTemplate(title: CarPlayStrings.nearbyStopsTitle, sections: [])
        nearby.tabTitle = CarPlayStrings.nearbyStopsTitle
        nearby.tabImage = UIImage(systemName: "location.fill")
        self.nearbyStopsTemplate = nearby

        self.tabBarTemplate = CPTabBarTemplate(templates: [favorites, nearby])

        super.init()

        favorites.trailingNavigationBarButtons = [makeRefreshBarButton { [weak self] in
            self?.triggerFavoritesRefresh()
        }]
        nearby.trailingNavigationBarButtons = [makeRefreshBarButton { [weak self] in
            self?.scheduleNearbyStopsRefresh(cancellingInFlight: true)
        }]

        self.tabBarTemplate.delegate = self
    }

    deinit {
        favoritesRefreshTask?.cancel()
        favoritesRefreshLoopTask?.cancel()
        nearbyStopsRefreshTask?.cancel()
        activeStopRefreshTask?.cancel()
        activeStopDrainTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Lifecycle

    /// Installs the root template, attaches service observers, and loads initial content.
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        interfaceController.delegate = self
        application.regionsService.addDelegate(self)
        application.locationService.addDelegate(self)

        application.notificationCenter.addObserver(
            self,
            selector: #selector(bookmarksDidChange),
            name: .bookmarksDidChange,
            object: application.userDataStore
        )
        application.notificationCenter.addObserver(
            self,
            selector: #selector(formattersTimeZoneDidChange),
            name: .formattersTimeZoneDidChange,
            object: application.formatters
        )

        if application.locationService.isLocationUseAuthorized {
            application.locationService.startUpdates()
        }

        // Render cached bookmarks immediately before network calls settle.
        isFavoritesTabSelected = true
        applyFavoritesSnapshot(dataService.cachedBookmarksSnapshot(), isLoading: true)
        applyNearbyEmptyState(isLoading: true, hasLocation: application.locationService.currentLocation != nil, error: nil)

        interfaceController.setRootTemplate(tabBarTemplate, animated: false)

        startFavoritesRefreshLoop()
        scheduleNearbyStopsRefresh()
    }

    /// Cancels all in-flight tasks/timers and detaches observers when CarPlay disconnects.
    public func stop() {
        guard isStarted else { return }
        isStarted = false

        cancelActiveStopUpdates()
        favoritesRefreshTask?.cancel()
        favoritesRefreshTask = nil
        favoritesRefreshLoopTask?.cancel()
        favoritesRefreshLoopTask = nil
        nearbyStopsRefreshTask?.cancel()
        nearbyStopsRefreshTask = nil
        lastNearbyRefreshLocation = nil
        inFlightNearbyOrigin = nil
        latestObservedLocation = nil
        lastFavoritesRowStates = [:]

        application.regionsService.removeDelegate(self)
        application.locationService.removeDelegate(self)
        application.notificationCenter.removeObserver(self)
        interfaceController.delegate = nil
    }

    // MARK: - Explicit Async Refreshers

    /// Refreshes Favorites/Bookmarks and updates `favoritesTemplate`.
    public func refreshFavorites() async {
        let snapshot = await dataService.loadBookmarksSnapshot(previousRowStates: lastFavoritesRowStates)
        guard !Task.isCancelled else { return }
        if snapshot.regionID != nil {
            lastFavoritesRowStates = snapshot.rowStates
        }
        applyFavoritesSnapshot(snapshot, isLoading: false)
    }

    /// Refreshes Nearby Stops and updates `nearbyStopsTemplate`.
    public func refreshNearbyStops() async {
        _ = await performNearbyStopsRefresh()
    }

    @discardableResult
    private func performNearbyStopsRefresh() async -> CarPlayNearbyStopsSnapshot {
        let requestOrigin = latestObservedLocation ?? application.locationService.currentLocation
        inFlightNearbyOrigin = requestOrigin
        applyNearbyEmptyState(
            isLoading: true,
            hasLocation: requestOrigin != nil,
            error: nil
        )

        let snapshot = await dataService.loadNearbyStopsSnapshot(origin: requestOrigin)
        guard !Task.isCancelled else { return snapshot }
        if snapshot.error == nil {
            lastNearbyRefreshLocation = snapshot.origin
        }
        inFlightNearbyOrigin = nil
        applyNearbySnapshot(snapshot)
        return snapshot
    }

    /// Pushes a live departures `CPListTemplate` for `stop` and starts periodic updates.
    public func showStopDepartures(for stop: Stop) {
        cancelActiveStopUpdates()
        favoritesRefreshLoopTask?.cancel()
        favoritesRefreshLoopTask = nil

        let stopTemplate = CPListTemplate(title: Formatters.formattedTitle(stop: stop), sections: [])
        stopTemplate.trailingNavigationBarButtons = [makeRefreshBarButton { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refreshActiveStopDepartures()
            }
        }]

        activeStop = stop
        activeStopTemplate = stopTemplate
        applyStopEmptyState(to: stopTemplate, isLoading: true, error: nil)

        interfaceController.pushTemplate(stopTemplate, animated: true)
        startLiveDeparturesRefreshLoop(for: stop, template: stopTemplate)
    }

    /// Performs a single live departures refresh for `activeStop`, if one is currently shown.
    public func refreshActiveStopDepartures() async {
        guard let stop = activeStop, let template = activeStopTemplate else { return }
        let drainTask = await dataService.loadStopDepartures(for: stop) { [weak self] state in
            guard let self, self.activeStopTemplate === template else { return }
            self.applyStopDeparturesState(state, to: template)
        }
        guard !Task.isCancelled, activeStopTemplate === template else {
            drainTask?.cancel()
            return
        }
        activeStopDrainTask?.cancel()
        activeStopDrainTask = drainTask
    }

    // MARK: - Private Scheduling

    private func triggerFavoritesRefresh() {
        if isStarted, isFavoritesTabSelected, activeStopTemplate == nil {
            startFavoritesRefreshLoop()
        } else {
            scheduleFavoritesRefresh()
        }
    }

    private func scheduleFavoritesRefresh() {
        favoritesRefreshTask?.cancel()
        favoritesRefreshTask = Task { @MainActor [weak self] in
            await self?.refreshFavorites()
        }
    }

    private func startFavoritesRefreshLoop() {
        favoritesRefreshLoopTask?.cancel()
        favoritesRefreshTask?.cancel()
        favoritesRefreshTask = nil
        guard isStarted, isFavoritesTabSelected, activeStopTemplate == nil else {
            favoritesRefreshLoopTask = nil
            return
        }

        let interval = refreshInterval
        let sleepFn = sleep

        favoritesRefreshLoopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.isStarted, self.isFavoritesTabSelected, self.activeStopTemplate == nil else {
                    return
                }
                await self.refreshFavorites()
                guard !Task.isCancelled else { return }
                do {
                    try await sleepFn(.seconds(interval))
                } catch {
                    return
                }
            }
        }
    }

    private func scheduleNearbyStopsRefresh(cancellingInFlight: Bool = false) {
        if !cancellingInFlight, nearbyStopsRefreshTask != nil {
            return
        }
        nearbyStopsRefreshTask?.cancel()
        inFlightNearbyOrigin = latestObservedLocation ?? application.locationService.currentLocation
        nearbyStopsRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await self.performNearbyStopsRefresh()
            guard !Task.isCancelled else { return }
            self.nearbyStopsRefreshTask = nil
            self.inFlightNearbyOrigin = nil

            if snapshot.error == nil,
               let origin = snapshot.origin,
               let newestLocation = self.latestObservedLocation ?? self.application.locationService.currentLocation,
               newestLocation.distance(from: origin) >= Self.minimumLocationRefreshDistance {
                self.scheduleNearbyStopsRefresh(cancellingInFlight: false)
            }
        }
    }

    private func startLiveDeparturesRefreshLoop(for stop: Stop, template: CPListTemplate) {
        let interval = refreshInterval
        let sleepFn = sleep

        activeStopRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeStop?.id == stop.id, self.activeStopTemplate === template else {
                    return
                }
                await self.refreshActiveStopDepartures()
                guard !Task.isCancelled else { return }
                do {
                    try await sleepFn(.seconds(interval))
                } catch {
                    return
                }
            }
        }
    }

    private func cancelActiveStopUpdates() {
        activeStopRefreshTask?.cancel()
        activeStopRefreshTask = nil
        activeStopDrainTask?.cancel()
        activeStopDrainTask = nil
        activeStop = nil
        activeStopTemplate = nil
    }

    // MARK: - Template Application

    private func applyFavoritesSnapshot(_ snapshot: CarPlayBookmarksSnapshot, isLoading: Bool) {
        if snapshot.regionID == nil {
            favoritesTemplate.emptyViewTitleVariants = [Strings.noTransitRegion]
            favoritesTemplate.emptyViewSubtitleVariants = []
            setSpinnerVisible(false, on: favoritesTemplate)
            favoritesTemplate.updateSections([])
            return
        }

        let sections = listBuilder.buildFavoritesSections(
            groups: snapshot.groups,
            groupedBookmarks: snapshot.groupedBookmarks,
            rowStates: snapshot.rowStates,
            onSelectBookmark: { [weak self] bookmark in
                self?.showStopDepartures(for: bookmark.stop)
            }
        )

        if sections.isEmpty {
            favoritesTemplate.emptyViewTitleVariants = [isLoading ? Strings.loading : Strings.emptyBookmarkTitle]
            favoritesTemplate.emptyViewSubtitleVariants = isLoading ? [] : [Strings.emptyBookmarkBody]
            setSpinnerVisible(isLoading, on: favoritesTemplate)
        } else {
            setSpinnerVisible(false, on: favoritesTemplate)
        }

        favoritesTemplate.updateSections(sections)
    }

    private func applyNearbySnapshot(_ snapshot: CarPlayNearbyStopsSnapshot) {
        guard snapshot.regionID != nil else {
            nearbyStopsTemplate.emptyViewTitleVariants = [Strings.noTransitRegion]
            nearbyStopsTemplate.emptyViewSubtitleVariants = []
            setSpinnerVisible(false, on: nearbyStopsTemplate)
            nearbyStopsTemplate.updateSections([])
            return
        }

        // Preserve existing stops during a transient refresh failure so a moving
        // driver doesn't lose a good nearby stops list.
        if snapshot.error != nil, !nearbyStopsTemplate.sections.isEmpty {
            setSpinnerVisible(false, on: nearbyStopsTemplate)
            return
        }

        let sections = listBuilder.buildNearbyStopSections(
            stops: snapshot.stops,
            origin: snapshot.origin,
            onSelectStop: { [weak self] stop in
                self?.showStopDepartures(for: stop)
            }
        )

        applyNearbyEmptyState(
            isLoading: false,
            hasLocation: snapshot.hasLocation,
            error: snapshot.error
        )
        nearbyStopsTemplate.updateSections(sections)
    }

    private func applyNearbyEmptyState(isLoading: Bool, hasLocation: Bool, error: Error?) {
        guard application.regionsService.currentRegion != nil else {
            nearbyStopsTemplate.emptyViewTitleVariants = [Strings.noTransitRegion]
            nearbyStopsTemplate.emptyViewSubtitleVariants = []
            setSpinnerVisible(false, on: nearbyStopsTemplate)
            return
        }

        if isLoading && nearbyStopsTemplate.sections.isEmpty {
            nearbyStopsTemplate.emptyViewTitleVariants = [Strings.loading]
            nearbyStopsTemplate.emptyViewSubtitleVariants = []
            setSpinnerVisible(true, on: nearbyStopsTemplate)
            return
        }

        setSpinnerVisible(false, on: nearbyStopsTemplate)

        if !hasLocation {
            nearbyStopsTemplate.emptyViewTitleVariants = [Strings.locationUnavailable]
            nearbyStopsTemplate.emptyViewSubtitleVariants = [Strings.locationFailed]
        } else if let error {
            let category = ErrorClassifier.category(for: error)
            if category == .offline || category == .timeout {
                nearbyStopsTemplate.emptyViewTitleVariants = [Strings.offlineTitle]
                nearbyStopsTemplate.emptyViewSubtitleVariants = [Strings.nearbyOffline]
            } else {
                nearbyStopsTemplate.emptyViewTitleVariants = [Strings.error]
                nearbyStopsTemplate.emptyViewSubtitleVariants = [error.localizedDescription]
            }
        } else {
            nearbyStopsTemplate.emptyViewTitleVariants = [CarPlayStrings.noNearbyStopsTitle]
            nearbyStopsTemplate.emptyViewSubtitleVariants = [CarPlayStrings.noNearbyStopsBody]
        }
    }

    private func applyStopDeparturesState(_ state: CarPlayStopDeparturesState, to template: CPListTemplate) {
        let sections = listBuilder.buildStopDepartureSections(
            state: state,
            filter: application.effectiveArrivalDepartureFilter
        )

        applyStopEmptyState(to: template, isLoading: state.isLoading, error: sections.isEmpty ? state.error : nil)
        template.updateSections(sections)
    }

    private func applyStopEmptyState(to template: CPListTemplate, isLoading: Bool, error: Error?) {
        guard application.regionsService.currentRegion != nil else {
            template.emptyViewTitleVariants = [Strings.noTransitRegion]
            template.emptyViewSubtitleVariants = []
            setSpinnerVisible(false, on: template)
            return
        }

        if isLoading && template.sections.isEmpty {
            template.emptyViewTitleVariants = [Strings.loading]
            template.emptyViewSubtitleVariants = []
            setSpinnerVisible(true, on: template)
            return
        }

        setSpinnerVisible(false, on: template)

        if let error {
            let category = ErrorClassifier.category(for: error)
            if category == .offline || category == .timeout {
                template.emptyViewTitleVariants = [Strings.offlineTitle]
                template.emptyViewSubtitleVariants = [Strings.offlineSummary]
            } else {
                template.emptyViewTitleVariants = [Strings.error]
                template.emptyViewSubtitleVariants = [error.localizedDescription]
            }
        } else {
            template.emptyViewTitleVariants = [CarPlayStrings.noUpcomingDepartures]
            template.emptyViewSubtitleVariants = []
        }
    }

    private func setSpinnerVisible(_ visible: Bool, on template: CPListTemplate) {
        if #available(iOS 18.4, *) {
            template.showsSpinnerWhileEmpty = visible
        }
    }

    private func makeRefreshBarButton(action: @escaping () -> Void) -> CPBarButton {
        if let image = UIImage(systemName: "arrow.clockwise") {
            return CPBarButton(image: image) { _ in
                action()
            }
        }
        return CPBarButton(title: Strings.refresh) { _ in
            action()
        }
    }

    // MARK: - Notifications

    @objc private func bookmarksDidChange() {
        triggerFavoritesRefresh()
    }

    @objc private func formattersTimeZoneDidChange() {
        triggerFavoritesRefresh()
        if activeStop != nil {
            Task { @MainActor [weak self] in
                await self?.refreshActiveStopDepartures()
            }
        }
    }

    // MARK: - Region Handling

    func handleRegionChange() {
        let hadActiveStop = activeStopTemplate != nil
        cancelActiveStopUpdates()
        lastNearbyRefreshLocation = nil
        inFlightNearbyOrigin = nil
        latestObservedLocation = nil
        lastFavoritesRowStates = [:]

        if hadActiveStop {
            interfaceController.popToRootTemplate(animated: true)
        }

        applyFavoritesSnapshot(dataService.cachedBookmarksSnapshot(), isLoading: application.currentRegion != nil)
        nearbyStopsTemplate.updateSections([])
        applyNearbyEmptyState(
            isLoading: application.currentRegion != nil,
            hasLocation: application.locationService.currentLocation != nil,
            error: nil
        )

        triggerFavoritesRefresh()
        scheduleNearbyStopsRefresh(cancellingInFlight: true)
    }
}

// MARK: - CPTabBarTemplateDelegate

extension CarPlayTemplateCoordinator: CPTabBarTemplateDelegate {
    public func tabBarTemplate(_ tabBarTemplate: CPTabBarTemplate, didSelect selectedTemplate: CPTemplate) {
        if selectedTemplate === favoritesTemplate {
            isFavoritesTabSelected = true
            startFavoritesRefreshLoop()
        } else if selectedTemplate === nearbyStopsTemplate {
            isFavoritesTabSelected = false
            favoritesRefreshLoopTask?.cancel()
            favoritesRefreshLoopTask = nil
            scheduleNearbyStopsRefresh()
        }
    }
}

// MARK: - CPInterfaceControllerDelegate

extension CarPlayTemplateCoordinator: CPInterfaceControllerDelegate {
    public func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        guard aTemplate === activeStopTemplate else { return }
        // Confirm the template was actually popped rather than obscured.
        let stillInStack = interfaceController.templates.contains { $0 === aTemplate }
        if !stillInStack {
            cancelActiveStopUpdates()
            if isStarted, isFavoritesTabSelected {
                startFavoritesRefreshLoop()
            }
        }
    }
}

// MARK: - RegionsServiceDelegate

extension CarPlayTemplateCoordinator: RegionsServiceDelegate {
    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        handleRegionChange()
    }

    public func regionsServiceUnableToSelectRegion(_ service: RegionsService) {
        handleRegionChange()
    }
}

// MARK: - LocationServiceDelegate

extension CarPlayTemplateCoordinator: LocationServiceDelegate {
    public func locationService(_ service: LocationService, locationChanged location: CLLocation) {
        latestObservedLocation = location
        if nearbyStopsRefreshTask != nil {
            return
        }
        if let lastLocation = inFlightNearbyOrigin ?? lastNearbyRefreshLocation,
           location.distance(from: lastLocation) < Self.minimumLocationRefreshDistance {
            return
        }
        scheduleNearbyStopsRefresh()
    }

    public func locationService(_ service: LocationService, authorizationStatusChanged status: CLAuthorizationStatus) {
        if service.isLocationUseAuthorized {
            service.startUpdates()
            scheduleNearbyStopsRefresh()
        } else {
            nearbyStopsTemplate.updateSections([])
            applyNearbyEmptyState(isLoading: false, hasLocation: false, error: nil)
        }
    }
}
#endif
