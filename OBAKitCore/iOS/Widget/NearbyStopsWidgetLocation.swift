//
//  NearbyStopsWidgetLocation.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import CoreLocation
import Foundation

/// The stops the nearby stops widget last found, kept for a reload that gets
/// no location.
///
/// WidgetKit hands a widget the rider's location only for a short while after
/// it was on screen, so most reloads get none. Without these, such a reload
/// would replace the stops with a message. Only what that needs is kept: the
/// region, the stops and when the rider was there, never the coordinate. Each
/// save replaces the last.
public struct NearbyStopsWidgetSavedStops: Codable, Equatable, Sendable {
    public let regionID: RegionIdentifier
    public let stops: [NearbyStopsWidgetStop]
    public let locatedAt: Date

    static let userDefaultsKey = "NearbyStopsWidget.savedStops"

    public init(regionID: RegionIdentifier, stops: [NearbyStopsWidgetStop], locatedAt: Date) {
        self.regionID = regionID
        self.stops = stops
        self.locatedAt = locatedAt
    }

    public func save(to userDefaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        userDefaults.set(data, forKey: Self.userDefaultsKey)
    }

    public static func load(from userDefaults: UserDefaults) -> NearbyStopsWidgetSavedStops? {
        guard let data = userDefaults.data(forKey: userDefaultsKey) else { return nil }
        return try? JSONDecoder().decode(NearbyStopsWidgetSavedStops.self, from: data)
    }
}

/// Where the nearby stops widget looks for stops on a reload.
public enum NearbyStopsWidgetLocation: Equatable, Sendable {
    /// Widgets may not use the rider's location. Saved stops aren't shown
    /// either: they would tell where the rider was.
    case notAllowed
    /// A recent location in the region: fetch the stops near it.
    case fix(CLLocation)
    case outsideRegion
    /// No recent location, but stops saved recently in this region.
    case saved(NearbyStopsWidgetSavedStops)
    case noLocation

    /// A location or saved stops older than this are where the rider was, not
    /// where they are.
    public static let maximumAge: TimeInterval = 60 * 60

    /// - Parameters:
    ///   - isAuthorized: `CLLocationManager.isAuthorizedForWidgetUpdates`.
    ///   - fix: The location Core Location gave this reload, if any.
    ///   - saved: What the widget saved last, from whichever region.
    public static func choose(
        isAuthorized: Bool,
        fix: CLLocation?,
        saved: NearbyStopsWidgetSavedStops?,
        region: Region,
        now: Date
    ) -> NearbyStopsWidgetLocation {
        guard isAuthorized else { return .notAllowed }

        if let fix, now.timeIntervalSince(fix.timestamp) <= maximumAge {
            return region.contains(location: fix) ? .fix(fix) : .outsideRegion
        }

        // Saved in another region, they would show stops the rider can't use
        // from the app's region.
        if let saved, saved.regionID == region.regionIdentifier, now.timeIntervalSince(saved.locatedAt) <= maximumAge {
            return .saved(saved)
        }

        return .noLocation
    }
}

#endif // os(iOS)
