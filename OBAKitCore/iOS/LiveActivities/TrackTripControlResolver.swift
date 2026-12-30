//
//  TrackTripControlResolver.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import ActivityKit
import Foundation

/// Error surfaced as an App Intents dialog when Live Activity trip tracking
/// cannot be toggled because no eligible trip bookmark exists.
public enum TrackTripControlError: LocalizedError, Equatable, Sendable {
    case noTripBookmarks

    public var errorDescription: String? {
        switch self {
        case .noTripBookmarks:
            return WidgetStrings.controlTrackTripNoBookmarksError
        }
    }
}

/// Snapshot rendered by `TrackTripControlToggle` in Control Center and Lock Screen.
public struct TrackTripControlState: Equatable, Sendable {
    public let bookmarkID: UUID?
    public let title: String
    public let subtitle: String
    public let isTracking: Bool
    public let activeActivityID: String?

    public init(
        bookmarkID: UUID?,
        title: String,
        subtitle: String,
        isTracking: Bool,
        activeActivityID: String?
    ) {
        self.bookmarkID = bookmarkID
        self.title = title
        self.subtitle = subtitle
        self.isTracking = isTracking
        self.activeActivityID = activeActivityID
    }
}

/// Outcome of deciding what `TrackTripControlIntent` should do for a requested toggle state.
public enum TrackTripControlAction: Equatable, Sendable {
    case startTracking(bookmarkID: UUID)
    case stopTracking(activityID: String)
    case alreadyStopped
}

/// Resolves the primary trip bookmark and synchronizes toggle state against active
/// `TripAttributes` Live Activities for `TrackTripControlToggle`.
public enum TrackTripControlResolver {
    /// Lightweight descriptor for an in-flight `Activity<TripAttributes>`.
    public struct RunningActivity: Equatable, Sendable {
        public let id: String
        public let staticData: TripAttributes.StaticData

        public init(id: String, staticData: TripAttributes.StaticData) {
            self.id = id
            self.staticData = staticData
        }
    }

    /// Picks the primary *trip* bookmark in `regionIdentifier` in Bookmarks display order,
    /// ignoring whole-stop bookmarks (which have no single route/headsign to track).
    public static func primaryTripBookmark(
        from bookmarks: [BookmarkSnapshot],
        groups: [BookmarkGroupSnapshot] = [],
        regionIdentifier: Int?
    ) -> BookmarkSnapshot? {
        let tripBookmarks = NextBusControlResolver
            .orderedBookmarks(from: bookmarks, groups: groups, regionIdentifier: regionIdentifier)
            .filter(\.isTripBookmark)
        return tripBookmarks.first(where: \.isFavorite) ?? tripBookmarks.first
    }

    public static func primaryTripBookmark(
        from bookmarks: [Bookmark],
        groups: [BookmarkGroup] = [],
        regionIdentifier: Int?
    ) -> BookmarkSnapshot? {
        primaryTripBookmark(
            from: bookmarks.map(BookmarkSnapshot.init),
            groups: groups.map(BookmarkGroupSnapshot.init),
            regionIdentifier: regionIdentifier
        )
    }

    /// Builds `TripAttributes.StaticData` with the same keys as `BookmarkActions.liveActivityStaticData`
    /// so `tracksSameTrip(as:)` identifies activities started from any in-app entry point.
    public static func staticData(for bookmark: BookmarkSnapshot, regionID: Int) -> TripAttributes.StaticData {
        let keys = TripAttributes.StaticData.bookmarkKeys(for: bookmark)
        return TripAttributes.StaticData(
            routeShortName: keys.routeShortName,
            routeHeadsign: keys.routeHeadsign,
            stopID: bookmark.stopID,
            regionID: regionID,
            tripID: ""
        )
    }

    public static func staticData(for bookmark: Bookmark, regionID: Int) -> TripAttributes.StaticData {
        staticData(for: bookmark.snapshot, regionID: regionID)
    }

    /// Returns the ID of the first live activity matching `bookmark`, or `nil` if none is running.
    public static func activeActivityID(
        for bookmark: BookmarkSnapshot,
        regionIdentifier: Int,
        runningActivities: [RunningActivity]
    ) -> String? {
        let targetStaticData = staticData(for: bookmark, regionID: regionIdentifier)
        return runningActivities.first { $0.staticData.tracksSameTrip(as: targetStaticData) }?.id
    }

    public static func activeActivityID(
        for bookmark: Bookmark,
        regionIdentifier: Int,
        runningActivities: [RunningActivity]
    ) -> String? {
        activeActivityID(for: bookmark.snapshot, regionIdentifier: regionIdentifier, runningActivities: runningActivities)
    }

    /// Reads currently live `TripAttributes` activities from ActivityKit, excluding `.dismissed` and `.ended`.
    public static func liveActivitiesSnapshot() -> [RunningActivity] {
        Activity<TripAttributes>.activities.compactMap { activity in
            guard LiveActivityRegistry.isLive(activity.activityState) else { return nil }
            return RunningActivity(id: activity.id, staticData: activity.attributes.staticData)
        }
    }

    /// Resolves toggle display state from cached bookmarks and live activities.
    public static func resolve(
        bookmarks: [BookmarkSnapshot],
        groups: [BookmarkGroupSnapshot] = [],
        regionIdentifier: Int?,
        runningActivities: [RunningActivity],
        emptyTitle: String,
        trackingSubtitle: String,
        idleSubtitle: String
    ) -> TrackTripControlState {
        guard let regionIdentifier,
              let bookmark = primaryTripBookmark(from: bookmarks, groups: groups, regionIdentifier: regionIdentifier) else {
            return TrackTripControlState(
                bookmarkID: nil,
                title: emptyTitle,
                subtitle: idleSubtitle,
                isTracking: false,
                activeActivityID: nil
            )
        }

        let activityID = activeActivityID(
            for: bookmark,
            regionIdentifier: regionIdentifier,
            runningActivities: runningActivities
        )
        let isTracking = activityID != nil

        return TrackTripControlState(
            bookmarkID: bookmark.id,
            title: bookmark.name,
            subtitle: isTracking ? trackingSubtitle : idleSubtitle,
            isTracking: isTracking,
            activeActivityID: activityID
        )
    }

    public static func resolve(
        bookmarks: [Bookmark],
        groups: [BookmarkGroup] = [],
        regionIdentifier: Int?,
        runningActivities: [RunningActivity],
        emptyTitle: String,
        trackingSubtitle: String,
        idleSubtitle: String
    ) -> TrackTripControlState {
        resolve(
            bookmarks: bookmarks.map(BookmarkSnapshot.init),
            groups: groups.map(BookmarkGroupSnapshot.init),
            regionIdentifier: regionIdentifier,
            runningActivities: runningActivities,
            emptyTitle: emptyTitle,
            trackingSubtitle: trackingSubtitle,
            idleSubtitle: idleSubtitle
        )
    }

    /// Computes the side effect for a `SetValueIntent` toggle request, throwing
    /// ``TrackTripControlError/noTripBookmarks`` when no trip bookmark exists in `regionIdentifier`.
    public static func toggleAction(
        targetValue: Bool,
        bookmarks: [BookmarkSnapshot],
        groups: [BookmarkGroupSnapshot] = [],
        regionIdentifier: Int?,
        runningActivities: [RunningActivity]
    ) throws -> TrackTripControlAction {
        guard let regionIdentifier,
              let bookmark = primaryTripBookmark(from: bookmarks, groups: groups, regionIdentifier: regionIdentifier) else {
            throw TrackTripControlError.noTripBookmarks
        }

        if targetValue {
            return .startTracking(bookmarkID: bookmark.id)
        }

        if let activityID = activeActivityID(
            for: bookmark,
            regionIdentifier: regionIdentifier,
            runningActivities: runningActivities
        ) {
            return .stopTracking(activityID: activityID)
        }
        return .alreadyStopped
    }

    public static func toggleAction(
        targetValue: Bool,
        bookmarks: [Bookmark],
        groups: [BookmarkGroup] = [],
        regionIdentifier: Int?,
        runningActivities: [RunningActivity]
    ) throws -> TrackTripControlAction {
        try toggleAction(
            targetValue: targetValue,
            bookmarks: bookmarks.map(BookmarkSnapshot.init),
            groups: groups.map(BookmarkGroupSnapshot.init),
            regionIdentifier: regionIdentifier,
            runningActivities: runningActivities
        )
    }
}

#endif // os(iOS)
