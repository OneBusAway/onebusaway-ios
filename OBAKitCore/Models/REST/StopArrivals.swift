//
//  StopArrivals.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

// @unchecked Sendable per the HasReferences concurrency contract (see References.swift):
// mutation is confined to decode + loadReferences, before the instance is shared.
public final class StopArrivals: NSObject, Identifiable, Decodable, HasReferences, @unchecked Sendable {
    public var id: String {
        return self.stopID
    }

    /// Upcoming and just-passed vehicle arrivals and departures.
    public let arrivalsAndDepartures: [ArrivalDeparture]

    /// A list of nearby stop IDs.
    let nearbyStopIDs: [StopID]

    /// A list of nearby `Stop`s.
    public private(set) var nearbyStops = [Stop]()

    /// A list of active service alert IDs.
    private let situationIDs: [String]

    /// Active service alerts tied to the `StopArrivals` model.
    private var _serviceAlerts = [ServiceAlert]()

    /// Returns this model's list of service alerts, if any exist. If this model does not have any, then it returns a flattened list of its `ArrivalDepartures` objects' service alerts.
    public var serviceAlerts: [ServiceAlert] {
        if _serviceAlerts.count > 0 {
            return _serviceAlerts
        }
        else {
            let allAlerts = arrivalsAndDepartures.flatMap { $0.serviceAlerts }
            var uniqueAlerts: [ServiceAlert] = []
            var seenIDs = Set<String>()

            for alert in allAlerts where !seenIDs.contains(alert.id) {
                uniqueAlerts.append(alert)
                seenIDs.insert(alert.id)
            }
            return uniqueAlerts
        }
    }

    /// The stop ID for the stop this represents.
    let stopID: StopID

    /// The stop to which this object refers.
    public private(set) var stop: Stop?

    public private(set) var regionIdentifier: Int?

    private enum CodingKeys: String, CodingKey {
        case arrivalsAndDepartures
        case nearbyStopIDs = "nearbyStopIds"
        case situationIDs = "situationIds"
        case stopID = "stopId"
    }

    public required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        // Some real-time feeds briefly assign two vehicles to one trip, which makes the
        // server emit two entries for a single trip visit. Collapse those at ingestion so
        // every consumer sees one entry per visit (see `filteringDuplicateVehicleReports`).
        // Drop epoch-sentinel times, which would sort to the top as millions of minutes
        // early (see `filteringImplausibleDates`), first: the collapse keeps the most
        // recently updated report, and that must not be a sentinel whose real twin goes.
        arrivalsAndDepartures = try container.decode([ArrivalDeparture].self, forKey: .arrivalsAndDepartures)
            .filteringImplausibleDates()
            .filteringDuplicateVehicleReports()
        nearbyStopIDs = try container.decode([StopID].self, forKey: .nearbyStopIDs)
        situationIDs = try container.decode([String].self, forKey: .situationIDs)
        stopID = try container.decode(StopID.self, forKey: .stopID)
    }

    public func loadReferences(_ references: References, regionIdentifier: Int?) {
        nearbyStops = references.stopsWithIDs(nearbyStopIDs)
        _serviceAlerts = references.serviceAlertsWithIDs(situationIDs)
        // `stop` is an optional, so an API payload whose
        // references omit it must leave it nil rather than trap here. Consumers
        // coalesce it.
        stop = references.stopWithID(stopID)
        arrivalsAndDepartures.loadReferences(references, regionIdentifier: regionIdentifier)
        self.regionIdentifier = regionIdentifier
    }
}
