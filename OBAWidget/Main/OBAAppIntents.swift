//
//  AppIntents.swift
//  OBAWidget
//
//  Created by Manu on 2024-10-12.
//

import WidgetKit
import AppIntents
import OBAKitCore

/// The bookmarks widget's settings: all favorites, one group, or one bookmark.
///
/// Strings resolve from this extension's `AppIntents.strings`; see `RefreshWidgetIntent`.
struct ConfigurationAppIntent: AppIntent, WidgetConfigurationIntent {
    static let title = LocalizedStringResource("widget_configuration_intent.title", defaultValue: "Bookmarks", table: "AppIntents", bundle: #bundle)
    static let description = IntentDescription(LocalizedStringResource("widget_configuration_intent.description", defaultValue: "See upcoming departures for your bookmarks.", table: "AppIntents", bundle: #bundle))

    /// All Bookmarks by default (`WidgetBookmarkGroupEntityQuery.defaultResult()`).
    @Parameter(title: LocalizedStringResource("widget_configuration_intent.title", defaultValue: "Bookmarks", table: "AppIntents", bundle: #bundle))
    var group: WidgetBookmarkGroupEntity?

    init() {}

    /// The group the widget shows; nil for All Bookmarks, and for a widget
    /// added before the setting existed.
    var groupID: UUID? {
        WidgetBookmarkGroupCatalog.groupID(forIdentifier: group?.id)
    }

    var bookmarkID: UUID? {
        WidgetBookmarkGroupCatalog.bookmarkID(forIdentifier: group?.id)
    }

    func perform() async throws -> some IntentResult {
        return .result()
    }
}

/// A choice in the bookmarks widget's settings.
struct WidgetBookmarkGroupEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("widget_configuration_intent.title", defaultValue: "Bookmarks", table: "AppIntents", bundle: #bundle)
    )
    static let defaultQuery = WidgetBookmarkGroupEntityQuery()

    let option: WidgetBookmarkGroupCatalog.Option

    var id: String { option.identifier }

    init(_ option: WidgetBookmarkGroupCatalog.Option) {
        self.option = option
    }

    var displayRepresentation: DisplayRepresentation {
        switch option {
        case .allBookmarks:
            DisplayRepresentation(title: LocalizedStringResource("widget_bookmark_group_entity.all_bookmarks", defaultValue: "All Bookmarks", table: "AppIntents", bundle: #bundle))
        case .group(_, let name):
            DisplayRepresentation(title: "\(name)")
        case .missingGroup:
            DisplayRepresentation(title: LocalizedStringResource("widget_bookmark_group_entity.missing_group", defaultValue: "Choose Group", table: "AppIntents", bundle: #bundle))
        case .bookmark(_, let name, let stopName):
            DisplayRepresentation(title: "\(name)", subtitle: "\(stopName)")
        case .missingBookmark:
            DisplayRepresentation(title: LocalizedStringResource("select_bookmark_control_intent.title", defaultValue: "Choose Bookmark", table: "AppIntents", bundle: #bundle))
        }
    }
}

/// Reads current groups and favorites when WidgetKit opens settings or resolves a saved choice.
struct WidgetBookmarkGroupEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetBookmarkGroupEntity] {
        let stored = BookmarkControlStore.storedState()
        return WidgetBookmarkGroupCatalog.options(
            for: identifiers,
            groups: stored.groups,
            bookmarks: stored.bookmarks,
            regionIdentifier: stored.region?.regionIdentifier
        ).map(WidgetBookmarkGroupEntity.init)
    }

    func suggestedEntities() async throws -> [WidgetBookmarkGroupEntity] {
        let stored = BookmarkControlStore.storedState()
        return WidgetBookmarkGroupCatalog.suggestedOptions(
            groups: stored.groups,
            bookmarks: stored.bookmarks,
            regionIdentifier: stored.region?.regionIdentifier
        ).map(WidgetBookmarkGroupEntity.init)
    }

    func defaultResult() async -> WidgetBookmarkGroupEntity? {
        WidgetBookmarkGroupEntity(.allBookmarks)
    }
}

// MARK: - RefreshWidgetIntent

/// This intent serves as a way to refresh the widget and its timelines.
///
/// The title is read out of process from this extension's metadata, so it
/// resolves from the extension's own `AppIntents.strings` (OBAWidget/Strings),
/// not OBAKitCore's tables. `#bundle` is the only form the metadata processor
/// accepts; see `TrackBookmarkIntent`.
struct RefreshWidgetIntent: AppIntent {
    static let title = LocalizedStringResource("refresh_widget_intent.title", defaultValue: "Refresh Widget", table: "AppIntents", bundle: #bundle)
    static let isDiscoverable = false

    func perform() async throws -> some IntentResult {
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

// MARK: - Pagination Intents

/// Advances `.systemMedium` widget bookmarks to the next page (wrapping to the first page).
struct NextBookmarkPageIntent: AppIntent {
    static let title = LocalizedStringResource(
        "next_bookmark_page_intent.title",
        defaultValue: "Next Bookmarks Page",
        table: "AppIntents",
        bundle: #bundle
    )
    static let isDiscoverable = false

    /// The widget's bookmark group, as a UUID string; nil for All Bookmarks.
    @Parameter(title: LocalizedStringResource("widget_configuration_intent.group_parameter_title", defaultValue: "Bookmark Group", table: "AppIntents", bundle: #bundle))
    var groupID: String?

    init() {}

    init(groupID: UUID?) {
        self.groupID = groupID?.uuidString
    }

    func perform() async throws -> some IntentResult {
        await performBookmarkPageStep(delta: 1, groupID: groupID)
        return .result()
    }
}

/// Moves `.systemMedium` widget bookmarks to the previous page (wrapping to the last page).
struct PreviousBookmarkPageIntent: AppIntent {
    static let title = LocalizedStringResource(
        "previous_bookmark_page_intent.title",
        defaultValue: "Previous Bookmarks Page",
        table: "AppIntents",
        bundle: #bundle
    )
    static let isDiscoverable = false

    /// The widget's bookmark group, as a UUID string; nil for All Bookmarks.
    @Parameter(title: LocalizedStringResource("widget_configuration_intent.group_parameter_title", defaultValue: "Bookmark Group", table: "AppIntents", bundle: #bundle))
    var groupID: String?

    init() {}

    init(groupID: UUID?) {
        self.groupID = groupID?.uuidString
    }

    func perform() async throws -> some IntentResult {
        await performBookmarkPageStep(delta: -1, groupID: groupID)
        return .result()
    }
}

/// Steps the page of widgets set to `groupID` only, so a widget showing
/// another group stays on its page.
@MainActor
private func performBookmarkPageStep(delta: Int, groupID: String?) {
    let groupID = WidgetBookmarkGroupCatalog.groupID(forIdentifier: groupID)
    let dataProvider = WidgetDataProvider.shared
    let bookmarkCount = dataProvider.currentRegionBookmarkCount(groupID: groupID)
    let paginator = WidgetBookmarkPaginator(userDefaults: dataProvider.userDefaults, groupID: groupID)
    // No explicit reload: WidgetKit reloads the widget after a `Button(intent:)`
    // intent's `perform()` returns.
    paginator.step(by: delta, bookmarkCount: bookmarkCount)
}
