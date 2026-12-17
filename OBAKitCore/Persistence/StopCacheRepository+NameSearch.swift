//
//  StopCacheRepository+NameSearch.swift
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
    /// Default maximum number of stops returned by a name search query so
    /// broad queries stay bounded in large regions.
    public static let defaultNameSearchLimit = 50

    /// Searches cached stops in `regionId` whose `name` matches `query` as a prefix
    /// or substring after case, diacritic, and width folding.
    ///
    /// Prefix matches rank before non-prefix substring matches. Within each tier,
    /// results are sorted nearest-first when a valid `referenceLocation` is provided,
    /// or alphabetically by normalized name (then `id`) otherwise.
    ///
    /// Empty or whitespace-only queries and non-positive `limit` values return `[]`.
    /// Routes are fully hydrated from `cachedRoute` and `cachedRouteSync`.
    public func stops(
        matchingName query: String,
        regionId: Int,
        near referenceLocation: CLLocation? = nil,
        limit: Int = defaultNameSearchLimit
    ) -> [Stop] {
        let normalizedQuery = Self.normalizeSearchText(query)
        guard !normalizedQuery.isEmpty, limit > 0 else { return [] }

        let validReference = referenceLocation.flatMap { location in
            CLLocationCoordinate2DIsValid(location.coordinate) ? location : nil
        }

        do {
            return try database.dbQueue.read { db in
                let candidates = try visibleNameSearchCandidates(regionId: regionId, in: db)
                let rankedIDs = Self.rankNameMatches(
                    candidates,
                    normalizedQuery: normalizedQuery,
                    referenceLocation: validReference,
                    limit: limit
                )
                guard !rankedIDs.isEmpty else { return [] }

                let cachedStops = try visibleStops(stopIDs: rankedIDs, regionId: regionId, in: db)
                let decodedStops = try stops(from: cachedStops, regionId: regionId, in: db)
                let byID = Dictionary(uniqueKeysWithValues: decodedStops.map { ($0.id, $0) })
                return rankedIDs.compactMap { byID[$0] }
            }
        } catch {
            Logger.error("Failed to search cached stops matching '\(query)' in region \(regionId): \(error)")
            return []
        }
    }

    static func normalizeSearchText(_ text: String) -> String {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
        return folded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func visibleNameSearchCandidates(regionId: Int, in db: Database) throws -> [NameSearchCandidate] {
        let publishedSyncID = try RegionStopSyncState.fetchOne(db, key: regionId)?.publishedSyncID

        let mainRows = try NameSearchCandidate.fetchAll(
            db,
            sql: "SELECT id, name, latitude, longitude, lastUpdated FROM cachedStop WHERE regionId = ?",
            arguments: [regionId]
        )
        var byID = Dictionary(uniqueKeysWithValues: mainRows.map { ($0.id, $0) })

        if let publishedSyncID {
            let stagedRows = try NameSearchCandidate.fetchAll(
                db,
                sql: "SELECT id, name, latitude, longitude, lastUpdated FROM cachedStopSync WHERE syncID = ? AND regionId = ?",
                arguments: [publishedSyncID, regionId]
            )
            for row in stagedRows {
                if let existing = byID[row.id] {
                    if row.lastUpdated >= existing.lastUpdated {
                        byID[row.id] = row
                    }
                } else {
                    byID[row.id] = row
                }
            }
        }

        return Array(byID.values)
    }

    private static func rankNameMatches(
        _ candidates: [NameSearchCandidate],
        normalizedQuery: String,
        referenceLocation: CLLocation?,
        limit: Int
    ) -> [StopID] {
        var matches: [RankedNameMatch] = []

        for candidate in candidates {
            guard let rawName = candidate.name else { continue }
            let foldedName = normalizeSearchText(rawName)
            guard !foldedName.isEmpty else { continue }

            let matchKind: NameMatchKind
            if foldedName.hasPrefix(normalizedQuery) {
                matchKind = .prefix
            } else if foldedName.contains(normalizedQuery) {
                matchKind = .substring
            } else {
                continue
            }

            let distance = referenceLocation.map { ref in
                CLLocation(latitude: candidate.latitude, longitude: candidate.longitude).distance(from: ref)
            }
            matches.append(
                RankedNameMatch(
                    id: candidate.id,
                    matchKind: matchKind,
                    distance: distance,
                    foldedName: foldedName
                )
            )
        }

        matches.sort { lhs, rhs in
            if lhs.matchKind != rhs.matchKind {
                return lhs.matchKind < rhs.matchKind
            }
            if let lhsDistance = lhs.distance, let rhsDistance = rhs.distance, lhsDistance != rhsDistance {
                return lhsDistance < rhsDistance
            }
            if lhs.foldedName != rhs.foldedName {
                return lhs.foldedName < rhs.foldedName
            }
            return lhs.id < rhs.id
        }

        return matches.prefix(limit).map(\.id)
    }
}

private enum NameMatchKind: Int, Comparable {
    case prefix = 0
    case substring = 1

    static func < (lhs: NameMatchKind, rhs: NameMatchKind) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

private struct NameSearchCandidate: FetchableRecord, Decodable {
    let id: String
    let name: String?
    let latitude: Double
    let longitude: Double
    let lastUpdated: Double
}

private struct RankedNameMatch {
    let id: StopID
    let matchKind: NameMatchKind
    let distance: CLLocationDistance?
    let foldedName: String
}
