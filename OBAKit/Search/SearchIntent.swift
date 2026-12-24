//
//  SearchIntent.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import OBAKitCore

/// Opens the app's search with the rider's words typed in, from Siri,
/// Shortcuts, or Spotlight's row for searching in the app.
///
/// The `.system.search` schema is what lets Siri run it with the words the
/// rider spoke. iOS 27 renames it `.system.searchInApp`, which an iOS 18
/// target can't name. `ShowInAppSearchResultsIntent` already runs in the
/// foreground, so there is no `openAppWhenRun` or `supportedModes` here.
///
/// Not `nonisolated`, for the same `@Parameter` reason as `TrackBookmarkIntent`.
/// Strings come from `AppIntents.strings`; see `TrackBookmarkIntent` for why.
@AppIntent(schema: .system.search)
public struct SearchIntent: ShowInAppSearchResultsIntent {
    public static let title = LocalizedStringResource("search_intent.title", defaultValue: "Search", table: "AppIntents")
    public static let description = IntentDescription(LocalizedStringResource("search_intent.description", defaultValue: "Open search with the text you give typed in.", table: "AppIntents"))
    public static let searchScopes: [StringSearchScope] = [.general]

    public init() {}

    init(term: String) {
        self.criteria = StringSearchCriteria(term: term)
    }

    @Parameter(
        title: LocalizedStringResource("search_intent.criteria_title", defaultValue: "Search Text", table: "AppIntents"),
        requestValueDialog: IntentDialog(LocalizedStringResource("search_intent.criteria_prompt", defaultValue: "What do you want to search for?", table: "AppIntents"))
    )
    public var criteria: StringSearchCriteria

    public func perform() async throws -> some IntentResult {
        InAppSearchRequest.post(criteria.term)
        return .result()
    }
}

extension Notification.Name {
    /// Posted by `InAppSearchRequest.post(_:)`. `Application` opens search.
    nonisolated static let inAppSearchRequested = Notification.Name("OBA.InAppSearchRequested")
}

/// Hands the Search intent's text to `Application`, which an intent can't
/// reach, the way `PlanTripRequest` does. `Application` observes it from
/// `init`, and `queueOrShowSearch(_:isUIReady:)` holds the text until the UI
/// and a region are ready.
nonisolated enum InAppSearchRequest {
    static let textUserInfoKey = "text"

    /// The most characters search opens with. A street address is far
    /// shorter; Shortcuts can pass a whole document.
    static let maximumLength = 200

    static func post(_ text: String) {
        NotificationCenter.default.post(name: .inAppSearchRequested, object: nil, userInfo: [textUserInfoKey: text])
    }

    /// What search opens with: the words on one line, as the search field
    /// holds them, cut to `maximumLength` characters. Empty text opens search
    /// with nothing typed.
    static func searchText(from text: String) -> String {
        let oneLine = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(oneLine.prefix(maximumLength)).trimmingCharacters(in: .whitespaces)
    }
}
