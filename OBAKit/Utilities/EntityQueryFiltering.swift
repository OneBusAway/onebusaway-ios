//
//  EntityQueryFiltering.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import Foundation

/// String comparison predicates shared across AppIntents `EntityPropertyQuery` implementations.
nonisolated public enum EntityStringFilter: Sendable, Equatable {
    case equalTo(String?)
    case notEqualTo(String?)
    case contains(String)
    case hasPrefix(String)
    case hasSuffix(String)

    func matches(_ candidate: String?) -> Bool {
        switch self {
        case .equalTo(let expected):
            guard let expected else { return candidate == nil }
            guard let candidate else { return false }
            return Self.isEqual(candidate, expected)
        case .notEqualTo(let excluded):
            guard let excluded else { return candidate != nil }
            guard let candidate else { return true }
            return !Self.isEqual(candidate, excluded)
        case .contains(let substring):
            guard let candidate, !substring.isEmpty else { return false }
            return candidate.localizedStandardContains(substring)
        case .hasPrefix(let prefix):
            guard let candidate, !prefix.isEmpty else { return false }
            return candidate.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        case .hasSuffix(let suffix):
            guard let candidate, !suffix.isEmpty else { return false }
            return candidate.range(of: suffix, options: [.anchored, .backwards, .caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    private static func isEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }
}

/// Shared filtering, sorting, and limiting helpers for `EntityPropertyQuery` types.
nonisolated enum EntityPropertyFiltering {
    static func filter<Entity, Comparator>(
        _ entities: [Entity],
        comparators: [Comparator],
        mode: EntityQueryComparatorMode,
        matches: (Entity, Comparator) -> Bool
    ) -> [Entity] {
        guard !comparators.isEmpty else { return entities }
        return entities.filter { entity in
            switch mode {
            case .and:
                comparators.allSatisfy { matches(entity, $0) }
            case .or:
                comparators.contains { matches(entity, $0) }
            }
        }
    }

    static func sort<Entity>(
        _ entities: [Entity],
        by sorts: [(PartialKeyPath<Entity>, EntityQuerySort<Entity>.Ordering)],
        compare: (Entity, Entity, PartialKeyPath<Entity>) -> ComparisonResult
    ) -> [Entity] {
        guard !sorts.isEmpty else { return entities }
        return entities.sorted { lhs, rhs in
            for (keyPath, order) in sorts {
                let rawResult = compare(lhs, rhs, keyPath)
                let ordered = applyOrder(rawResult, order: order)
                if ordered != .orderedSame {
                    return ordered == .orderedAscending
                }
            }
            return false
        }
    }

    static func compareOptionalStrings(_ lhs: String?, _ rhs: String?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): .orderedSame
        case (nil, .some): .orderedDescending
        case (.some, nil): .orderedAscending
        case let (l?, r?): l.localizedStandardCompare(r)
        }
    }

    static func compareValues<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }

    static func compareBools(_ lhs: Bool, _ rhs: Bool) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs ? .orderedDescending : .orderedAscending
    }

    static func applyOrder<Entity>(
        _ result: ComparisonResult,
        order: EntityQuerySort<Entity>.Ordering
    ) -> ComparisonResult {
        switch order {
        case .ascending:
            return result
        case .descending:
            switch result {
            case .orderedAscending: return .orderedDescending
            case .orderedDescending: return .orderedAscending
            case .orderedSame: return .orderedSame
            }
        }
    }

    static func limit<Entity>(_ entities: [Entity], to limit: Int?) -> [Entity] {
        guard let limit else { return entities }
        guard limit > 0 else { return [] }
        return Array(entities.prefix(limit))
    }

    static func nonBlank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
