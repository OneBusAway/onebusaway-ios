//
//  SavedRoute.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// A route the rider saved from its page.
///
/// It keeps its own copy of the route, so the list can show its name and colors
/// offline. A class because `SavedRoutesStoreProtocol` is an `@objc` protocol.
@objc(OBASavedRoute)
public final class SavedRoute: NSObject, Identifiable, Codable, Sendable {

    /// The region the route is in. Kept beside the route because
    /// `Route.regionIdentifier` is nil on one decoded without a region.
    public let regionIdentifier: Int

    public let route: Route

    /// The same for every copy of one route, however old. Route IDs are only
    /// unique within a region.
    public var id: String {
        "\(regionIdentifier)/\(route.id)"
    }

    public init(regionIdentifier: Int, route: Route) {
        self.regionIdentifier = regionIdentifier
        self.route = route
    }
}
