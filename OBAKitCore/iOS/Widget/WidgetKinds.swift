//
//  WidgetKinds.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

/// Extension kind identifiers shared by the app (`OBAKit`, which requests
/// reloads) and the widget extension (`OBAWidget`, which registers them).
/// Keeping a single source of truth here prevents the two targets from
/// silently drifting apart (#2006).
public enum WidgetKinds {
    /// Registered `kind` of the Home Screen bookmarks widget (`OBAWidget`).
    public static let bookmarksWidget = "OBAWidget"

    /// Registered `kind` of the Lock Screen next-departure accessory widget (`NextDepartureWidget`).
    public static let nextDepartureWidget = "NextDepartureWidget"

    /// Every Home Screen and Lock Screen widget timeline kind that shows bookmarks,
    /// which the app reloads when they or their arrivals change.
    public static let timelineKinds = [bookmarksWidget, nextDepartureWidget]

    /// Registered `kind` of the Home Screen nearby stops widget (`NearbyStopsWidget`).
    /// Not in `timelineKinds`: it shows no bookmarks, so the app reloads it only
    /// when the region changes.
    public static let nearbyStopsWidget = "OBANearbyStopsWidget"

    /// Registered `kind` of the Control Center / Lock Screen / Action button
    /// Bookmark control (`BookmarkControl`).
    public static let bookmarkControl = "OBABookmarkControl"

    /// Registered `kind` of the Control Center / Lock Screen Primary Bookmark quick-action
    /// control (`NextBusControlWidget`).
    public static let primaryBookmarkControl = "OBAPrimaryBookmarkControl"

    /// Registered `kind` of the Control Center / Lock Screen toggle control for Live Activity
    /// trip tracking (`TrackTripControlToggle`).
    public static let trackTripControl = "OBATrackTripControl"

    /// Every Control Center / Lock Screen control kind registered by the widget extension.
    public static let controlKinds = [bookmarkControl, primaryBookmarkControl, trackTripControl]
}

#endif // os(iOS)
