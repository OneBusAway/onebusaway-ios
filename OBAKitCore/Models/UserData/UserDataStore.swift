//
//  UserDataStore.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit

/// `UserDataStore` is a repository for the user's data, such as bookmarks, and recent stops.
///
/// This protocol composes focused domain repositories (`BookmarksStoreProtocol`,
/// `RecentStopsStoreProtocol`, `RecentRoutesStoreProtocol`, `ProximityAlertsStoreProtocol`,
/// `SavedRoutesStoreProtocol`, `SurveyStateStoreProtocol`, `TabStateStoreProtocol`) alongside
/// general user preferences, and is designed to support pluggable data storage layers ranging
/// from `UserDefaults` to custom persistence systems.
@objc(OBAUserDataStore)
public protocol UserDataStore:
    BookmarksStoreProtocol,
    RecentStopsStoreProtocol,
    RecentRoutesStoreProtocol,
    ProximityAlertsStoreProtocol,
    SavedRoutesStoreProtocol,
    SurveyStateStoreProtocol,
    TabStateStoreProtocol {

    // MARK: - Debug Mode

    var debugMode: Bool { get set }

    /// Whether the stop page renders route badges in reduced-color form
    /// (thin route-color bar + label-colored text). Surfaced in
    /// Settings > Accessibility.
    var stopUIReducedColors: Bool { get set }

    /// Whether the new stop and trip screens use tighter spacing. Opt-in,
    /// off by default (#1278). Surfaced in Settings > Accessibility.
    var stopTripCompactMode: Bool { get set }

    /// Whether opening a stop from a trip highlights that trip's departure on
    /// the stop page. Default `true` so existing riders keep current behavior;
    /// Settings > Arrival & Departure Display can turn it off.
    var highlightTransferTrip: Bool { get set }

    /// Whether arrival/departure clock times use the transit region's time
    /// zone (with a short offset badge when the phone differs). Default
    /// `false` — opt-in per #1102 / #332; Settings > Arrival & Departure Display.
    var showRegionTimeZone: Bool { get set }

    // MARK: - Recent Map Items

    /// A list of recently-selected map items from search
    var recentMapItems: [MKMapItem] { get }

    /// Add a `MKMapItem` to the list of recently-selected map items
    ///
    /// - Parameter mapItem: The map item to add to the list
    func addRecentMapItem(_ mapItem: MKMapItem)

    /// Deletes all recent map items.
    func deleteAllRecentMapItems()

    /// The maximum number of recent map items that will be stored.
    var maximumRecentMapItemsCount: Int { get }

    // MARK: - Alarms

    /// Deletes (but does not deregister) all `Alarm`s that have arrived/departed.
    func deleteExpiredAlarms()

    /// All currently-known and registered `Alarm`s.
    var alarms: [Alarm] { get }

    /// Store a new alarm.
    /// - Note: Calling this method does not register your `Alarm`.
    /// - Parameter alarm: The alarm object to store.
    func add(alarm: Alarm)

    /// Delete an alarm.
    /// - Note: Calling this method does not deregister your `Alarm`.
    /// - Parameter alarm: The alarm object to delete.
    func delete(alarm: Alarm)

    // MARK: - Service Alerts

    /// Lets you check whether the passed-in service has been viewed by the user or not.
    /// - Parameter serviceAlert: The service alert to check the read status of.
    func isUnread(serviceAlert: ServiceAlert) -> Bool

    /// Lets you mark a service alert as having been read.
    /// - Parameter serviceAlert: The service alert to mark read.
    func markRead(serviceAlert: ServiceAlert)

    // MARK: - Trip Planning

    /// Returns whether trip planning is enabled for the specified region.
    /// - Parameter region: The region to check trip planning status for.
    func isTripPlanningEnabled(for region: Region) -> Bool

    /// Sets trip planning enabled/disabled for the specified region.
    /// - Parameters:
    ///   - enabled: Whether trip planning should be enabled.
    ///   - region: The region to set trip planning status for.
    func setTripPlanningEnabled(_ enabled: Bool, for region: Region)

    // MARK: - Vehicle Feed Agency Filters

    /// Returns whether the agency is enabled for vehicle feed display.
    /// - Parameter agencyID: The agency ID to check.
    func isAgencyEnabledForVehicleFeed(agencyID: String) -> Bool

    /// Sets whether the agency is enabled for vehicle feed display.
    /// - Parameters:
    ///   - enabled: Whether the agency should be enabled.
    ///   - agencyID: The agency ID to set.
    func setAgencyEnabledForVehicleFeed(_ enabled: Bool, agencyID: String)

    /// Returns the set of disabled agency IDs for vehicle feed.
    var disabledVehicleFeedAgencyIDs: Set<String> { get }

    /// Sets all agencies to enabled or disabled for vehicle feed.
    /// - Parameters:
    ///   - enabled: Whether all agencies should be enabled.
    ///   - agencyIDs: All agency IDs to update.
    func setAllAgenciesEnabledForVehicleFeed(_ enabled: Bool, agencyIDs: [String])

    // MARK: - Walking Speed

    /// The user's preferred walking speed in meters per second.
    var walkingSpeedMetersPerSecond: Double { get set }

    /// The source of the walking speed value (manual preset or synced).
    var walkingSpeedSource: WalkingSpeedSource { get set }

    // MARK: - Bike Mode

    /// Whether Bike Mode is enabled. When `true`, walk-time-to-stop calculations
    /// app-wide should use `bikeSpeedMetersPerSecond` instead of `walkingSpeedMetersPerSecond`.
    var bikeModeEnabled: Bool { get set }

    /// The user's effective cycling speed in meters per second (synced value,
    /// or `BikeSpeed.defaultMetersPerSecond` when no sync has ever succeeded).
    var bikeSpeedMetersPerSecond: Double { get set }

    /// The source of the bike speed value (fixed fallback constant or synced).
    var bikeSpeedSource: BikeSpeedSource { get set }

    // MARK: - Alarm Lead Time

    /// The alarm lead time in minutes for one-tap alarms on the Stop page.
    /// Adjustable per-alarm afterward.
    var defaultAlarmLeadTimeMinutes: Int { get }
}

extension UserDataStore {
    /// Drops `context` when the rider has turned the trip highlight off, so
    /// the stop page highlights no departure.
    /// Lives on the protocol extension rather than the `@objc` protocol:
    /// `TransferContext` is a Swift struct and cannot appear in an ObjC requirement.
    public func displayedTransferContext(_ context: TransferContext?) -> TransferContext? {
        highlightTransferTrip ? context : nil
    }
}

public extension UserDataStore {
    /// The velocity (m/s) that all walk-time-to-stop calculations should use.
    /// Bike Mode, when enabled, takes priority over the walking speed. This is the
    /// single place call sites should read from instead of branching on
    /// `bikeModeEnabled` themselves.
    var effectiveTravelVelocityMetersPerSecond: Double {
        bikeModeEnabled ? bikeSpeedMetersPerSecond : walkingSpeedMetersPerSecond
    }
}

// MARK: - Stop Preferences

public protocol StopPreferencesStore: NSObjectProtocol {
    /// Updates the Stop Preferences (sorting/filtering) for the specified Stop.
    /// - Parameter stopPreferences: The sorting and filtering options for the `Stop`.
    /// - Parameter stop: The `Stop` to which the `stopPreferences` will be applied.
    /// - Parameter region: The `Region` in which `stop` exists.
    func set(stopPreferences: StopPreferences, stop: Stop, region: Region)

    /// Retrieves the `stopPreferences` for the specified `Stop`. Always returns a value.
    /// - Parameter stopID: The ID of the `Stop` for which `StopPreferences` will be retrieved.
    /// - Parameter region: The `Region` in which `stop` exists.
    func preferences(stopID: StopID, region: Region) -> StopPreferences

    /// `true` when preferences have been explicitly saved for this `Stop`.
    ///
    /// `preferences(stopID:region:)` always returns a value, so its result can't
    /// distinguish "the user chose the defaults" from "the user never chose
    /// anything" — callers that need that distinction (e.g. seeding a stop with a
    /// last-used sort mode only when it is untouched) ask here instead.
    /// - Parameter stopID: The ID of the `Stop` to check.
    /// - Parameter region: The `Region` in which `stop` exists.
    func hasPreferences(stopID: StopID, region: Region) -> Bool
}

/// Inclusive delay cutoffs for the remaining trip line, in whole minutes.
public struct TripDelayThresholds: Equatable, Sendable {
    public let yellow: Int
    public let red: Int

    public init(yellow: Int = 2, red: Int = 5) {
        self.yellow = min(max(yellow, 1), 59)
        self.red = min(max(red, self.yellow + 1), 60)
    }
}

// MARK: - UserDataStore Defaults

/// Canonical defaults for `UserDefaultsStore` configuration. Shared with OBAKit's UI
/// so registered defaults and UI defaults remain synchronized.
public enum UserDataStoreDefaults {
    /// Default lead time in minutes for one-tap alarms on the Stop page.
    /// Referenced by OBAKit's `AlarmLeadTime.defaultMinutes`.
    public static let alarmLeadTimeMinutes = 10
}
