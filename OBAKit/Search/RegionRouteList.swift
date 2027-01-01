//
//  RegionRouteList.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore

/// One region's cached routes by name, which the search list suggests from as the
/// rider types. A region sync fills the cache with every route of the region.
///
/// Reading them all takes longer than a keystroke should, so they load once, off
/// the main actor, and stay until the rider clears the search field.
final class RegionRouteList {
    nonisolated struct Item: Sendable {
        let route: Route
        /// What a search matches against.
        let entity: RouteEntity
    }

    private var items: [Item] = []
    private var regionID: Int?
    private var syncCount = 0
    private var loadTask: Task<Void, Never>?

    /// Runs off the main actor. This exists for tests, which replace it to hold a load.
    var readItems: @Sendable (StopCacheRepository, Int) -> [Item] = { RegionRouteList.items(in: $0, regionID: $1) }

    /// Loads `regionID`'s routes, unless they are loaded or on their way, then calls
    /// `onLoad`. Another region's routes go at once. Once `syncCount` shows that the
    /// region has synced, they load again, and the old ones stay until then.
    func load(regionID: Int, syncCount: Int, from cache: StopCacheRepository?, onLoad: @escaping @MainActor () -> Void) {
        guard regionID != self.regionID || syncCount != self.syncCount else { return }
        if regionID == self.regionID {
            loadTask?.cancel()
        } else {
            reset()
        }
        self.regionID = regionID
        self.syncCount = syncCount
        guard let cache else { return }

        let readItems = readItems
        loadTask = Task { [weak self] in
            let items = await Task.detached(priority: .userInitiated) { readItems(cache, regionID) }.value
            // An empty reload still replaces the old routes: the cache has none left.
            guard !Task.isCancelled, let self, !(items.isEmpty && self.items.isEmpty) else { return }
            self.items = items
            onLoad()
        }
    }

    /// Forgets the routes, so the next search reads what has been cached since.
    func reset() {
        loadTask?.cancel()
        loadTask = nil
        items = []
        regionID = nil
    }

    /// The first `limit` routes that match `query`, without those in `listedIDs`:
    /// first the ones it names, then the ones that go there.
    func routes(matching query: String, excluding listedIDs: Set<RouteID>, limit: Int) -> [Route] {
        var named = [Route]()
        var going = [Route]()
        for item in items where !listedIDs.contains(item.route.id) {
            switch RouteEntityMapping.match(query, item.entity) {
            case .name:
                named.append(item.route)
                if named.count == limit { return named }
            case .place:
                going.append(item.route)
            case nil:
                break
            }
        }
        return Array((named + going).prefix(limit))
    }

    private nonisolated static func items(in cache: StopCacheRepository, regionID: Int) -> [Item] {
        RouteEntityMapping.cachedRoutes(in: cache, regionID: regionID)
            .map { Item(route: $0, entity: RouteEntityMapping.entity(for: $0, regionID: regionID)) }
            .sorted { RouteEntityMapping.isOrderedByName($0.entity, $1.entity) }
    }
}
