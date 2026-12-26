//
//  CarPlayStrings.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Localized strings used by the CarPlay templates, reusing existing app and core localization keys.
enum CarPlayStrings {
    static var bookmarksTitle: String {
        Strings.bookmarksTabTitle
    }

    static var nearbyStopsTitle: String {
        Strings.nearbyStops
    }

    static var noNearbyStopsTitle: String {
        OBALoc(
            "nearby_stops_controller.empty_set.title",
            value: "No Nearby Stops",
            comment: "Title shown on CarPlay when there are no nearby transit stops."
        )
    }

    static var noNearbyStopsBody: String {
        OBALoc(
            "nearby_stops_controller.empty_set.body",
            value: "There are no other stops in the vicinity.",
            comment: "Subtitle shown on CarPlay when there are no nearby transit stops."
        )
    }

    static var noUpcomingDepartures: String {
        OBALoc(
            "bookmarks_controller.no_upcoming_departures",
            value: "No upcoming departures",
            comment: "Shown on CarPlay when arrival data has loaded but there are no departures in the near future."
        )
    }

    static var otherBookmarksSectionTitle: String {
        OBALoc(
            "bookmarks_controller.other_bookmarks_section.title",
            value: "Other",
            comment: "Header of the Bookmarks list section holding bookmarks that aren't in a group."
        )
    }

    static func offlineSaved(time: String) -> String {
        let format = OBALoc(
            "bookmark_card.offline_saved_fmt",
            value: "Offline, saved %@",
            comment: "Shown on CarPlay when the device is offline and saved departures stand in. The placeholder is the time they were saved."
        )
        return String(format: format, time)
    }

    static var offlineTimetable: String {
        OBALoc(
            "bookmark_card.offline_timetable",
            value: "Offline, scheduled times",
            comment: "Shown on CarPlay when the device is offline and scheduled timetable departures are displayed."
        )
    }

    static var arrivalsUnavailable: String {
        Strings.arrivalTimesLoadFailed
    }
}
