//
//  RouteDirectionModel+WatchAppHost.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import OBAKitCore

extension RouteDirectionModel {
    public convenience init(
        host: WatchAppHost,
        origin: CLLocation,
        direction: NearbyRouteDirection,
        opposite: NearbyRouteDirection?,
        snapshotDate: Date,
        apiService: RESTAPIService? = nil
    ) {
        self.init(
            origin: origin,
            direction: direction,
            opposite: opposite,
            snapshotDate: snapshotDate,
            apiService: apiService ?? host.apiService,
            currentRegion: { [weak host] in host?.currentRegion },
            locationRequester: { [weak host] in
                guard let host else { throw LocationServiceError.notAuthorized }
                return try await host.locationService.requestLocation(desiredAccuracy: kCLLocationAccuracyHundredMeters)
            }
        )
    }
}
