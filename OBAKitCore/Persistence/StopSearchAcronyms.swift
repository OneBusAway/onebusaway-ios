//
//  StopSearchAcronyms.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// The acronyms riders in one region use for its places, such as "UW" for
/// "University of Washington", so stop search can find stops by them.
///
/// An app lists them by region in `OBAKitConfig.StopSearchAcronyms`. A region
/// without a list has none.
public struct StopSearchAcronyms: Equatable, Sendable {
    public static let none = StopSearchAcronyms([:])

    private let expansionsByAcronym: [String: [String]]

    /// - Parameter expansions: What each acronym stands for, as it appears in
    ///   stop names. Case and diacritics don't matter.
    public init(_ expansions: [String: [String]]) {
        // Folded as `StopSearchMatcher` folds the query and the names. An empty
        // expansion is dropped: every name contains it.
        expansionsByAcronym = Dictionary(
            expansions.map { acronym, names in
                (StopSearchMatcher.fold(acronym), names.map(StopSearchMatcher.fold).filter { !$0.isEmpty })
            },
            uniquingKeysWith: +
        )
    }

    /// - Parameter token: A query token from `StopSearchMatcher.normalizedTokens`.
    func expansions(of token: String) -> [String] {
        expansionsByAcronym[token] ?? []
    }
}
