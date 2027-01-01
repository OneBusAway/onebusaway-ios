//
//  WidgetStrings.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import Foundation

/// Copy for the home-screen bookmarks widget (OBAWidget).
///
/// Lives in OBAKitCore for the same reason as `LiveActivityStaleChrome`: the
/// widget extension links OBAKitCore, so these resolve from OBAKitCore's
/// translated `Localizable.strings` and `scripts/extract_strings` picks them up
/// with the rest of the module. The extension's own `.lproj`s hold only its
/// `AppIntents.strings`, which the system reads out of process.
///
/// Computed rather than stored so a language change takes effect on the next
/// timeline render instead of being frozen at first access.
public enum WidgetStrings {
    /// Name of the widget in the Add Widget gallery.
    public static var galleryDisplayName: String {
        OBALoc("widget.gallery.display_name", value: "Bookmarks", comment: "Name of the bookmarks widget in the iOS Add Widget gallery.")
    }

    /// Description of the widget in the Add Widget gallery.
    public static var galleryDescription: String {
        OBALoc("widget.gallery.description", value: "See upcoming departures for your bookmarks.", comment: "Description of the bookmarks widget in the iOS Add Widget gallery.")
    }

    /// Row subtitle when departures for a bookmark have not been loaded.
    public static var tapForMoreInformation: String {
        OBALoc("widget.tap_for_more_information", value: "Tap for more information", comment: "Widget row subtitle when departures for a bookmark are not loaded yet. Tapping opens the stop in the app.")
    }

    /// Row subtitle when a bookmark has nothing coming within `minutes`.
    public static func noDepartures(inNextMinutes minutes: Int) -> String {
        let fmt = OBALoc("widget.no_departures_in_next_minutes_fmt", value: "No departures in the next %d min", comment: "Widget row subtitle when a bookmark has no departures soon. %d is a number of minutes (currently always 60); the abbreviation avoids plural agreement.")
        return String(format: fmt, locale: .current, minutes)
    }

    /// Header label in place of `lastUpdated(at:)` while the departures shown are saved ones.
    /// - Parameter time: An already-formatted clock time, e.g. "8:42 AM".
    public static func offlineSaved(at time: String) -> String {
        let fmt = OBALoc("widget.offline_saved_fmt", value: "Offline, saved %@", comment: "Home screen widget header when the device is offline and the departures shown are the last ones the widget saved. The placeholder is the time they were saved, e.g. 'Offline, saved 8:42 AM'.")
        return String(format: fmt, time)
    }

    /// Shown in place of rows when no bookmark is set to appear in the widget.
    public static var emptyState: String {
        OBALoc("widget.empty_state", value: "Turn on “Show in Today View widget” for a bookmark to see it here.", comment: "Widget empty state. Quotes the bookmark editor's switch title (edit_bookmark_controller.show_in_today_view_switch_title); keep the two identical.")
    }

    /// What a bookmarks widget says when the bookmark group it was set to has been deleted.
    public static var chooseBookmarkGroup: String {
        OBALoc("widget.choose_bookmark_group", value: "Edit the widget to choose a bookmark group.", comment: "Bookmarks widget message when the bookmark group chosen in its settings was deleted. Riders change the group with Edit Widget.")
    }

    /// Header label: when the widget's data was fetched.
    /// - Parameter time: An already-formatted clock time, e.g. "9:41 AM".
    public static func lastUpdated(at time: String) -> String {
        let fmt = OBALoc("widget.last_updated_fmt", value: "Last updated at %@", comment: "Widget header showing when departures were last fetched. %@ is a clock time such as 9:41 AM.")
        return String(format: fmt, time)
    }

    /// Name of the next-departure accessory widget in the Add Widget gallery.
    public static var nextDepartureGalleryDisplayName: String {
        OBALoc("widget.next_departure.gallery.display_name", value: "Next Departure", comment: "Name of the next-departure Lock Screen accessory widget in the Add Widget gallery.")
    }

    /// Description of the next-departure accessory widget in the Add Widget gallery.
    public static var nextDepartureGalleryDescription: String {
        OBALoc("widget.next_departure.gallery.description", value: "See the next upcoming departure for your top bookmark.", comment: "Description of the next-departure Lock Screen accessory widget in the Add Widget gallery.")
    }

    /// Short fallback label when an accessory widget's bookmark has no upcoming departures.
    public static var complicationNoDepartures: String {
        OBALoc("widget.complication.no_departures", value: "No departures", comment: "Short fallback text on a Lock Screen accessory widget when a bookmark has no upcoming departures.")
    }

    /// Short fallback label when no bookmarks are configured for the accessory widget.
    public static var complicationNoBookmarks: String {
        OBALoc("widget.complication.no_bookmarks", value: "No bookmarks", comment: "Short fallback text on a Lock Screen accessory widget when no bookmarks are configured.")
    }

    /// Short hint shown in a rectangular accessory widget when no bookmarks are configured.
    public static var complicationNoBookmarksHint: String {
        OBALoc("widget.complication.no_bookmarks_hint", value: "Enable a widget bookmark in the app.", comment: "Hint shown in a rectangular Lock Screen accessory widget when no bookmarks are shown in the widget.")
    }

    /// Short fallback label when accessory widget departure data is unavailable.
    public static var complicationUnavailable: String {
        OBALoc("widget.complication.unavailable", value: "Unavailable", comment: "Short fallback text on a Lock Screen accessory widget when departure data could not be loaded.")
    }

    /// VoiceOver accessibility label for the widget pagination previous-page button.
    public static var previousPage: String {
        OBALoc("widget.pagination.previous_page", value: "Previous page", comment: "VoiceOver accessibility label for the button that shows the previous page of bookmarks in the home screen widget.")
    }

    /// VoiceOver accessibility label for the widget pagination next-page button.
    public static var nextPage: String {
        OBALoc("widget.pagination.next_page", value: "Next page", comment: "VoiceOver accessibility label for the button that shows the next page of bookmarks in the home screen widget.")
    }

    /// VoiceOver accessibility label for the widget pagination page indicator.
    public static func pageIndicator(current: Int, total: Int) -> String {
        let fmt = OBALoc("widget.pagination.page_indicator_fmt", value: "Page %d of %d", comment: "VoiceOver accessibility label for the current bookmark page in the home screen widget, e.g. 'Page 1 of 3'.")
        return String(format: fmt, locale: .current, current, total)
    }

    // MARK: - Stop Board Accessory Widget

    /// Name of the configurable Lock Screen Stop Departures Board widget in the Add Widget gallery.
    public static var stopBoardDisplayName: String {
        OBALoc("widget.stop_board.display_name", value: "Stop Departures Board", comment: "Name of the configurable Lock Screen Stop Departures Board widget in the iOS Add Widget gallery.")
    }

    /// Description of the configurable Lock Screen Stop Departures Board widget in the Add Widget gallery.
    public static var stopBoardDescription: String {
        OBALoc("widget.stop_board.description", value: "Track multiple routes and offline schedules for a chosen bookmark on your Lock Screen.", comment: "Description of the configurable Lock Screen Stop Departures Board widget in the iOS Add Widget gallery.")
    }

    // MARK: - Bookmark control

    /// The control's label before a bookmark is picked for it, or after it was deleted.
    public static var controlChooseBookmark: String {
        OBALoc("widget.control.choose_bookmark", value: "Choose Bookmark", comment: "Label of the bookmark control in Control Center before a bookmark is picked for it, or after its bookmark was deleted.")
    }

    // MARK: - Primary Bookmark control

    /// Primary label of the Primary Bookmark control when no bookmark exists in the active region.
    public static var controlNextBusEmptyTitle: String {
        OBALoc("widget.control.next_bus.empty_title", value: "Primary Bookmark", comment: "Title of the Primary Bookmark Control Center control when no bookmarks are saved.")
    }

    /// Secondary label of the Primary Bookmark control when no bookmark exists in the active region.
    public static var controlNextBusEmptySubtitle: String {
        OBALoc("widget.control.next_bus.empty_subtitle", value: "Add a bookmark", comment: "Subtitle of the Primary Bookmark Control Center control prompting the rider to add a bookmark.")
    }

    // MARK: - Track Trip control

    /// Primary label of the Track Trip toggle control when no trip bookmark exists in the active region.
    public static var controlTrackTripEmptyTitle: String {
        OBALoc("widget.control.track_trip.empty_title", value: "Track Trip", comment: "Title of the Track Trip Control Center toggle when no trip bookmarks are saved.")
    }

    /// Status value label shown on the Track Trip control when Live Activity tracking is active.
    public static var controlTrackTripTrackingValue: String {
        OBALoc("widget.control.track_trip.tracking_value", value: "Tracking", comment: "On-state value label for the Track Trip Control Center toggle while a Live Activity is running.")
    }

    /// Status value label shown on the Track Trip control when Live Activity tracking is off.
    public static var controlTrackTripIdleValue: String {
        OBALoc("widget.control.track_trip.idle_value", value: "Off", comment: "Off-state value label for the Track Trip Control Center toggle when no Live Activity is running.")
    }

    /// Error dialog text shown when the rider toggles trip tracking without any eligible trip bookmarks.
    public static var controlTrackTripNoBookmarksError: String {
        OBALoc("widget.control.track_trip.no_bookmarks_error", value: "Add a trip bookmark in the app to start Live Activity tracking.", comment: "Error message shown when toggling Live Activity trip tracking with no trip bookmarks in the current region.")
    }
}

#endif // os(iOS)
