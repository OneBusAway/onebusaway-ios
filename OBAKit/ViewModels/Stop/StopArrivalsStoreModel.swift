//
//  StopArrivalsStoreModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Observation
import OBAKitCore

/// Owns stop data loading, auto-refresh, offline saved-arrivals fallback,
/// time-window extension, on-demand service pointers and station siblings for
/// `StopViewModel`.
@MainActor
@Observable
final class StopArrivalsStoreModel {

    // MARK: - Observable State

    private(set) var stop: Stop?
    private(set) var arrivalsServerClock: ServerClockSample?
    private(set) var stopArrivals: StopArrivals?
    private(set) var savedArrivals: SavedArrivalsFallback?
    /// Guarded on transition so 15 s refreshes with unchanged alert presence do not rebuild UIKit menus.
    private(set) var hasServiceAlerts = false
    private(set) var hasSavedArrivals = false
    private(set) var onDemandServices: [OnDemandService] = []
    /// The other platforms or bays of this stop's station; see `StopStationSiblingsLoader`.
    private(set) var stationSiblings: [Stop] = []
    private(set) var isLoading = false
    private(set) var statusText: String = ""
    private(set) var operationError: Error?
    private(set) var operationErrorCount: UInt = 0
    private(set) var isBrokenBookmark = false
    private(set) var stopIsMissing = false
    private(set) var minutesAfter: UInt
    private(set) var isLoadMoreExhausted = false
    private(set) var formattersTimeZoneGeneration = 0
    /// Incremented on every 15 s status tick so SwiftUI departure countdowns re-evaluate
    /// even when `statusText` stays equal (e.g. `"Updated: Just Now"`).
    private(set) var statusTickGeneration: UInt = 0
    private(set) var successfulRefreshCount: UInt = 0

    // MARK: - Untracked Configuration & Internals

    let stopID: StopID
    let minutesBefore: UInt = 5
    @ObservationIgnored var bookmarkContext: Bookmark?
    @ObservationIgnored private(set) var lastUpdated: Date?
    @ObservationIgnored
    private(set) lazy var onDemandLoader = StopOnDemandServicesLoader { [weak self] in
        self?.onDemandServices = $0
    }
    @ObservationIgnored
    private(set) lazy var stationSiblingsLoader = StopStationSiblingsLoader { [weak self] in
        self?.stationSiblings = $0
    }
    @ObservationIgnored var onFetchApplied: (() -> Void)?
    @ObservationIgnored var onInitialStopSetup: ((Stop) -> Void)?
    @ObservationIgnored var isRouteVisibleInList: ((RouteID) -> Bool)?

    @ObservationIgnored private let environment: any StopViewModelEnvironment
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var timeZoneTask: Task<Void, Never>?
    @ObservationIgnored private var activeRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var activeRefreshWaiterIDs: Set<UUID> = []
    @ObservationIgnored private var refreshGeneration: UInt = 0
    @ObservationIgnored private var lastAnnouncedRefreshCount: UInt = 0
    @ObservationIgnored private var hasPerformedInitialStopSetup = false
    @ObservationIgnored private var hasRecordedReviewSuccess = false

    private static let defaultMinutesAfter: UInt = 35
    private static let timerInterval: TimeInterval = 15
    private static let refreshThreshold: TimeInterval = 30
    private static let maxMinutesAfter: UInt = 720

    // MARK: - Init & Deinit

    init(
        environment: any StopViewModelEnvironment,
        stopID: StopID,
        stop: Stop? = nil,
        bookmarkContext: Bookmark? = nil
    ) {
        self.environment = environment
        self.stopID = stopID
        self.stop = stop
        self.bookmarkContext = bookmarkContext
        self.minutesAfter = Self.defaultMinutesAfter

        let timeZoneChanges = NotificationCenter.default.notifications(named: .formattersTimeZoneDidChange, object: environment.formatters)
        timeZoneTask = Task { [weak self] in
            for await _ in timeZoneChanges {
                guard !Task.isCancelled, let self else { return }
                self.formattersTimeZoneGeneration += 1
            }
        }
    }

    isolated deinit {
        refreshTask?.cancel()
        statusTask?.cancel()
        timeZoneTask?.cancel()
        activeRefreshTask?.cancel()
    }

    // MARK: - Derived Properties

    /// User-facing copy for `operationError`, classified for region & connectivity context.
    var operationErrorMessage: String? {
        guard let operationError else { return nil }
        return ErrorClassifier.classify(
            operationError,
            regionName: environment.currentRegionName,
            isCellularDataRestricted: environment.isCellularDataRestricted
        ).localizedDescription
    }

    /// `true` when enough time has elapsed since `lastUpdated` for auto-refresh.
    var shouldRefresh: Bool {
        guard let lastUpdated else { return true }
        return abs(lastUpdated.timeIntervalSinceNow) > Self.refreshThreshold
    }

    // MARK: - Lifecycle & Loading

    /// Starts periodic refresh/status tasks and triggers an immediate refresh.
    func start() async {
        if statusTask == nil {
            statusTask = makePeriodicTask(interval: Self.timerInterval) { [weak self] in self?.updateStatus() }
        }
        if refreshTask == nil {
            refreshTask = makePeriodicTask(interval: Self.timerInterval) { [weak self] in await self?.handleAutoRefreshTimerTick() }
        }
        await refresh()
    }

    /// Stops periodic tasks and cancels any in-flight refresh.
    func deactivate() {
        refreshTask?.cancel()
        refreshTask = nil
        statusTask?.cancel()
        statusTask = nil
        refreshGeneration &+= 1
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
        activeRefreshWaiterIDs.removeAll()
        isLoading = false
    }

    /// Fetches fresh arrivals/departures, coalescing concurrent callers and auto-extending empty windows.
    func refresh() async {
        guard !Task.isCancelled else { return }
        let task: Task<Void, Never>
        if let activeRefreshTask {
            task = activeRefreshTask
        } else {
            guard let apiService = environment.apiService else { return }
            refreshGeneration &+= 1
            let generation = refreshGeneration
            isLoading = true
            let newTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.performRefreshLoop(apiService: apiService, generation: generation)
            }
            activeRefreshTask = newTask
            task = newTask
        }

        let waiterID = UUID()
        activeRefreshWaiterIDs.insert(waiterID)
        defer { activeRefreshWaiterIDs.remove(waiterID) }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.activeRefreshWaiterIDs.remove(waiterID)
                if self.activeRefreshWaiterIDs.isEmpty { self.activeRefreshTask?.cancel() }
            }
        }
    }

    /// Runs a rider-initiated refresh, returning `true` for at most one uncancelled caller when new data lands.
    @discardableResult
    func refreshFromUserAction() async -> Bool {
        let countBefore = successfulRefreshCount
        await refresh()
        guard !Task.isCancelled, successfulRefreshCount != countBefore, lastAnnouncedRefreshCount != successfulRefreshCount else {
            return false
        }
        lastAnnouncedRefreshCount = successfulRefreshCount
        return true
    }

    /// Extends the departure window by 30 minutes and reloads.
    func loadMoreDepartures() async {
        if let activeRefreshTask { await activeRefreshTask.value }
        let previous = minutesAfter
        applyLoadMoreWindow(minutes: 30)
        guard minutesAfter > previous else { return }
        await refresh()
    }

    /// Runs one auto-refresh poller tick if stale.
    func handleAutoRefreshTimerTick() async {
        guard shouldRefresh else { return }
        await refresh()
    }

    #if DEBUG
    func supersedeInFlightRefreshForTesting() {
        refreshGeneration &+= 1
        activeRefreshTask = nil
        activeRefreshWaiterIDs.removeAll()
        isLoading = false
    }
    #endif

    // MARK: - Private Fetch Helpers

    private func makePeriodicTask(interval: TimeInterval, action: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard !Task.isCancelled else { return }
                await action()
            }
        }
    }

    private func performRefreshLoop(apiService: RESTAPIService, generation: UInt) async {
        defer {
            if generation == refreshGeneration {
                isLoading = false
                activeRefreshTask = nil
            }
        }
        while !Task.isCancelled, generation == refreshGeneration {
            let pendingExtension = await executeSingleFetch(apiService: apiService, generation: generation)
            guard !Task.isCancelled, generation == refreshGeneration, let additionalMinutes = pendingExtension else { return }
            applyLoadMoreWindow(minutes: additionalMinutes)
        }
    }

    private func executeSingleFetch(apiService: RESTAPIService, generation: UInt) async -> UInt? {
        do {
            let response = try await apiService.getArrivalsAndDeparturesForStop(
                id: stopID,
                minutesBefore: minutesBefore,
                minutesAfter: minutesAfter,
                cachePolicy: FeatureFlags.realtimeCachePolicy(userDefaults: environment.userDefaults)
            )
            guard !Task.isCancelled, generation == refreshGeneration else { return nil }
            let result = response.entry
            guard let loadedStop = result.stop else { return nil }

            arrivalsServerClock = response.serverClock
            applySuccessfulFetch(stop: loadedStop, arrivals: result)
            performInitialStopSetupIfNeeded(for: loadedStop)
            return result.arrivalsAndDepartures.isEmpty ? pendingAutoExtensionAmount() : nil
        } catch let error as APIError where error.indicatesMissingStop {
            guard !Task.isCancelled, generation == refreshGeneration else { return nil }
            handleMissingStop()
            return nil
        } catch {
            guard !Task.isCancelled, generation == refreshGeneration else { return nil }
            if !error.isCancellation {
                operationError = error
                operationErrorCount &+= 1
                environment.noteStopLoadFailed()
                showSavedArrivalsIfOffline(after: error, apiService: apiService)
            }
            return nil
        }
    }

    private func handleMissingStop() {
        operationError = nil
        isBrokenBookmark = bookmarkContext != nil
        stopIsMissing = true
        stopArrivals = nil
        if hasServiceAlerts { hasServiceAlerts = false }
        setSavedArrivals(nil)
        lastUpdated = nil
        updateStatus()
        onDemandLoader.clear()
        stationSiblingsLoader.clear()
        if bookmarkContext == nil { environment.noteStopLoadFailed() }
    }

    private func showSavedArrivalsIfOffline(after error: Error, apiService: RESTAPIService) {
        guard !stopIsMissing, stopArrivals == nil, let store = environment.savedArrivals else { return }
        let fallback = BookmarkArrivalsLoader(savedArrivals: store).savedArrivalsFallback(stopID: stopID, error: error, using: apiService)
        setSavedArrivals(fallback)
        updateStatus()
    }

    private func applySuccessfulFetch(stop: Stop, arrivals: StopArrivals) {
        operationError = nil
        isBrokenBookmark = false
        stopIsMissing = false
        setSavedArrivals(nil)
        lastUpdated = Date()
        successfulRefreshCount &+= 1
        updateStatus()

        if self.stop != stop { self.stop = stop }
        stopArrivals = arrivals
        let alertsPresent = !arrivals.serviceAlerts.isEmpty
        if hasServiceAlerts != alertsPresent { hasServiceAlerts = alertsPresent }

        onDemandLoader.refresh(for: stop, apiService: environment.apiService)
        stationSiblingsLoader.refresh(for: stop, apiService: environment.apiService)
        onFetchApplied?()
        recordReviewSuccessIfNeeded(arrivals: arrivals)
    }

    private func setSavedArrivals(_ fallback: SavedArrivalsFallback?) {
        savedArrivals = fallback
        let hasSaved = fallback != nil
        if hasSavedArrivals != hasSaved { hasSavedArrivals = hasSaved }
    }

    private func recordReviewSuccessIfNeeded(arrivals: StopArrivals) {
        guard !hasRecordedReviewSuccess else { return }
        let visible = arrivals.arrivalsAndDepartures.filter {
            $0.hasPlausibleArrivalDepartureDate && (isRouteVisibleInList?($0.routeID) ?? true)
        }
        guard visible.contains(where: \.predicted) else { return }
        hasRecordedReviewSuccess = true
        environment.reviewPromptPolicy.recordSuccess()
    }

    private func performInitialStopSetupIfNeeded(for stop: Stop) {
        guard !hasPerformedInitialStopSetup else { return }
        hasPerformedInitialStopSetup = true
        if let region = environment.currentRegion {
            environment.recordRecentStop(stop, region: region)
            environment.analytics?.reportStopViewed(
                name: stop.name,
                id: stop.id,
                stopDistance: Self.analyticsDistanceBucket(userLocation: environment.currentUserLocation, stopLocation: stop.location)
            )
        }
        onInitialStopSetup?(stop)
    }

    private func applyLoadMoreWindow(minutes: UInt) {
        let cappedMinutes = min(minutesAfter + minutes, Self.maxMinutesAfter)
        minutesAfter = cappedMinutes
        if cappedMinutes >= Self.maxMinutesAfter { isLoadMoreExhausted = true }
    }

    private func pendingAutoExtensionAmount() -> UInt? {
        guard minutesAfter < Self.maxMinutesAfter else {
            isLoadMoreExhausted = true
            return nil
        }
        return minutesAfter < 60 ? 60 : minutesAfter < 240 ? 60 : 120
    }

    func updateStatus() {
        defer { statusTickGeneration &+= 1 }
        if let savedArrivals {
            statusText = environment.formatters.savedArrivalsText(
                savedAt: savedArrivals.savedAt,
                isShowingTimetable: savedArrivals.arrivals.allSatisfy { $0.temporalState == .past }
                    && savedArrivals.scheduledDepartures.contains { $0.minutes >= 0 }
            )
            return
        }
        guard let lastUpdated else {
            statusText = ""
            return
        }
        statusText = environment.formatters.updatedText(since: lastUpdated)
    }

    // MARK: - Analytics Distance Bucket

    /// Fixes at or above this accuracy (meters) are too coarse to bucket. Matches Android.
    static let analyticsLocationAccuracyThreshold: CLLocationAccuracy = 50

    /// The `User Distance` bucket reported with a stop view, matching Android labels.
    static func analyticsDistanceBucket(userLocation: CLLocation?, stopLocation: CLLocation) -> String {
        guard let userLocation,
              userLocation.horizontalAccuracy >= 0,
              userLocation.horizontalAccuracy < analyticsLocationAccuracyThreshold else {
            return "User Distance: UNKNOWN"
        }
        switch userLocation.distance(from: stopLocation) {
        case ..<50:   return "User Distance: 00000-00050m"
        case ..<100:  return "User Distance: 00050-00100m"
        case ..<200:  return "User Distance: 00100-00200m"
        case ..<400:  return "User Distance: 00200-00400m"
        case ..<800:  return "User Distance: 00400-00800m"
        case ..<1600: return "User Distance: 00800-01600m"
        case ..<3200: return "User Distance: 01600-03200m"
        default:      return "User Distance: 03200-INFINITY"
        }
    }
}
