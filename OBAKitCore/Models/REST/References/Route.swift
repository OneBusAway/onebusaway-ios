//
//  Route.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import UIKit

public typealias RouteID = String

// @unchecked Sendable per the HasReferences concurrency contract (see References.swift):
// mutation is confined to decode + loadReferences, before the instance is shared.
public final class Route: NSObject, Identifiable, Codable, HasReferences, @unchecked Sendable {

    let agencyID: String
    public var agency: Agency!

    public let color: UIColor?
    public let routeDescription: String?
    public let id: RouteID
    public let longName: String?
    public let shortName: String
    public let textColor: UIColor?
    public let routeType: RouteType
    public let routeURL: URL?

    /// IDs of `/api/ondemand` services compiled from this route's trips (wiki
    /// §3.1). Empty and omitted from encoding for non-flex routes.
    public let onDemandServiceIDs: [String]

    public private(set) var regionIdentifier: Int?

    private enum CodingKeys: String, CodingKey {
        case agency
        case agencyID = "agencyId"
        case color
        case id
        case longName
        case onDemandServiceIDs = "onDemandServiceIds"
        case regionIdentifier
        case routeDescription = "description"
        case routeType = "type"
        case routeURL = "url"
        case shortName
        case textColor
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        agencyID = try container.decode(String.self, forKey: .agencyID)

        // If we are decoding a Route that has been serialized internally (e.g. as
        // part of a Recent Stops list), then it should contain an agency and a regionIdentifier.
        // However, if we are decoding data from the REST API, then it will not
        // have an agency or a regionIdentifier at this time. Instead, this data will be loaded
        // via `HasReferences.loadReferences()`.
        agency = try container.decodeIfPresent(Agency.self, forKey: .agency)
        regionIdentifier = try container.decodeIfPresent(Int.self, forKey: .regionIdentifier)

        color = UIColor(hex: String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .color)))

        routeDescription = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .routeDescription))
        id = try container.decode(RouteID.self, forKey: .id)
        longName = String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .longName))
        shortName = try container.decode(String.self, forKey: .shortName)
        textColor = UIColor(hex: String.nilifyBlankValue(try container.decodeIfPresent(String.self, forKey: .textColor)))
        routeType = try container.decode(RouteType.self, forKey: .routeType)
        routeURL = try? container.decodeGarbageURL(forKey: .routeURL)
        onDemandServiceIDs = try container.decodeIfPresent([String].self, forKey: .onDemandServiceIDs) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agencyID, forKey: .agencyID)
        try container.encode(agency, forKey: .agency)
        try container.encodeIfPresent(regionIdentifier, forKey: .regionIdentifier)
        try container.encodeIfPresent(color?.toHex, forKey: .color)
        try container.encodeIfPresent(routeDescription, forKey: .routeDescription)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(longName, forKey: .longName)
        try container.encode(shortName, forKey: .shortName)
        try container.encodeIfPresent(textColor?.toHex, forKey: .textColor)
        try container.encode(routeType, forKey: .routeType)
        try container.encodeIfPresent(routeURL?.absoluteString, forKey: .routeURL)
        if !onDemandServiceIDs.isEmpty {
            try container.encode(onDemandServiceIDs, forKey: .onDemandServiceIDs)
        }
    }

    // MARK: - HasReferences

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        agency = references.agencyWithID(agencyID)
        self.regionIdentifier = regionIdentifier
    }

    // MARK: - CustomDebugStringConvertible

    public override var debugDescription: String {
        var builder = DebugDescriptionBuilder(baseDescription: super.debugDescription)
        builder.add(key: "id", value: id)
        builder.add(key: "regionIdentifier", value: regionIdentifier)
        builder.add(key: "shortName", value: shortName)
        return builder.description
    }

    // MARK: - Equatable and Hashable

    public override func isEqual(_ object: Any?) -> Bool {
        guard let rhs = object as? Route else {
            return false
        }

        return
            agencyID == rhs.agencyID &&
            color == rhs.color &&
            regionIdentifier == rhs.regionIdentifier &&
            routeDescription == rhs.routeDescription &&
            id == rhs.id &&
            longName == rhs.longName &&
            onDemandServiceIDs == rhs.onDemandServiceIDs &&
            shortName == rhs.shortName &&
            textColor == rhs.textColor &&
            routeType == rhs.routeType &&
            routeURL == rhs.routeURL
    }

    public override var hash: Int {
        var hasher = Hasher()
        hasher.combine(agencyID)
        hasher.combine(color)
        hasher.combine(regionIdentifier)
        hasher.combine(routeDescription)
        hasher.combine(id)
        hasher.combine(longName)
        hasher.combine(onDemandServiceIDs)
        hasher.combine(shortName)
        hasher.combine(textColor)
        hasher.combine(routeType)
        hasher.combine(routeURL)
        return hasher.finalize()
    }

    // MARK: - RouteType

    public enum RouteType: Int, Codable, Sendable {
        /// Tram, Streetcar, Light rail. Any light rail or street level system within a metropolitan area.
        case lightRail = 0

        /// Subway, Metro. Any underground rail system within a metropolitan area.
        case subway = 1

        ///  Rail. Used for intercity or long-distance travel.
        case rail = 2

        /// Bus. Used for short- and long-distance bus routes.
        case bus = 3

        /// Ferry. Used for short- and long-distance boat service.
        case ferry = 4

        /// Cable car. Used for street-level cable cars where the cable runs beneath the car.
        case cableCar = 5

        /// Gondola, Suspended cable car. Typically used for aerial cable cars where the car is suspended from the cable.
        case gondola = 6

        /// Funicular. Any rail system designed for steep inclines.
        case funicular = 7

        /// An electric bus powered from overhead wires.
        case trolleybus = 11

        /// A train supported or suspended by a single rail or beam.
        case monorail = 12

        /// An unknown route type. Shouldn't ever happen.
        case unknown = 999

        public init(from decoder: Decoder) throws {
            let val = try decoder.singleValueContainer().decode(Int.self)
            self = RouteType(rawValue: val) ?? .unknown
        }
    }
}

// MARK: - Display Name

public extension Route {

    /// The name to show for this route: its short name, else its long name, else its
    /// description, else its ID. Values that are only whitespace count as missing.
    ///
    /// Some feeds leave the short name empty. Every Washington State Ferries route and
    /// Amtrak Cascades do, and a screen that shows `shortName` draws a blank for them.
    var displayName: String {
        [shortName, longName, routeDescription]
            .lazy
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? id
    }

    /// The long name, or nil when it is blank or is already the ``displayName``, so a
    /// title and subtitle don't say the same thing twice.
    var distinctLongName: String? {
        guard let longName = longName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !longName.isEmpty,
              longName != displayName else {
            return nil
        }
        return longName
    }
}

// MARK: - [Route] Extensions

public extension Sequence where Element == Route {

    /// Sorted by short name the way Finder sorts names, with
    /// `localizedStandardCompare`: case-insensitive and numeric-aware, so route
    /// 2 comes before route 10.
    func localizedStandardSorted() -> [Element] {
        return sorted { (s1, s2) -> Bool in
            return s1.shortName.localizedStandardCompare(s2.shortName) == .orderedAscending
        }
    }

    @available(*, deprecated, renamed: "localizedStandardSorted()")
    func localizedCaseInsensitiveSort() -> [Element] { localizedStandardSorted() }
}
