//
//  StopWalkingDirections.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit

/// A named transit stop that can be opened as a walking destination in Apple Maps.
public struct StopWalkingDirections {
    private let stop: Stop

    public init?(stop: Stop) {
        let coordinate = stop.location.coordinate
        // Stops constructed without a location use (0, 0).
        guard LaunchMapCamera.isValidCoordinate(coordinate), coordinate.latitude != 0 || coordinate.longitude != 0 else { return nil }
        self.stop = stop
    }

    var destination: MKMapItem {
        let item: MKMapItem
        if #available(iOS 26.0, watchOS 26.0, macOS 26.0, *) {
            item = MKMapItem(location: stop.location, address: nil)
        } else {
            item = MKMapItem(placemark: MKPlacemark(coordinate: stop.location.coordinate))
        }
        item.name = stop.nameWithLocalizedDirectionAbbreviation
        return item
    }

    var launchOptions: [String: Any] {
        [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking]
    }

    @MainActor
    public func openInMaps() -> Bool {
        destination.openInMaps(launchOptions: launchOptions)
    }
}
