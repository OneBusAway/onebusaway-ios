//
//  StopCacheRepository+FuzzySearch.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import GRDB

extension StopCacheRepository {
    /// Page size for lightweight candidate scans so each hold on `dbQueue` stays
    /// brief and never starves map reads while still scanning the full region.
    private static let fuzzyCandidatePageSize = 1_000

    private struct FuzzyCandidateRow: FetchableRecord, Decodable {
        let id: String
        let name: String?
        let code: String?
        let latitude: Double
        let longitude: Double
        let lastUpdated: Double
    }

    /// Fetches cached stops matching `query` using acronym, intersection,
    /// diacritic folding, and bounded typo tolerance via ``StopSearchMatcher``.
    ///
    /// Reads only lightweight `(id, name, code, latitude, longitude, lastUpdated)` columns
    /// across short paged transactions (starting with the code-prefix index so exact code
    /// hits stay ordered first), ranks in memory outside the database lock, and hydrates
    /// only the winning `limit` stops with their routes.
    ///
    /// `acronyms` are the region's own, from ``StopSearchAcronyms``.
    public func searchStopsMatching(
        _ query: String,
        regionId: Int,
        acronyms: StopSearchAcronyms = .none,
        around coordinate: CLLocationCoordinate2D? = nil,
        limit: Int = 50
    ) -> [Stop] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        let validCoordinate = coordinate.flatMap { CLLocationCoordinate2DIsValid($0) ? $0 : nil }

        do {
            try Task.checkCancellation()
            let candidates = try fetchAllFuzzySearchCandidates(
                query: trimmed,
                regionId: regionId,
                codePrefixLimit: max(limit * 2, 100)
            )
            guard !candidates.isEmpty else { return [] }

            // Score and rank strictly in memory outside the SQLite queue lock.
            let rankedIDs = StopSearchMatcher.rankCandidateIDs(
                candidates: candidates,
                query: trimmed,
                acronyms: acronyms,
                around: validCoordinate,
                limit: limit
            )
            guard !rankedIDs.isEmpty, !Task.isCancelled else { return [] }

            // Hydrate only the winning stop IDs (<= limit) with routes.
            return try database.dbQueue.read { db in
                let cachedStops = try visibleStops(stopIDs: rankedIDs, regionId: regionId, in: db)
                let decodedStops = try stops(from: cachedStops, regionId: regionId, in: db)
                let byID = Dictionary(uniqueKeysWithValues: decodedStops.map { ($0.id, $0) })
                return rankedIDs.compactMap { byID[$0] }
            }
        } catch is CancellationError {
            return []
        } catch {
            Logger.error("Failed fuzzy search for query in region \(regionId): \(error)")
            return []
        }
    }

    private func fetchAllFuzzySearchCandidates(
        query: String,
        regionId: Int,
        codePrefixLimit: Int
    ) throws -> [StopSearchCandidate] {
        var orderedRows: [FuzzyCandidateRow] = []
        var indexByID: [StopID: Int] = [:]

        func appendOrUpdate(_ rows: [FuzzyCandidateRow]) {
            for row in rows {
                if let existingIndex = indexByID[row.id] {
                    if row.lastUpdated >= orderedRows[existingIndex].lastUpdated {
                        orderedRows[existingIndex] = row
                    }
                } else {
                    indexByID[row.id] = orderedRows.count
                    orderedRows.append(row)
                }
            }
        }

        // Pass 1: indexed case-insensitive code-prefix hits stay at the front of the ordered array.
        let codePattern = Self.likePrefixPattern(for: query)
        let publishedSyncID = try database.dbQueue.read { db -> String? in
            let syncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
            let codeRows = try fetchFuzzyCodePrefixRows(
                regionId: regionId,
                publishedSyncID: syncID,
                pattern: codePattern,
                limit: codePrefixLimit,
                in: db
            )
            appendOrUpdate(codeRows)
            return syncID
        }

        // Pass 2: brief primary-key-paged lightweight scan across the whole region
        // so diacritic folding, intersections, acronyms, and multi-token queries never lose recall.
        var mainCursor: StopID?
        while true {
            try Task.checkCancellation()
            let page = try database.dbQueue.read { db in
                try fetchMainCandidatePage(regionId: regionId, after: mainCursor, limit: Self.fuzzyCandidatePageSize, in: db)
            }
            appendOrUpdate(page)
            if page.count < Self.fuzzyCandidatePageSize { break }
            mainCursor = page.last?.id
        }

        if let publishedSyncID {
            var stagedCursor: StopID?
            while true {
                try Task.checkCancellation()
                let page = try database.dbQueue.read { db in
                    try fetchStagedCandidatePage(
                        syncID: publishedSyncID,
                        regionId: regionId,
                        after: stagedCursor,
                        limit: Self.fuzzyCandidatePageSize,
                        in: db
                    )
                }
                appendOrUpdate(page)
                if page.count < Self.fuzzyCandidatePageSize { break }
                stagedCursor = page.last?.id
            }
        }

        return orderedRows.map { row in
            StopSearchCandidate(
                id: row.id,
                name: row.name ?? "",
                code: row.code ?? "",
                latitude: row.latitude,
                longitude: row.longitude
            )
        }
    }

    private func fetchFuzzyCodePrefixRows(
        regionId: Int,
        publishedSyncID: String?,
        pattern: String,
        limit: Int,
        in db: Database
    ) throws -> [FuzzyCandidateRow] {
        var rows = try FuzzyCandidateRow.fetchAll(
            db,
            sql: """
                SELECT id, name, code, latitude, longitude, lastUpdated
                FROM cachedStop
                WHERE regionId = ? AND code LIKE ? ESCAPE '\\'
                ORDER BY code COLLATE NOCASE ASC, id ASC
                LIMIT ?
                """,
            arguments: [regionId, pattern, limit]
        )
        if let publishedSyncID {
            rows += try FuzzyCandidateRow.fetchAll(
                db,
                sql: """
                    SELECT id, name, code, latitude, longitude, lastUpdated
                    FROM cachedStopSync
                    WHERE syncID = ? AND regionId = ? AND code LIKE ? ESCAPE '\\'
                    ORDER BY code COLLATE NOCASE ASC, id ASC
                    LIMIT ?
                    """,
                arguments: [publishedSyncID, regionId, pattern, limit]
            )
        }
        return rows
    }

    private func fetchMainCandidatePage(
        regionId: Int,
        after cursor: StopID?,
        limit: Int,
        in db: Database
    ) throws -> [FuzzyCandidateRow] {
        if let cursor {
            return try FuzzyCandidateRow.fetchAll(
                db,
                sql: """
                    SELECT id, name, code, latitude, longitude, lastUpdated
                    FROM cachedStop
                    WHERE regionId = ? AND id > ?
                    ORDER BY id ASC
                    LIMIT ?
                    """,
                arguments: [regionId, cursor, limit]
            )
        }
        return try FuzzyCandidateRow.fetchAll(
            db,
            sql: """
                SELECT id, name, code, latitude, longitude, lastUpdated
                FROM cachedStop
                WHERE regionId = ?
                ORDER BY id ASC
                LIMIT ?
                """,
            arguments: [regionId, limit]
        )
    }

    private func fetchStagedCandidatePage(
        syncID: String,
        regionId: Int,
        after cursor: StopID?,
        limit: Int,
        in db: Database
    ) throws -> [FuzzyCandidateRow] {
        if let cursor {
            return try FuzzyCandidateRow.fetchAll(
                db,
                sql: """
                    SELECT id, name, code, latitude, longitude, lastUpdated
                    FROM cachedStopSync
                    WHERE syncID = ? AND regionId = ? AND id > ?
                    ORDER BY id ASC
                    LIMIT ?
                    """,
                arguments: [syncID, regionId, cursor, limit]
            )
        }
        return try FuzzyCandidateRow.fetchAll(
            db,
            sql: """
                SELECT id, name, code, latitude, longitude, lastUpdated
                FROM cachedStopSync
                WHERE syncID = ? AND regionId = ?
                ORDER BY id ASC
                LIMIT ?
                """,
            arguments: [syncID, regionId, limit]
        )
    }
}
