//
//  RecentRoutesStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Repository protocol for the routes whose pages the rider opened.
@objc(OBARecentRoutesStoreProtocol)
public protocol RecentRoutesStoreProtocol: NSObjectProtocol {

    /// Every recently-viewed route, in every region, newest first.
    var recentRoutes: [Route] { get }

    /// The recently-viewed routes of `region`, newest first.
    /// Returns `[]` when `region` is nil.
    func recentRoutes(in region: Region?) -> [Route]

    /// Puts `route` first, in place of any older copy of it. A route with no
    /// `regionIdentifier` isn't kept, since nothing could say where to open it.
    func addRecentRoute(_ route: Route)

    /// Deletes every recent route, in every region.
    func deleteAllRecentRoutes()

    /// Deletes every recent route of one region.
    func deleteRecentRoutes(inRegion regionIdentifier: RegionIdentifier)

    /// The maximum number of recent routes that will be stored.
    var maximumRecentRoutesCount: Int { get }
}

// MARK: - UserDefaultsStore + Recent Routes

extension UserDefaultsStore {

    public var recentRoutes: [Route] {
        decodeReadableElements(of: Route.self, key: UserDefaultsKeys.recentRoutes)
    }

    public func recentRoutes(in region: Region?) -> [Route] {
        guard let region else { return [] }
        return recentRoutes.filter { $0.regionIdentifier == region.regionIdentifier }
    }

    public func addRecentRoute(_ route: Route) {
        guard let regionIdentifier = route.regionIdentifier else {
            Logger.error("Not keeping route \(route.id) as a recent route: it has no region.")
            return
        }
        // Route IDs are only unique within a region.
        let others = recentRoutes.filter { $0.id != route.id || $0.regionIdentifier != regionIdentifier }
        let routes = Array(([route] + others).prefix(maximumRecentRoutesCount))
        persistUserDefaultsObjects(routes, key: UserDefaultsKeys.recentRoutes, label: "recentRoutes")
    }

    public func deleteAllRecentRoutes() {
        userDefaults.removeObject(forKey: UserDefaultsKeys.recentRoutes)
    }

    public func deleteRecentRoutes(inRegion regionIdentifier: RegionIdentifier) {
        let all = recentRoutes
        let others = all.filter { $0.regionIdentifier != regionIdentifier }
        guard others.count < all.count else { return }
        persistUserDefaultsObjects(others, key: UserDefaultsKeys.recentRoutes, label: "recentRoutes")
    }

    public var maximumRecentRoutesCount: Int {
        20
    }
}
