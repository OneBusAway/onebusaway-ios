//
//  TrackBookmarkIntent.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import OBAKitCore

/// Starts a Live Activity for a trip bookmark via Shortcuts.
///
/// The intent only queues the bookmark id in the app-group defaults and opens
/// the app (foreground: `openAppWhenRun` < iOS 26, `.foreground(.immediate)` ≥ 26).
/// `Application` starts the activity on the existing Track path once arrivals
/// load — ActivityKit is not called from the intent, and no `Activity` is
/// captured into a `Task`. See #1222.
///
/// Not `nonisolated`: `@Parameter` property wrappers are incompatible with a
/// nonisolated AppIntent type on this SDK (entity/query/provider stay opted out).
///
/// Every user-facing string on the intent surface names an explicit key in
/// the `AppIntents.strings` table. Shortcuts and Siri resolve them out of
/// process from the app's `Metadata.appintents` (OBAKit's is merged into it),
/// which records only key, table, and default value; the lookup bundle is
/// implicitly the one holding that metadata, so the table ships in the app,
/// from `Apps/Shared/CommonClient`. In-process lookups use the default bundle,
/// `.main`, to read the same table; `#bundle` would name OBAKit's resource
/// bundle, which doesn't have it. (The processor rejects any explicit bundle,
/// even `.main`: "requires 'LocalizedStringResource' to use the main bundle".)
/// A separate table keeps `scripts/extract_strings`, which regenerates
/// `Localizable.strings` from `OBALoc` calls only, from deleting these keys.
public struct TrackBookmarkIntent: AppIntent {
    public static let title = LocalizedStringResource("track_bookmark_intent.title", defaultValue: "Track Bookmark", table: "AppIntents")
    public static let description = IntentDescription(LocalizedStringResource("track_bookmark_intent.description", defaultValue: "Start a Live Activity for a bookmarked trip.", table: "AppIntents"))
    // iOS 18–25. Deprecated in iOS 26, where `supportedModes` takes precedence.
    public static let openAppWhenRun = true

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .foreground(.immediate) }

    public init() {}

    /// For the Track button on the Next Departures card (#1554).
    public init(bookmark: BookmarkEntity) {
        self.bookmark = bookmark
    }

    @Parameter(title: LocalizedStringResource("bookmark_entity.parameter_title", defaultValue: "Bookmark", table: "AppIntents"))
    public var bookmark: BookmarkEntity

    public func perform() async throws -> some IntentResult {
        guard let suite = Bundle.main.appGroup,
              let defaults = UserDefaults(suiteName: suite) else {
            Logger.error("Track Bookmark Shortcut: app group UserDefaults unavailable; cannot queue a Live Activity.")
            throw TrackTripControlError.noTripBookmarks
        }

        let store = UserDefaultsStore(userDefaults: defaults)
        let currentRegionID = defaults.object(forKey: BookmarkIntentMapping.regionIdentifierUserDefaultsKey) as? Int
        guard let matched = store.findBookmark(id: bookmark.id),
              matched.isTripBookmark,
              matched.regionIdentifier == currentRegionID else {
            Logger.warn("Track Bookmark Shortcut: bookmark \(bookmark.id) is unavailable or not a trip bookmark in region \(String(describing: currentRegionID)).")
            throw TrackTripControlError.noTripBookmarks
        }

        LiveActivityShortcutRequest.store(matched.id, userDefaults: defaults)
        return .result()
    }
}

/// App Entity types are extracted off the main actor; OBAKit defaults to `@MainActor`.
/// Not `nonisolated` on the struct itself: `@Property` property wrappers are
/// incompatible with a `nonisolated` type under default `@MainActor` isolation.
/// `AppEntity` conformance and read accessors remain `nonisolated`.
public struct BookmarkEntity: AppEntity {
    nonisolated public static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("bookmark_entity.type_name", defaultValue: "Bookmark", table: "AppIntents")
    )
    nonisolated public static let defaultQuery = BookmarkEntityQuery()

    nonisolated public let id: UUID

    @Property(title: LocalizedStringResource("bookmark_entity.property.name", defaultValue: "Name", table: "AppIntents"))
    public var name: String

    @Property(title: LocalizedStringResource("bookmark_entity.property.route_name", defaultValue: "Route", table: "AppIntents"))
    public var routeName: String?

    @Property(title: LocalizedStringResource("bookmark_entity.property.stop_name", defaultValue: "Stop", table: "AppIntents"))
    public var stopName: String?

    @Property(title: LocalizedStringResource("bookmark_entity.property.is_favorite", defaultValue: "Favorite", table: "AppIntents"))
    public var isFavorite: Bool

    @Property(title: LocalizedStringResource("bookmark_entity.property.region_identifier", defaultValue: "Region", table: "AppIntents"))
    public var regionIdentifier: Int

    nonisolated public init(
        id: UUID,
        name: String,
        routeName: String? = nil,
        stopName: String? = nil,
        isFavorite: Bool = false,
        regionIdentifier: Int = 0
    ) {
        self.id = id
        self.name = name
        self.routeName = routeName
        self.stopName = stopName
        self.isFavorite = isFavorite
        self.regionIdentifier = regionIdentifier
    }

    nonisolated public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

/// Property filter comparators supported by `BookmarkEntityQuery`.
nonisolated public enum BookmarkQueryComparator: Sendable, Equatable {
    case name(EntityStringFilter)
    case routeName(EntityStringFilter)
    case stopName(EntityStringFilter)
    case isFavorite(Bool, equal: Bool)
    case regionIdentifier(Int, equal: Bool)
}

nonisolated public struct BookmarkEntityQuery: EntityStringQuery, EntityPropertyQuery {
    private let userDefaultsProvider: @Sendable () -> UserDefaults?

    public init() {
        self.userDefaultsProvider = Self.appGroupDefaults
    }

    init(userDefaultsProvider: @escaping @Sendable () -> UserDefaults?) {
        self.userDefaultsProvider = userDefaultsProvider
    }

    public static var properties: QueryProperties {
        QueryProperties {
            Property(\BookmarkEntity.$name) {
                EqualToComparator { .name(.equalTo($0)) }
                NotEqualToComparator { .name(.notEqualTo($0)) }
                ContainsComparator { .name(.contains($0)) }
                HasPrefixComparator { .name(.hasPrefix($0)) }
                HasSuffixComparator { .name(.hasSuffix($0)) }
            }
            Property(\BookmarkEntity.$routeName) {
                EqualToComparator { .routeName(.equalTo($0)) }
                NotEqualToComparator { .routeName(.notEqualTo($0)) }
                ContainsComparator { .routeName(.contains($0)) }
                HasPrefixComparator { .routeName(.hasPrefix($0)) }
                HasSuffixComparator { .routeName(.hasSuffix($0)) }
            }
            Property(\BookmarkEntity.$stopName) {
                EqualToComparator { .stopName(.equalTo($0)) }
                NotEqualToComparator { .stopName(.notEqualTo($0)) }
                ContainsComparator { .stopName(.contains($0)) }
                HasPrefixComparator { .stopName(.hasPrefix($0)) }
                HasSuffixComparator { .stopName(.hasSuffix($0)) }
            }
            Property(\BookmarkEntity.$isFavorite) {
                EqualToComparator { .isFavorite($0, equal: true) }
                NotEqualToComparator { .isFavorite($0, equal: false) }
            }
            Property(\BookmarkEntity.$regionIdentifier) {
                EqualToComparator { .regionIdentifier($0, equal: true) }
                NotEqualToComparator { .regionIdentifier($0, equal: false) }
            }
        }
    }

    public static var sortingOptions: SortingOptions {
        SortingOptions {
            SortableBy(\.$name)
            SortableBy(\.$routeName)
            SortableBy(\.$stopName)
            SortableBy(\.$isFavorite)
            SortableBy(\.$regionIdentifier)
        }
    }

    public static var findIntentDescription: IntentDescription? {
        IntentDescription(
            LocalizedStringResource(
                "bookmark_entity_query.find_description",
                defaultValue: "Find trip bookmarks matching the given filters.",
                table: "AppIntents"
            )
        )
    }

    public func entities(for identifiers: [UUID]) async throws -> [BookmarkEntity] {
        let (bookmarks, regionID) = loadBookmarksAndRegion()
        return BookmarkIntentMapping.entities(for: identifiers, from: bookmarks, regionIdentifier: regionID)
    }

    public func suggestedEntities() async throws -> [BookmarkEntity] {
        tripBookmarkEntities()
    }

    public func entities(matching string: String) async throws -> [BookmarkEntity] {
        BookmarkIntentMapping.matching(string, in: tripBookmarkEntities())
    }

    public func entities(
        matching comparators: [BookmarkQueryComparator],
        mode: ComparatorMode,
        sortedBy: [EntityQuerySort<BookmarkEntity>],
        limit: Int?
    ) async throws -> [BookmarkEntity] {
        let (bookmarks, regionID) = loadBookmarksAndRegion()
        return BookmarkIntentMapping.entities(
            matching: comparators,
            mode: mode,
            sortedBy: sortedBy.map { ($0.by, $0.order) },
            limit: limit,
            from: bookmarks,
            currentRegionIdentifier: regionID
        )
    }

    /// Trip bookmarks in the current region only. A whole-stop bookmark has
    /// no single route to Track; an out-of-region trip bookmark never gets
    /// arrivals loaded, so offering it would queue a request that cannot start.
    private func tripBookmarkEntities() -> [BookmarkEntity] {
        let (bookmarks, regionID) = loadBookmarksAndRegion()
        return BookmarkIntentMapping.entities(from: bookmarks, regionIdentifier: regionID)
    }

    private func loadBookmarksAndRegion() -> (bookmarks: [Bookmark], regionID: Int?) {
        guard let defaults = userDefaultsProvider() else { return ([], nil) }
        let store = UserDefaultsStore(userDefaults: defaults)
        let regionID = defaults.object(forKey: BookmarkIntentMapping.regionIdentifierUserDefaultsKey) as? Int
        return (store.bookmarks, regionID)
    }

    private static func appGroupDefaults() -> UserDefaults? {
        guard let suite = Bundle.main.appGroup,
              let defaults = UserDefaults(suiteName: suite) else { return nil }
        return defaults
    }
}

nonisolated enum BookmarkIntentMapping {
    static let regionIdentifierUserDefaultsKey = RegionsService.currentRegionIdentifierUserDefaultsKey
    static let searchResultLimit = 20

    static func entity(for bookmark: Bookmark) -> BookmarkEntity {
        BookmarkEntity(
            id: bookmark.id,
            name: bookmark.name,
            routeName: EntityPropertyFiltering.nonBlank(bookmark.routeShortName),
            stopName: EntityPropertyFiltering.nonBlank(bookmark.stop.name),
            isFavorite: bookmark.isFavorite,
            regionIdentifier: bookmark.regionIdentifier
        )
    }

    static func entities(from bookmarks: [Bookmark], regionIdentifier: Int?) -> [BookmarkEntity] {
        bookmarks
            .filter { $0.isTripBookmark && $0.regionIdentifier == regionIdentifier }
            .map(entity(for:))
    }

    static func entities(for identifiers: [UUID], from bookmarks: [Bookmark], regionIdentifier: Int?) -> [BookmarkEntity] {
        let eligible = entities(from: bookmarks, regionIdentifier: regionIdentifier)
        let map = Dictionary(eligible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { map[$0] }
    }

    static func matching(_ query: String, in entities: [BookmarkEntity]) -> [BookmarkEntity] {
        let hits = entities.filter { entity in
            entity.name.localizedStandardContains(query)
        }
        return Array(hits.prefix(searchResultLimit))
    }

    static func entities(
        matching comparators: [BookmarkQueryComparator],
        mode: EntityQueryComparatorMode,
        sortedBy: [(PartialKeyPath<BookmarkEntity>, EntityQuerySort<BookmarkEntity>.Ordering)],
        limit: Int?,
        from bookmarks: [Bookmark],
        currentRegionIdentifier: Int?
    ) -> [BookmarkEntity] {
        let filtersByRegion = comparators.contains { comparator in
            if case .regionIdentifier = comparator { return true }
            return false
        }

        let candidates: [BookmarkEntity]
        if filtersByRegion {
            candidates = bookmarks.filter(\.isTripBookmark).map(entity(for:))
        } else {
            guard let currentRegionIdentifier else { return [] }
            candidates = entities(from: bookmarks, regionIdentifier: currentRegionIdentifier)
        }

        let filtered = EntityPropertyFiltering.filter(candidates, comparators: comparators, mode: mode, matches: matches)
        let sorted = EntityPropertyFiltering.sort(filtered, by: sortedBy, compare: compare)
        return EntityPropertyFiltering.limit(sorted, to: limit)
    }

    private static func matches(_ entity: BookmarkEntity, _ comparator: BookmarkQueryComparator) -> Bool {
        switch comparator {
        case .name(let filter):
            return filter.matches(entity.name)
        case .routeName(let filter):
            return filter.matches(entity.routeName)
        case .stopName(let filter):
            return filter.matches(entity.stopName)
        case .isFavorite(let expected, let equal):
            return equal ? (entity.isFavorite == expected) : (entity.isFavorite != expected)
        case .regionIdentifier(let expected, let equal):
            return equal ? (entity.regionIdentifier == expected) : (entity.regionIdentifier != expected)
        }
    }

    private static func compare(
        _ lhs: BookmarkEntity,
        _ rhs: BookmarkEntity,
        keyPath: PartialKeyPath<BookmarkEntity>
    ) -> ComparisonResult {
        switch keyPath {
        case \BookmarkEntity.$name, \BookmarkEntity.name:
            return lhs.name.localizedStandardCompare(rhs.name)
        case \BookmarkEntity.$routeName, \BookmarkEntity.routeName:
            return EntityPropertyFiltering.compareOptionalStrings(lhs.routeName, rhs.routeName)
        case \BookmarkEntity.$stopName, \BookmarkEntity.stopName:
            return EntityPropertyFiltering.compareOptionalStrings(lhs.stopName, rhs.stopName)
        case \BookmarkEntity.$isFavorite, \BookmarkEntity.isFavorite:
            return EntityPropertyFiltering.compareBools(lhs.isFavorite, rhs.isFavorite)
        case \BookmarkEntity.$regionIdentifier, \BookmarkEntity.regionIdentifier:
            return EntityPropertyFiltering.compareValues(lhs.regionIdentifier, rhs.regionIdentifier)
        default:
            return .orderedSame
        }
    }
}
