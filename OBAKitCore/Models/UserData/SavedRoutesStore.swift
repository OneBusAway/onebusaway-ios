//
//  SavedRoutesStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public extension Notification.Name {
    /// Posted by a `UserDataStore` whenever a saved route is added, updated, or
    /// deleted. Not `.bookmarksDidChange`: some of its observers (the widget, the
    /// watch) don't show saved routes.
    static let savedRoutesDidChange = Notification.Name("UserDataStore.savedRoutesDidChange")
}

/// Repository protocol for the routes the rider saved.
@objc(OBASavedRoutesStoreProtocol)
public protocol SavedRoutesStoreProtocol: NSObjectProtocol {

    /// Every saved route, in every region, oldest first.
    var savedRoutes: [SavedRoute] { get }

    /// Saves a route. One that's already saved keeps its place, and its stored
    /// copy is replaced with this one.
    /// - Returns: `false` when the change couldn't be saved; nothing changed.
    @discardableResult
    func add(savedRoute: SavedRoute) -> Bool

    /// Deletes a saved route. Any copy of it will do: it's found by `SavedRoute.id`.
    /// - Returns: `false` when the change couldn't be saved; nothing changed.
    @discardableResult
    func delete(savedRoute: SavedRoute) -> Bool

    /// Deletes every saved route of one region.
    /// - Returns: `false` when the change couldn't be saved; nothing changed.
    @discardableResult
    func deleteSavedRoutes(inRegion regionIdentifier: RegionIdentifier) -> Bool
}

// MARK: - UserDefaultsStore + Saved Routes

extension UserDefaultsStore {

    public var savedRoutes: [SavedRoute] {
        decodeReadableElements(of: SavedRoute.self, key: UserDefaultsKeys.savedRoutes)
    }

    @discardableResult
    public func add(savedRoute: SavedRoute) -> Bool {
        var routes = savedRoutes
        if let index = routes.firstIndex(where: { $0.id == savedRoute.id }) {
            routes[index] = savedRoute
        } else {
            routes.append(savedRoute)
        }
        return persist(savedRoutes: routes)
    }

    @discardableResult
    public func delete(savedRoute: SavedRoute) -> Bool {
        persist(savedRoutes: savedRoutes.filter { $0.id != savedRoute.id })
    }

    @discardableResult
    public func deleteSavedRoutes(inRegion regionIdentifier: RegionIdentifier) -> Bool {
        let all = savedRoutes
        let others = all.filter { $0.regionIdentifier != regionIdentifier }
        return others.count == all.count || persist(savedRoutes: others)
    }

    private func persist(savedRoutes: [SavedRoute]) -> Bool {
        do {
            try encodeUserDefaultsObjects(savedRoutes, key: UserDefaultsKeys.savedRoutes)
        } catch {
            Logger.error("Failed to persist savedRoutes: \(error)")
            return false
        }
        NotificationCenter.default.post(name: .savedRoutesDidChange, object: self)
        return true
    }
}
