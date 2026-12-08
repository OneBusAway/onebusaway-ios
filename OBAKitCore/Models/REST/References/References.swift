//
//  References.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

// @unchecked Sendable per the HasReferences concurrency contract below: all stored
// properties are immutable `let`s and `loadReferences` finishes inside `init(from:)`
// before the instance is shared.
public final class References: NSObject, Decodable, @unchecked Sendable {
    public let agencies: [Agency]
    public let routes: [Route]
    public let serviceAlerts: [ServiceAlert]
    public let stops: [Stop]
    public let trips: [Trip]

    // `/api/ondemand` responses only (wiki §2.4); every `/where` response
    // decodes these as empty.
    public let serviceAreas: [ServiceArea]
    public let locationGroups: [OnDemandLocationGroup]
    public let bookingRules: [OnDemandBookingRule]
    public let calendars: [OnDemandCalendar]

    static var regionIdentifierUserInfoKey: CodingUserInfoKey {
        return CodingUserInfoKey(rawValue: "regionIdentifier")!
    }

    // MARK: - Initialization

    private enum CodingKeys: String, CodingKey {
        case agencies, routes, stops, trips
        case alerts = "situations"
        case serviceAreas, locationGroups, bookingRules, calendars
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        // Sort entries for binary search.

        let serviceAlerts = try container.decodeIfPresent([ServiceAlert].self, forKey: .alerts) ?? []
        self.serviceAlerts = serviceAlerts.sorted(by: \.id)

        let agencies = try container.decodeIfPresent([Agency].self, forKey: .agencies) ?? []
        self.agencies = agencies.sorted(by: \.id)

        let routes = try container.decodeIfPresent([Route].self, forKey: .routes) ?? []
        self.routes = routes.sorted(by: \.id)

        let stops = try container.decodeIfPresent([Stop].self, forKey: .stops) ?? []
        self.stops = stops.sorted(by: \.id)

        let trips = try container.decodeIfPresent([Trip].self, forKey: .trips) ?? []
        self.trips = trips.sorted(by: \.id)

        let serviceAreas = try container.decodeIfPresent([ServiceArea].self, forKey: .serviceAreas) ?? []
        self.serviceAreas = serviceAreas.sorted(by: \.id)

        let locationGroups = try container.decodeIfPresent([OnDemandLocationGroup].self, forKey: .locationGroups) ?? []
        self.locationGroups = locationGroups.sorted(by: \.id)

        let bookingRules = try container.decodeIfPresent([OnDemandBookingRule].self, forKey: .bookingRules) ?? []
        self.bookingRules = bookingRules.sorted(by: \.id)

        let calendars = try container.decodeIfPresent([OnDemandCalendar].self, forKey: .calendars) ?? []
        self.calendars = calendars.sorted(by: \.id)

        super.init()

        let regionIdentifier = decoder.userInfo[References.regionIdentifierUserInfoKey] as? Int

        // depends: Agency
        routes.loadReferences(self, regionIdentifier: regionIdentifier)

        // depends: Route
        stops.loadReferences(self, regionIdentifier: regionIdentifier)
        trips.loadReferences(self, regionIdentifier: regionIdentifier)

        // depends: Agency, Route, Stop, Trip
        serviceAlerts.loadReferences(self, regionIdentifier: regionIdentifier)
    }
}

// MARK: - HasReferences

/// A model whose object graph is wired up in a second pass after `Decodable` decoding.
///
/// **Concurrency contract**: `loadReferences(_:regionIdentifier:)` is the only mutation a
/// conforming model may perform after `init`, and it must complete before the instance is
/// shared across an isolation boundary. For API responses, decode + wiring both happen
/// inside the API service actor that produced the response; any other decode site (e.g.
/// the stop cache) must uphold the same ordering. Conforming classes rely on this
/// invariant for their `@unchecked Sendable` conformances: after the handoff, instances
/// are read-only.
public protocol HasReferences {
    func loadReferences(_ references: References, regionIdentifier: Int?)
    var regionIdentifier: Int? { get }
}

extension Array: HasReferences where Element: HasReferences {
    public var regionIdentifier: Int? { first?.regionIdentifier }

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        for elt in self {
            elt.loadReferences(references, regionIdentifier: regionIdentifier)
        }
    }
}

// MARK: - Finders
extension References {

    // MARK: - Agencies

    public func agencyWithID(_ id: String?) -> Agency? {
        guard let id = id else { return nil }
        return agencies.binarySearch(sortedBy: \.id, element: id)?.element
    }

    // MARK: - Routes

    public func routeWithID(_ id: String?) -> Route? {
        guard let id = id else { return nil }
        return routes.binarySearch(sortedBy: \.id, element: id)?.element
    }

    public func routesWithIDs(_ ids: [String]) -> [Route] {
        return routes.filter { ids.contains($0.id) }
    }

    // MARK: - Service Alerts

    public func alertWithID(_ id: String?) -> ServiceAlert? {
        guard let id = id else { return nil }
        return serviceAlerts.binarySearch(sortedBy: \.id, element: id)?.element
    }

    public func serviceAlertsWithIDs(_ ids: [String]) -> [ServiceAlert] {
        return serviceAlerts.filter { ids.contains($0.id) }
    }

    // MARK: - Stops

    public func stopWithID(_ id: String?) -> Stop? {
        guard let id = id else { return nil }
        return stops.binarySearch(sortedBy: \.id, element: id)?.element
    }

    public func stopsWithIDs(_ ids: [String]) -> [Stop] {
        return ids.compactMap { id in stopWithID(id) }
    }

    // MARK: - Trips

    public func tripWithID(_ id: String?) -> Trip? {
        guard let id = id else { return nil }
        return trips.binarySearch(sortedBy: \.id, element: id)?.element
    }

    // MARK: - On-demand

    public func serviceAreaWithID(_ id: String?) -> ServiceArea? {
        guard let id else { return nil }
        return serviceAreas.binarySearch(sortedBy: \.id, element: id)?.element
    }

    public func locationGroupWithID(_ id: String?) -> OnDemandLocationGroup? {
        guard let id else { return nil }
        return locationGroups.binarySearch(sortedBy: \.id, element: id)?.element
    }

    public func bookingRuleWithID(_ id: String?) -> OnDemandBookingRule? {
        guard let id else { return nil }
        return bookingRules.binarySearch(sortedBy: \.id, element: id)?.element
    }

    public func calendarWithID(_ id: String?) -> OnDemandCalendar? {
        guard let id else { return nil }
        return calendars.binarySearch(sortedBy: \.id, element: id)?.element
    }
}
