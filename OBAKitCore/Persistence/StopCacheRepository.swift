//
//  StopCacheRepository.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import GRDB

/// Provides read/write access to the cached stops database.
/// See: https://github.com/OneBusAway/onebusaway-ios/issues/62
public final class StopCacheRepository: Sendable {

    let database: StopCacheDatabase
    let syncGate = RegionStopSyncGate()

    public init(database: StopCacheDatabase) {
        self.database = database
    }

    // MARK: - Freshness

    /// Returns the set of distinct region IDs currently present in the cache.
    /// Includes regions left with only route rows: without `cachedRoute` /
    /// `cachedRouteSync` in the union, such a region would never be cleaned up.
    public func cachedRegionIDs() -> Set<Int> {
        do {
            return try database.dbQueue.read { db in
                let sql = """
                SELECT DISTINCT regionId FROM cachedStop
                UNION
                SELECT DISTINCT regionId FROM cachedStopSync
                UNION
                SELECT DISTINCT regionId FROM cachedRoute
                UNION
                SELECT DISTINCT regionId FROM cachedRouteSync
                UNION
                SELECT DISTINCT regionId FROM regionStopSync
                """
                let ids = try Int.fetchAll(db, sql: sql)
                return Set(ids)
            }
        } catch {
            Logger.error("Failed to query cached region IDs: \(error)")
            return []
        }
    }

    /// Classifies a region from its last successful sync. Unsynced
    /// caches are expired so callers have one deterministic answer before
    /// deciding whether offline data may be used.
    public func cacheFreshness(regionId: Int, now: Date = Date()) -> StopCacheFreshness {
        do {
            return StopCacheFreshnessPolicy.classify(
                lastSuccessfulSyncAt: try syncState(regionId: regionId)?.lastSuccessAt,
                now: now
            )
        } catch {
            Logger.error("Failed to read cache freshness for region \(regionId): \(error)")
            return .expired
        }
    }

    // MARK: - Read

    /// Fetches a single cached stop by primary key (`stopID`, `regionId`).
    /// Returns `nil` if the stop does not exist in the cache or fails to decode.
    ///
    /// Routes are fully hydrated from `cachedRoute` and `cachedRouteSync`.
    public func stop(stopID: StopID, regionId: Int) -> Stop? {
        do {
            return try database.dbQueue.read { db in
                guard let cachedStop = try visibleStop(stopID: stopID, regionId: regionId, in: db) else {
                    return nil
                }
                return try stops(from: [cachedStop], regionId: regionId, in: db).first
            }
        } catch {
            Logger.error("Failed to fetch stop \(stopID) in region \(regionId): \(error)")
            return nil
        }
    }

    /// Fetches multiple cached stops by primary key (`stopIDs`, `regionId`).
    /// Missing stops are omitted. The returned stops preserve the order
    /// of unique requested `stopIDs`.
    ///
    /// Routes are fully hydrated from `cachedRoute` and `cachedRouteSync`.
    public func stops(stopIDs: [StopID], regionId: Int) -> [Stop] {
        guard !stopIDs.isEmpty else { return [] }
        if stopIDs.count == 1, let single = stopIDs.first {
            return stop(stopID: single, regionId: regionId).map { [$0] } ?? []
        }

        do {
            return try readStops(stopIDs: stopIDs, regionId: regionId)
        } catch {
            Logger.error("Failed to fetch stops \(stopIDs) in region \(regionId): \(error)")
            return []
        }
    }

    /// `stops(stopIDs:regionId:)`, but a failed database read throws instead of
    /// reading as no stops. For a caller that must tell a failed read from a
    /// cache that doesn't hold the stops, as the Spotlight indexer must.
    public func readStops(stopIDs: [StopID], regionId: Int) throws -> [Stop] {
        guard !stopIDs.isEmpty else { return [] }
        return try database.dbQueue.read { db in
            let cachedStops = try visibleStops(stopIDs: stopIDs, regionId: regionId, in: db)
            guard !cachedStops.isEmpty else { return [] }
            let decodedStops = try stops(from: cachedStops, regionId: regionId, in: db)
            let byID = Dictionary(uniqueKeysWithValues: decodedStops.map { ($0.id, $0) })
            var seen = Set<StopID>()
            return stopIDs.compactMap { id in
                guard seen.insert(id).inserted else { return nil }
                return byID[id]
            }
        }
    }

    /// Fetches cached stops within the given coordinate bounds for a specific region.
    /// Uses a bounding-box query on lat/lon columns as described in the issue requirements.
    ///
    /// - Parameter limit: Returns at most this many stops, nearest the box's
    ///   centre first. With a whole region synced (#1555) a map-sized box can
    ///   hold hundreds of stops, and every one returned is decoded.
    public func stopsInRegion(
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        regionId: Int,
        limit: Int? = nil
    ) -> [Stop] {
        do {
            return try database.dbQueue.read { db in
                let cachedStops = try visibleStops(
                    regionId: regionId,
                    minLat: minLat,
                    maxLat: maxLat,
                    minLon: minLon,
                    maxLon: maxLon,
                    limit: limit,
                    in: db
                )
                return try stops(from: cachedStops, regionId: regionId, in: db)
            }
        } catch {
            Logger.error("Failed to fetch cached stops in region \(regionId): \(error)")
            return []
        }
    }

    /// One page of `stops(regionId:after:limit:)`.
    public struct Page: Sendable {
        /// The page's stops that decoded. A corrupted row is left out.
        public let stops: [Stop]

        /// Pass as `after` for the next page; nil when there are no more rows.
        /// It is the id of the last row read, decoded or not, so a page of
        /// corrupted rows neither ends paging early nor re-reads itself.
        public let cursor: StopID?
    }

    /// Reads a region's cached stops in id order, `limit` rows at a time.
    ///
    /// Short pages keep each hold on the shared database queue brief, so the
    /// map's reads aren't stuck behind a scan of the whole region.
    public func stops(regionId: Int, after cursor: StopID?, limit: Int) -> Page {
        do {
            return try readStops(regionId: regionId, after: cursor, limit: limit)
        } catch {
            Logger.error("Failed to fetch a page of cached stops in region \(regionId): \(error)")
            return Page(stops: [], cursor: nil)
        }
    }

    /// `stops(regionId:after:limit:)`, but a failed database read throws instead
    /// of returning an empty page with no cursor, which reads as the end of the
    /// cache. For a caller that pages through the whole region and must not
    /// mistake a failed read for the end, as the Spotlight indexer must.
    public func readStops(regionId: Int, after cursor: StopID?, limit: Int) throws -> Page {
        let (cachedStops, decodedStops) = try database.dbQueue.read { db in
            let rows = try visibleStops(regionId: regionId, after: cursor, limit: limit, in: db)
            return (rows, try stops(from: rows, regionId: regionId, in: db))
        }
        let nextCursor = cachedStops.count == limit ? cachedStops.last?.id : nil
        return Page(stops: decodedStops, cursor: nextCursor)
    }

    /// Decodes `cachedStops` and gives each stop its routes from `cachedRoute`
    /// in a single read using the active database connection.
    /// Every returned stop has non-nil `routes`.
    func stops(from cachedStops: [CachedStop], regionId: Int, in db: Database) throws -> [Stop] {
        let stops = cachedStops.compactMap { $0.toStop() }
        let failedCount = cachedStops.count - stops.count
        if failedCount > 0 {
            Logger.warn("Failed to decode \(failedCount) of \(cachedStops.count) cached stops in region \(regionId)")
        }

        // Rows from before schema v3 embed their routes; only the rest need a lookup.
        let needingRoutes = stops.filter { $0.routes == nil }
        let routeIDs = Array(Set(needingRoutes.flatMap(\.routeIDs)))
        guard !routeIDs.isEmpty else {
            needingRoutes.forEach { $0.routes = [] }
            return stops
        }

        let cachedRoutes = try visibleRoutes(routeIDs: routeIDs, regionId: regionId, in: db)
        var routesByID = [RouteID: Route]()
        for cachedRoute in cachedRoutes {
            routesByID[cachedRoute.id] = cachedRoute.toRoute()
        }
        let missingCount = routeIDs.count - routesByID.count
        if missingCount > 0 {
            Logger.warn("\(missingCount) of \(routeIDs.count) routes of cached stops in region \(regionId) are missing or unreadable")
        }

        // Sorted by ID, as `Stop.loadReferences` leaves them.
        for stop in needingRoutes {
            stop.routes = stop.routeIDs.compactMap { routesByID[$0] }.sorted { $0.id < $1.id }
        }
        return stops
    }

    private func visibleStops(
        regionId: Int,
        minLat: Double,
        maxLat: Double,
        minLon: Double,
        maxLon: Double,
        limit: Int?,
        in db: Database
    ) throws -> [CachedStop] {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
        var main = CachedStop
            .filter(CachedStop.Columns.regionId == regionId)
            .filter(CachedStop.Columns.latitude >= minLat)
            .filter(CachedStop.Columns.latitude <= maxLat)
            .filter(CachedStop.Columns.longitude >= minLon)
            .filter(CachedStop.Columns.longitude <= maxLon)
        if let publishedSyncID {
            main = main.filter(
                sql: "NOT EXISTS (SELECT 1 FROM cachedStopSync WHERE syncID = ? AND regionId = cachedStop.regionId AND id = cachedStop.id AND lastUpdated >= cachedStop.lastUpdated)",
                arguments: [publishedSyncID]
            )
        }
        let staged = try stagedStops(
            regionId: regionId,
            syncID: publishedSyncID,
            minLat: minLat,
            maxLat: maxLat,
            minLon: minLon,
            maxLon: maxLon,
            limit: limit,
            in: db
        )
        let centerLat = (minLat + maxLat) / 2
        let centerLon = (minLon + maxLon) / 2
        let scale = cos(centerLat * .pi / 180)
        if let limit {
            let dLat = CachedStop.Columns.latitude - centerLat
            let dLon = (CachedStop.Columns.longitude - centerLon) * scale
            main = main.order(dLat * dLat + dLon * dLon).limit(limit)
        }

        let mainRows = try main.fetchAll(db)
        var byID = Dictionary(uniqueKeysWithValues: mainRows.map { ($0.id, $0) })
        merge(staged, into: &byID)
        return rankByDistance(Array(byID.values), centerLat: centerLat, centerLon: centerLon, scale: scale, limit: limit)
    }

    func merge(_ staged: [StagedCachedStop], into byID: inout [StopID: CachedStop]) {
        for row in staged {
            if let existing = byID[row.id] {
                if row.lastUpdated >= existing.lastUpdated {
                    byID[row.id] = row.cachedStop
                }
            } else {
                byID[row.id] = row.cachedStop
            }
        }
    }

    private func rankByDistance(_ stops: [CachedStop], centerLat: Double, centerLon: Double, scale: Double, limit: Int?) -> [CachedStop] {
        let sorted = stops.sorted {
            let lhs = ($0.latitude - centerLat) * ($0.latitude - centerLat) + (($0.longitude - centerLon) * scale) * (($0.longitude - centerLon) * scale)
            let rhs = ($1.latitude - centerLat) * ($1.latitude - centerLat) + (($1.longitude - centerLon) * scale) * (($1.longitude - centerLon) * scale)
            return lhs < rhs
        }
        return limit.map { Array(sorted.prefix($0)) } ?? sorted
    }

    private func stagedStops(regionId: Int, syncID: String?, minLat: Double, maxLat: Double, minLon: Double, maxLon: Double, limit: Int?, in db: Database) throws -> [StagedCachedStop] {
        guard let syncID else { return [] }
        var request = StagedCachedStop
            .filter(StagedCachedStop.Columns.syncID == syncID)
            .filter(StagedCachedStop.Columns.regionId == regionId)
            .filter(sql: "NOT EXISTS (SELECT 1 FROM cachedStop WHERE regionId = cachedStopSync.regionId AND id = cachedStopSync.id AND lastUpdated > cachedStopSync.lastUpdated)")
            .filter(StagedCachedStop.Columns.latitude >= minLat)
            .filter(StagedCachedStop.Columns.latitude <= maxLat)
            .filter(StagedCachedStop.Columns.longitude >= minLon)
            .filter(StagedCachedStop.Columns.longitude <= maxLon)
        if let limit {
            let centerLat = (minLat + maxLat) / 2
            let centerLon = (minLon + maxLon) / 2
            let scale = cos(centerLat * .pi / 180)
            let dLat = StagedCachedStop.Columns.latitude - centerLat
            let dLon = (StagedCachedStop.Columns.longitude - centerLon) * scale
            request = request.order(dLat * dLat + dLon * dLon).limit(limit)
        }
        return try request.fetchAll(db)
    }

    private func visibleStops(regionId: Int, after cursor: StopID?, limit: Int, in db: Database) throws -> [CachedStop] {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
        var main = CachedStop.filter(CachedStop.Columns.regionId == regionId)
        if let cursor { main = main.filter(CachedStop.Columns.id > cursor) }
        if let publishedSyncID {
            main = main.filter(
                sql: "NOT EXISTS (SELECT 1 FROM cachedStopSync WHERE syncID = ? AND regionId = cachedStop.regionId AND id = cachedStop.id AND lastUpdated >= cachedStop.lastUpdated)",
                arguments: [publishedSyncID]
            )
        }
        let mainRows = try main.order(CachedStop.Columns.id).limit(limit).fetchAll(db)
        var byID = Dictionary(uniqueKeysWithValues: mainRows.map { ($0.id, $0) })
        if let publishedSyncID {
            var staged = StagedCachedStop
                .filter(StagedCachedStop.Columns.syncID == publishedSyncID)
                .filter(StagedCachedStop.Columns.regionId == regionId)
                .filter(sql: "NOT EXISTS (SELECT 1 FROM cachedStop WHERE regionId = cachedStopSync.regionId AND id = cachedStopSync.id AND lastUpdated > cachedStopSync.lastUpdated)")
            if let cursor { staged = staged.filter(StagedCachedStop.Columns.id > cursor) }
            merge(try staged.order(StagedCachedStop.Columns.id).limit(limit).fetchAll(db), into: &byID)
        }
        return Array(byID.values.sorted { $0.id < $1.id }.prefix(limit))
    }

    private func visibleStop(stopID: StopID, regionId: Int, in db: Database) throws -> CachedStop? {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID

        let mainStop = try CachedStop
            .filter(CachedStop.Columns.regionId == regionId && CachedStop.Columns.id == stopID)
            .fetchOne(db)

        if let publishedSyncID {
            let stagedStop = try StagedCachedStop
                .filter(StagedCachedStop.Columns.syncID == publishedSyncID && StagedCachedStop.Columns.regionId == regionId && StagedCachedStop.Columns.id == stopID)
                .fetchOne(db)

            if let stagedStop {
                if let mainStop {
                    return stagedStop.lastUpdated >= mainStop.lastUpdated ? stagedStop.cachedStop : mainStop
                } else {
                    return stagedStop.cachedStop
                }
            }
        }

        return mainStop
    }

    func visibleStops(stopIDs: [StopID], regionId: Int, in db: Database) throws -> [CachedStop] {
        guard !stopIDs.isEmpty else { return [] }
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID

        let batchSize = 500
        var byID = [StopID: CachedStop]()

        for chunk in stride(from: 0, to: stopIDs.count, by: batchSize).map({ Array(stopIDs[$0..<min($0 + batchSize, stopIDs.count)]) }) {
            let mainRows = try CachedStop
                .filter(CachedStop.Columns.regionId == regionId)
                .filter(chunk.contains(CachedStop.Columns.id))
                .fetchAll(db)
            for row in mainRows {
                byID[row.id] = row
            }

            if let publishedSyncID {
                let stagedRows = try StagedCachedStop
                    .filter(StagedCachedStop.Columns.syncID == publishedSyncID)
                    .filter(StagedCachedStop.Columns.regionId == regionId)
                    .filter(chunk.contains(StagedCachedStop.Columns.id))
                    .fetchAll(db)
                merge(stagedRows, into: &byID)
            }
        }

        return Array(byID.values)
    }

    func visibleRoutes(routeIDs: [RouteID], regionId: Int, in db: Database) throws -> [CachedRoute] {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
        var byID = Dictionary(uniqueKeysWithValues: try CachedRoute
            .filter(CachedRoute.Columns.regionId == regionId)
            .filter(routeIDs.contains(CachedRoute.Columns.id))
            .fetchAll(db)
            .map { ($0.id, $0) })
        if let publishedSyncID {
            for row in try StagedCachedRoute
                .filter(StagedCachedRoute.Columns.syncID == publishedSyncID)
                .filter(StagedCachedRoute.Columns.regionId == regionId)
                .filter(routeIDs.contains(StagedCachedRoute.Columns.id))
                .fetchAll(db) {
                if let existing = byID[row.id] {
                    if row.lastUpdated >= existing.lastUpdated {
                        byID[row.id] = row.cachedRoute
                    }
                } else {
                    byID[row.id] = row.cachedRoute
                }
            }
        }
        return Array(byID.values)
    }

    // MARK: - Write

    /// Saves an array of stops into the cache, upserting on the composite key (regionId, id).
    /// Stops that fail to encode are skipped rather than persisting corrupted data.
    /// All writes happen in a single transaction for atomicity.
    public func saveStops(_ stops: [Stop], regionId: Int) {
        do {
            try database.dbQueue.write { db in
                try write(stops, regionId: regionId, at: Date(), in: db)
            }
        } catch {
            Logger.error("Failed to save \(stops.count) stops to cache for region \(regionId): \(error)")
        }
    }

    /// Writes all stops in one transaction for callers that already own the
    /// complete payload. Region syncs use `stageSyncedStops` instead, so each
    /// database hold stays short and publication remains atomic.
    ///
    /// Unlike `saveStops`, this throws: a sync that recorded itself complete
    /// after a failed write would then delete stops it never replaced.
    func writeSyncedStops(_ stops: [Stop], regionId: Int, syncedAt: Date) throws {
        try database.dbQueue.write { db in
            try write(stops, regionId: regionId, at: syncedAt, in: db)
        }
    }

    /// Writes one sync batch to its private snapshot. Each call owns only one
    /// short transaction; the snapshot is invisible until its ID is published
    /// in `RegionStopSyncState`.
    func stageSyncedStops(_ stops: [Stop], regionId: Int, syncID: String, syncedAt: Date, agencyID: String? = nil) throws {
        try database.dbQueue.write { db in
            var routes = [RouteID: Route]()
            for stop in stops {
                guard let record = CachedStop(stop: stop, regionId: regionId, lastUpdated: syncedAt) else { continue }
                try StagedCachedStop(record: record, syncID: syncID, agencyId: agencyID).save(db)
                for route in stop.routes ?? [] { routes[route.id] = route }
            }
            for route in routes.values {
                guard let record = CachedRoute(route: route, regionId: regionId, lastUpdated: syncedAt) else { continue }
                try StagedCachedRoute(record: record, syncID: syncID, agencyId: agencyID).save(db)
            }
        }
    }

    /// Removes a snapshot that never reached the publication marker in bounded batches.
    func discardStagedStops(regionId: Int, syncID: String, batchSize: Int = 500) throws {
        try deleteRowidsInBatches(
            table: StagedCachedStop.databaseTableName,
            where: "regionId = ? AND syncID = ?",
            arguments: [regionId, syncID],
            batchSize: batchSize
        )
        try deleteRowidsInBatches(
            table: StagedCachedRoute.databaseTableName,
            where: "regionId = ? AND syncID = ?",
            arguments: [regionId, syncID],
            batchSize: batchSize
        )
    }

    /// Copies staged stops and routes from a previous snapshot into the current snapshot
    /// in bounded batches for any stops and routes not already staged in `toSyncID`.
    /// When `agencyIDs` is non-nil, only rows belonging to those agencies are copied
    /// forward (used for mixed 304/200 syncs so stops deleted by a 200 agency are dropped).
    /// - Returns: whether any stops were copied forward.
    @discardableResult
    func carryOverStagedStops(
        regionId: Int,
        fromSyncID: String,
        toSyncID: String,
        agencyIDs: Set<String>? = nil,
        batchSize: Int = 500
    ) throws -> Bool {
        guard fromSyncID != toSyncID else { return false }
        if let agencyIDs, agencyIDs.isEmpty { return false }
        let sortedAgencyIDs = agencyIDs.map { $0.sorted() }

        let copiedStops = try carryOverStagedRows(
            table: StagedCachedStop.databaseTableName,
            columns: "id, regionId, latitude, longitude, lastUpdated, stopData, name, code, agencyId",
            regionId: regionId,
            fromSyncID: fromSyncID,
            toSyncID: toSyncID,
            sortedAgencyIDs: sortedAgencyIDs,
            batchSize: batchSize
        )
        _ = try carryOverStagedRows(
            table: StagedCachedRoute.databaseTableName,
            columns: "id, regionId, lastUpdated, routeData, agencyId",
            regionId: regionId,
            fromSyncID: fromSyncID,
            toSyncID: toSyncID,
            sortedAgencyIDs: sortedAgencyIDs,
            batchSize: batchSize
        )
        return copiedStops
    }

    private func carryOverStagedRows(
        table: String,
        columns: String,
        regionId: Int,
        fromSyncID: String,
        toSyncID: String,
        sortedAgencyIDs: [String]?,
        batchSize: Int
    ) throws -> Bool {
        var selectArgs: [DatabaseValue] = [fromSyncID.databaseValue, regionId.databaseValue]
        let agencyFilterSQL: String
        if let sortedAgencyIDs {
            let placeholders = sortedAgencyIDs.map { _ in "?" }.joined(separator: ",")
            agencyFilterSQL = "AND s.agencyId IN (\(placeholders))"
            selectArgs.append(contentsOf: sortedAgencyIDs.map(\.databaseValue))
        } else {
            agencyFilterSQL = ""
        }
        selectArgs.append(contentsOf: [toSyncID.databaseValue, regionId.databaseValue, batchSize.databaseValue])
        let selectSQL = """
            SELECT s.rowid FROM \(table) s
            WHERE s.syncID = ? AND s.regionId = ?
            \(agencyFilterSQL)
            AND NOT EXISTS (
                SELECT 1 FROM \(table) t
                WHERE t.syncID = ? AND t.regionId = ? AND t.id = s.id
            )
            LIMIT ?
            """
        let statementArgs = StatementArguments(selectArgs)

        var copiedAny = false
        var hasMore = true
        while hasMore {
            let batch = try database.dbQueue.write { db -> (hasMore: Bool, copied: Bool) in
                let rowids = try Int64.fetchAll(db, sql: selectSQL, arguments: statementArgs)
                guard !rowids.isEmpty else { return (false, false) }
                let placeholders = rowids.map { _ in "?" }.joined(separator: ",")
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO \(table) (syncID, \(columns))
                    SELECT ?, \(columns)
                    FROM \(table)
                    WHERE rowid IN (\(placeholders))
                    """,
                    arguments: StatementArguments([toSyncID.databaseValue] + rowids.map(\.databaseValue))
                )
                return (rowids.count == batchSize, true)
            }
            if batch.copied { copiedAny = true }
            hasMore = batch.hasMore
        }
        return copiedAny
    }

    /// Purges staged stops and routes for a region that belong to older superseded sync snapshots in bounded batches,
    /// and optionally purges legacy cachedStop/cachedRoute rows older than `purgeLegacyOlderThan` once a complete sync has published.
    func purgeSupersededStagedStops(regionId: Int, currentSyncID: String, purgeLegacyOlderThan: Date? = nil, batchSize: Int = 500) throws {
        try deleteRowidsInBatches(
            table: "cachedStopSync",
            where: "regionId = ? AND syncID != ?",
            arguments: [regionId, currentSyncID],
            batchSize: batchSize
        )
        try deleteRowidsInBatches(
            table: "cachedRouteSync",
            where: "regionId = ? AND syncID != ?",
            arguments: [regionId, currentSyncID],
            batchSize: batchSize
        )

        if let purgeLegacyOlderThan {
            let timestamp = purgeLegacyOlderThan.timeIntervalSince1970
            try deleteRowidsInBatches(
                table: "cachedStop",
                where: "regionId = ? AND lastUpdated < ?",
                arguments: [regionId, timestamp],
                batchSize: batchSize
            )
            try deleteRowidsInBatches(
                table: "cachedRoute",
                where: "regionId = ? AND lastUpdated < ?",
                arguments: [regionId, timestamp],
                batchSize: batchSize
            )
        }
    }

    private func deleteRowidsInBatches(
        table: String,
        where sqlCondition: String,
        arguments: [DatabaseValueConvertible],
        batchSize: Int = 500,
        shouldContinue: () -> Bool = { true }
    ) throws {
        var hasMore = true
        while hasMore && shouldContinue() {
            hasMore = try database.dbQueue.write { db in
                let selectArgs = StatementArguments(arguments.map { DatabaseValue(value: $0) } + [DatabaseValue(value: batchSize)])
                let rowids = try Int64.fetchAll(
                    db,
                    sql: "SELECT rowid FROM \(table) WHERE \(sqlCondition) LIMIT ?",
                    arguments: selectArgs
                )
                guard !rowids.isEmpty else { return false }
                let placeholders = rowids.map { _ in "?" }.joined(separator: ",")
                try db.execute(
                    sql: "DELETE FROM \(table) WHERE rowid IN (\(placeholders))",
                    arguments: StatementArguments(rowids.map { DatabaseValue(value: $0) })
                )
                return rowids.count == batchSize
            }
        }
    }

    /// Upserts each stop and, once per batch, each of their routes.
    private func write(_ stops: [Stop], regionId: Int, at date: Date, in db: Database) throws {
        var skippedStops = 0
        var routes = [RouteID: Route]()
        for stop in stops {
            guard let record = CachedStop(stop: stop, regionId: regionId, lastUpdated: date) else {
                skippedStops += 1
                continue
            }
            try record.save(db)
            for route in stop.routes ?? [] {
                routes[route.id] = route
            }
        }

        var skippedRoutes = 0
        for route in routes.values {
            guard let record = CachedRoute(route: route, regionId: regionId, lastUpdated: date) else {
                skippedRoutes += 1
                continue
            }
            try record.save(db)
        }

        if skippedStops > 0 || skippedRoutes > 0 {
            Logger.warn("Skipped \(skippedStops) of \(stops.count) stops and \(skippedRoutes) of \(routes.count) routes during cache save for region \(regionId) due to encoding failures")
        }
    }

    // MARK: - Delete

    /// Prunes expired stops and routes across cached regions.
    /// Fully clears retired regions (regions not in `knownRegionIDs`).
    /// Prunes expired stops and routes older than `date` in all inactive regions (and the active region if specified).
    /// Checks database freelistCount against threshold; triggers incrementalVacuum if >= threshold.
    /// - Returns: whether incremental vacuum was executed.
    @discardableResult
    public func pruneExpiredStops(
        activeRegionID: Int?,
        olderThan date: Date = Date().addingTimeInterval(-StopCacheFreshnessPolicy.expirationInterval),
        knownRegionIDs: Set<Int>? = nil,
        // Matches StopCacheDatabase.defaultFreelistThreshold; a literal is used
        // because a public function can't take its default from an internal constant.
        freelistPageThreshold: Int = 50
    ) -> Bool {
        prune(
            activeRegionID: activeRegionID,
            pruneActiveRegion: true,
            olderThan: date,
            knownRegionIDs: knownRegionIDs,
            freelistPageThreshold: freelistPageThreshold
        )
    }

    @discardableResult
    func pruneExpiredStops(
        activeRegionID: Int?,
        olderThan date: Date = Date().addingTimeInterval(-StopCacheFreshnessPolicy.expirationInterval),
        knownRegionIDs: Set<Int>? = nil,
        freelistPageThreshold: Int = StopCacheDatabase.defaultFreelistThreshold,
        shouldContinue: () -> Bool
    ) -> Bool {
        prune(
            activeRegionID: activeRegionID,
            pruneActiveRegion: true,
            olderThan: date,
            knownRegionIDs: knownRegionIDs,
            freelistPageThreshold: freelistPageThreshold,
            shouldContinue: shouldContinue
        )
    }

    /// Prunes inactive and retired regions.
    /// Fully clears retired regions (regions not in `knownRegionIDs`, excluding `activeRegionID`).
    /// Prunes expired stops and routes older than `date` in all inactive regions, preserving the active region.
    /// Checks database freelistCount against threshold; triggers incrementalVacuum if >= threshold.
    /// - Returns: whether incremental vacuum was executed.
    @discardableResult
    func pruneInactiveRegions(
        activeRegionID: Int? = nil,
        olderThan date: Date = Date().addingTimeInterval(-StopCacheFreshnessPolicy.expirationInterval),
        knownRegionIDs: Set<Int>? = nil,
        freelistPageThreshold: Int = StopCacheDatabase.defaultFreelistThreshold
    ) -> Bool {
        prune(
            activeRegionID: activeRegionID,
            pruneActiveRegion: false,
            olderThan: date,
            knownRegionIDs: knownRegionIDs,
            freelistPageThreshold: freelistPageThreshold
        )
    }

    private func prune(
        activeRegionID: Int?,
        pruneActiveRegion: Bool,
        olderThan date: Date,
        knownRegionIDs: Set<Int>?,
        freelistPageThreshold: Int,
        shouldContinue: () -> Bool = { true }
    ) -> Bool {
        guard shouldContinue() else { return false }
        database.upgradeAutoVacuumIfNeeded()
        guard shouldContinue() else { return false }

        let cachedIDs = cachedRegionIDs()

        let retiredIDs: Set<Int>
        if let knownRegionIDs {
            var candidateRetired = cachedIDs.subtracting(knownRegionIDs)
            if let activeRegionID {
                candidateRetired.remove(activeRegionID)
            }
            retiredIDs = candidateRetired
            for regionId in retiredIDs {
                guard shouldContinue() else { return false }
                clearCache(regionId: regionId, shouldContinue: shouldContinue)
            }
        } else {
            retiredIDs = []
        }

        let remainingIDs = cachedIDs.subtracting(retiredIDs)
        for regionId in remainingIDs {
            guard shouldContinue() else { return false }
            if let activeRegionID, regionId == activeRegionID {
                if pruneActiveRegion {
                    deleteStopsOlderThan(date, regionId: regionId, shouldContinue: shouldContinue)
                }
            } else {
                deleteStopsOlderThan(date, regionId: regionId, shouldContinue: shouldContinue)
            }
        }

        guard shouldContinue() else { return false }
        let freelist = database.freelistCount
        if freelist >= freelistPageThreshold {
            do {
                try database.incrementalVacuumInChunks(shouldContinue: shouldContinue)
                return shouldContinue()
            } catch {
                Logger.error("Failed to run incremental vacuum: \(error)")
                return false
            }
        }
        return false
    }

    /// Deletes cached stops and routes older than the given date for a specific region.
    /// A stop's routes are rewritten whenever the stop is, so no fresh stop loses its routes.
    public func deleteStopsOlderThan(_ date: Date, regionId: Int) {
        deleteStopsOlderThan(date, regionId: regionId, shouldContinue: { true })
    }

    private func deleteStopsOlderThan(_ date: Date, regionId: Int, shouldContinue: () -> Bool) {
        do {
            try deleteRows(regionId: regionId, olderThan: date, shouldContinue: shouldContinue)
        } catch {
            Logger.error("Failed to purge stale stops for region \(regionId): \(error)")
        }
    }

    private func deleteRows(regionId: Int, olderThan date: Date, shouldContinue: () -> Bool = { true }) throws {
        let timestamp = date.timeIntervalSince1970
        for table in ["cachedStop", "cachedRoute", "cachedStopSync", "cachedRouteSync"] {
            guard shouldContinue() else { return }
            try deleteRowidsInBatches(
                table: table,
                where: "regionId = ? AND lastUpdated < ?",
                arguments: [regionId, timestamp],
                shouldContinue: shouldContinue
            )
        }
        guard shouldContinue() else { return }

        try database.dbQueue.write { db in
            if let syncState = try RegionStopSyncState.fetchOne(db, key: regionId),
               let publishedSyncID = syncState.publishedSyncID {
                let hasRemainingStagedStops = try StagedCachedStop
                    .filter(StagedCachedStop.Columns.regionId == regionId)
                    .filter(StagedCachedStop.Columns.syncID == publishedSyncID)
                    .fetchCount(db) > 0
                if !hasRemainingStagedStops {
                    let unpState = RegionStopSyncState(
                        regionId: syncState.regionId,
                        outcome: syncState.outcome,
                        lastAttemptAt: syncState.lastAttemptAt,
                        lastSuccessAt: syncState.lastSuccessAt,
                        etag: syncState.etag,
                        appVersion: syncState.appVersion,
                        publishedSyncID: nil,
                        lastModified: syncState.lastModified,
                        agencyValidators: syncState.agencyValidators
                    )
                    try unpState.save(db)
                }
            }
        }
    }

    /// Deletes all cached stops and routes for a specific region, and forgets its
    /// sync, so the next sync starts over instead of trusting an emptied cache.
    /// The sync state is forgotten first, then rows are deleted in bounded batches
    /// so clearing a large retired region doesn't hold the database queue for one
    /// long transaction.
    /// This is deliberately not one transaction, so the clear is best-effort, not
    /// atomic. Forgetting the sync state first keeps a partial clear safe: if it
    /// fails partway, the region has no sync state, and the next sync for it does
    /// a full refresh instead of trusting the partly emptied cache.
    public func clearCache(regionId: Int) {
        clearCache(regionId: regionId, shouldContinue: { true })
    }

    private func clearCache(regionId: Int, shouldContinue: () -> Bool) {
        do {
            try database.dbQueue.write { db in
                _ = try RegionStopSyncState.deleteOne(db, key: regionId)
            }
            for table in ["cachedStop", "cachedRoute", "cachedStopSync", "cachedRouteSync"] {
                guard shouldContinue() else { return }
                try deleteRowidsInBatches(
                    table: table,
                    where: "regionId = ?",
                    arguments: [regionId],
                    shouldContinue: shouldContinue
                )
            }
        } catch {
            Logger.error("Failed to clear cache for region \(regionId): \(error)")
        }
    }

    // MARK: - Region Sync State

    /// What the last sync of `regionId` did, or nil if it was never synced.
    func syncState(regionId: Int) throws -> RegionStopSyncState? {
        try database.dbQueue.read { db in
            try RegionStopSyncState.fetchOne(db, key: regionId)
        }
    }

    func saveSyncState(_ state: RegionStopSyncState) throws {
        try database.dbQueue.write { db in
            try state.save(db)
        }
    }

    /// Publishes a complete staged snapshot by saving its marker.
    /// Superseded staged snapshots and legacy rows are cleaned up separately in batches.
    func publishCompleteSync(_ state: RegionStopSyncState) throws {
        try database.dbQueue.write { db in
            try state.save(db)
        }
    }
}

// MARK: - Column Definitions

extension CachedStop {
    enum Columns {
        static let id = Column("id")
        static let regionId = Column("regionId")
        static let latitude = Column("latitude")
        static let longitude = Column("longitude")
        static let lastUpdated = Column("lastUpdated")
    }
}

extension CachedRoute {
    enum Columns {
        static let id = Column("id")
        static let regionId = Column("regionId")
        static let lastUpdated = Column("lastUpdated")
    }
}

struct StagedCachedStop: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "cachedStopSync"

    let syncID: String
    let id: String
    let regionId: Int
    let latitude: Double
    let longitude: Double
    let lastUpdated: Double
    let stopData: Data
    let name: String?
    let code: String?
    let agencyId: String?

    init(record: CachedStop, syncID: String, agencyId: String? = nil) {
        self.syncID = syncID
        id = record.id
        regionId = record.regionId
        latitude = record.latitude
        longitude = record.longitude
        lastUpdated = record.lastUpdated
        stopData = record.stopData
        name = record.name
        code = record.code
        self.agencyId = agencyId
    }

    var cachedStop: CachedStop {
        CachedStop(id: id, regionId: regionId, latitude: latitude, longitude: longitude, lastUpdated: lastUpdated, stopData: stopData, name: name, code: code)
    }

    enum Columns {
        static let syncID = Column("syncID")
        static let id = Column("id")
        static let regionId = Column("regionId")
        static let latitude = Column("latitude")
        static let longitude = Column("longitude")
        static let lastUpdated = Column("lastUpdated")
        static let agencyId = Column("agencyId")
    }
}

struct StagedCachedRoute: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "cachedRouteSync"

    let syncID: String
    let id: String
    let regionId: Int
    let lastUpdated: Double
    let routeData: Data
    let agencyId: String?

    init(record: CachedRoute, syncID: String, agencyId: String? = nil) {
        self.syncID = syncID
        id = record.id
        regionId = record.regionId
        lastUpdated = record.lastUpdated
        routeData = record.routeData
        self.agencyId = agencyId
    }

    var cachedRoute: CachedRoute {
        CachedRoute(id: id, regionId: regionId, lastUpdated: lastUpdated, routeData: routeData)
    }

    enum Columns {
        static let syncID = Column("syncID")
        static let id = Column("id")
        static let regionId = Column("regionId")
        static let lastUpdated = Column("lastUpdated")
        static let agencyId = Column("agencyId")
    }
}

// MARK: - Spotlight Signatures

public extension StopCacheRepository {
    /// Reads persisted Spotlight content signatures keyed by entity ID for `regionId`.
    func spotlightSignatures(regionId: Int) throws -> [String: String] {
        try database.dbQueue.read { db in
            let rows = try SpotlightIndexedStop
                .filter(SpotlightIndexedStop.Columns.regionId == regionId)
                .fetchAll(db)
            return Dictionary(uniqueKeysWithValues: rows.map { ($0.entityId, $0.signature) })
        }
    }

    /// Replaces all persisted Spotlight signatures with `signatures` for `regionId`,
    /// purging rows belonging to any other region in the same transaction.
    func replaceSpotlightSignatures(_ signatures: [String: String], regionId: Int) throws {
        try database.dbQueue.write { db in
            try SpotlightIndexedStop.deleteAll(db)
            for (entityId, signature) in signatures {
                try SpotlightIndexedStop(regionId: regionId, entityId: entityId, signature: signature).insert(db)
            }
        }
    }

    /// Upserts only the provided Spotlight signatures for `regionId`.
    func upsertSpotlightSignatures(_ signatures: [String: String], regionId: Int) throws {
        guard !signatures.isEmpty else { return }
        try database.dbQueue.write { db in
            for (entityId, signature) in signatures {
                try SpotlightIndexedStop(regionId: regionId, entityId: entityId, signature: signature).save(db)
            }
        }
    }

    /// Removes all persisted Spotlight signatures across all regions.
    func clearSpotlightSignatures() throws {
        try database.dbQueue.write { db in
            _ = try SpotlightIndexedStop.deleteAll(db)
        }
    }
}

private struct SpotlightIndexedStop: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "spotlightIndexedStop"

    let regionId: Int
    let entityId: String
    let signature: String

    enum Columns {
        static let regionId = Column("regionId")
        static let entityId = Column("entityId")
        static let signature = Column("signature")
    }
}
