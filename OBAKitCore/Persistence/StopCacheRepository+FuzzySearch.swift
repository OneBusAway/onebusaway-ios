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
    /// Maximum lightweight candidate rows pulled into memory per fuzzy search call
    /// so each read lock on the shared database queue stays brief.
    private static let maxFuzzyCandidateRows = 250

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
    /// Narrows lightweight candidate projections in SQL first (using the code prefix
    /// indexes, name `LIKE` terms including acronym expansions, and a bounded fallback),
    /// ranks them outside the database read lock, and hydrates only the winning `limit` stops.
    public func searchStopsMatching(
        _ query: String,
        regionId: Int,
        around coordinate: CLLocationCoordinate2D? = nil,
        limit: Int = 50
    ) -> [Stop] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        let validCoordinate = coordinate.flatMap { CLLocationCoordinate2DIsValid($0) ? $0 : nil }
        let candidateLimit = min(max(limit * 6, 120), Self.maxFuzzyCandidateRows)
        let searchTerms = StopSearchMatcher.sqlSearchTerms(for: trimmed)

        do {
            // Brief read #1: fetch lightweight candidate rows without decoding stopData blobs or routes.
            let candidates = try database.dbQueue.read { db in
                try fetchFuzzySearchCandidates(
                    query: trimmed,
                    searchTerms: searchTerms,
                    regionId: regionId,
                    around: validCoordinate,
                    candidateLimit: candidateLimit,
                    in: db
                )
            }
            guard !candidates.isEmpty else { return [] }

            // Score and rank strictly in memory outside the SQLite queue lock.
            let rankedIDs = StopSearchMatcher.rankCandidateIDs(
                candidates: candidates,
                query: trimmed,
                around: validCoordinate,
                limit: limit
            )
            guard !rankedIDs.isEmpty else { return [] }

            // Brief read #2: hydrate only the winning stop IDs (<= limit) with routes.
            return try database.dbQueue.read { db in
                let cachedStops = try visibleStops(stopIDs: rankedIDs, regionId: regionId, in: db)
                let decodedStops = try stops(from: cachedStops, regionId: regionId, in: db)
                let byID = Dictionary(uniqueKeysWithValues: decodedStops.map { ($0.id, $0) })
                return rankedIDs.compactMap { byID[$0] }
            }
        } catch {
            Logger.error("Failed fuzzy search for query in region \(regionId): \(error)")
            return []
        }
    }

    private func fetchFuzzySearchCandidates(
        query: String,
        searchTerms: [String],
        regionId: Int,
        around coordinate: CLLocationCoordinate2D?,
        candidateLimit: Int,
        in db: Database
    ) throws -> [StopSearchCandidate] {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID
        var byID: [StopID: FuzzyCandidateRow] = [:]

        // Pass A: indexed case-insensitive code prefix lookup.
        let codePattern = Self.likePrefixPattern(for: query)
        Self.mergeFuzzyCandidates(
            try fetchFuzzyCodePrefixRows(regionId: regionId, publishedSyncID: publishedSyncID, pattern: codePattern, limit: candidateLimit, in: db),
            into: &byID
        )

        // Pass B: bounded name LIKE lookup for normalized tokens and acronym expansions.
        if !searchTerms.isEmpty, byID.count < candidateLimit {
            let remaining = candidateLimit - byID.count
            Self.mergeFuzzyCandidates(
                try fetchFuzzyNameRows(regionId: regionId, publishedSyncID: publishedSyncID, searchTerms: searchTerms, limit: remaining, in: db),
                into: &byID
            )
        }

        // Pass C: bounded lightweight fallback for non-ASCII diacritics or typo-tolerant matches
        // that SQL ASCII LIKE cannot match (e.g. "lodz" -> "Łódź" or "Belltwn" -> "Belltown").
        if byID.count < candidateLimit {
            let remaining = candidateLimit - byID.count
            Self.mergeFuzzyCandidates(
                try fetchFuzzyFallbackRows(regionId: regionId, publishedSyncID: publishedSyncID, around: coordinate, limit: remaining, in: db),
                into: &byID
            )
        }

        return byID.values.prefix(candidateLimit).map { row in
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

    private func fetchFuzzyNameRows(
        regionId: Int,
        publishedSyncID: String?,
        searchTerms: [String],
        limit: Int,
        in db: Database
    ) throws -> [FuzzyCandidateRow] {
        let likeClauses = searchTerms.map { _ in "name LIKE ? ESCAPE '\\'" }.joined(separator: " OR ")
        let likePatterns = searchTerms.map { "%\(Self.escapeLikePattern($0))%" }

        var mainArgs: [any DatabaseValueConvertible] = [regionId]
        mainArgs.append(contentsOf: likePatterns)
        mainArgs.append(limit)
        var rows = try FuzzyCandidateRow.fetchAll(
            db,
            sql: """
                SELECT id, name, code, latitude, longitude, lastUpdated
                FROM cachedStop
                WHERE regionId = ? AND (\(likeClauses))
                LIMIT ?
                """,
            arguments: StatementArguments(mainArgs)
        )
        if let publishedSyncID {
            var stagedArgs: [any DatabaseValueConvertible] = [publishedSyncID, regionId]
            stagedArgs.append(contentsOf: likePatterns)
            stagedArgs.append(limit)
            rows += try FuzzyCandidateRow.fetchAll(
                db,
                sql: """
                    SELECT id, name, code, latitude, longitude, lastUpdated
                    FROM cachedStopSync
                    WHERE syncID = ? AND regionId = ? AND (\(likeClauses))
                    LIMIT ?
                    """,
                arguments: StatementArguments(stagedArgs)
            )
        }
        return rows
    }

    private func fetchFuzzyFallbackRows(
        regionId: Int,
        publishedSyncID: String?,
        around coordinate: CLLocationCoordinate2D?,
        limit: Int,
        in db: Database
    ) throws -> [FuzzyCandidateRow] {
        let orderClause: String
        let orderArgs: [any DatabaseValueConvertible]
        if let coordinate {
            let scale = cos(coordinate.latitude * .pi / 180)
            orderClause = "(latitude - ?) * (latitude - ?) + ((longitude - ?) * ?) * ((longitude - ?) * ?) ASC"
            orderArgs = [coordinate.latitude, coordinate.latitude, coordinate.longitude, scale, coordinate.longitude, scale]
        } else {
            orderClause = "id ASC"
            orderArgs = []
        }

        var mainArgs: [any DatabaseValueConvertible] = [regionId]
        mainArgs.append(contentsOf: orderArgs)
        mainArgs.append(limit)
        var rows = try FuzzyCandidateRow.fetchAll(
            db,
            sql: """
                SELECT id, name, code, latitude, longitude, lastUpdated
                FROM cachedStop
                WHERE regionId = ?
                ORDER BY \(orderClause)
                LIMIT ?
                """,
            arguments: StatementArguments(mainArgs)
        )
        if let publishedSyncID {
            var stagedArgs: [any DatabaseValueConvertible] = [publishedSyncID, regionId]
            stagedArgs.append(contentsOf: orderArgs)
            stagedArgs.append(limit)
            rows += try FuzzyCandidateRow.fetchAll(
                db,
                sql: """
                    SELECT id, name, code, latitude, longitude, lastUpdated
                    FROM cachedStopSync
                    WHERE syncID = ? AND regionId = ?
                    ORDER BY \(orderClause)
                    LIMIT ?
                    """,
                arguments: StatementArguments(stagedArgs)
            )
        }
        return rows
    }

    private static func mergeFuzzyCandidates(_ rows: [FuzzyCandidateRow], into byID: inout [StopID: FuzzyCandidateRow]) {
        for row in rows {
            if let existing = byID[row.id] {
                if row.lastUpdated >= existing.lastUpdated {
                    byID[row.id] = row
                }
            } else {
                byID[row.id] = row
            }
        }
    }

    private static func escapeLikePattern(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
