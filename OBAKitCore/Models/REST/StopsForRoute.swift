//
//  StopsForRoute.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit

// swiftlint:disable nesting

// @unchecked Sendable per the HasReferences concurrency contract (see References.swift):
// mutation is confined to decode + loadReferences, before the instance is shared.

/// Retrieve the set of stops serving a particular route, including groups by direction of travel.
///
/// The stops-for-route method first and foremost provides a method for retrieving the set of stops
/// that serve a particular route. In addition to the full set of stops, we provide various
/// “stop groupings” that are used to group the stops into useful collections. Currently, the main
/// grouping provided organizes the set of stops by direction of travel for the route. Finally,
/// this method also returns a set of polylines that can be used to draw the path traveled by the route.
public final class StopsForRoute: NSObject, Identifiable, Decodable, HasReferences, @unchecked Sendable {
    public var id: String {
        return routeID
    }

    let routeID: String
    public private(set) var route: Route!

    public let rawPolylines: [String]
    public let polylines: [MKPolyline]

    /// Bounds the route shapes, or the resolved stops when there are no shapes.
    public private(set) var mapRect: MKMapRect

    let stopIDs: [String]
    public private(set) var stops: [Stop]!

    public private(set) var regionIdentifier: Int?

    public let stopGroupings: [StopGrouping]

    /// The route's directions of travel, in the server's order: every stop group
    /// that has stops. Empty when the server sent no groupings, or when none of
    /// the groups' stops resolved; show the flat `stops` list then.
    ///
    /// Filled in by `loadReferences`, where the groups' stops resolve, so a
    /// direction's polylines are decoded once and stay the same objects.
    public private(set) var directions = [Direction]()

    private enum CodingKeys: String, CodingKey {
        case routeID = "routeId"
        case rawPolylines = "polylines"
        case stopIDs = "stopIds"
        case stopGroupings
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        routeID = try container.decode(String.self, forKey: .routeID)
        let decodedPolylines = try container.decode([PolylineEntity].self, forKey: .rawPolylines).compactMap { $0.points }
        rawPolylines = decodedPolylines
        let builtPolylines = decodedPolylines.compactMap { Polyline(encodedPolyline: $0).mkPolyline }
        polylines = builtPolylines
        mapRect = builtPolylines.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) }
        stopIDs = try container.decode([String].self, forKey: .stopIDs)
        stopGroupings = try container.decode([StopGrouping].self, forKey: .stopGroupings)
    }

    // MARK: - HasReferences

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        // `route` and `stops` are implicitly-unwrapped optionals, so an API payload
        // whose references omit either one must leave them nil rather than trap here.
        // Consumers coalesce them; `RouteStopsSheetView` and `MapSearchDisplayModel`
        // have always done so, and the UIKit paths do the same now.
        route = references.routeWithID(routeID)
        let resolvedStops = references.stopsWithIDs(stopIDs)
        stops = resolvedStops
        if polylines.isEmpty {
            mapRect = TripCameraFraming.rect(of: resolvedStops.map(\.location.coordinate)) ?? .null
        }
        stopGroupings.loadReferences(references, regionIdentifier: regionIdentifier)
        directions = makeDirections()
        self.regionIdentifier = regionIdentifier
    }

    // MARK: - Directions

    /// One direction of travel along the route: a stop group, ready to list and to
    /// draw. The phone and the watch both show a route's stops from these.
    public struct Direction: Identifiable {
        /// Its place among the route's directions, from 0. A group's own id is
        /// numbered within its grouping, so it could repeat across groupings.
        public let id: Int

        /// The server's name for the direction, usually where it is headed. May
        /// be empty.
        public let name: String

        /// The direction's stops in travel order, each one once: a stop the group
        /// repeats, as a loop that ends where it began would, keeps its first place.
        public let stops: [Stop]

        /// The direction's own path, or the whole route's when its group has none.
        public let polylines: [MKPolyline]

        /// Bounds everything the direction draws: `polylines` and `stops`.
        public let mapRect: MKMapRect

        /// The `Trip.direction` of the trips running this way, when the server
        /// grouped the route's stops by direction. Not `id`: the server can list
        /// direction 1 first.
        public let tripDirection: String?

        /// Stops the group lists more than once, as a loop that ends where it began
        /// does. `stops` keeps only the first visit, so a vehicle headed for one of
        /// these can't be placed among them.
        public let revisitedStopIDs: Set<StopID>

        /// Whether any of the direction's stops is inside `mapRect`. A map asks
        /// before it moves its camera to a direction the rider switched to, so
        /// one that is already on screen stays where the rider put it.
        public func hasStop(in mapRect: MKMapRect) -> Bool {
            stops.contains { mapRect.contains(MKMapPoint($0.location.coordinate)) }
        }
    }

    private func makeDirections() -> [Direction] {
        let groups = stopGroupings.flatMap { grouping in
            grouping.stopGroups.map { (group: $0, byDirection: grouping.groupingType == "direction") }
        }.filter { !$0.group.stops.isEmpty }
        return groups.enumerated().map { index, entry in
            let group = entry.group
            var seen = Set<StopID>()
            var revisited = Set<StopID>()
            let stops = group.stops.filter {
                guard seen.insert($0.id).inserted else {
                    revisited.insert($0.id)
                    return false
                }
                return true
            }

            let decoded = group.polylines.compactMap { Polyline(encodedPolyline: $0).mkPolyline }
            let polylines = decoded.isEmpty ? self.polylines : decoded

            let pathRect = polylines.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) }
            let coordinates = stops.map(\.location.coordinate)
            let mapRect = pathRect.isNull
                ? TripCameraFraming.rect(of: coordinates) ?? .null
                : pathRect.union(TripCameraFraming.boundingRect(of: coordinates))

            return Direction(
                id: index,
                name: group.name,
                stops: stops,
                polylines: polylines,
                mapRect: mapRect,
                tripDirection: entry.byDirection ? group.id : nil,
                revisitedStopIDs: revisited
            )
        }
    }

    // MARK: - Nested Types

    // MARK: - StopGrouping

    public final class StopGrouping: NSObject, Decodable, HasReferences, @unchecked Sendable {
        public let ordered: Bool
        public let groupingType: String
        public let stopGroups: [StopGroup]

        public private(set) var regionIdentifier: Int?

        private enum CodingKeys: String, CodingKey {
            case ordered
            case groupingType = "type"
            case stopGroups
        }

        public required init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            ordered = try container.decode(Bool.self, forKey: .ordered)
            groupingType = try container.decode(String.self, forKey: .groupingType)
            stopGroups = try container.decode([StopGroup].self, forKey: .stopGroups)
        }

        public func loadReferences(_ references: References, regionIdentifier: Int?) {
            stopGroups.loadReferences(references, regionIdentifier: regionIdentifier)
            self.regionIdentifier = regionIdentifier
        }
    }

    // MARK: - StopGroup

    public final class StopGroup: NSObject, Decodable, HasReferences, @unchecked Sendable {
        public let id: String
        public let name: String
        public let groupingType: String
        public let polylines: [String]

        let stopIDs: [String]
        public private(set) var stops = [Stop]()

        public private(set) var regionIdentifier: Int?

        private enum CodingKeys: String, CodingKey {
            case id
            case name
            case groupingType = "type"
            case polylines
            case stopIDs = "stopIds"
        }

        public required init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)

            id = try container.decode(String.self, forKey: .id)

            let nameContainer = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: .name)
            name = try nameContainer.decode(String.self, forKey: .name)
            groupingType = try nameContainer.decode(String.self, forKey: .groupingType)

            let polylineEntities = try container.decode([PolylineEntity].self, forKey: .polylines)
            polylines = polylineEntities.compactMap { $0.points }

            stopIDs = try container.decode([String].self, forKey: .stopIDs)
        }

        public func loadReferences(_ references: References, regionIdentifier: Int?) {
            stops = references.stopsWithIDs(stopIDs)
            self.regionIdentifier = regionIdentifier
        }
    }
}

// swiftlint:enable nesting
