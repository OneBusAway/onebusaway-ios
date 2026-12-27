//
//  RecentStopsStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public extension Notification.Name {
    /// Posted whenever the recent stops list changes in the UserDataStore.
    static let recentStopsDidChange = Notification.Name("UserDataStore.recentStopsDidChange")
}

/// Repository protocol for managing recently-viewed stops.
@objc(OBARecentStopsStoreProtocol)
public protocol RecentStopsStoreProtocol: NSObjectProtocol {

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
}

// MARK: - UserDefaultsStore + Recent Stops

extension UserDefaultsStore {

    public var recentStops: [Stop] {
        get {
            decodeUserDefaultsObjects(type: [Stop].self, key: UserDefaultsKeys.recentStops) ?? []
        }
        set {
            persistUserDefaultsObjects(newValue, key: UserDefaultsKeys.recentStops, label: "recentStops")
            NotificationCenter.default.post(name: .recentStopsDidChange, object: self)
        }
    }

    public func addRecentStop(_ stop: Stop, region: Region) {
        var recentStops = self.recentStops

        // A response can carry a stop from the region selected when the request started.
        let targetRegionID = stop.regionIdentifier ?? region.regionIdentifier
        updateBookmarksWithStop(stop, regionID: targetRegionID)

        // A stop's identity within a region is its `id` and `regionIdentifier`.
        // `firstIndex(of:)` would compare every field `Stop.isEqual` covers —
        // route list, name, code, coordinates — so the same stop re-fetched
        // after any server-side change wouldn't match the stored copy and would
        // be appended a second time under one id. Scoping by region keeps
        // colliding stop IDs in other regions intact (matching
        // `updateBookmarksWithStop`).
        //
        // `removeAll` rather than removing the first match: a store that already
        // accumulated duplicates before this fix heals the next time the user
        // views that stop, instead of shedding one copy per visit.
        recentStops.removeAll { existing in
            guard existing.id == stop.id else { return false }
            if let existingRegionID = existing.regionIdentifier {
                return existingRegionID == targetRegionID
            }
            return stop.regionIdentifier == nil
        }
        recentStops.insert(stop, at: 0)

        if recentStops.count > maximumRecentStopsCount {
            self.recentStops = Array(recentStops[0..<maximumRecentStopsCount])
        } else {
            self.recentStops = recentStops
        }
    }

    public func deleteAllRecentStops() {
        recentStops.removeAll()
    }

    /// Identifies the stop by `id` and `regionIdentifier`, like `addRecentStop`.
    /// The instance a list hands back on swipe-to-delete was decoded from the
    /// store, but the caller may equally pass a freshly-fetched copy whose
    /// fields have since drifted; matching on full equality would silently
    /// delete nothing. Falls back to `id`-only matching when `recentStop` has
    /// no `regionIdentifier`.
    public func delete(recentStop: Stop) {
        recentStops.removeAll { existing in
            guard existing.id == recentStop.id else { return false }
            guard let targetRegionID = recentStop.regionIdentifier else { return true }
            return existing.regionIdentifier == targetRegionID
        }
    }

    public var maximumRecentStopsCount: Int {
        20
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
}
