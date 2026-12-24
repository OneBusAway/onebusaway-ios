//
//  TripDetails.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

// @unchecked Sendable per the HasReferences concurrency contract (see References.swift):
// mutation is confined to decode + loadReferences, before the instance is shared.
public final class TripDetails: NSObject, Identifiable, Decodable, HasReferences, @unchecked Sendable {
    public var id: String {
        return self.tripID
    }

    /// Captures information about a trip that uses frequency-based scheduling.
    /// Frequency-based scheduling is where a trip doesn’t have specifically
    /// scheduled stop times, but instead just a headway specifying the frequency
    /// of service (ex. service every 10 minutes).
    public let frequency: Frequency?

    /// The ID for the represented trip.
    public let tripID: String
    public private(set) var trip: Trip?

    public let serviceDate: Date

    /// Contains information about the current status of the transit vehicle serving this trip.
    public let status: TripStatus?

    /// The ID of the default time zone for this trip. e.g. `America/Los_Angeles`.
    public let timeZone: String

    /// Specific details about which stops are visited during the course of the trip and at what times
    public let stopTimes: [TripStopTime]

    /// If this trip is part of a block and has an incoming trip from another route, this element will give the id of the incoming trip.
    let previousTripID: String?

    /// If this trip is part of a block and has an incoming trip from another route, this element will provide the incoming trip.
    public private(set) var previousTrip: Trip?

    /// If this trip is part of a block and has an outgoing trip to another route, this element will give the id of the outgoing trip.
    let nextTripID: String?

    /// If this trip is part of a block and has an outgoing trip to another route, this will provide the outgoing trip.
    public private(set) var nextTrip: Trip?

    /// Contains the IDs for any active `Situation` elements that currently apply to the trip.
    let situationIDs: [String]

    /// Contains any active `ServiceAlert` elements that currently apply to the trip.
    public private(set) var serviceAlerts = [ServiceAlert]()

    public private(set) var regionIdentifier: Int?

    private enum CodingKeys: String, CodingKey {
        case frequency
        case tripID = "tripId"
        case serviceDate
        case status
        case schedule
        case timeZone
        case stopTimes
        case previousTripID = "previousTripId"
        case nextTripID = "nextTripId"
        case situationIDs = "situationIds"
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        frequency = try container.decodeIfPresent(Frequency.self, forKey: .frequency)
        tripID = try container.decode(String.self, forKey: .tripID)
        serviceDate = try container.decode(Date.self, forKey: .serviceDate)
        status = try container.decodeIfPresent(TripStatus.self, forKey: .status)

        situationIDs = try container.decode([String].self, forKey: .situationIDs)

        // trips-for-route leaves the schedule out when asked to, which leaves no
        // stop times and no zone to read them in.
        let hasSchedule = try container.contains(.schedule) && !container.decodeNil(forKey: .schedule)
        if !hasSchedule {
            timeZone = ""
            stopTimes = []
            previousTripID = nil
            nextTripID = nil
            return
        }

        let schedule = try container.nestedContainer(keyedBy: CodingKeys.self, forKey: .schedule)
        timeZone = try schedule.decode(String.self, forKey: .timeZone)
        stopTimes = try schedule.decode([TripStopTime].self, forKey: .stopTimes)
        for st in stopTimes {
            // Set the zone first: assigning `serviceDate` converts the GTFS
            // seconds into dates, anchored on the agency's service day.
            st.timeZone = TimeZone(identifier: timeZone)
            st.serviceDate = serviceDate
        }

        previousTripID = try schedule.decodeIfPresent(String.self, forKey: .previousTripID)
        nextTripID = try schedule.decodeIfPresent(String.self, forKey: .nextTripID)
    }

    // MARK: - HasReferences

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        // `trip` is an optional, so an API payload whose
        // references omit it must leave it nil rather than trap here. Consumers
        // coalesce it; `TripConvertible.trip` returns nil when it is unresolved.
        trip = references.tripWithID(tripID)
        previousTrip = references.tripWithID(previousTripID)
        nextTrip = references.tripWithID(nextTripID)
        serviceAlerts = references.serviceAlertsWithIDs(situationIDs)
        stopTimes.loadReferences(references, regionIdentifier: regionIdentifier)
        status?.loadReferences(references, regionIdentifier: regionIdentifier)
        self.regionIdentifier = regionIdentifier
    }
}
