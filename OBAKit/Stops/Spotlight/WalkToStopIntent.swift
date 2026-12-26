//
//  WalkToStopIntent.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import CoreLocation
import Foundation
import MapKit

/// Starts a walk to a stop identified by Siri or Shortcuts. Apple Maps
/// supplies the origin; this intent only passes the stop's public coordinates.
public struct WalkToStopIntent: AppIntent {
    public static let title = LocalizedStringResource("walk_to_stop_intent.title", defaultValue: "Walk to Stop", table: "AppIntents")
    public static let description = IntentDescription(LocalizedStringResource("walk_to_stop_intent.description", defaultValue: "Open walking directions to a transit stop in Apple Maps.", table: "AppIntents"))

    public static let openAppWhenRun = true

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .foreground(.immediate) }

    public init() {}

    @Parameter(title: LocalizedStringResource("stop_entity.parameter_title", defaultValue: "Stop", table: "AppIntents"))
    public var stop: StopEntity?

    @MainActor
    public func perform() async throws -> some IntentResult {
        guard let stop else {
            let prompt = OBALoc("walk_to_stop_intent.choose_stop", value: "Which stop do you want to walk to?", comment: "Siri asks which stop to open walking directions to")
            throw $stop.needsValueError("\(prompt)")
        }

        guard let mapItem = Self.mapItem(for: stop) else { throw WalkError.noStopLocation }
        guard await mapItem.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking]) else {
            throw WalkError.mapsUnavailable
        }
        return .result()
    }

    static func mapItem(for stop: StopEntity) -> MKMapItem? {
        guard let latitude = stop.latitude, let longitude = stop.longitude else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        guard CLLocationCoordinate2DIsValid(coordinate) else { return nil }

        let mapItem: MKMapItem
        if #available(iOS 26.0, macOS 26.0, *) {
            mapItem = MKMapItem(location: CLLocation(latitude: latitude, longitude: longitude), address: nil)
        } else {
            mapItem = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        }
        mapItem.name = stop.title
        return mapItem
    }

    private enum WalkError: LocalizedError {
        case noStopLocation
        case mapsUnavailable

        var errorDescription: String? {
            switch self {
            case .noStopLocation:
                OBALoc("walk_to_stop_intent.no_location", value: "This stop doesn’t have a location for walking directions.", comment: "Shortcut error when the stop's coordinates are unavailable")
            case .mapsUnavailable:
                OBALoc("walk_to_stop_intent.maps_unavailable", value: "Couldn’t open Apple Maps.", comment: "Shortcut error when Apple Maps could not open")
            }
        }
    }
}
