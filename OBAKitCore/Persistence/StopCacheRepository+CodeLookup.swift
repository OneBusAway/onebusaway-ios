//
//  StopCacheRepository+CodeLookup.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import GRDB

extension StopCacheRepository {
    /// Fetches cached stops whose `code` starts with `codePrefix` in `regionId`,
    /// matched case-insensitively and ordered by `code` (case-insensitive) then `id`.
    ///
    /// Empty or whitespace-only prefixes and non-positive `limit` values return `[]`.
    /// Routes are fully hydrated from `cachedRoute` and `cachedRouteSync`.
    public func stops(codePrefix: String, regionId: Int, limit: Int? = nil) -> [Stop] {
        let trimmedPrefix = codePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty else { return [] }
        if let limit, limit <= 0 { return [] }

        do {
            return try database.dbQueue.read { db in
                let cachedStops = try visibleStops(
                    regionId: regionId,
                    codePrefix: trimmedPrefix,
                    limit: limit,
                    in: db
                )
                return try stops(from: cachedStops, regionId: regionId, in: db)
            }
        } catch {
            Logger.error("Failed to fetch stops matching code prefix '\(trimmedPrefix)' in region \(regionId): \(error)")
            return []
        }
    }

    private func visibleStops(
        regionId: Int,
        codePrefix: String,
        limit: Int?,
        in db: Database
    ) throws -> [CachedStop] {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
        let pattern = Self.likePrefixPattern(for: codePrefix)

        var main = CachedStop
            .filter(CachedStop.Columns.regionId == regionId)
            .filter(sql: "code LIKE ? ESCAPE '\\'", arguments: [pattern])
        if let publishedSyncID {
            main = main.filter(
                sql: "NOT EXISTS (SELECT 1 FROM cachedStopSync WHERE syncID = ? AND regionId = cachedStop.regionId AND id = cachedStop.id AND lastUpdated >= cachedStop.lastUpdated)",
                arguments: [publishedSyncID]
            )
        }
        main = main.order(sql: "code COLLATE NOCASE ASC, id ASC")
        if let limit {
            main = main.limit(limit)
        }

        var byID = Dictionary(uniqueKeysWithValues: try main.fetchAll(db).map { ($0.id, $0) })

        if let publishedSyncID {
            var staged = StagedCachedStop
                .filter(StagedCachedStop.Columns.syncID == publishedSyncID)
                .filter(StagedCachedStop.Columns.regionId == regionId)
                .filter(sql: "code LIKE ? ESCAPE '\\'", arguments: [pattern])
                .filter(sql: "NOT EXISTS (SELECT 1 FROM cachedStop WHERE regionId = cachedStopSync.regionId AND id = cachedStopSync.id AND lastUpdated > cachedStopSync.lastUpdated)")
                .order(sql: "code COLLATE NOCASE ASC, id ASC")
            if let limit {
                staged = staged.limit(limit)
            }
            merge(try staged.fetchAll(db), into: &byID)
        }

        return Self.sortByCodePrefixOrder(Array(byID.values), limit: limit)
    }

    private static func likePrefixPattern(for prefix: String) -> String {
        let escaped = prefix
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "\(escaped)%"
    }

    private static func sortByCodePrefixOrder(_ stops: [CachedStop], limit: Int?) -> [CachedStop] {
        let sorted = stops.sorted { lhs, rhs in
            let lhsCode = lhs.code ?? ""
            let rhsCode = rhs.code ?? ""
            if asciiNoCaseLessThan(lhsCode, rhsCode) { return true }
            if asciiNoCaseLessThan(rhsCode, lhsCode) { return false }
            return lhs.id < rhs.id
        }
        return limit.map { Array(sorted.prefix($0)) } ?? sorted
    }

    /// Mirrors SQLite's `COLLATE NOCASE` ordering (ASCII A-Z folded to a-z).
    private static func asciiNoCaseLessThan(_ lhs: String, _ rhs: String) -> Bool {
        var lIter = lhs.utf8.makeIterator()
        var rIter = rhs.utf8.makeIterator()
        while true {
            switch (lIter.next(), rIter.next()) {
            case (nil, nil): return false
            case (nil, .some): return true
            case (.some, nil): return false
            case let (lByte?, rByte?):
                let lFolded = (65...90).contains(lByte) ? lByte + 32 : lByte
                let rFolded = (65...90).contains(rByte) ? rByte + 32 : rByte
                if lFolded != rFolded {
                    return lFolded < rFolded
                }
            }
        }
    }
}
