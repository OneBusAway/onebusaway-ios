//
//  WidgetBookmarkGroupCatalog.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// The bookmark groups and individual favorites a bookmarks widget can show.
/// Each widget has its own selection.
///
/// Pure Foundation logic so `OBAKitTests` (which links `OBAKitCore` rather
/// than `OBAWidget`) can exercise it directly, like `BookmarkControlCatalog`.
public enum WidgetBookmarkGroupCatalog {

    /// The setting's identifier for All Bookmarks, the default. A group's
    /// identifier is its UUID string, which this can never be.
    public static let allBookmarksIdentifier = "all"
    private static let bookmarkIdentifierPrefix = "bookmark:"

    /// One choice in the widget's settings.
    public enum Option: Equatable, Sendable {
        case allBookmarks
        case group(id: UUID, name: String)
        /// A widget's saved choice of a group that has since been deleted.
        case missingGroup(id: UUID)
        case bookmark(id: UUID, name: String, stopName: String)
        /// A saved favorite that cannot currently be shown.
        case missingBookmark(id: UUID)

        public var identifier: String {
            switch self {
            case .allBookmarks: WidgetBookmarkGroupCatalog.allBookmarksIdentifier
            case .group(let id, _), .missingGroup(let id): id.uuidString
            case .bookmark(let id, _, _), .missingBookmark(let id): WidgetBookmarkGroupCatalog.bookmarkIdentifierPrefix + id.uuidString
            }
        }
    }

    /// What a widget set to a group shows.
    public enum Selection {
        /// Favorited bookmarks in the region, in the Bookmarks tab's order.
        /// Empty when there are none.
        case bookmarks([Bookmark])

        /// The widget's group was deleted. The widget asks for another one
        /// rather than showing bookmarks the rider didn't choose.
        case missingGroup
        /// The widget's chosen bookmark is unavailable in the current region.
        case missingBookmark
    }

    /// The group a setting's identifier names: nil for All Bookmarks, and for
    /// a widget added before the setting existed.
    public static func groupID(forIdentifier identifier: String?) -> UUID? {
        identifier.flatMap(UUID.init(uuidString:))
    }

    /// Individual favorites use a separate ID namespace from existing group choices.
    public static func bookmarkID(forIdentifier identifier: String?) -> UUID? {
        guard let identifier, identifier.hasPrefix(bookmarkIdentifierPrefix) else { return nil }
        return UUID(uuidString: String(identifier.dropFirst(bookmarkIdentifierPrefix.count)))
    }

    /// All Bookmarks, groups in their stored order, and regional favorites by name.
    public static func suggestedOptions(
        groups: [BookmarkGroup],
        bookmarks: [Bookmark] = [],
        regionIdentifier: Int? = nil
    ) -> [Option] {
        let groupOptions = sorted(groups).map { Option.group(id: $0.id, name: $0.name) }
        let bookmarkOptions = BookmarkControlCatalog.bookmarks(from: bookmarks, regionIdentifier: regionIdentifier)
            .filter(\.isFavorite)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { Option.bookmark(id: $0.id, name: $0.name, stopName: $0.stop.name) }
        return [.allBookmarks] + groupOptions + bookmarkOptions
    }

    /// The option for each of `identifiers`, in the order asked.
    ///
    /// WidgetKit looks a widget's saved choice up again before each timeline,
    /// and a choice it can't find reaches the widget as no choice at all,
    /// which reads as All Bookmarks. So a deleted group comes back as
    /// `missingGroup`, and the widget asks for another group instead.
    public static func options(
        for identifiers: [String],
        groups: [BookmarkGroup],
        bookmarks: [Bookmark] = [],
        regionIdentifier: Int? = nil
    ) -> [Option] {
        let offered = suggestedOptions(groups: groups, bookmarks: bookmarks, regionIdentifier: regionIdentifier)
        return identifiers.compactMap { identifier in
            if let option = offered.first(where: { $0.identifier == identifier }) {
                return option
            }
            if let bookmarkID = bookmarkID(forIdentifier: identifier) {
                return .missingBookmark(id: bookmarkID)
            }
            return UUID(uuidString: identifier).map { .missingGroup(id: $0) }
        }
    }

    /// The bookmarks a widget set to `groupID` shows: the favorited ones in
    /// `regionIdentifier`, in the Bookmarks tab's order, from that group only,
    /// or from every group and then the ungrouped ones when `groupID` is nil.
    /// A bookmark choice shows just that favorite, regardless of its group.
    public static func favorites(
        inGroup groupID: UUID?,
        bookmarks: [Bookmark],
        groups: [BookmarkGroup],
        regionIdentifier: Int,
        bookmarkID: UUID? = nil
    ) -> Selection {
        let favorites = bookmarks.filter { $0.isFavorite && $0.regionIdentifier == regionIdentifier }
        if let bookmarkID {
            guard let bookmark = favorites.first(where: { $0.id == bookmarkID }) else { return .missingBookmark }
            return .bookmarks([bookmark])
        }

        let sortedGroups = sorted(groups)
        let shownGroupIDs: [UUID?]
        if let groupID {
            guard sortedGroups.contains(where: { $0.id == groupID }) else {
                return .missingGroup
            }
            shownGroupIDs = [groupID]
        } else {
            shownGroupIDs = sortedGroups.map(\.id) + [nil]
        }

        return .bookmarks(shownGroupIDs.flatMap { id in
            favorites.filter { $0.groupID == id }.sorted { $0.sortOrder < $1.sortOrder }
        })
    }

    private static func sorted(_ groups: [BookmarkGroup]) -> [BookmarkGroup] {
        groups.sorted { $0.sortOrder < $1.sortOrder }
    }
}
