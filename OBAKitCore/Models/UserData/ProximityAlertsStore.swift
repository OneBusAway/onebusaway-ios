//
//  ProximityAlertsStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public extension Notification.Name {
    /// Posted whenever proximity alerts are added or deleted in the UserDataStore.
    static let proximityAlertsDidChange = Notification.Name("UserDataStore.proximityAlertsDidChange")
}

/// Repository protocol for managing stored stop proximity alerts.
@objc(OBAProximityAlertsStoreProtocol)
public protocol ProximityAlertsStoreProtocol: NSObjectProtocol {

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
}

// MARK: - UserDefaultsStore + Proximity Alerts

extension UserDefaultsStore {

    public var proximityAlerts: [ProximityAlert] {
        get {
            decodeUserDefaultsObjects(type: [ProximityAlert].self, key: UserDefaultsKeys.proximityAlerts) ?? []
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
}
