//
//  WidgetStrings+NearbyStops.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import Foundation

/// Copy for the nearby stops widget. Computed for the reason `WidgetStrings` gives.
extension WidgetStrings {
    /// Name of the nearby stops widget in the Add Widget gallery.
    public static var nearbyGalleryDisplayName: String {
        OBALoc("widget.nearby.gallery.display_name", value: "Nearby Stops", comment: "Name of the nearby stops widget in the iOS Add Widget gallery, and its title when it shows a message.")
    }

    /// Description of the nearby stops widget in the Add Widget gallery.
    public static var nearbyGalleryDescription: String {
        OBALoc("widget.nearby.gallery.description", value: "See the next departures from the stops closest to you.", comment: "Description of the nearby stops widget in the iOS Add Widget gallery.")
    }

    /// Shown when the rider hasn't let widgets use their location.
    public static var nearbyLocationNotAllowed: String {
        OBALoc("widget.nearby.location_not_allowed", value: "Turn on location for widgets in Settings to see stops near you.", comment: "Nearby stops widget message when the rider has not allowed widgets to use their location. In Settings, the choice is called 'While Using the App or Widgets'.")
    }

    /// Shown when the rider is outside the app's region.
    /// - Parameter regionName: The region's name, e.g. "Puget Sound".
    public static func nearbyOutsideRegion(_ regionName: String) -> String {
        let fmt = OBALoc("widget.nearby.outside_region_fmt", value: "You’re outside %@.", comment: "Nearby stops widget message when the rider is outside the transit region the app uses. %@ is the region's name, e.g. 'Puget Sound'.")
        return String(format: fmt, regionName)
    }

    /// Shown when the server lists no stops near the rider.
    public static var nearbyNoStops: String {
        OBALoc("widget.nearby.no_stops", value: "No stops near you.", comment: "Nearby stops widget message when there are no transit stops near the rider.")
    }

    /// Header label while the stops shown are the ones near an older location.
    /// - Parameter time: An already-formatted clock time, e.g. "8:42 AM".
    public static func nearbyLocationFrom(_ time: String) -> String {
        let fmt = OBALoc("widget.nearby.location_from_fmt", value: "Location from %@", comment: "Nearby stops widget header when the stops shown were found for the rider's location at an earlier time, because the widget could not get a new one. %@ is a clock time such as 8:42 AM.")
        return String(format: fmt, time)
    }

    /// Header label while the rider has Precise Location off.
    public static var nearbyApproximateLocation: String {
        OBALoc("widget.nearby.approximate_location", value: "Approximate location", comment: "Nearby stops widget header when the rider has turned off Precise Location, so the stops shown may not be the closest ones.")
    }
}

#endif // os(iOS)
