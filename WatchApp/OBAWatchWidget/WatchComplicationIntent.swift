//
//  WatchComplicationIntent.swift
//  OBAWatchWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import Foundation
import OBAKitCore
import WidgetKit

/// Configuration intent allowing watch riders to pin a specific synced bookmark
/// per watch face or Smart Stack complication slot.
struct SelectWatchBookmarkIntent: AppIntent, WidgetConfigurationIntent {
    static let title: LocalizedStringResource = LocalizedStringResource(
        "watch_complication.intent.title",
        defaultValue: "Select Bookmark",
        table: "AppIntents",
        bundle: #bundle
    )
    static let description = IntentDescription(
        LocalizedStringResource(
            "watch_complication.intent.description",
            defaultValue: "Choose which bookmarked stop to show in this complication.",
            table: "AppIntents",
            bundle: #bundle
        )
    )

    @Parameter(
        title: LocalizedStringResource(
            "watch_complication.intent.bookmark_parameter",
            defaultValue: "Bookmark",
            table: "AppIntents",
            bundle: #bundle
        )
    )
    var bookmark: WatchBookmarkEntity?

    init() {}

    init(bookmark: WatchBookmarkEntity?) {
        self.bookmark = bookmark
    }
}

/// A synced watch bookmark presented in the complication configuration picker.
struct WatchBookmarkEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource(
            "watch_complication.entity.type_name",
            defaultValue: "Bookmark",
            table: "AppIntents",
            bundle: #bundle
        )
    )
    static let defaultQuery = WatchBookmarkEntityQuery()

    let id: UUID
    let name: String
    let stopName: String

    init(_ bookmark: WatchBookmark) {
        self.id = bookmark.id
        self.name = bookmark.name
        self.stopName = bookmark.stopName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(stopName)")
    }
}

/// Queries synced watch bookmarks non-destructively via `WatchBookmarkStore(..., quarantineCorrupted: false)`.
struct WatchBookmarkEntityQuery: EntityStringQuery {
    @MainActor
    func entities(for identifiers: [UUID]) async throws -> [WatchBookmarkEntity] {
        guard let provider = WatchComplicationDataProvider.fromMainBundle() else { return [] }
        return provider.bookmarks(withIDs: identifiers).map(WatchBookmarkEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [WatchBookmarkEntity] {
        guard let provider = WatchComplicationDataProvider.fromMainBundle() else { return [] }
        return provider.availableBookmarks().map(WatchBookmarkEntity.init)
    }

    @MainActor
    func entities(matching string: String) async throws -> [WatchBookmarkEntity] {
        guard let provider = WatchComplicationDataProvider.fromMainBundle() else { return [] }
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = provider.availableBookmarks()
        guard !query.isEmpty else {
            return all.map(WatchBookmarkEntity.init)
        }
        return all
            .filter {
                $0.name.localizedCaseInsensitiveContains(query) ||
                $0.stopName.localizedCaseInsensitiveContains(query)
            }
            .map(WatchBookmarkEntity.init)
    }
}
