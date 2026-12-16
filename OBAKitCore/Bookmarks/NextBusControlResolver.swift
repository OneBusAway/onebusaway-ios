//
//  NextBusControlResolver.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Resolved state rendered by the Control Center / Lock Screen Next Bus quick-action control.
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

/// Resolves the primary bookmark and its next route label for `NextBusControlWidget`.
///
/// Controls have no timeline, so relative countdowns are omitted to avoid displaying stale
/// minutes on the Lock Screen or Control Center; tapping opens the stop with live times.
/// Lives in `OBAKitCore` so `OBAKitTests` can verify cached-bookmark value resolution
/// without linking the widget extension target directly.
public enum NextBusControlResolver {
    /// Picks the primary bookmark in `regionIdentifier`, prioritizing favorited bookmarks
    /// in stored order before falling back to the first region bookmark.
    public static func primaryBookmark(from bookmarks: [Bookmark], regionIdentifier: Int?) -> Bookmark? {
        let offered = BookmarkControlCatalog.bookmarks(from: bookmarks, regionIdentifier: regionIdentifier)
        return offered.first(where: \.isFavorite) ?? offered.first
    }

    /// Resolves the control's bookmark title and next route subtitle from cached bookmarks and arrivals.
    public static func resolve(
        bookmarks: [Bookmark],
        regionIdentifier: Int?,
        arrivalsForBookmark: (Bookmark) -> [ArrivalDeparture],
        scheduledForBookmark: (Bookmark) -> [ScheduledDeparture] = { _ in [] },
        now: Date = Date(),
        emptyTitle: String,
        emptySubtitle: String,
        noDeparturesSubtitle: String
    ) -> NextBusControlState {
        guard let bookmark = primaryBookmark(from: bookmarks, regionIdentifier: regionIdentifier) else {
            return NextBusControlState(
                bookmarkID: nil,
                title: emptyTitle,
                subtitle: emptySubtitle
            )
        }

        let candidates: [ArrivalDeparture]
        if let tripKey = TripBookmarkKey(bookmark: bookmark) {
            candidates = arrivalsForBookmark(bookmark).tripKeyGroupedElements[tripKey] ?? []
        } else {
            candidates = arrivalsForBookmark(bookmark)
        }
        let upcomingLive = candidates
            .filter { $0.arrivalDepartureDate > now }
            .sorted { $0.arrivalDepartureDate < $1.arrivalDepartureDate }

        if let next = upcomingLive.first {
            let route = next.routeShortName.isEmpty ? (bookmark.routeShortName ?? "") : next.routeShortName
            let headsign = next.tripHeadsign ?? bookmark.tripHeadsign ?? ""
            let subtitle = routeSubtitle(route: route, headsign: headsign, bookmark: bookmark) ?? noDeparturesSubtitle
            return NextBusControlState(
                bookmarkID: bookmark.id,
                title: bookmark.name,
                subtitle: subtitle
            )
        }

        let upcomingScheduled = scheduledForBookmark(bookmark)
            .filter { $0.date > now }
            .sorted { $0.date < $1.date }

        if let nextScheduled = upcomingScheduled.first {
            let route = nextScheduled.route?.shortName ?? bookmark.routeShortName ?? ""
            let headsign = nextScheduled.tripHeadsign.isEmpty ? (bookmark.tripHeadsign ?? "") : nextScheduled.tripHeadsign
            let subtitle = routeSubtitle(route: route, headsign: headsign, bookmark: bookmark) ?? noDeparturesSubtitle
            return NextBusControlState(
                bookmarkID: bookmark.id,
                title: bookmark.name,
                subtitle: subtitle
            )
        }

        let fallbackSubtitle = routeSubtitle(
            route: bookmark.routeShortName ?? "",
            headsign: bookmark.tripHeadsign ?? "",
            bookmark: bookmark
        ) ?? noDeparturesSubtitle

        return NextBusControlState(
            bookmarkID: bookmark.id,
            title: bookmark.name,
            subtitle: fallbackSubtitle
        )
    }

    private static func routeSubtitle(route: String, headsign: String, bookmark: Bookmark) -> String? {
        guard !route.isEmpty else { return nil }
        let label = headsign.isEmpty ? route : "\(route) · \(headsign)"
        if label != bookmark.name {
            return label
        }
        return bookmark.stop.name != bookmark.name ? bookmark.stop.name : nil
    }
}
