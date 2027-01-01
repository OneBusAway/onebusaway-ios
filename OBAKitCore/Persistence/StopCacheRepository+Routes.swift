//
//  StopCacheRepository+Routes.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import GRDB

// MARK: - Routes

extension StopCacheRepository {
    /// One page of `routes(regionId:after:limit:)`.
    public struct RoutePage: Sendable {
        /// The page's routes that decoded. A corrupted row is left out.
        public let routes: [Route]

        /// Pass as `after` for the next page; nil when there are no more rows.
        /// It is the id of the last row read, decoded or not, so a page of
        /// corrupted rows neither ends paging early nor re-reads itself.
        public let cursor: RouteID?
    }

    /// Reads a region's cached routes in id order, `limit` rows at a time:
    /// every route of a cached stop, including those a published region sync
    /// wrote. Short pages keep each hold on the shared database queue brief,
    /// as `stops(regionId:after:limit:)` does.
    public func routes(regionId: Int, after cursor: RouteID?, limit: Int) -> RoutePage {
        do {
            return try readRoutes(regionId: regionId, after: cursor, limit: limit)
        } catch {
            Logger.error("Failed to fetch a page of cached routes in region \(regionId): \(error)")
            return RoutePage(routes: [], cursor: nil)
        }
    }

    /// `routes(regionId:after:limit:)`, but a failed database read throws
    /// instead of returning an empty page with no cursor, which reads as the end
    /// of the cache. For a caller that pages through the whole region and must
    /// not mistake a failed read for the end, as the Spotlight indexer must.
    public func readRoutes(regionId: Int, after cursor: RouteID?, limit: Int) throws -> RoutePage {
        let rows = try database.dbQueue.read { db in
            try visibleRoutes(regionId: regionId, after: cursor, limit: limit, in: db)
        }
        let routes = rows.compactMap { $0.toRoute() }
        if routes.count < rows.count {
            Logger.warn("Failed to decode \(rows.count - routes.count) of \(rows.count) cached routes in region \(regionId)")
        }
        return RoutePage(routes: routes, cursor: rows.count == limit ? rows.last?.id : nil)
    }

    /// The cached route `id` in `regionId`, or nil if the cache has no readable copy.
    public func route(id: RouteID, regionId: Int) -> Route? {
        do {
            let rows = try database.dbQueue.read { db in
                try visibleRoutes(routeIDs: [id], regionId: regionId, in: db)
            }
            return rows.first?.toRoute()
        } catch {
            Logger.error("Failed to fetch cached route \(id) in region \(regionId): \(error)")
            return nil
        }
    }

    /// The cached routes among `routeIDs` in `regionId`, in the order asked,
    /// each once. An id with no readable copy is left out.
    public func routes(routeIDs: [RouteID], regionId: Int) -> [Route] {
        do {
            return try readRoutes(routeIDs: routeIDs, regionId: regionId)
        } catch {
            Logger.error("Failed to fetch \(routeIDs.count) cached routes in region \(regionId): \(error)")
            return []
        }
    }

    /// `routes(routeIDs:regionId:)`, but a failed database read throws instead
    /// of reading as no routes. For a caller that must tell a failed read from
    /// a cache that doesn't hold the routes, as the Spotlight indexer must.
    public func readRoutes(routeIDs: [RouteID], regionId: Int) throws -> [Route] {
        guard !routeIDs.isEmpty else { return [] }
        let rows = try database.dbQueue.read { db in
            try visibleRoutes(routeIDs: routeIDs, regionId: regionId, in: db)
        }
        let routes = rows.compactMap { $0.toRoute() }
        if routes.count < rows.count {
            Logger.warn("Failed to decode \(rows.count - routes.count) of \(rows.count) cached routes in region \(regionId)")
        }
        let byID = Dictionary(routes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<RouteID>()
        return routeIDs.compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return byID[id]
        }
    }

    /// Writes one agency's routes in one transaction, for a region sync on a server
    /// that can't list stops. Throws, as `writeSyncedStops` does, so a failed
    /// write isn't recorded as a sync.
    func writeSyncedRoutes(_ routes: [Route], regionId: Int, syncedAt: Date) throws {
        try database.dbQueue.write { db in
            for route in routes {
                try CachedRoute(route: route, regionId: regionId, lastUpdated: syncedAt)?.save(db)
            }
        }
    }

    /// Each route once: the published sync's row where it is at least as new
    /// as the main table's, which is the rule `visibleRoutes(routeIDs:regionId:in:)`
    /// applies. Both sides are cut to `limit` before merging, so the merged
    /// page holds the first `limit` ids after `cursor`.
    private func visibleRoutes(regionId: Int, after cursor: RouteID?, limit: Int, in db: Database) throws -> [CachedRoute] {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
        var main = CachedRoute.filter(CachedRoute.Columns.regionId == regionId)
        if let cursor { main = main.filter(CachedRoute.Columns.id > cursor) }
        if let publishedSyncID {
            main = main.filter(
                sql: "NOT EXISTS (SELECT 1 FROM cachedRouteSync WHERE syncID = ? AND regionId = cachedRoute.regionId AND id = cachedRoute.id AND lastUpdated >= cachedRoute.lastUpdated)",
                arguments: [publishedSyncID]
            )
        }
        var byID = [RouteID: CachedRoute]()
        for row in try main.order(CachedRoute.Columns.id).limit(limit).fetchAll(db) {
            byID[row.id] = row
        }
        if let publishedSyncID {
            var staged = StagedCachedRoute
                .filter(StagedCachedRoute.Columns.syncID == publishedSyncID)
                .filter(StagedCachedRoute.Columns.regionId == regionId)
                .filter(sql: "NOT EXISTS (SELECT 1 FROM cachedRoute WHERE regionId = cachedRouteSync.regionId AND id = cachedRouteSync.id AND lastUpdated > cachedRouteSync.lastUpdated)")
            if let cursor { staged = staged.filter(StagedCachedRoute.Columns.id > cursor) }
            for row in try staged.order(StagedCachedRoute.Columns.id).limit(limit).fetchAll(db) {
                byID[row.id] = row.cachedRoute
            }
        }
        return Array(byID.values.sorted { $0.id < $1.id }.prefix(limit))
    }
}
