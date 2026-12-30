//
//  NextBusControlResolver.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Resolved state rendered by the Control Center / Lock Screen Primary Bookmark quick-action control.
public struct NextBusControlState: Equatable, Sendable {
    public let bookmarkID: UUID?
    public let title: String
    public let subtitle: String
    public let systemImageName: String

    public init(
        bookmarkID: UUID?,
        title: String,
        subtitle: String,
        systemImageName: String = "bus.fill"
    ) {
        self.bookmarkID = bookmarkID
        self.title = title
        self.subtitle = subtitle
        self.systemImageName = systemImageName
    }
}

/// Resolves the rider's first favorited bookmark in the active region for `NextBusControlWidget`.
///
/// Controls reload only on interaction, bookmark changes, or region changes, so resolution
/// uses only the bookmark's stored metadata: route and headsign for trip bookmarks, or the
/// stop name for whole-stop bookmarks, with no network requests or time-dependent text.
/// Lives in `OBAKitCore` so `OBAKitTests` can verify resolution without linking the widget extension.
public enum NextBusControlResolver {
    /// Returns bookmarks in `regionIdentifier` in Bookmarks-tab display order:
    /// groups sorted by `sortOrder`, bookmarks within each group sorted by `sortOrder`,
    /// then ungrouped bookmarks sorted by `sortOrder`.
    public static func orderedBookmarks(
        from bookmarks: [BookmarkSnapshot],
        groups: [BookmarkGroupSnapshot] = [],
        regionIdentifier: Int?
    ) -> [BookmarkSnapshot] {
        guard let regionIdentifier else { return [] }
        let regional = bookmarks.filter { $0.regionIdentifier == regionIdentifier }
        let sortedGroups = groups.sorted { $0.sortOrder < $1.sortOrder }

        var ordered: [BookmarkSnapshot] = []
        ordered.reserveCapacity(regional.count)
        var seenIDs = Set<UUID>()

        for group in sortedGroups {
            let groupBookmarks = regional
                .filter { $0.groupID == group.id }
                .sorted { $0.sortOrder < $1.sortOrder }
            for bookmark in groupBookmarks where seenIDs.insert(bookmark.id).inserted {
                ordered.append(bookmark)
            }
        }

        let ungrouped = regional
            .filter { $0.groupID == nil && !seenIDs.contains($0.id) }
            .sorted { $0.sortOrder < $1.sortOrder }
        for bookmark in ungrouped where seenIDs.insert(bookmark.id).inserted {
            ordered.append(bookmark)
        }

        let orphaned = regional
            .filter { !seenIDs.contains($0.id) }
            .sorted { $0.sortOrder < $1.sortOrder }
        ordered.append(contentsOf: orphaned)

        return ordered
    }

    public static func orderedBookmarks(
        from bookmarks: [Bookmark],
        groups: [BookmarkGroup] = [],
        regionIdentifier: Int?
    ) -> [BookmarkSnapshot] {
        orderedBookmarks(
            from: bookmarks.map(BookmarkSnapshot.init),
            groups: groups.map(BookmarkGroupSnapshot.init),
            regionIdentifier: regionIdentifier
        )
    }

    /// Picks the primary bookmark in `regionIdentifier`, prioritizing favorited bookmarks
    /// in display order before falling back to the first displayed region bookmark.
    public static func primaryBookmark(
        from bookmarks: [BookmarkSnapshot],
        groups: [BookmarkGroupSnapshot] = [],
        regionIdentifier: Int?
    ) -> BookmarkSnapshot? {
        let offered = orderedBookmarks(from: bookmarks, groups: groups, regionIdentifier: regionIdentifier)
        return offered.first(where: \.isFavorite) ?? offered.first
    }

    public static func primaryBookmark(
        from bookmarks: [Bookmark],
        groups: [BookmarkGroup] = [],
        regionIdentifier: Int?
    ) -> BookmarkSnapshot? {
        primaryBookmark(
            from: bookmarks.map(BookmarkSnapshot.init),
            groups: groups.map(BookmarkGroupSnapshot.init),
            regionIdentifier: regionIdentifier
        )
    }

    /// Resolves the control's title and static subtitle from cached bookmarks only.
    public static func resolve(
        bookmarks: [BookmarkSnapshot],
        groups: [BookmarkGroupSnapshot] = [],
        regionIdentifier: Int?,
        emptyTitle: String,
        emptySubtitle: String
    ) -> NextBusControlState {
        guard let bookmark = primaryBookmark(from: bookmarks, groups: groups, regionIdentifier: regionIdentifier) else {
            return NextBusControlState(
                bookmarkID: nil,
                title: emptyTitle,
                subtitle: emptySubtitle
            )
        }

        return NextBusControlState(
            bookmarkID: bookmark.id,
            title: bookmark.name,
            subtitle: staticSubtitle(for: bookmark)
        )
    }

    public static func resolve(
        bookmarks: [Bookmark],
        groups: [BookmarkGroup] = [],
        regionIdentifier: Int?,
        emptyTitle: String,
        emptySubtitle: String
    ) -> NextBusControlState {
        resolve(
            bookmarks: bookmarks.map(BookmarkSnapshot.init),
            groups: groups.map(BookmarkGroupSnapshot.init),
            regionIdentifier: regionIdentifier,
            emptyTitle: emptyTitle,
            emptySubtitle: emptySubtitle
        )
    }

    private static func staticSubtitle(for bookmark: BookmarkSnapshot) -> String {
        if bookmark.isTripBookmark,
           let route = bookmark.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !route.isEmpty {
            let headsign = bookmark.tripHeadsign?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return headsign.isEmpty ? route : "\(route) · \(headsign)"
        }
        return bookmark.stopName
    }
}
