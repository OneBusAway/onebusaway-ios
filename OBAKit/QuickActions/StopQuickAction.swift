//
//  StopQuickAction.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKitCore

/// A stop on the menu a long press on the app's Home Screen icon shows. Plain
/// values, so which stops make the menu can be tested without `UIApplication`.
struct StopQuickAction: Equatable {
    enum Source: Equatable {
        case bookmark
        case recentStop
    }

    /// The `UIApplicationShortcutItem.type` of every stop item.
    static let type = "org.onebusaway.quickaction.stop"

    enum UserInfoKeys {
        static let stopID = "stopID"
        static let regionID = "regionID"
    }

    let title: String
    let subtitle: String?
    let source: Source
    let stopID: StopID
    let regionID: Int

    /// The Bookmarks and Recent tabs' symbols, so each item says where it came from.
    var iconSystemName: String {
        switch source {
        case .bookmark: Icons.bookmarksTabSymbolName
        case .recentStop: Icons.recentTabSymbolName
        }
    }

    /// The region travels with the stop, so a tap after the rider switches
    /// regions can't load this stop from the wrong region's server.
    var userInfo: [String: any NSSecureCoding] {
        [UserInfoKeys.stopID: stopID as NSString, UserInfoKeys.regionID: NSNumber(value: regionID)]
    }

    var shortcutItem: UIApplicationShortcutItem {
        UIApplicationShortcutItem(
            type: Self.type,
            localizedTitle: title,
            localizedSubtitle: subtitle,
            icon: UIApplicationShortcutIcon(systemImageName: iconSystemName),
            userInfo: userInfo
        )
    }

    /// The stop a tapped item opens, or nil for an item of another type or one
    /// missing its stop or region. The menu can hold items an older version
    /// published (#182), so an unknown item is expected, not an error.
    static func destination(type: String, userInfo: [String: Any]?) -> AppLinksRouter.StopDestination? {
        guard type == Self.type,
              let stopID = userInfo?[UserInfoKeys.stopID] as? String, !stopID.isEmpty,
              let regionID = userInfo?[UserInfoKeys.regionID] as? Int
        else { return nil }

        return AppLinksRouter.StopDestination(stopID: stopID, regionID: regionID)
    }
}

/// Chooses the stops for the Home Screen quick action menu.
enum StopQuickActionBuilder {
    /// The menu shows four of an app's items; the system drops the rest.
    static let maximumCount = 4

    /// The current region's bookmarks in the home sheet's order: pinned first,
    /// then newest. With no bookmarks there, its recent stops, newest first.
    /// One item per stop, at most `maximumCount`, and none without a region.
    static func actions(bookmarks: [Bookmark], recentStops: [Stop], regionID: Int?) -> [StopQuickAction] {
        guard let regionID else { return [] }

        let regionBookmarks = bookmarks
            .filter { $0.regionIdentifier == regionID }
            .sorted(by: HomeBookmarksSectionModel.isOrderedBefore)
        let ordered = regionBookmarks.filter(\.isPinned) + regionBookmarks.filter { !$0.isPinned }

        let candidates: [StopQuickAction]
        if ordered.isEmpty {
            candidates = recentStops
                .filter { $0.regionIdentifier == regionID }
                .map { action(recentStop: $0, regionID: regionID) }
        } else {
            candidates = ordered.map(action(bookmark:))
        }

        var seen = Set<StopID>()
        return Array(candidates.filter { seen.insert($0.stopID).inserted }.prefix(maximumCount))
    }

    /// The rider's name for the bookmark, then the stop it's for. When the name
    /// is the stop's own, the direction tells the two sides of a street apart.
    private static func action(bookmark: Bookmark) -> StopQuickAction {
        let name = bookmark.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let stop = bookmark.stop
        let isStopName = name.isEmpty || name == stop.name

        return StopQuickAction(
            title: isStopName ? stop.name : name,
            subtitle: isStopName ? Formatters.adjectiveFormOfCardinalDirection(stop.direction) : stop.name,
            source: .bookmark,
            stopID: bookmark.stopID,
            regionID: bookmark.regionIdentifier
        )
    }

    private static func action(recentStop stop: Stop, regionID: Int) -> StopQuickAction {
        StopQuickAction(
            title: stop.name,
            subtitle: Formatters.adjectiveFormOfCardinalDirection(stop.direction),
            source: .recentStop,
            stopID: stop.id,
            regionID: regionID
        )
    }
}
