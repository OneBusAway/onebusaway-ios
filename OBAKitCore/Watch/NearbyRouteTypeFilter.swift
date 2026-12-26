//
//  NearbyRouteTypeFilter.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

/// The routes and filter choices in one Nearby screen snapshot.
public struct NearbyRouteTypeFilter {
    public let directions: [NearbyRouteDirection]
    /// A selection stays available if its last departure disappears on refresh.
    public let choices: [Route.RouteType]
    public let showsPicker: Bool

    public init(directions: [NearbyRouteDirection], selectedType: Route.RouteType?) {
        var availableTypes = Set(directions.map(\.route.routeType))
        showsPicker = selectedType != nil || availableTypes.count > 1
        if let selectedType {
            availableTypes.insert(selectedType)
            self.directions = directions.filter { $0.route.routeType == selectedType }
        } else {
            self.directions = directions
        }
        // Unknown modes still appear in All Routes and have no picker label.
        choices = availableTypes.filter { $0 != .unknown }.sorted { $0.rawValue < $1.rawValue }
    }
}
