//
//  StopSearchMatcher.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// Scored stop search result produced by ``StopSearchMatcher``.
public struct StopSearchMatch: Sendable {
    public let stop: Stop
    public let score: Int
    public let distanceMeters: CLLocationDistance?
}

/// Lightweight projection of a cached stop row for ranking before hydrating full `Stop` models.
struct StopSearchCandidate: Sendable {
    let id: StopID
    let name: String
    let code: String
    let latitude: Double
    let longitude: Double
}

/// Normalizes transit queries (acronyms, intersections, diacritics) and ranks stops
/// with bounded Damerau-Levenshtein typo tolerance.
public enum StopSearchMatcher {

    private static let acronymExpansions: [String: [String]] = [
        "uw": ["university of washington", "u district"],
        "seatac": ["sea-tac", "seattle tacoma", "airport"],
        "slc": ["south lake union", "salt lake"],
        "slu": ["south lake union"],
        "sccc": ["seattle central"],
        "cc": ["community college", "convention center"],
        "st": ["street", "station"],
        "ave": ["avenue"],
        "blvd": ["boulevard"],
        "pkwy": ["parkway"],
        "n": ["north"],
        "s": ["south"],
        "e": ["east"],
        "w": ["west"],
        "ne": ["northeast"],
        "nw": ["northwest"],
        "se": ["southeast"],
        "sw": ["southwest"]
    ]

    /// Folds case, width, combining diacritics, and non-decomposing Latin letters
    /// commonly used in transit stop names (`ł`, `ø`, `đ`, `ß`).
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "ø", with: "o")
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "ß", with: "ss")
    }

    /// Folds case and diacritics while normalizing intersection separators (`&`, `/`, `@`, `and`)
    /// into whitespace-delimited alphanumeric tokens.
    public static func normalizedTokens(_ text: String) -> [String] {
        let folded = fold(text)
        let unified = folded
            .replacingOccurrences(of: "&", with: " ")
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: "@", with: " ")
            .replacingOccurrences(of: "-", with: " ")

        return unified
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "and" }
    }

    /// Returns deduplicated lowercase search terms (including acronym expansion words)
    /// suitable for narrowing candidates in SQL `LIKE` queries before in-memory ranking.
    static func sqlSearchTerms(for query: String) -> [String] {
        var terms: [String] = []
        var seen = Set<String>()

        for token in normalizedTokens(query) {
            if token.count >= 2 && seen.insert(token).inserted {
                terms.append(token)
            }
            if let expansions = acronymExpansions[token] {
                for expansion in expansions {
                    for word in normalizedTokens(expansion) where word.count >= 3 && seen.insert(word).inserted {
                        terms.append(word)
                    }
                }
            }
        }
        return terms
    }

    /// Computes optimal string alignment (restricted Damerau-Levenshtein) edit distance
    /// between two normalized strings.
    public static func damerauLevenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs.unicodeScalars)
        let b = Array(rhs.unicodeScalars)
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { dp[i][0] = i }
        for j in 0...n { dp[0][j] = j }

        for i in 1...m {
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(
                    dp[i - 1][j] + 1,
                    dp[i][j - 1] + 1,
                    dp[i - 1][j - 1] + cost
                )
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    best = min(best, dp[i - 2][j - 2] + cost)
                }
                dp[i][j] = best
            }
        }
        return dp[m][n]
    }

    /// Evaluates how well `stop` matches `query`. Returns `nil` when all matching signals miss.
    public static func score(
        stop: Stop,
        query: String,
        coordinate: CLLocationCoordinate2D? = nil,
        allowTypoTolerance: Bool = true
    ) -> StopSearchMatch? {
        guard let result = scoreFields(
            name: stop.name,
            code: stop.code,
            latitude: stop.location.coordinate.latitude,
            longitude: stop.location.coordinate.longitude,
            query: query,
            coordinate: coordinate,
            allowTypoTolerance: allowTypoTolerance
        ) else {
            return nil
        }
        return StopSearchMatch(stop: stop, score: result.score, distanceMeters: result.distanceMeters)
    }

    /// Ranks stops matching `query` by descending match score then ascending distance.
    public static func rank(
        stops: [Stop],
        query: String,
        around coordinate: CLLocationCoordinate2D? = nil,
        limit: Int = 50,
        allowTypoTolerance: Bool = true
    ) -> [Stop] {
        guard limit > 0 else { return [] }
        let matches = stops.compactMap {
            score(stop: $0, query: query, coordinate: coordinate, allowTypoTolerance: allowTypoTolerance)
        }
        let sorted = matches.sorted { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if let ld = lhs.distanceMeters, let rd = rhs.distanceMeters, ld != rd {
                return ld < rd
            }
            return lhs.stop.name.localizedCaseInsensitiveCompare(rhs.stop.name) == .orderedAscending
        }
        return sorted.prefix(limit).map(\.stop)
    }

    private struct RankedCandidate {
        let id: StopID
        let name: String
        let score: Int
        let distanceMeters: CLLocationDistance?
    }

    /// Ranks lightweight SQL candidate rows and returns at most `limit` winning stop IDs.
    static func rankCandidateIDs(
        candidates: [StopSearchCandidate],
        query: String,
        around coordinate: CLLocationCoordinate2D? = nil,
        limit: Int = 50,
        allowTypoTolerance: Bool = true
    ) -> [StopID] {
        guard limit > 0 else { return [] }
        let matches: [RankedCandidate] = candidates.compactMap { candidate in
            guard let result = scoreFields(
                name: candidate.name,
                code: candidate.code,
                latitude: candidate.latitude,
                longitude: candidate.longitude,
                query: query,
                coordinate: coordinate,
                allowTypoTolerance: allowTypoTolerance
            ) else {
                return nil
            }
            return RankedCandidate(
                id: candidate.id,
                name: candidate.name,
                score: result.score,
                distanceMeters: result.distanceMeters
            )
        }
        let sorted = matches.sorted { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if let ld = lhs.distanceMeters, let rd = rhs.distanceMeters, ld != rd {
                return ld < rd
            }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }
        return sorted.prefix(limit).map(\.id)
    }

    private static func scoreFields(
        name: String,
        code: String,
        latitude: Double,
        longitude: Double,
        query: String,
        coordinate: CLLocationCoordinate2D?,
        allowTypoTolerance: Bool
    ) -> (score: Int, distanceMeters: CLLocationDistance?)? {
        let queryTokens = normalizedTokens(query)
        guard !queryTokens.isEmpty else { return nil }

        let foldedName = fold(name)
        let nameTokens = normalizedTokens(name)
        let codeNormalized = fold(code)
        let trimmedQuery = fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let initialism = String(nameTokens.compactMap(\.first))

        var score = 0
        var matchedTokenCount = 0

        if !codeNormalized.isEmpty, codeNormalized == queryTokens.joined(separator: " ") || codeNormalized == trimmedQuery {
            score += 1_000
            matchedTokenCount = queryTokens.count
        } else if !codeNormalized.isEmpty, queryTokens.count == 1, codeNormalized.hasPrefix(queryTokens[0]) {
            score += 650
            matchedTokenCount = 1
        } else if !codeNormalized.isEmpty, queryTokens.count == 1, codeNormalized.contains(queryTokens[0]) {
            score += 500
            matchedTokenCount = 1
        } else {
            for token in queryTokens {
                if let tokenScore = scoreToken(
                    token,
                    foldedName: foldedName,
                    nameTokens: nameTokens,
                    initialism: initialism,
                    allowTypoTolerance: allowTypoTolerance
                ) {
                    score += tokenScore
                    matchedTokenCount += 1
                }
            }
        }

        guard matchedTokenCount == queryTokens.count, score > 0 else { return nil }

        let distance = coordinate.flatMap { center -> CLLocationDistance? in
            guard CLLocationCoordinate2DIsValid(center) else { return nil }
            return CLLocation(latitude: latitude, longitude: longitude)
                .distance(from: CLLocation(latitude: center.latitude, longitude: center.longitude))
        }

        return (score, distance)
    }

    private static func scoreToken(
        _ token: String,
        foldedName: String,
        nameTokens: [String],
        initialism: String,
        allowTypoTolerance: Bool
    ) -> Int? {
        if nameTokens.contains(token) {
            return 200
        }
        if nameTokens.contains(where: { $0.hasPrefix(token) }) {
            return 140
        }
        if token.count >= 2 && initialism.contains(token) {
            return 120
        }
        if let expansions = acronymExpansions[token],
           expansions.contains(where: { foldedName.contains($0) || nameTokens.contains($0) }) {
            return 110
        }
        if token.count >= 3 && foldedName.contains(token) {
            return 90
        }
        if allowTypoTolerance && token.count >= 4 {
            let maxEdits = token.count >= 7 ? 2 : 1
            var bestDistance = Int.max
            for candidate in nameTokens where abs(candidate.count - token.count) <= maxEdits {
                let dist = damerauLevenshteinDistance(token, candidate)
                if dist <= maxEdits {
                    bestDistance = min(bestDistance, dist)
                }
            }
            if bestDistance <= maxEdits {
                return bestDistance == 1 ? 75 : 50
            }
        }
        return nil
    }
}
