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
    public let countdownText: String?
    public let systemImageName: String

    public init(
        bookmarkID: UUID?,
        title: String,
        subtitle: String,
        countdownText: String? = nil,
        systemImageName: String = "bus.fill"
    ) {
        self.bookmarkID = bookmarkID
        self.title = title
        self.subtitle = subtitle
        self.countdownText = countdownText
        self.systemImageName = systemImageName
    }
}

/// Resolves the primary bookmark and next upcoming departure countdown for `NextBusControlWidget`.
///
/// Lives in `OBAKitCore` so `OBAKitTests` can verify cached-bookmark value resolution
/// without linking the widget extension target directly.
public enum NextBusControlResolver {
    /// Picks the primary bookmark in `regionIdentifier`, prioritizing favorited bookmarks
    /// in stored order before falling back to the first region bookmark.
    public static func primaryBookmark(from bookmarks: [Bookmark], regionIdentifier: Int?) -> Bookmark? {
        let offered = BookmarkControlCatalog.bookmarks(from: bookmarks, regionIdentifier: regionIdentifier)
        return offered.first(where: \.isFavorite) ?? offered.first
    }

    /// Resolves the control's label and target bookmark from cached bookmarks and arrivals.
    public static func resolve(
        bookmarks: [Bookmark],
        regionIdentifier: Int?,
        arrivalsForBookmark: (Bookmark) -> [ArrivalDeparture],
        scheduledForBookmark: (Bookmark) -> [ScheduledDeparture] = { _ in [] },
        formatters: Formatters,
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
            let countdown = formatters.shortFormattedTime(until: next, now: now)
            let route = next.routeShortName.isEmpty ? bookmark.name : next.routeShortName
            return NextBusControlState(
                bookmarkID: bookmark.id,
                title: "\(route) · \(countdown)",
                subtitle: bookmark.name,
                countdownText: countdown
            )
        }

        let upcomingScheduled = scheduledForBookmark(bookmark)
            .filter { $0.date > now }
            .sorted { $0.date < $1.date }

        if let nextScheduled = upcomingScheduled.first {
            let minutes = nextScheduled.minutes(from: now)
            let temporalState: TemporalState = minutes == 0 ? .present : .future
            let countdown = formatters.shortFormattedTime(untilMinutes: minutes, temporalState: temporalState)
            let route = nextScheduled.route?.shortName ?? bookmark.name
            return NextBusControlState(
                bookmarkID: bookmark.id,
                title: "\(route) · \(countdown)",
                subtitle: bookmark.name,
                countdownText: countdown
            )
        }

        return NextBusControlState(
            bookmarkID: bookmark.id,
            title: bookmark.name,
            subtitle: noDeparturesSubtitle
        )
    }
}
