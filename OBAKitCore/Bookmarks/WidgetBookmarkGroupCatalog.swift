//
//  WidgetBookmarkGroupCatalog.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// The bookmark groups the bookmarks widget's settings offer, and the
/// bookmarks a widget set to one of them shows. Each widget on the Home
/// Screen has its own setting, so one can show Home and another Work.
///
/// Pure Foundation logic so `OBAKitTests` (which links `OBAKitCore` rather
/// than `OBAWidget`) can exercise it directly, like `BookmarkControlCatalog`.
public enum WidgetBookmarkGroupCatalog {

    /// The setting's identifier for All Bookmarks, the default. A group's
    /// identifier is its UUID string, which this can never be.
    public static let allBookmarksIdentifier = "all"

    /// One choice in the widget's settings.
    public enum Option: Equatable, Sendable {
        case allBookmarks
        case group(id: UUID, name: String)
        /// A widget's saved choice of a group that has since been deleted.
        case missingGroup(id: UUID)

        public var identifier: String {
            switch self {
            case .allBookmarks: WidgetBookmarkGroupCatalog.allBookmarksIdentifier
            case .group(let id, _), .missingGroup(let id): id.uuidString
            }
        }
    }

    /// What a widget set to a group shows.
    public enum Selection: Equatable, Sendable {
        /// Favorited bookmarks in the region, in the Bookmarks tab's order.
        /// Empty when there are none.
        case bookmarks([BookmarkSnapshot])

        /// The widget's group was deleted. The widget asks for another one
        /// rather than showing bookmarks the rider didn't choose.
        case missingGroup
    }

    /// The group a setting's identifier names: nil for All Bookmarks, and for
    /// a widget added before the setting existed.
    public static func groupID(forIdentifier identifier: String?) -> UUID? {
        identifier.flatMap(UUID.init(uuidString:))
    }

    /// What the settings list: All Bookmarks first, then each group in the
    /// Bookmarks tab's order.
    public static func suggestedOptions(groups: [BookmarkGroupSnapshot]) -> [Option] {
        [.allBookmarks] + sorted(groups).map { .group(id: $0.id, name: $0.name) }
    }

    public static func suggestedOptions(groups: [BookmarkGroup]) -> [Option] {
        suggestedOptions(groups: groups.map(BookmarkGroupSnapshot.init))
    }

    /// The option for each of `identifiers`, in the order asked.
    ///
    /// WidgetKit looks a widget's saved choice up again before each timeline,
    /// and a choice it can't find reaches the widget as no choice at all,
    /// which reads as All Bookmarks. So a deleted group comes back as
    /// `missingGroup`, and the widget asks for another group instead.
    public static func options(for identifiers: [String], groups: [BookmarkGroupSnapshot]) -> [Option] {
        let offered = suggestedOptions(groups: groups)
        return identifiers.compactMap { identifier in
            if let option = offered.first(where: { $0.identifier == identifier }) {
                return option
            }
            return UUID(uuidString: identifier).map { .missingGroup(id: $0) }
        }
    }

    public static func options(for identifiers: [String], groups: [BookmarkGroup]) -> [Option] {
        options(for: identifiers, groups: groups.map(BookmarkGroupSnapshot.init))
    }

    /// The bookmarks a widget set to `groupID` shows: the favorited ones in
    /// `regionIdentifier`, in the Bookmarks tab's order, from that group only,
    /// or from every group and then the ungrouped ones when `groupID` is nil.
    public static func favorites(
        inGroup groupID: UUID?,
        bookmarks: [BookmarkSnapshot],
        groups: [BookmarkGroupSnapshot],
        regionIdentifier: Int
    ) -> Selection {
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

        let favorites = bookmarks.filter { $0.isFavorite && $0.regionIdentifier == regionIdentifier }
        return .bookmarks(shownGroupIDs.flatMap { id in
            favorites.filter { $0.groupID == id }.sorted { $0.sortOrder < $1.sortOrder }
        })
    }

    public static func favorites(
        inGroup groupID: UUID?,
        bookmarks: [Bookmark],
        groups: [BookmarkGroup],
        regionIdentifier: Int
    ) -> Selection {
        favorites(
            inGroup: groupID,
            bookmarks: bookmarks.map(BookmarkSnapshot.init),
            groups: groups.map(BookmarkGroupSnapshot.init),
            regionIdentifier: regionIdentifier
        )
    }

    private static func sorted(_ groups: [BookmarkGroupSnapshot]) -> [BookmarkGroupSnapshot] {
        groups.sorted { $0.sortOrder < $1.sortOrder }
    }
}
