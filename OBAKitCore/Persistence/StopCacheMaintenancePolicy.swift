//
//  StopCacheMaintenancePolicy.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Tracks periodic stop-cache maintenance scheduling and launch-fallback state in `UserDefaults`.
///
/// Keeping scheduling anchors and completion timestamps in portable `OBAKitCore` lets both
/// ``CoreApplication`` (all platforms) and ``BackgroundMaintenanceHandler`` (iOS) share one
/// source of truth without sliding the `BGProcessingTask` window forward on repeated launches.
public enum StopCacheMaintenancePolicy {
    /// Minimum cadence between periodic background maintenance runs (24 hours).
    public static let maintenanceInterval: TimeInterval = 24 * 60 * 60

    /// Maximum age since the last successful maintenance run (or initial schedule) before
    /// `CoreApplication` runs a launch-time fallback prune (7 days), ensuring devices that
    /// rarely meet `BGProcessingTask` external-power conditions are still cleaned up.
    public static let launchFallbackInterval: TimeInterval = 7 * 86_400

    static let lastMaintenanceRunKey = "OBAKitCore.StopCacheMaintenancePolicy.lastMaintenanceRunAt"
    static let initialScheduleAnchorKey = "OBAKitCore.StopCacheMaintenancePolicy.initialScheduleAnchorAt"

    /// Returns the timestamp of the last successful stop-cache maintenance run, if any.
    public static func lastRunDate(in userDefaults: UserDefaults) -> Date? {
        userDefaults.object(forKey: lastMaintenanceRunKey) as? Date
    }

    /// Records a successful stop-cache maintenance completion and clears any initial schedule anchor.
    public static func recordSuccessfulRun(at date: Date = Date(), in userDefaults: UserDefaults) {
        userDefaults.set(date, forKey: lastMaintenanceRunKey)
        userDefaults.removeObject(forKey: initialScheduleAnchorKey)
    }

    /// Returns the `earliestBeginDate` for the next background maintenance submission without
    /// deferring it further on repeated background transitions.
    ///
    /// - When a previous run succeeded, returns `lastRun + 24 hours`.
    /// - When no run has succeeded yet, latches `now` on first call so later background entries
    ///   keep the same `earliestBeginDate`.
    public static func nextEarliestBeginDate(in userDefaults: UserDefaults, now: Date = Date()) -> Date {
        if let lastRun = lastRunDate(in: userDefaults) {
            return lastRun.addingTimeInterval(maintenanceInterval)
        }
        if let anchor = userDefaults.object(forKey: initialScheduleAnchorKey) as? Date {
            return anchor
        }
        userDefaults.set(now, forKey: initialScheduleAnchorKey)
        return now
    }

    /// Returns `true` when stop-cache maintenance has not completed within ``launchFallbackInterval``
    /// since the last run (or since maintenance was first scheduled), warranting a launch fallback.
    public static func shouldRunLaunchFallback(in userDefaults: UserDefaults, now: Date = Date()) -> Bool {
        let referenceDate = lastRunDate(in: userDefaults)
            ?? (userDefaults.object(forKey: initialScheduleAnchorKey) as? Date)
        guard let referenceDate else { return false }
        return now.timeIntervalSince(referenceDate) >= launchFallbackInterval
    }
}
