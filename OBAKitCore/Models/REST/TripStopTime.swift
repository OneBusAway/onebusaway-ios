//
//  TripStopTime.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public class TripStopTime: NSObject, Decodable, HasReferences {

    /// Time, in seconds since the start of the service date, when the trip arrives at the specified stop.
    private let arrival: TimeInterval

    public private(set) var arrivalDate: Date!

    /// Time, in seconds since the start of the service date, when the trip arrives at the specified stop
    private let departure: TimeInterval

    public private(set) var departureDate: Date!

    /// The stop id of the stop visited during the trip
    public let stopID: StopID

    /// How far along the trip's shape the stop is, in meters, as the server measures
    /// the shape. Comparable to `TripStatus.distanceAlongTrip`, not to the length of the
    /// decoded polyline; see `TripGeometry`. `nil` when the server omits it.
    public let distanceAlongTrip: Double?

    /// The stop visited during the trip.
    public private(set) var stop: Stop!

    var serviceDate: Date! {
        didSet {
            arrivalDate = Calendar.current.date(byAdding: .second, value: Int(arrival), to: serviceDate)
            departureDate = Calendar.current.date(byAdding: .second, value: Int(departure), to: serviceDate)
        }
    }

    public private(set) var regionIdentifier: Int?

    private enum CodingKeys: String, CodingKey {
        case arrival = "arrivalTime"
        case departure = "departureTime"
        case stopID = "stopId"
        case distanceAlongTrip
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        arrival = try container.decode(TimeInterval.self, forKey: .arrival)
        departure = try container.decode(TimeInterval.self, forKey: .departure)
        stopID = try container.decode(String.self, forKey: .stopID)
        distanceAlongTrip = try container.decodeIfPresent(Double.self, forKey: .distanceAlongTrip)
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let rhs = object as? TripStopTime else { return false }

        return
            arrival == rhs.arrival &&
            departure == rhs.departure &&
            distanceAlongTrip == rhs.distanceAlongTrip &&
            regionIdentifier == rhs.regionIdentifier &&
            stopID == rhs.stopID
    }

    public override var hash: Int {
        var hasher = Hasher()
        hasher.combine(arrival)
        hasher.combine(departure)
        hasher.combine(distanceAlongTrip)
        hasher.combine(regionIdentifier)
        hasher.combine(stopID)
        return hasher.finalize()
    }

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        // `stop` is an implicitly-unwrapped optional, so an API payload whose
        // references omit it must leave it nil rather than trap here. Consumers
        // coalesce it; `TripStopListEntry.stopName` and `stopCoordinate` do the same.
        stop = references.stopWithID(stopID)
        self.regionIdentifier = regionIdentifier
    }
}
