//
//  Stop.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation

public typealias StopID = String

/// Whether a rider in a wheelchair can board at a stop: GTFS `wheelchair_boarding`.
///
/// The REST API spells the cases `ACCESSIBLE`, `NOT_ACCESSIBLE` and `UNKNOWN`. The raw
/// values stay the case names, because that is what `Stop.encode(to:)` writes into
/// bookmarks, recent stops, the stop cache and watch sync, so both spellings decode.
/// Anything else is `.unknown`.
public enum WheelchairBoarding: String, Codable, Sendable {
    case accessible
    case notAccessible
    case unknown

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = WheelchairBoarding(rawValue: value) ?? WheelchairBoarding(serverValue: value) ?? .unknown
    }

    private init?(serverValue: String) {
        switch serverValue {
        case "ACCESSIBLE": self = .accessible
        case "NOT_ACCESSIBLE": self = .notAccessible
        case "UNKNOWN": self = .unknown
        default: return nil
        }
    }
}

public enum Direction: Int, Comparable {
    case n, ne, e, se, s, sw, w, nw, unknown

    public static func < (lhs: Direction, rhs: Direction) -> Bool {
        return lhs.rawValue < rhs.rawValue
    }

    /// The canonical unlocalized cardinal direction abbreviation (e.g. "N", "S", "W"), or nil if unknown.
    public var canonicalAbbreviation: String? {
        switch self {
        case .n: return "N"
        case .ne: return "NE"
        case .e: return "E"
        case .se: return "SE"
        case .s: return "S"
        case .sw: return "SW"
        case .w: return "W"
        case .nw: return "NW"
        case .unknown: return nil
        }
    }
}

public enum StopLocationType: Int, Decodable {
    /// Stop. A location where passengers board or disembark from a transit vehicle.
    case stop

    /// Station. A physical structure or area that contains one or more stop.
    case station

    /// Station Entrance/Exit. A location where passengers can enter or exit a station from the street. The stop entry must also specify a parent_station value referencing the stop ID of the parent station for the entrance.
    case stationEntrance

    case unknown

    public init(from decoder: Decoder) throws {
        let val = try decoder.singleValueContainer().decode(Int.self)
        self = StopLocationType(rawValue: val) ?? .unknown
    }
}

// @unchecked Sendable per the HasReferences concurrency contract (see References.swift):
// mutation is confined to decode + loadReferences, before the instance is shared.
public final class Stop: NSObject, Identifiable, Codable, HasReferences, @unchecked Sendable {

    /// The stop_code field contains a short piece of text or a number that uniquely identifies the stop for passengers.
    ///
    /// Stop codes are often used in phone-based transit information systems or printed on stop signage to
    /// make it easier for riders to get a stop schedule or real-time arrival information for a particular stop.
    /// The stop_code field contains short text or a number that uniquely identifies the stop for passengers.
    /// The stop_code can be the same as stop_id if it is passenger-facing. This field should be left blank
    /// for stops without a code presented to passengers.
    public let code: String

    private let _direction: String?

    /// A cardinal direction: N, E, S, W.
    public var direction: Direction {
        guard let _direction = _direction else {
            return .unknown
        }

        switch _direction.lowercased() {
        case "n": return .n
        case "ne": return .ne
        case "e": return .e
        case "se": return .se
        case "s": return .s
        case "sw": return .sw
        case "w": return .w
        case "nw": return .nw
        default: return .unknown
        }
    }

    /// The stop_id field contains an ID that uniquely identifies a stop, station, or station entrance.
    ///
    /// Multiple routes may use the same stop. The stop_id is used by systems as an internal identifier
    /// of this record (e.g., primary key in database), and therefore the stop_id must be dataset unique.
    public let id: StopID

    /// The coordinates of the stop.
    public let location: CLLocation

    /// Identifies whether this stop represents a stop, station, or station entrance.
    public let locationType: StopLocationType

    /// A human-readable name for this stop.
    public let name: String

    /// A localized name for this stop including the direction, if available.
    /// Example: "E Pine St & 15th Ave (W)" for a westbound bus stop.
    public var nameWithLocalizedDirectionAbbreviation: String {
        if let direction = Formatters.directionAbbreviation(direction) {
            return "\(name) (\(direction))"
        } else {
            return name
        }
    }

    /// A list of route IDs served by this stop.
    ///
    /// Route IDs correspond to values in References.
    public let routeIDs: [String]

    /// The station this stop is one platform or bay of: GTFS `parent_station`,
    /// which the REST API calls `parent`. Both Westlake platforms in Seattle
    /// have `40_C03`. Nil for a stop outside any station; the API sends an
    /// empty string for those.
    public let parentStationID: StopID?

    /// IDs of `/api/ondemand` services that reference this stop — a
    /// location-group member, or a deviated route's timed stop (wiki §3.1).
    /// Empty for servers and feeds without flex data; the key is omitted on the
    /// wire when empty and this property is encoded only when non-empty, so
    /// cached stop blobs for non-flex regions are byte-identical to before.
    public let onDemandServiceIDs: [String]

    /// A list of `Route`s served by this stop.
    public var routes: [Route]!

    /// All unique route types at this Stop.
    public var routeTypes: Set<Route.RouteType> {
        Set((routes ?? []).map { $0.routeType })
    }

    /// The route type that should be used to represent this Stop on a map.
    public var prioritizedRouteTypeForDisplay: Route.RouteType {
        let priorities: [Route.RouteType] = [.ferry, .lightRail, .subway, .rail, .bus]

        // swiftlint:disable for_where
        for t in priorities {
            if routeTypes.contains(t) {
                return t
            }
        }
        // swiftlint:enable for_where

        return .unknown
    }

    /// Denotes the availability of wheelchair boarding at this stop.
    public let wheelchairBoarding: WheelchairBoarding

    public internal(set) var regionIdentifier: Int?

    private enum CodingKeys: String, CodingKey {
        case code
        case direction
        case id
        case lat
        case lon
        case locationType
        case name
        case onDemandServiceIDs = "onDemandServiceIds"
        case parentStationID = "parent"
        case regionIdentifier
        case routes
        case routeIDs = "routeIds"
        case wheelchairBoarding
    }

    public init(
        id: StopID,
        name: String,
        code: String = "",
        direction: String? = nil,
        location: CLLocation = CLLocation(latitude: 0, longitude: 0),
        locationType: StopLocationType = .stop,
        routeIDs: [String] = [],
        onDemandServiceIDs: [String] = [],
        parentStationID: StopID? = nil,
        regionIdentifier: Int? = nil,
        wheelchairBoarding: WheelchairBoarding = .unknown
    ) {
        self.id = id
        self.name = name
        self.code = code
        self._direction = direction
        self.location = location
        self.locationType = locationType
        self.routeIDs = routeIDs
        self.onDemandServiceIDs = onDemandServiceIDs
        self.parentStationID = parentStationID
        self.routes = []
        self.regionIdentifier = regionIdentifier
        self.wheelchairBoarding = wheelchairBoarding
        super.init()
    }

    public convenience init(watchBookmark: WatchBookmark) {
        self.init(
            id: watchBookmark.stopID,
            name: watchBookmark.stopName,
            direction: watchBookmark.stopDirection,
            location: CLLocation(latitude: watchBookmark.latitude, longitude: watchBookmark.longitude),
            regionIdentifier: Int(watchBookmark.regionIdentifier),
            wheelchairBoarding: watchBookmark.wheelchairBoarding ?? .unknown
        )
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        code = try container.decode(String.self, forKey: .code)
        _direction = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .direction))
        id = try container.decode(StopID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)

        let lat = try container.decode(Double.self, forKey: .lat)
        let lon = try container.decode(Double.self, forKey: .lon)
        location = CLLocation(latitude: lat, longitude: lon)

        locationType = try container.decode(StopLocationType.self, forKey: .locationType)

        routeIDs = try container.decode([String].self, forKey: .routeIDs)
        onDemandServiceIDs = try container.decodeIfPresent([String].self, forKey: .onDemandServiceIDs) ?? []
        parentStationID = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .parentStationID))

        if let encodedRoutes = try container.decodeIfPresent([Route].self, forKey: .routes) {
            // If we are decoding a Stop that has been serialized internally (e.g. as
            // part of a Recent Stops list), then it should contain a list of routes.
            // However, if we are decoding data from the REST API, then it will not
            // have routes at this time. Instead, routes will be loaded via the
            // `loadReferences()` method call, which is part of the HasReferences protocol.
            routes = encodedRoutes
        }

        regionIdentifier = try container.decodeIfPresent(Int.self, forKey: .regionIdentifier)

        wheelchairBoarding = (try container.decodeIfPresent(WheelchairBoarding.self, forKey: .wheelchairBoarding)) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        try container.encodeIfPresent(_direction, forKey: .direction)
        try container.encode(id, forKey: .id)
        try container.encode(location.coordinate.latitude, forKey: .lat)
        try container.encode(location.coordinate.longitude, forKey: .lon)
        try container.encode(locationType.rawValue, forKey: .locationType)
        try container.encode(name, forKey: .name)
        try container.encode(routeIDs, forKey: .routeIDs)
        if !onDemandServiceIDs.isEmpty {
            try container.encode(onDemandServiceIDs, forKey: .onDemandServiceIDs)
        }
        // Only for a stop in a station, so a saved stop outside one encodes as before.
        try container.encodeIfPresent(parentStationID, forKey: .parentStationID)
        try container.encodeIfPresent(regionIdentifier, forKey: .regionIdentifier)
        if encoder.userInfo[Self.omitsRoutesUserInfoKey] as? Bool != true {
            try container.encodeIfPresent(routes, forKey: .routes)
        }
        try container.encode(wheelchairBoarding.rawValue, forKey: .wheelchairBoarding)
    }

    /// Set to `true` in an encoder's `userInfo` to leave `routes` out. The stop
    /// cache stores routes once per region instead, since a full copy in every
    /// stop made a synced region several times larger (#1555). Recent stops and
    /// bookmarks don't set it, so they keep their routes.
    static var omitsRoutesUserInfoKey: CodingUserInfoKey {
        CodingUserInfoKey(rawValue: "omitsRoutes")!
    }

    // MARK: - HasReferences

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        routes = references.routesWithIDs(routeIDs)
        self.regionIdentifier = regionIdentifier
    }

    // MARK: - CustomDebugStringConvertible

    public override var debugDescription: String {
        return String(format: "%@({id: %@, name: %@})", super.debugDescription, id, name)
    }

    // MARK: - Equatable and Hashable

    public override func isEqual(_ object: Any?) -> Bool {
        guard let rhs = object as? Stop else {
            return false
        }

        return
            code == rhs.code &&
            direction == rhs.direction &&
            id == rhs.id &&
            location.coordinate.latitude == rhs.location.coordinate.latitude &&
            location.coordinate.longitude == rhs.location.coordinate.longitude &&
            locationType == rhs.locationType &&
            name == rhs.name &&
            onDemandServiceIDs == rhs.onDemandServiceIDs &&
            parentStationID == rhs.parentStationID &&
            regionIdentifier == rhs.regionIdentifier &&
            routeIDs == rhs.routeIDs &&
            wheelchairBoarding == rhs.wheelchairBoarding
    }

    public override var hash: Int {
        var hasher = Hasher()
        hasher.combine(code)
        hasher.combine(direction)
        hasher.combine(id)
        hasher.combine(location.coordinate.latitude)
        hasher.combine(location.coordinate.longitude)
        hasher.combine(locationType)
        hasher.combine(name)
        hasher.combine(onDemandServiceIDs)
        hasher.combine(parentStationID)
        hasher.combine(regionIdentifier)
        hasher.combine(routeIDs)
        hasher.combine(wheelchairBoarding)
        return hasher.finalize()
    }
}
