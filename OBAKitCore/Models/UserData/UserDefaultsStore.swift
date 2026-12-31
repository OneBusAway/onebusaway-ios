//
//  UserDefaultsStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// `UserDefaults`-backed implementation of `UserDataStore` and `StopPreferencesStore`.
/// Domain-specific conformances are implemented in focused extensions across `Models/UserData/`.
@objc(OBAUserDefaultsStore)
public class UserDefaultsStore: NSObject, UserDataStore, StopPreferencesStore {

    let userDefaults: UserDefaults

    enum UserDefaultsKeys {
        static let alarms = "UserDataStore.alarms"
        static let bookmarks = "UserDataStore.bookmarks"
        static let bookmarkGroups = "UserDataStore.bookmarkGroups"
        static let debugMode = "UserDataStore.debugMode"
        static let proximityAlerts = "UserDataStore.proximityAlerts"
        static let disabledVehicleFeedAgencies = "UserDataStore.disabledVehicleFeedAgencies"
        static let lastSelectedView = "UserDataStore.lastSelectedView"
        static let readServiceAlerts = "UserDataStore.readServiceAlerts"
        static let recentRoutes = "UserDataStore.recentRoutes"
        static let recentStops = "UserDataStore.recentStops"
        static let recentMapItems = "UserDataStore.recentMapItems"
        static let savedRoutes = "UserDataStore.savedRoutes"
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
        static let tripDelayThresholds = "UserDataStore.tripDelayThresholds"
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

    // MARK: - Persistence Helpers

    /// Decodes `Decodable` objects stored in user defaults.
    ///
    /// - Parameter type: The type of the object to be decoded. For example, `[Bookmark].self` or `[Stop].self`.
    /// - Parameter key: The user defaults key that corresponds to the data type.
    /// - Returns: The decoded value, or `nil` if decoding fails or no value is stored.
    func decodeUserDefaultsObjects<T>(type: T.Type, key: String) -> T? where T: Decodable {
        do {
            return try userDefaults.decodeUserDefaultsObjects(type: T.self, key: key)
        } catch {
            Logger.error("Unable to decode \(key): \(error)")
            return nil
        }
    }

    /// One element of a stored list, `nil` when it can't be read.
    private struct StoredElement<Element: Decodable>: Decodable {
        let element: Element?

        init(from decoder: Decoder) throws {
            do {
                element = try Element(from: decoder)
            } catch {
                Logger.error("Skipping a stored \(Element.self) that can't be read: \(error)")
                element = nil
            }
        }
    }

    /// Decodes a stored list, leaving out the elements that can't be read.
    ///
    /// Decoding `[Element]` whole would lose every element to a single bad one,
    /// for good once the next change is written.
    func decodeReadableElements<Element: Decodable>(of type: Element.Type, key: String) -> [Element] {
        let stored = decodeUserDefaultsObjects(type: [StoredElement<Element>].self, key: key) ?? []
        return stored.compactMap(\.element)
    }

    /// Encodes an `Encodable` object and stores it in user defaults.
    /// - Parameter object: An `Encodable` object (or an array/dictionary of them).
    /// - Parameter key: The user defaults key that corresponds to the data being saved.
    func encodeUserDefaultsObjects<T>(_ object: T, key: String) throws where T: Encodable {
        #if DEBUG
        if let simulatedPersistenceError,
           simulatedPersistenceErrorKey == nil || simulatedPersistenceErrorKey == key {
            throw simulatedPersistenceError
        }
        #endif
        try userDefaults.encodeUserDefaultsObjects(object, key: key)
    }

    /// Encodes and stores `object`, logging on failure instead of throwing.
    func persistUserDefaultsObjects<T: Encodable>(_ object: T, key: String, label: String) {
        do {
            try encodeUserDefaultsObjects(object, key: key)
        } catch {
            Logger.error("Failed to persist \(label): \(error)")
        }
    }
}
