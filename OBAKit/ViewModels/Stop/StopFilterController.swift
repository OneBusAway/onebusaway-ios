//
//  StopFilterController.swift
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

/// Owns per-stop route preferences, list filter toggles, app-wide
/// arrival/departure filtering and stop-specific overrides, and walk/bike speed settings synchronization.
@MainActor
@Observable
final class StopFilterController {

    private struct BikeState: Equatable {
        let walkingSpeed: Double
        let bikeSpeed: Double
        let bikeModeEnabled: Bool
    }

    // MARK: - Observable State

    /// User-saved preferences for this stop (sort order, hidden routes).
    private(set) var stopPreferences: StopPreferences

    /// `true` when the arrival list should be filtered to `stopPreferences`.
    var isListFiltered: Bool = true

    private var defaultArrivalDepartureFilter: ArrivalDepartureFilter
    private var departureFilterOverride: ArrivalDepartureFilter?

    var arrivalDepartureFilter: ArrivalDepartureFilter { departureFilterOverride ?? defaultArrivalDepartureFilter }
    var remembersDepartureFilter: Bool { departureFilterOverride != nil }

    /// Incremented only when walking/bike speed or Bike Mode actually changes in
    /// `UserDefaults`, so travel-time reads react without invalidating on
    /// unrelated Settings writes.
    private(set) var bikeStateGeneration = 0

    // MARK: - Untracked Internals

    @ObservationIgnored private let environment: any StopViewModelEnvironment
    @ObservationIgnored private let stopID: StopID
    @ObservationIgnored private let regionAtOpen: Region?
    @ObservationIgnored private let store: UserDefaultsStore
    @ObservationIgnored private var lastBikeState: BikeState?
    @ObservationIgnored private var userDefaultsTask: Task<Void, Never>?

    // MARK: - Init & Deinit

    init(environment: any StopViewModelEnvironment, stopID: StopID) {
        self.environment = environment
        self.stopID = stopID
        let store = UserDefaultsStore(userDefaults: environment.userDefaults)
        self.store = store
        let region = environment.currentRegion
        self.regionAtOpen = region
        self.defaultArrivalDepartureFilter = environment.effectiveArrivalDepartureFilter

        if let region {
            self.stopPreferences = environment.stopPreferences(stopID: stopID, region: region)
            self.departureFilterOverride = store.departureFilterOverride(stopID: stopID, region: region)
        } else {
            self.stopPreferences = StopPreferences()
        }

        self.lastBikeState = currentBikeState

        let defaultsChanges = NotificationCenter.default.notifications(
            named: UserDefaults.didChangeNotification,
            object: environment.userDefaults
        )
        userDefaultsTask = Task { [weak self] in
            for await _ in defaultsChanges {
                guard !Task.isCancelled, let self else { return }
                self.syncArrivalDepartureFilterFromDefaults()
                self.syncBikeStateFromDefaults()
            }
        }
    }

    isolated deinit {
        userDefaultsTask?.cancel()
    }

    // MARK: - Preferences & Filters

    /// Persists updated stop preferences and enforces the all-routes-hidden guard.
    func updateStopPreferences(_ prefs: StopPreferences, stop: Stop?) {
        stopPreferences = prefs
        guard let stop, let region = environment.currentRegion else { return }
        environment.setStopPreferences(prefs, stop: stop, region: region)
        disableFilterIfAllRoutesHidden(for: stop)
    }

    /// Updates the sort type preference.
    func updateSortType(_ sortType: StopSort, stop: Stop?) {
        var prefs = stopPreferences
        prefs.sortType = sortType
        updateStopPreferences(prefs, stop: stop)
    }

    /// A stop-specific setting owns edits while it is on. Otherwise the existing app default applies.
    func updateArrivalDepartureFilter(_ filter: ArrivalDepartureFilter) {
        guard filter != arrivalDepartureFilter else { return }
        if remembersDepartureFilter {
            setDepartureFilterOverride(filter)
        } else {
            defaultArrivalDepartureFilter = filter
            environment.setArrivalDepartureFilter(filter)
        }
    }

    var canRememberDepartureFilter: Bool { departureFilterRegion != nil }

    func toggleRemembersDepartureFilter() {
        setDepartureFilterOverride(remembersDepartureFilter ? nil : arrivalDepartureFilter)
    }

    private var departureFilterRegion: Region? {
        guard let regionAtOpen, regionAtOpen.regionIdentifier == environment.currentRegion?.regionIdentifier else { return nil }
        return regionAtOpen
    }

    private func setDepartureFilterOverride(_ filter: ArrivalDepartureFilter?) {
        guard let region = departureFilterRegion else { return }
        departureFilterOverride = filter
        store.setDepartureFilterOverride(filter, stopID: stopID, region: region)
        syncArrivalDepartureFilterFromDefaults()
    }

    /// `true` when the user has saved preferences for this stop.
    var hasCustomizedPreferences: Bool {
        guard let region = environment.currentRegion else { return false }
        return environment.hasStopPreferences(stopID: stopID, region: region)
    }

    /// Applies a sort type for display only without persisting.
    func seedSortType(_ sortType: StopSort) {
        guard stopPreferences.sortType != sortType else { return }
        stopPreferences.sortType = sortType
    }

    /// Drops `isListFiltered` if every route served by `stop` is hidden.
    func disableFilterIfAllRoutesHidden(for stop: Stop?) {
        guard isListFiltered, let stop else { return }
        let allHidden = stop.routes.allSatisfy { stopPreferences.hiddenRoutes.contains($0.id) }
        if allHidden { isListFiltered = false }
    }

    /// Returns `true` if `routeID` should be visible under the current filter.
    func isRouteVisible(_ routeID: RouteID) -> Bool {
        !isListFiltered || !stopPreferences.isRouteIDHidden(routeID)
    }

    // MARK: - Walk & Bike Travel Time

    private func travelTime(to stopLocation: CLLocation?, atSpeed speed: Double) -> WalkTimeInfo? {
        _ = bikeStateGeneration
        return WalkTimeInfo.compute(
            from: environment.currentUserLocation,
            to: stopLocation,
            speedMetersPerSecond: speed
        )
    }

    /// Travel time using the mode the user has selected (walk or bike).
    func walkTime(to stopLocation: CLLocation?) -> WalkTimeInfo? {
        travelTime(to: stopLocation, atSpeed: environment.effectiveTravelVelocityMetersPerSecond)
    }

    /// Walk time at the user's walking speed, independent of Bike Mode.
    func headerWalkTime(to stopLocation: CLLocation?) -> WalkTimeInfo? {
        travelTime(to: stopLocation, atSpeed: environment.walkingSpeedMetersPerSecond)
    }

    /// Bike time at the user's cycling speed, independent of Bike Mode.
    func headerBikeTime(to stopLocation: CLLocation?) -> WalkTimeInfo? {
        travelTime(to: stopLocation, atSpeed: environment.bikeSpeedMetersPerSecond)
    }

    /// Whether `walkTime(to:)` is currently reading bike speed.
    var isBikeModeEnabled: Bool {
        _ = bikeStateGeneration
        return environment.bikeModeEnabled
    }

    // MARK: - Defaults Sync

    private func syncArrivalDepartureFilterFromDefaults() {
        let persisted = environment.effectiveArrivalDepartureFilter
        if persisted != defaultArrivalDepartureFilter {
            defaultArrivalDepartureFilter = persisted
        }
        let saved = departureFilterRegion.flatMap { store.departureFilterOverride(stopID: stopID, region: $0) }
        if saved != departureFilterOverride {
            departureFilterOverride = saved
        }
    }

    private var currentBikeState: BikeState {
        BikeState(
            walkingSpeed: environment.walkingSpeedMetersPerSecond,
            bikeSpeed: environment.bikeSpeedMetersPerSecond,
            bikeModeEnabled: environment.bikeModeEnabled
        )
    }

    private func syncBikeStateFromDefaults() {
        let current = currentBikeState
        if current != lastBikeState {
            lastBikeState = current
            bikeStateGeneration &+= 1
        }
    }
}
