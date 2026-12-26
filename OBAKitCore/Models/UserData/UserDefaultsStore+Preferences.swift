//
//  UserDefaultsStore+Preferences.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit

// MARK: - UserDefaultsStore + Preferences, Alerts, Alarms & Travel Speed

extension UserDefaultsStore {

    // MARK: - Debug Mode

    public var debugMode: Bool {
        get { userDefaults.bool(forKey: UserDefaultsKeys.debugMode) }
        set { userDefaults.set(newValue, forKey: UserDefaultsKeys.debugMode) }
    }

    // MARK: - Stop UI Reduced Colors

    public var stopUIReducedColors: Bool {
        get { userDefaults.bool(forKey: UserDefaultsKeys.stopUIReducedColors) }
        set { userDefaults.set(newValue, forKey: UserDefaultsKeys.stopUIReducedColors) }
    }

    // MARK: - Compact Stop / Trip Mode

    public var stopTripCompactMode: Bool {
        get { userDefaults.bool(forKey: UserDefaultsKeys.stopTripCompactMode) }
        set { userDefaults.set(newValue, forKey: UserDefaultsKeys.stopTripCompactMode) }
    }

    // MARK: - Transfer Trip Highlight

    public var highlightTransferTrip: Bool {
        get { userDefaults.bool(forKey: UserDefaultsKeys.highlightTransferTrip) }
        set { userDefaults.set(newValue, forKey: UserDefaultsKeys.highlightTransferTrip) }
    }

    // MARK: - Trip Delay Colors

    public var tripDelayThresholds: TripDelayThresholds {
        get {
            guard let values = userDefaults.array(forKey: UserDefaultsKeys.tripDelayThresholds) as? [Int],
                  values.count == 2 else { return TripDelayThresholds() }
            return TripDelayThresholds(yellow: values[0], red: values[1])
        }
        set {
            userDefaults.set([newValue.yellow, newValue.red], forKey: UserDefaultsKeys.tripDelayThresholds)
        }
    }

    // MARK: - Region Time Zone Display

    public var showRegionTimeZone: Bool {
        get { userDefaults.bool(forKey: UserDefaultsKeys.showRegionTimeZone) }
        set { userDefaults.set(newValue, forKey: UserDefaultsKeys.showRegionTimeZone) }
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
        10
    }

    // MARK: - Alarms

    public func deleteExpiredAlarms() {
        let now = Date()

        for a in alarms {
            if a.tripDate == nil {
                delete(alarm: a)
            } else if let tripDate = a.tripDate, tripDate < now {
                delete(alarm: a)
            }
        }
    }

    public var alarms: [Alarm] {
        get {
            decodeUserDefaultsObjects(type: [Alarm].self, key: UserDefaultsKeys.alarms) ?? []
        }
        set {
            persistUserDefaultsObjects(newValue, key: UserDefaultsKeys.alarms, label: "alarms")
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

    /// A departure-type choice remembered just for this stop, or nil to use the app default.
    public func departureFilterOverride(stopID: StopID, region: Region) -> ArrivalDepartureFilter? {
        let key = departureFilterOverrideKey(stopID: stopID, region: region)
        return userDefaults.string(forKey: key).flatMap(ArrivalDepartureFilter.init(rawValue:))
    }

    public func setDepartureFilterOverride(_ filter: ArrivalDepartureFilter?, stopID: StopID, region: Region) {
        let key = departureFilterOverrideKey(stopID: stopID, region: region)
        userDefaults.set(filter?.rawValue, forKey: key)
    }

    private func departureFilterOverrideKey(stopID: StopID, region: Region) -> String {
        "\(UserDefaultsKeys.stopDepartureFilters).\(stopPreferencesKey(id: stopID, region: region))"
    }

    private func stopPreferencesKey(id: String, region: Region) -> String {
        "\(region.regionIdentifier)_\(id)"
    }

    private var stopPreferences: [String: StopPreferences] {
        get {
            decodeUserDefaultsObjects(type: [String: StopPreferences].self, key: UserDefaultsKeys.stopPreferences) ?? [:]
        }
        set {
            persistUserDefaultsObjects(newValue, key: UserDefaultsKeys.stopPreferences, label: "stopPreferences")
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
            decodeUserDefaultsObjects(type: [String: Bool].self, key: UserDefaultsKeys.readServiceAlerts) ?? [:]
        }
        set {
            persistUserDefaultsObjects(newValue, key: UserDefaultsKeys.readServiceAlerts, label: "readServiceAlerts")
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
        "\(region.regionIdentifier)_trip_planning"
    }

    private var tripPlanningSettings: [String: Bool] {
        get {
            decodeUserDefaultsObjects(type: [String: Bool].self, key: UserDefaultsKeys.tripPlanningEnabled) ?? [:]
        }
        set {
            persistUserDefaultsObjects(newValue, key: UserDefaultsKeys.tripPlanningEnabled, label: "tripPlanningEnabled")
        }
    }

    // MARK: - Vehicle Feed Agency Filters

    public func isAgencyEnabledForVehicleFeed(agencyID: String) -> Bool {
        !disabledVehicleFeedAgencyIDs.contains(agencyID)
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
            WalkingSpeed.clamped(userDefaults.double(forKey: UserDefaultsKeys.walkingSpeedMetersPerSecond))
        }
        set {
            userDefaults.set(WalkingSpeed.clamped(newValue), forKey: UserDefaultsKeys.walkingSpeedMetersPerSecond)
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
            BikeSpeed.clamped(userDefaults.double(forKey: UserDefaultsKeys.bikeSpeedMetersPerSecond))
        }
        set {
            userDefaults.set(BikeSpeed.clamped(newValue), forKey: UserDefaultsKeys.bikeSpeedMetersPerSecond)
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
}
