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

// swiftlint:disable file_length

@objc(OBASelectedTab) public enum SelectedTab: Int {
    case map, recentStops, bookmarks, vehicles, settings
}

public extension Notification.Name {
    /// Posted whenever bookmarks are added, updated, or deleted in the UserDataStore.
    static let bookmarksDidChange = Notification.Name("UserDataStore.bookmarksDidChange")

    /// Posted whenever proximity alerts are added or deleted in the UserDataStore.
    static let proximityAlertsDidChange = Notification.Name("UserDataStore.proximityAlertsDidChange")

    /// Posted whenever bookmark groups are added, updated, reordered, or deleted in the UserDataStore.
    static let bookmarkGroupsDidChange = Notification.Name("UserDataStore.bookmarkGroupsDidChange")
}

/// `UserDataStore` is a repository for the user's data, such as bookmarks, and recent stops.
///
/// This protocol is designed to support pluggable data storage layers, so that services ranging
/// from UserDefaults, CloudKit, Firebase, or custom persistence systems (local or remote)
/// could be used to store a user's data.
@objc(OBAUserDataStore)
public protocol UserDataStore: NSObjectProtocol {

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

    // MARK: - Bookmark Groups

    /// Retrieves a list of `BookmarkGroup` objects.
    var bookmarkGroups: [BookmarkGroup] { get }

    /// Adds the `BookmarkGroup` to the `UserDataStore`, or updates it if it's new.
    /// - Parameter bookmarkGroup: The `BookmarkGroup` to add.
    func upsert(bookmarkGroup: BookmarkGroup)

    /// Removes the specified `BookmarkGroup` from the `UserDataStore`.
    /// - Parameter group: The `BookmarkGroup` to remove.
    ///
    /// - Note: `Bookmark`s should not be deleted when their `BookmarkGroup` is deleted.
    func deleteGroup(_ group: BookmarkGroup)

    /// Removes the `BookmarkGroup` that matches `id` from the `UserDataStore`.
    /// - Parameter id: The `UUID` of the `BookmarkGroup` to remove.
    ///
    /// - Note: `Bookmark`s should not be deleted when their `BookmarkGroup` is deleted.
    func deleteGroup(id: UUID)

    /// Finds the `BookmarkGroup` with a matching `id` if it exists.
    /// - Parameter id: The `UUID` for which to search in existing bookmark groups.
    func findGroup(id: UUID?) -> BookmarkGroup?

    /// Updates, inserts, and deletes existing bookmark groups with the supplied list.
    /// - Parameter newGroups: The new, canonical list of `BookmarkGroup`s.
    func replaceBookmarkGroups(with newGroups: [BookmarkGroup])

    // MARK: - Bookmarks

    /// Retrieves a list of `Bookmark` objects.
    var bookmarks: [Bookmark] { get }

    /// Retrieves `Bookmark`s where `isFavorite == true`.
    var favoritedBookmarks: [Bookmark] { get }

    /// Returns a list of `Bookmark`s in the specified `BookmarkGroup`
    /// - Parameter bookmarkGroup: The `BookmarkGroup` for which `Bookmark`s should be returned.
    func bookmarksInGroup(_ bookmarkGroup: BookmarkGroup?) -> [Bookmark]

    /// Adds the specified `Bookmark` to the `UserDataStore`, optionally adding it to a `BookmarkGroup`.
    /// - Parameters:
    ///   - bookmark: The `Bookmark` to add to the store.
    ///   - group: Optional. The `BookmarkGroup` to which this `Bookmark` will belong.
    func add(_ bookmark: Bookmark, to group: BookmarkGroup?)

    /// Adds the specified `Bookmark` to the `UserDataStore`, optionally adding it to a `BookmarkGroup` at `index`.
    /// - Parameters:
    ///   - bookmark: The `Bookmark` to add to the store.
    ///   - group: Optional. The `BookmarkGroup` to which this `Bookmark` will belong.
    ///   - index: The sort order or index of the bookmark in its group. Pass in `Int.max` to append to the end.
    func add(_ bookmark: Bookmark, to group: BookmarkGroup?, index: Int)

    /// Sets whether `bookmark` is pinned to the top of the home sheet's bookmarks
    /// section, and persists the change.
    ///
    /// Separate from `add(_:to:)` on purpose. `bookmarks` is computed over
    /// `UserDefaults` — its getter decodes fresh instances — so mutating a
    /// `Bookmark` in memory doesn't persist, and routing the write through
    /// `add(_:to:)` would re-append the bookmark and renumber `sortOrder` within
    /// its group, quietly moving it to the bottom of the Bookmarks tab. This
    /// updates in place and leaves group membership and `sortOrder` alone.
    ///
    /// Posts `.bookmarksDidChange`. No-op if `bookmark` isn't in the store.
    /// - Parameters:
    ///   - isPinned: The new pinned state.
    ///   - bookmark: The `Bookmark` to update.
    func setPinned(_ isPinned: Bool, for bookmark: Bookmark)

    /// Saves `bookmark`'s edited fields (its name, favorite flag and so on) over
    /// the stored copy with the same `id`, without moving it.
    ///
    /// Use this rather than `add(_:to:)` for an edit that doesn't change the
    /// bookmark's group: `add` re-appends it and renumbers `sortOrder`, moving it
    /// to the bottom of its group (see `setPinned(_:for:)`). The stored
    /// `groupID` and `sortOrder` win, and are copied back onto `bookmark`; every
    /// other field is taken from `bookmark`, so pass a copy fetched just before
    /// editing (`findBookmark(id:)`), or a stale one will undo newer changes
    /// such as `setPinned`.
    ///
    /// Posts `.bookmarksDidChange`. No-op if `bookmark` isn't in the store.
    func update(_ bookmark: Bookmark)

    /// Deletes the specified `Bookmark` from the `UserDataStore`.
    /// - Parameter bookmark: The `Bookmark` to delete.
    func delete(bookmark: Bookmark)

    /// Finds the `Bookmark` with a matching `id` if it exists.
    /// - Parameter id: The `UUID` for which to search in existing bookmarks.
    func findBookmark(id: UUID) -> Bookmark?

    /// Finds the `Bookmark` with a matching `stopID` if it exists.
    /// - Parameter stopID: The Stop ID for which to search in existing bookmarks.
    func findBookmark(stopID: StopID) -> Bookmark?

    /// Finds `Bookmark`s that match the provided search text.
    /// - Parameter searchText: The text to search `Bookmark`s for.
    func findBookmarks(matching searchText: String) -> [Bookmark]

    /// Finds `Bookmark`s in the specified `Region`.
    /// - Parameter region: The region of the `Bookmark`s.
    func findBookmarks(in region: Region?) -> [Bookmark]

    /// Examines the list of bookmarks to see if a `Bookmark` exists whose contents match `bookmark`
    /// by using the method `Bookmark.isEqualish()` to determine if a match exists.
    /// - Parameter bookmark: The bookmark that will compared to the current list of bookmarks.
    func checkForDuplicates(bookmark: Bookmark) -> Bool

    // MARK: - Recent Stops

    /// Find recent stops that match `searchText`
    /// - Parameter searchText: The search string
    func findRecentStops(matching searchText: String) -> [Stop]

    /// A list of recently-viewed stops
    var recentStops: [Stop] { get }

    /// Recent stops belonging to `region`, most-recently-used first.
    /// Returns `[]` when `region` is nil.
    func recentStops(in region: Region?) -> [Stop]

    /// Add a `Stop` to the list of recently-viewed `Stop`s
    ///
    /// - Parameter stop: The stop to add to the list
    /// - Parameter region: The `Region` in which this `Stop` resides.
    func addRecentStop(_ stop: Stop, region: Region)

    /// Deletes all recent stops.
    func deleteAllRecentStops()

    /// Deletes the specified Stop from the list of recent stops.
    /// - Parameter recentStop: The stop to delete.
    func delete(recentStop: Stop)

    /// The maximum number of recent stops that will be stored.
    var maximumRecentStopsCount: Int { get }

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

    // MARK: - Proximity Alerts

    /// All currently-stored proximity alerts.
    var proximityAlerts: [ProximityAlert] { get }

    /// Store a new proximity alert.
    /// - Parameter proximityAlert: The proximity alert to store.
    /// - Returns: `false` when the change couldn't be saved; nothing changed.
    @discardableResult
    func add(proximityAlert: ProximityAlert) -> Bool

    /// Delete a proximity alert.
    /// - Parameter proximityAlert: The proximity alert to delete.
    /// - Returns: `false` when the change couldn't be saved; nothing changed.
    @discardableResult
    func delete(proximityAlert: ProximityAlert) -> Bool

    /// Delete all proximity alerts.
    /// - Returns: `false` when the change couldn't be saved; nothing changed.
    @discardableResult
    func deleteAllProximityAlerts() -> Bool

    /// Deletes all proximity alerts that have expired (older than 24 hours).
    func deleteExpiredProximityAlerts()
    // MARK: - Survey Tracking

    /// Stores information about completed surveys to avoid showing them again
    /// - Parameter surveyId: The ID of the survey that was completed
    /// - Parameter userIdentifier: The user's UUID
    func markSurveyCompleted(surveyId: Int, userIdentifier: String)

    /// Checks if a survey has been completed by the user
    /// - Parameter surveyId: The ID of the survey to check
    /// - Parameter userIdentifier: The user's UUID
    /// - Returns: True if the survey has been completed
    func isSurveyCompleted(surveyId: Int, userIdentifier: String) -> Bool

    /// Stores information about surveys the user chose to answer later
    /// - Parameter surveyId: The ID of the survey to show later
    /// - Parameter userIdentifier: The user's UUID
    func markSurveyForLater(surveyId: Int, userIdentifier: String)

    /// Checks whether a survey has been deferred via "show later".
    /// - Parameter surveyId: The ID of the survey to check
    /// - Parameter userIdentifier: The user's UUID
    /// - Returns: True if the survey is currently marked for later.
    func isSurveyMarkedForLater(surveyId: Int, userIdentifier: String) -> Bool

    /// Checks if a deferred ("show later") survey is due to be shown again,
    /// based on the number of app launches since it was deferred.
    /// - Parameter surveyId: The ID of the survey to check
    /// - Parameter userIdentifier: The user's UUID
    /// - Returns: True if the survey should be shown again
    func shouldShowSurveyLater(surveyId: Int, userIdentifier: String) -> Bool

    /// Stores the user's unique identifier for survey responses
    var surveyUserIdentifier: String { get set }

    /// Whether the survey feature is enabled
    var isSurveyEnabled: Bool { get set }

    /// The next date at which the user should be reminded about surveys
    var nextSurveyReminderDate: Date? { get set }

    /// Whether to always show surveys on stops, bypassing gating checks
    var alwaysShowSurveysOnStops: Bool { get set }

    /// Increments the app launch count for "answer later" logic
    func incrementAppLaunchCount()

    /// Returns the current app launch count
    var appLaunchCount: Int { get }

    // MARK: - View State/Last Selected Tab

    /// Stores the last selected tab that the user viewed.
    ///
    /// - Note: Only applies if the user is using a tab-style UI.
    var lastSelectedView: SelectedTab { get set }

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

// MARK: - Survey Tracking Data Models

/// Represents a completed survey entry
public struct CompletedSurvey: Codable, Hashable {
    public let surveyId: Int
    public let userIdentifier: String

    public init(surveyId: Int, userIdentifier: String) {
        self.surveyId = surveyId
        self.userIdentifier = userIdentifier
    }
}

/// Represents a survey marked for later viewing. `appLaunchCountWhenMarked`
/// records the launch count at deferral so the survey can be re-shown a fixed
/// number of launches later (see `shouldShowSurveyLater`).
public struct SurveyForLater: Codable, Hashable {
    public let surveyId: Int
    public let userIdentifier: String
    public let appLaunchCountWhenMarked: Int

    public init(surveyId: Int, userIdentifier: String, appLaunchCountWhenMarked: Int) {
        self.surveyId = surveyId
        self.userIdentifier = userIdentifier
        self.appLaunchCountWhenMarked = appLaunchCountWhenMarked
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

// MARK: - UserDataStore Defaults

/// Canonical defaults for `UserDefaultsStore` configuration. Shared with OBAKit's UI
/// so registered defaults and UI defaults remain synchronized.
public enum UserDataStoreDefaults {
    /// Default lead time in minutes for one-tap alarms on the Stop page.
    /// Referenced by OBAKit's `AlarmLeadTime.defaultMinutes`.
    public static let alarmLeadTimeMinutes = 10
}

// MARK: - UserDefaultsStore

@objc(OBAUserDefaultsStore)
public class UserDefaultsStore: NSObject, UserDataStore, StopPreferencesStore {

    let userDefaults: UserDefaults

    private struct UserDefaultsKeys {
        static let alarms = "UserDataStore.alarms"
        static let bookmarks = "UserDataStore.bookmarks"
        static let bookmarkGroups = "UserDataStore.bookmarkGroups"
        static let debugMode = "UserDataStore.debugMode"
        static let proximityAlerts = "UserDataStore.proximityAlerts"
        static let disabledVehicleFeedAgencies = "UserDataStore.disabledVehicleFeedAgencies"
        static let lastSelectedView = "UserDataStore.lastSelectedView"
        static let readServiceAlerts = "UserDataStore.readServiceAlerts"
        static let recentStops = "UserDataStore.recentStops"
        static let recentMapItems = "UserDataStore.recentMapItems"
        static let stopPreferences = "UserDataStore.stopPreferences"
        static let tripPlanningEnabled = "UserDataStore.tripPlanningEnabled"
        static let completedSurveys = "UserDataStore.completedSurveys"
        static let surveysForLater = "UserDataStore.surveysForLater"
        static let surveyUserIdentifier = "UserDataStore.surveyUserIdentifier"
        static let appLaunchCount = "UserDataStore.appLaunchCount"
        static let isSurveyEnabled = "UserDataStore.isSurveyEnabled"
        static let nextSurveyReminderDate = "UserDataStore.nextSurveyReminderDate"
        static let alwaysShowSurveysOnStops = "UserDataStore.alwaysShowSurveysOnStops"
        static let walkingSpeedMetersPerSecond = "UserDataStore.walkingSpeedMetersPerSecond"
        static let walkingSpeedSource = "UserDataStore.walkingSpeedSource"
        static let bikeModeEnabled = "UserDataStore.bikeModeEnabled"
        static let bikeSpeedMetersPerSecond = "UserDataStore.bikeSpeedMetersPerSecond"
        static let bikeSpeedSource = "UserDataStore.bikeSpeedSource"
        static let defaultAlarmLeadTimeMinutes = "UserDataStore.defaultAlarmLeadTimeMinutes"
        static let stopUIReducedColors = UserDefaultsStore.stopUIReducedColorsKey
        static let stopTripCompactMode = UserDefaultsStore.stopTripCompactModeKey
        static let highlightTransferTrip = UserDefaultsStore.highlightTransferTripKey
        static let showRegionTimeZone = UserDefaultsStore.showRegionTimeZoneKey
    }

    /// The defaults key backing `stopUIReducedColors`, public so the stop
    /// page's `@AppStorage` readers and the Settings form reference the same
    /// string. Deliberately dot-free, unlike its `UserDataStore.`-prefixed
    /// neighbors: `@AppStorage` observes the key via KVO, which treats dots
    /// as key-path separators and silently never fires. See
    /// docs/superpowers/specs/2026-07-20-stop-ui-accessibility-design.md §3.
    public static let stopUIReducedColorsKey = "stopUIReducedColors"

    /// Defaults key for `stopTripCompactMode`. Dot-free so `@AppStorage`
    /// on the stop and trip pages can observe it; see `stopUIReducedColorsKey`.
    public static let stopTripCompactModeKey = "stopTripCompactMode"

    /// Defaults key for `highlightTransferTrip`. It keeps the old banner name so
    /// riders who turned the setting off keep their choice. Dot-free so a future
    /// `@AppStorage` reader can observe it; see `stopUIReducedColorsKey`.
    public static let highlightTransferTripKey = "showTransferArrivalBanner"

    /// Defaults key for `showRegionTimeZone`. Dot-free; see `stopUIReducedColorsKey`.
    public static let showRegionTimeZoneKey = "showRegionTimeZone"

    #if DEBUG
    /// Hook for unit tests to simulate persistence failure and verify that the write rolls back.
    public var simulatedPersistenceError: Error?
    /// Optional key filter for `simulatedPersistenceError`. When `nil`, every encoded key fails;
    /// when non-nil, only writes for that key throw so tests can exercise multi-key rollback.
    public var simulatedPersistenceErrorKey: String?
    #endif

    public init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults

        self.userDefaults.register(defaults: [
            UserDefaultsKeys.debugMode: false,
            UserDefaultsKeys.stopUIReducedColors: false,
            UserDefaultsKeys.stopTripCompactMode: false,
            UserDefaultsKeys.highlightTransferTrip: true,
            UserDefaultsKeys.showRegionTimeZone: false,
            UserDefaultsKeys.walkingSpeedMetersPerSecond: WalkingSpeed.defaultMetersPerSecond,
            UserDefaultsKeys.walkingSpeedSource: WalkingSpeedSource.manual.rawValue,
            UserDefaultsKeys.bikeModeEnabled: false,
            UserDefaultsKeys.bikeSpeedMetersPerSecond: BikeSpeed.defaultMetersPerSecond,
            UserDefaultsKeys.bikeSpeedSource: BikeSpeedSource.manual.rawValue
        ])

        // The alarm lead time used to be user-configurable; the setting has been removed
        // and everyone gets `UserDataStoreDefaults.alarmLeadTimeMinutes` now.
        self.userDefaults.removeObject(forKey: UserDefaultsKeys.defaultAlarmLeadTimeMinutes)
    }

    // MARK: - Debug Mode

    public var debugMode: Bool {
        get {
            return userDefaults.bool(forKey: UserDefaultsKeys.debugMode)
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.debugMode)
        }
    }

    // MARK: - Stop UI Reduced Colors

    public var stopUIReducedColors: Bool {
        get {
            return userDefaults.bool(forKey: UserDefaultsKeys.stopUIReducedColors)
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.stopUIReducedColors)
        }
    }

    // MARK: - Compact Stop / Trip Mode

    public var stopTripCompactMode: Bool {
        get {
            return userDefaults.bool(forKey: UserDefaultsKeys.stopTripCompactMode)
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.stopTripCompactMode)
        }
    }

    // MARK: - Transfer Trip Highlight

    public var highlightTransferTrip: Bool {
        get {
            return userDefaults.bool(forKey: UserDefaultsKeys.highlightTransferTrip)
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.highlightTransferTrip)
        }
    }

    // MARK: - Region Time Zone Display

    public var showRegionTimeZone: Bool {
        get {
            return userDefaults.bool(forKey: UserDefaultsKeys.showRegionTimeZone)
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.showRegionTimeZone)
        }
    }

    // MARK: - Bookmark Groups

    public var bookmarkGroups: [BookmarkGroup] {
        get {
            let groups: [BookmarkGroup] = decodeUserDefaultsObjects(type: [BookmarkGroup].self, key: UserDefaultsKeys.bookmarkGroups) ?? []
            return groups.sorted { $0.sortOrder < $1.sortOrder }
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.bookmarkGroups)
                NotificationCenter.default.post(name: .bookmarkGroupsDidChange, object: self)
            } catch {
                Logger.error("Failed to persist bookmark groups: \(error)")
            }
        }
    }

    public func upsert(bookmarkGroup: BookmarkGroup) {
        var groups = bookmarkGroups
        if let index = groups.firstIndex(where: { $0.id == bookmarkGroup.id }) {
            guard groups[index] != bookmarkGroup else { return }
            groups[index] = bookmarkGroup
        }
        else {
            groups.append(bookmarkGroup)
        }
        bookmarkGroups = groups
    }

    public func deleteGroup(_ group: BookmarkGroup) {
        let groupID = group.id
        var groups = bookmarkGroups
        let groupIndex = groups.firstIndex(where: { $0.id == groupID })
        let groupExists = (groupIndex != nil)

        var allBookmarks = bookmarks
        let groupBookmarks = allBookmarks
            .filter { $0.groupID == groupID }
            .sorted { $0.sortOrder < $1.sortOrder }

        guard groupExists || !groupBookmarks.isEmpty else { return }

        let bookmarksChanged = !groupBookmarks.isEmpty
        if bookmarksChanged {
            let existingUngrouped = allBookmarks
                .filter { $0.groupID == nil }
                .sorted { $0.sortOrder < $1.sortOrder }

            let otherBookmarks = allBookmarks.filter { $0.groupID != nil && $0.groupID != groupID }

            for bm in groupBookmarks {
                bm.groupID = nil
            }

            let combinedUngrouped = existingUngrouped + groupBookmarks
            for (idx, bm) in combinedUngrouped.enumerated() {
                bm.sortOrder = idx
            }

            allBookmarks = otherBookmarks + combinedUngrouped
        }

        if let groupIndex {
            groups.remove(at: groupIndex)
        }

        let originalBookmarks = bookmarks
        let originalGroups = bookmarkGroups

        do {
            if bookmarksChanged {
                try encodeUserDefaultsObjects(allBookmarks, key: UserDefaultsKeys.bookmarks)
            }
            if groupExists {
                try encodeUserDefaultsObjects(groups, key: UserDefaultsKeys.bookmarkGroups)
            }
        } catch {
            try? encodeUserDefaultsObjects(originalBookmarks, key: UserDefaultsKeys.bookmarks)
            try? encodeUserDefaultsObjects(originalGroups, key: UserDefaultsKeys.bookmarkGroups)
            Logger.error("Failed to delete bookmark group: \(error)")
            return
        }

        if bookmarksChanged {
            NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
        }
        if groupExists {
            NotificationCenter.default.post(name: .bookmarkGroupsDidChange, object: self)
        }
    }

    public func deleteGroup(id: UUID) {
        if let group = findGroup(id: id) {
            deleteGroup(group)
        } else {
            deleteGroup(BookmarkGroup(name: "", id: id, sortOrder: 0))
        }
    }

    public func findGroup(id: UUID?) -> BookmarkGroup? {
        guard let id = id else {
            return nil
        }

        return bookmarkGroups.first { $0.id == id }
    }

    public func findGroupIndex(id: UUID) -> Int? {
        bookmarkGroups.firstIndex { $0.id == id }
    }

    public func replaceBookmarkGroups(with newGroups: [BookmarkGroup]) {
        let currentGroups = bookmarkGroups
        let currentGroupIDs = Set(currentGroups.map { $0.id })
        let newGroupIDs = Set(newGroups.map { $0.id })
        let deletedGroupIDs = currentGroupIDs.subtracting(newGroupIDs)

        var allBookmarks = bookmarks
        let orphanedBookmarks = allBookmarks.filter { bm in
            guard let gid = bm.groupID else { return false }
            return deletedGroupIDs.contains(gid)
        }

        let bookmarksChanged = !orphanedBookmarks.isEmpty
        if bookmarksChanged {
            allBookmarks = migrateDeletedGroupBookmarks(
                deletedGroupIDs: deletedGroupIDs,
                from: currentGroups,
                in: allBookmarks
            )
        }

        let groupsChanged = (currentGroups != newGroups)
        guard groupsChanged || bookmarksChanged else { return }

        let originalBookmarks = bookmarks
        let originalGroups = bookmarkGroups

        do {
            if bookmarksChanged {
                try encodeUserDefaultsObjects(allBookmarks, key: UserDefaultsKeys.bookmarks)
            }
            if groupsChanged {
                try encodeUserDefaultsObjects(newGroups, key: UserDefaultsKeys.bookmarkGroups)
            }
        } catch {
            try? encodeUserDefaultsObjects(originalBookmarks, key: UserDefaultsKeys.bookmarks)
            try? encodeUserDefaultsObjects(originalGroups, key: UserDefaultsKeys.bookmarkGroups)
            Logger.error("Failed to replace bookmark groups: \(error)")
            return
        }

        if bookmarksChanged {
            NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
        }
        if groupsChanged {
            NotificationCenter.default.post(name: .bookmarkGroupsDidChange, object: self)
        }
    }

    private func migrateDeletedGroupBookmarks(
        deletedGroupIDs: Set<UUID>,
        from currentGroups: [BookmarkGroup],
        in allBookmarks: [Bookmark]
    ) -> [Bookmark] {
        let existingUngrouped = allBookmarks
            .filter { $0.groupID == nil }
            .sorted { $0.sortOrder < $1.sortOrder }

        let survivingBookmarks = allBookmarks.filter { bm in
            guard let gid = bm.groupID else { return false }
            return !deletedGroupIDs.contains(gid)
        }

        let orderedDeletedGroups = currentGroups.filter { deletedGroupIDs.contains($0.id) }
        var movedBookmarks: [Bookmark] = []
        for group in orderedDeletedGroups {
            let bookmarksInDeletedGroup = allBookmarks
                .filter { $0.groupID == group.id }
                .sorted { $0.sortOrder < $1.sortOrder }
            movedBookmarks.append(contentsOf: bookmarksInDeletedGroup)
        }

        let knownDeletedIDs = Set(orderedDeletedGroups.map(\.id))
        let otherOrphanedIDs = deletedGroupIDs.subtracting(knownDeletedIDs)
        if !otherOrphanedIDs.isEmpty {
            let otherOrphanedBookmarks = allBookmarks
                .filter { bm in bm.groupID.map(otherOrphanedIDs.contains) == true }
                .sorted { $0.sortOrder < $1.sortOrder }
            movedBookmarks.append(contentsOf: otherOrphanedBookmarks)
        }

        for bm in movedBookmarks {
            bm.groupID = nil
        }

        let combinedUngrouped = existingUngrouped + movedBookmarks
        for (idx, bm) in combinedUngrouped.enumerated() {
            bm.sortOrder = idx
        }

        return survivingBookmarks + combinedUngrouped
    }

    // MARK: - Bookmarks

    public var bookmarks: [Bookmark] {
        get {
            return decodeUserDefaultsObjects(type: [Bookmark].self, key: UserDefaultsKeys.bookmarks) ?? []
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.bookmarks)
            } catch {
                Logger.error("Failed to persist bookmarks: \(error)")
            }
        }
    }

    public var favoritedBookmarks: [Bookmark] {
        bookmarks.filter { $0.isFavorite }
    }

    public func bookmarksInGroup(_ bookmarkGroup: BookmarkGroup?) -> [Bookmark] {
        let id = bookmarkGroup?.id ?? nil
        return bookmarks.filter { $0.groupID == id }.sorted { $0.sortOrder < $1.sortOrder }
    }

    public func add(_ bookmark: Bookmark, to group: BookmarkGroup? = nil) {
        add(bookmark, to: group, index: .max)
    }

    // swiftlint:disable for_where

    public func checkForDuplicates(bookmark: Bookmark) -> Bool {
        for candidate in bookmarks {
            if bookmark.isEqualish(candidate) {
                return true
            }
        }
        return false
    }

    // swiftlint:enable for_where

    private func groupUpdateForAdd(_ group: BookmarkGroup?) -> (original: [BookmarkGroup], updated: [BookmarkGroup])? {
        guard let group else { return nil }
        let original = bookmarkGroups
        var updated = original
        if let existingIndex = updated.firstIndex(where: { $0.id == group.id }) {
            guard updated[existingIndex] != group else { return nil }
            updated[existingIndex] = group
            return (original, updated)
        }
        updated.append(group)
        return (original, updated)
    }

    private func isNoOpBookmarkAdd(_ bookmark: Bookmark, newGroupID: UUID?, index: Int, allExisting: [Bookmark]) -> Bool {
        guard let stored = allExisting.first(where: { $0.id == bookmark.id }),
              stored.groupID == newGroupID,
              stored.isEqual(bookmark) else {
            return false
        }
        let currentGroup = allExisting
            .filter { $0.groupID == newGroupID }
            .sorted { $0.sortOrder < $1.sortOrder }
        let currentIndex = currentGroup.firstIndex(where: { $0.id == bookmark.id })
        let maxIndex = max(0, currentGroup.count - 1)
        let targetClampedIndex = max(0, min(index, maxIndex))
        return currentIndex == targetClampedIndex
    }

    private func reorderedBookmarksForAdd(
        allExisting: [Bookmark],
        bookmark: Bookmark,
        newGroupID: UUID?,
        oldGroupID: UUID?,
        index: Int
    ) -> [Bookmark] {
        var all = allExisting.filter { $0.id != bookmark.id }
        var destination = all
            .filter { $0.groupID == newGroupID }
            .sorted { $0.sortOrder < $1.sortOrder }
        let clampedIndex = max(0, min(index, destination.count))
        destination.insert(bookmark, at: clampedIndex)
        for (idx, elt) in destination.enumerated() {
            elt.sortOrder = idx
        }

        let destinationIDs = Set(destination.map(\.id))
        all.removeAll { destinationIDs.contains($0.id) }
        all.append(contentsOf: destination)

        if oldGroupID != newGroupID {
            let remaining = all
                .filter { $0.groupID == oldGroupID }
                .sorted { $0.sortOrder < $1.sortOrder }
            for (idx, elt) in remaining.enumerated() {
                elt.sortOrder = idx
            }
        }
        return all
    }

    public func add(_ bookmark: Bookmark, to group: BookmarkGroup?, index: Int) {
        let oldGroupID = bookmark.groupID
        let newGroupID = group?.id
        let groupUpdate = groupUpdateForAdd(group)
        // Decode once, mutate in memory, encode once. The previous loop called
        // `bookmarks` get/set (full plist round-trip) per row, which froze the
        // UI for several seconds with a dozen bookmarks. See #548.
        let allExisting = bookmarks

        if groupUpdate == nil && isNoOpBookmarkAdd(bookmark, newGroupID: newGroupID, index: index, allExisting: allExisting) {
            return
        }

        let originalGroupID = bookmark.groupID
        let originalSortOrder = bookmark.sortOrder
        bookmark.groupID = newGroupID

        let all = reorderedBookmarksForAdd(
            allExisting: allExisting,
            bookmark: bookmark,
            newGroupID: newGroupID,
            oldGroupID: oldGroupID,
            index: index
        )

        var wroteGroups = false
        do {
            if let groupUpdate {
                try encodeUserDefaultsObjects(groupUpdate.updated, key: UserDefaultsKeys.bookmarkGroups)
                wroteGroups = true
            }
            try encodeUserDefaultsObjects(all, key: UserDefaultsKeys.bookmarks)
        } catch {
            if let groupUpdate, wroteGroups {
                try? userDefaults.encodeUserDefaultsObjects(groupUpdate.original, key: UserDefaultsKeys.bookmarkGroups)
            }
            bookmark.groupID = originalGroupID
            bookmark.sortOrder = originalSortOrder
            Logger.error("Failed to persist bookmark add: \(error)")
            return
        }

        if groupUpdate != nil {
            NotificationCenter.default.post(name: .bookmarkGroupsDidChange, object: self)
        }
        NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
    }

    public func setPinned(_ isPinned: Bool, for bookmark: Bookmark) {
        let allBookmarks = bookmarks
        guard let index = allBookmarks.firstIndex(where: { $0.id == bookmark.id }) else { return }
        guard allBookmarks[index].isPinned != isPinned else { return }

        for b in allBookmarks where b.id == bookmark.id {
            b.isPinned = isPinned
        }

        do {
            try encodeUserDefaultsObjects(allBookmarks, key: UserDefaultsKeys.bookmarks)
        } catch {
            Logger.error("Failed to persist pinned state: \(error)")
            return
        }

        // Keep the caller's instance in step. `bookmarks`' getter decodes fresh
        // objects, so the one the caller is holding is a different instance than
        // the one just written — without this its `isPinned` would still read
        // stale to whoever kept a reference.
        bookmark.isPinned = isPinned
        NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
    }

    public func update(_ bookmark: Bookmark) {
        var all = bookmarks
        guard let index = all.firstIndex(where: { $0.id == bookmark.id }) else { return }

        bookmark.groupID = all[index].groupID
        bookmark.sortOrder = all[index].sortOrder
        all[index] = bookmark

        do {
            try encodeUserDefaultsObjects(all, key: UserDefaultsKeys.bookmarks)
        } catch {
            Logger.error("Failed to persist bookmark update: \(error)")
            return
        }

        NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
    }

    public func delete(bookmark: Bookmark) {
        var all = bookmarks
        guard let stored = all.first(where: { $0.id == bookmark.id }) else { return }
        let groupID = stored.groupID
        all.removeAll { $0.id == bookmark.id }

        let remaining = all
            .filter { $0.groupID == groupID }
            .sorted { $0.sortOrder < $1.sortOrder }
        for (idx, elt) in remaining.enumerated() {
            elt.sortOrder = idx
        }

        do {
            try encodeUserDefaultsObjects(all, key: UserDefaultsKeys.bookmarks)
        } catch {
            Logger.error("Failed to persist bookmark deletion: \(error)")
            return
        }

        NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
    }

    /// Finds the specified `Bookmark` by `id` or returns the `defaultValue`. Useful for upserts and the like.
    /// - Parameter id: The unique identifier of the `Bookmark` you want to find.
    /// - Parameter defaultValue: A `Bookmark` to replace if a match is not found for `id`.
    func findBookmark(id: UUID, defaultValue: Bookmark) -> Bookmark {
        findBookmark(id: id) ?? defaultValue
    }

    /// Finds the `Bookmark` with a matching `id` if it exists.
    /// - Parameter id: The unique identifier for which to search in existing bookmarks.
    public func findBookmark(id: UUID) -> Bookmark? {
        bookmarks.first { $0.id == id }
    }

    public func findBookmark(stopID: StopID) -> Bookmark? {
        bookmarks.first { $0.stopID == stopID }
    }

    public func findBookmarks(matching searchText: String) -> [Bookmark] {
        let cleanedText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return bookmarks.filter { $0.matchesQuery(cleanedText) }
    }

    public func findBookmarks(in region: Region?) -> [Bookmark] {
        guard let region = region else { return [] }
        return bookmarks.filter { $0.regionIdentifier == region.regionIdentifier }
    }

    private func updateBookmarksWithStop(_ stop: Stop, region: Region) {
        let matchingBookmarks = bookmarks.filter { $0.stopID == stop.id && $0.regionIdentifier == region.regionIdentifier}
        for bookmark in matchingBookmarks {
            bookmark.stop = stop
            upsert(bookmark: bookmark)
        }
    }

    // MARK: - Recent Stops

    public var recentStops: [Stop] {
        get {
            return decodeUserDefaultsObjects(type: [Stop].self, key: UserDefaultsKeys.recentStops) ?? []
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.recentStops)
            } catch {
                Logger.error("Failed to persist recentStops: \(error)")
            }
        }
    }

    public func addRecentStop(_ stop: Stop, region: Region) {
        var recentStops = self.recentStops

        updateBookmarksWithStop(stop, region: region)

        // A stop's identity is its `id`. `firstIndex(of:)` would compare every
        // field `Stop.isEqual` covers — route list, name, code, coordinates — so
        // the same stop re-fetched after any server-side change wouldn't match
        // the stored copy and would be appended a second time under one id.
        // Bookmarks already identify by id (see `add(_:to:index:)`, which looks
        // up `findBookmark(id:)`); recents now do too.
        //
        // `removeAll` rather than removing the first match: a store that already
        // accumulated duplicates before this fix heals the next time the user
        // views that stop, instead of shedding one copy per visit.
        recentStops.removeAll { $0.id == stop.id }
        recentStops.insert(stop, at: 0)

        if recentStops.count > maximumRecentStopsCount {
            self.recentStops = Array(recentStops[0..<maximumRecentStopsCount])
        }
        else {
            self.recentStops = recentStops
        }
    }

    public func deleteAllRecentStops() {
        recentStops.removeAll()
    }

    /// Identifies the stop by `id`, like `addRecentStop`. The instance a list
    /// hands back on swipe-to-delete was decoded from the store, but the caller
    /// may equally pass a freshly-fetched copy whose fields have since drifted;
    /// matching on full equality would silently delete nothing.
    public func delete(recentStop: Stop) {
        recentStops.removeAll { $0.id == recentStop.id }
    }

    public var maximumRecentStopsCount: Int {
        return 20
    }

    public func findRecentStops(matching searchText: String) -> [Stop] {
        let cleanedText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return recentStops.filter { $0.matchesQuery(cleanedText) }
    }

    public func recentStops(in region: Region?) -> [Stop] {
        guard let region = region else { return [] }

        // Deduped by `id`, keeping the most recent occurrence. `addRecentStop`
        // prevents duplicates going in, but stores written before it identified
        // stops by id can already hold two entries for one stop — and callers
        // key their list rows off `id`, where a repeat is undefined behaviour
        // rather than a cosmetic issue. This makes such a store render
        // correctly now instead of only after the user revisits each stop.
        var seen = Set<StopID>()
        return recentStops
            .filter { $0.regionIdentifier == region.regionIdentifier }
            .filter { seen.insert($0.id).inserted }
    }

    // MARK: - Recent Map Items

    public var recentMapItems: [MKMapItem] {
        get {
            guard let data = userDefaults.data(forKey: UserDefaultsKeys.recentMapItems) else {
                return []
            }

            do {
                let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
                unarchiver.requiresSecureCoding = true
                guard let items = unarchiver.decodeObject(of: [NSArray.self, MKMapItem.self], forKey: NSKeyedArchiveRootObjectKey) as? [MKMapItem] else {
                    return []
                }
                return items
            } catch {
                Logger.error("Unable to decode recent map items: \(error)")
                return []
            }
        }
        set {
            let archiver = NSKeyedArchiver(requiringSecureCoding: true)
            archiver.encode(newValue, forKey: NSKeyedArchiveRootObjectKey)
            let data = archiver.encodedData
            userDefaults.set(data, forKey: UserDefaultsKeys.recentMapItems)
        }
    }

    public func addRecentMapItem(_ mapItem: MKMapItem) {
        var items = self.recentMapItems

        // Remove duplicate if it exists (same location)
        items.removeAll { existingItem in
            guard let existingLocation = existingItem.placemark.location,
                  let newLocation = mapItem.placemark.location else {
                return false
            }
            // Consider items within 10 meters as duplicates
            return existingLocation.distance(from: newLocation) < 10
        }

        // Insert at the beginning
        items.insert(mapItem, at: 0)

        // Trim to maximum count
        if items.count > maximumRecentMapItemsCount {
            items = Array(items.prefix(maximumRecentMapItemsCount))
        }

        self.recentMapItems = items
    }

    public func deleteAllRecentMapItems() {
        userDefaults.removeObject(forKey: UserDefaultsKeys.recentMapItems)
    }

    public var maximumRecentMapItemsCount: Int {
        return 10
    }

    // MARK: - Alarms

    public func deleteExpiredAlarms() {
        let now = Date()

        for a in alarms {
            if a.tripDate == nil {
                delete(alarm: a)
            }
            else if let tripDate = a.tripDate, tripDate < now {
                delete(alarm: a)
            }
        }
    }

    public var alarms: [Alarm] {
        get {
            return decodeUserDefaultsObjects(type: [Alarm].self, key: UserDefaultsKeys.alarms) ?? []
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.alarms)
            } catch {
                Logger.error("Failed to persist alarms: \(error)")
            }
        }
    }

    public func add(alarm: Alarm) {
        alarms.append(alarm)
    }

    public func delete(alarm: Alarm) {
        // Match on `url` — the stable server-side identifier for the alarm. Full
        // `Alarm` equality is now date-precision-safe (see Alarm.isEqual), but `url`
        // is still the right notion of identity here: two alarms with the same URL
        // are the same alarm regardless of any other field drift.
        let matches = alarms.filter { $0.url == alarm.url }
        if matches.count > 1 {
            Logger.warn("delete(alarm:) found \(matches.count) alarms sharing url \(alarm.url) — removing all.")
        }
        alarms.removeAll { $0.url == alarm.url }
    }

    // MARK: - Proximity Alerts

    public var proximityAlerts: [ProximityAlert] {
        get {
            return decodeUserDefaultsObjects(type: [ProximityAlert].self, key: UserDefaultsKeys.proximityAlerts) ?? []
        }
        set {
            persistProximityAlerts(newValue)
        }
    }

    /// Persists the given proximity-alert list to `UserDefaults`.
    ///
    /// - Returns: `true` when the write succeeds; `false` when encoding or
    ///   storage fails (the error is logged and the stored value is unchanged).
    @discardableResult
    private func persistProximityAlerts(_ alerts: [ProximityAlert]) -> Bool {
        do {
            try encodeUserDefaultsObjects(alerts, key: UserDefaultsKeys.proximityAlerts)
            return true
        } catch {
            Logger.error("Failed to persist proximityAlerts: \(error)")
            return false
        }
    }

    @discardableResult
    public func add(proximityAlert: ProximityAlert) -> Bool {
        var alerts = proximityAlerts
        alerts.append(proximityAlert)
        guard persistProximityAlerts(alerts) else { return false }
        NotificationCenter.default.post(name: .proximityAlertsDidChange, object: self)
        return true
    }

    @discardableResult
    public func delete(proximityAlert: ProximityAlert) -> Bool {
        var alerts = proximityAlerts
        alerts.removeAll { $0 == proximityAlert }
        guard persistProximityAlerts(alerts) else { return false }
        NotificationCenter.default.post(name: .proximityAlertsDidChange, object: self)
        return true
    }

    @discardableResult
    public func deleteAllProximityAlerts() -> Bool {
        guard persistProximityAlerts([]) else { return false }
        NotificationCenter.default.post(name: .proximityAlertsDidChange, object: self)
        return true
    }

    public func deleteExpiredProximityAlerts() {
        let current = proximityAlerts
        let filtered = current.filter { !$0.isExpired }
        guard filtered.count != current.count else { return }
        guard persistProximityAlerts(filtered) else { return }
        NotificationCenter.default.post(name: .proximityAlertsDidChange, object: self)
    }

    // MARK: - Survey Tracking

    public func markSurveyCompleted(surveyId: Int, userIdentifier: String) {
        let completedSurvey = CompletedSurvey(surveyId: surveyId, userIdentifier: userIdentifier)
        var completedSurveys = self.completedSurveys

        // Remove any existing completion record for this survey and user
        completedSurveys.removeAll { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }

        // Add the new completion record
        completedSurveys.append(completedSurvey)

        self.completedSurveys = completedSurveys

        // Also remove from "for later" if it exists
        var surveysForLater = self.surveysForLater
        surveysForLater.removeAll { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }
        self.surveysForLater = surveysForLater
    }

    public func isSurveyCompleted(surveyId: Int, userIdentifier: String) -> Bool {
        return completedSurveys.contains { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }
    }

    public func markSurveyForLater(surveyId: Int, userIdentifier: String) {
        let surveyForLater = SurveyForLater(
            surveyId: surveyId,
            userIdentifier: userIdentifier,
            appLaunchCountWhenMarked: appLaunchCount
        )

        var surveysForLater = self.surveysForLater

        // Remove any existing "for later" record for this survey and user
        surveysForLater.removeAll { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }

        // Add the new "for later" record
        surveysForLater.append(surveyForLater)

        self.surveysForLater = surveysForLater
    }

    public func isSurveyMarkedForLater(surveyId: Int, userIdentifier: String) -> Bool {
        return surveysForLater.contains { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }
    }

    public func shouldShowSurveyLater(surveyId: Int, userIdentifier: String) -> Bool {
        guard let surveyForLater = surveysForLater.first(where: { $0.surveyId == surveyId && $0.userIdentifier == userIdentifier }) else {
            return false
        }

        // Show survey again after 3, 6, 9, 12, etc. app launches
        let launchesSinceMarked = appLaunchCount - surveyForLater.appLaunchCountWhenMarked
        return launchesSinceMarked > 0 && launchesSinceMarked % 3 == 0
    }

    public var surveyUserIdentifier: String {
        get {
            if let existingIdentifier = userDefaults.string(forKey: UserDefaultsKeys.surveyUserIdentifier) {
                return existingIdentifier
            } else {
                // Generate a new UUID for the user
                let newIdentifier = UUID().uuidString
                userDefaults.set(newIdentifier, forKey: UserDefaultsKeys.surveyUserIdentifier)
                return newIdentifier
            }
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.surveyUserIdentifier)
        }
    }

    public func incrementAppLaunchCount() {
        let currentCount = appLaunchCount
        userDefaults.set(currentCount + 1, forKey: UserDefaultsKeys.appLaunchCount)
    }

    public var appLaunchCount: Int {
        return userDefaults.integer(forKey: UserDefaultsKeys.appLaunchCount)
    }

    public var isSurveyEnabled: Bool {
        get {
            // Default to true if never set
            if userDefaults.object(forKey: UserDefaultsKeys.isSurveyEnabled) == nil {
                return true
            }
            return userDefaults.bool(forKey: UserDefaultsKeys.isSurveyEnabled)
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.isSurveyEnabled)
        }
    }

    public var nextSurveyReminderDate: Date? {
        get {
            return userDefaults.object(forKey: UserDefaultsKeys.nextSurveyReminderDate) as? Date
        }
        set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.nextSurveyReminderDate)
        }
    }

    public var alwaysShowSurveysOnStops: Bool {
        get { userDefaults.bool(forKey: UserDefaultsKeys.alwaysShowSurveysOnStops) }
        set { userDefaults.set(newValue, forKey: UserDefaultsKeys.alwaysShowSurveysOnStops) }
    }

    // MARK: - Survey Tracking Private Properties

    private var completedSurveys: [CompletedSurvey] {
        get {
            return decodeUserDefaultsObjects(type: [CompletedSurvey].self, key: UserDefaultsKeys.completedSurveys) ?? []
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.completedSurveys)
            } catch {
                Logger.error("Failed to persist completedSurveys: \(error)")
            }
        }
    }

    private var surveysForLater: [SurveyForLater] {
        get {
            return decodeUserDefaultsObjects(type: [SurveyForLater].self, key: UserDefaultsKeys.surveysForLater) ?? []
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.surveysForLater)
            } catch {
                Logger.error("Failed to persist surveysForLater: \(error)")
            }
        }
    }

    // MARK: - Stop Preferences

    public func set(stopPreferences: StopPreferences, stop: Stop, region: Region) {
        let key = stopPreferencesKey(id: stop.id, region: region)
        self.stopPreferences[key] = stopPreferences
    }

    public func preferences(stopID: StopID, region: Region) -> StopPreferences {
        let prefs = stopPreferences
        let key = stopPreferencesKey(id: stopID, region: region)
        return prefs[key] ?? StopPreferences()
    }

    public func hasPreferences(stopID: StopID, region: Region) -> Bool {
        stopPreferences[stopPreferencesKey(id: stopID, region: region)] != nil
    }

    private func stopPreferencesKey(id: String, region: Region) -> String {
        "\(region.regionIdentifier)_\(id)"
    }

    private var stopPreferences: [String: StopPreferences] {
        get {
            return decodeUserDefaultsObjects(type: [String: StopPreferences].self, key: UserDefaultsKeys.stopPreferences) ?? [:]
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.stopPreferences)
            } catch {
                Logger.error("Failed to persist stopPreferences: \(error)")
            }
        }
    }

    // MARK: - View State/Last Selected Tab

    public var lastSelectedView: SelectedTab {
        get {
            guard userDefaults.contains(key: UserDefaultsKeys.lastSelectedView) else {
                return .map
            }
            let raw = userDefaults.integer(forKey: UserDefaultsKeys.lastSelectedView)
            guard let tab = SelectedTab(rawValue: raw) else {
                Logger.warn("Invalid SelectedTab raw value \(raw) in UserDefaults. Falling back to .map.")
                return .map
            }
            return tab
        }
        set {
            userDefaults.set(newValue.rawValue, forKey: UserDefaultsKeys.lastSelectedView)
        }
    }

    // MARK: - Service Alerts

    public func isUnread(serviceAlert: ServiceAlert) -> Bool {
        readAlerts[serviceAlert.id] ?? true
    }

    public func markRead(serviceAlert: ServiceAlert) {
        readAlerts[serviceAlert.id] = false
    }

    private var readAlerts: [String: Bool] {
        get {
            return decodeUserDefaultsObjects(type: [String: Bool].self, key: UserDefaultsKeys.readServiceAlerts) ?? [:]
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.readServiceAlerts)
            } catch {
                Logger.error("Failed to persist readServiceAlerts: \(error)")
            }
        }
    }

    // MARK: - Trip Planning

    public func isTripPlanningEnabled(for region: Region) -> Bool {
        let key = tripPlanningKey(for: region)
        return tripPlanningSettings[key] ?? true  // Default to enabled for OTP-supported regions
    }

    public func setTripPlanningEnabled(_ enabled: Bool, for region: Region) {
        let key = tripPlanningKey(for: region)
        tripPlanningSettings[key] = enabled
    }

    private func tripPlanningKey(for region: Region) -> String {
        return "\(region.regionIdentifier)_trip_planning"
    }

    private var tripPlanningSettings: [String: Bool] {
        get {
            return decodeUserDefaultsObjects(type: [String: Bool].self, key: UserDefaultsKeys.tripPlanningEnabled) ?? [:]
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.tripPlanningEnabled)
            } catch {
                Logger.error("Failed to persist tripPlanningEnabled: \(error)")
            }
        }
    }

    // MARK: - Vehicle Feed Agency Filters

    public func isAgencyEnabledForVehicleFeed(agencyID: String) -> Bool {
        return !disabledVehicleFeedAgencyIDs.contains(agencyID)
    }

    public func setAgencyEnabledForVehicleFeed(_ enabled: Bool, agencyID: String) {
        var disabled = disabledVehicleFeedAgencyIDs
        if enabled {
            disabled.remove(agencyID)
        } else {
            disabled.insert(agencyID)
        }
        disabledVehicleFeedAgencyIDs = disabled
    }

    public var disabledVehicleFeedAgencyIDs: Set<String> {
        get {
            let array = userDefaults.stringArray(forKey: UserDefaultsKeys.disabledVehicleFeedAgencies) ?? []
            return Set(array)
        }
        set {
            userDefaults.set(Array(newValue), forKey: UserDefaultsKeys.disabledVehicleFeedAgencies)
        }
    }

    public func setAllAgenciesEnabledForVehicleFeed(_ enabled: Bool, agencyIDs: [String]) {
        // An empty agency list is a no-op: it means the agencies for the
        // current region never loaded, and the old "clear all" behaviour wiped
        // every region's choices.
        if enabled {
            disabledVehicleFeedAgencyIDs = disabledVehicleFeedAgencyIDs.subtracting(agencyIDs)
        } else {
            disabledVehicleFeedAgencyIDs = disabledVehicleFeedAgencyIDs.union(agencyIDs)
        }
    }

    // MARK: - Walking Speed

    public var walkingSpeedMetersPerSecond: Double {
        get {
            let stored = userDefaults.double(forKey: UserDefaultsKeys.walkingSpeedMetersPerSecond)
            return min(max(stored, WalkingSpeed.validRange.lowerBound), WalkingSpeed.validRange.upperBound)
        }
        set {
            let clamped = min(max(newValue, WalkingSpeed.validRange.lowerBound), WalkingSpeed.validRange.upperBound)
            userDefaults.set(clamped, forKey: UserDefaultsKeys.walkingSpeedMetersPerSecond)
        }
    }

    public var walkingSpeedSource: WalkingSpeedSource {
        get {
            WalkingSpeedSource(rawValue: userDefaults.integer(forKey: UserDefaultsKeys.walkingSpeedSource)) ?? .manual
        }
        set {
            userDefaults.set(newValue.rawValue, forKey: UserDefaultsKeys.walkingSpeedSource)
        }
    }

    // MARK: - Bike Mode

    public var bikeModeEnabled: Bool {
        get { userDefaults.bool(forKey: UserDefaultsKeys.bikeModeEnabled) }
        set { userDefaults.set(newValue, forKey: UserDefaultsKeys.bikeModeEnabled) }
    }

    /// Reads clamp into BikeSpeed.validRange. Stored values below the 2.0 floor
    /// from the earlier 1.0 range read back as 2.0 without changing the stored
    /// value or the source. The next successful speed sync overwrites them.
    public var bikeSpeedMetersPerSecond: Double {
        get {
            let stored = userDefaults.double(forKey: UserDefaultsKeys.bikeSpeedMetersPerSecond)
            return min(max(stored, BikeSpeed.validRange.lowerBound), BikeSpeed.validRange.upperBound)
        }
        set {
            let clamped = min(max(newValue, BikeSpeed.validRange.lowerBound), BikeSpeed.validRange.upperBound)
            userDefaults.set(clamped, forKey: UserDefaultsKeys.bikeSpeedMetersPerSecond)
        }
    }

    public var bikeSpeedSource: BikeSpeedSource {
        get {
            BikeSpeedSource(rawValue: userDefaults.integer(forKey: UserDefaultsKeys.bikeSpeedSource)) ?? .manual
        }
        set {
            userDefaults.set(newValue.rawValue, forKey: UserDefaultsKeys.bikeSpeedSource)
        }
    }

    // MARK: - Alarm Lead Time

    public var defaultAlarmLeadTimeMinutes: Int {
        UserDataStoreDefaults.alarmLeadTimeMinutes
    }

    // MARK: - Private Helpers

    private func upsert(bookmark: Bookmark) {
        if let existing = findBookmark(id: bookmark.id), let index = bookmarks.firstIndex(of: existing) {
            bookmarks.remove(at: index)
            bookmarks.insert(bookmark, at: index)
        }
        else {
            bookmarks.append(bookmark)
        }
    }

    /// Decodes arrays of `Decodable` objects stored in user defaults.
    ///
    /// - Parameter type: the type of the object to be decoded. For example, `Bookmark.self` or `Stop.self`.
    /// - Parameter key: The user defaults key that corresponds to the data type.
    /// - Returns: An array of objects of type `T`.
    ///
    /// - Note: If an error is encountered while decoding the array, a message will be printed to the console and an empty array returned.
    private func decodeUserDefaultsObjects<T>(type: T.Type, key: String) -> T? where T: Decodable {
        do {
            let obj = try userDefaults.decodeUserDefaultsObjects(type: T.self, key: key)
            return obj
        }
        catch let error {
            Logger.error("Unable to decode \(key): \(error)")
            return nil
        }
    }

    /// Encodes an array of `Encodable` objects and stores them in user defaults.
    /// - Parameter objects: An `Encodable` object (or an array of them). For example, bookmarks.
    /// - Parameter key: The user defaults key that corresponds to the data being saved.
    private func encodeUserDefaultsObjects<T>(_ object: T, key: String) throws where T: Encodable {
        #if DEBUG
        if let simulatedPersistenceError,
           simulatedPersistenceErrorKey == nil || simulatedPersistenceErrorKey == key {
            throw simulatedPersistenceError
        }
        #endif
        try userDefaults.encodeUserDefaultsObjects(object, key: key)
    }
}
