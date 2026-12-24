//
//  ArrivalDepartureDeepLink.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

@objc(OBAArrivalDepartureDeepLink)
public class ArrivalDepartureDeepLink: NSObject, Codable {
    public let title: String
    public let regionID: Int
    public let stopID: StopID
    public let tripID: TripIdentifier
    public let serviceDate: Date
    public let stopSequence: Int
    public let vehicleID: String?
    public let destinationStopID: StopID?

    public convenience init(arrivalDeparture: ArrivalDeparture, regionID: Int, destinationStopID: StopID? = nil) {
        self.init(
            title: arrivalDeparture.routeAndHeadsign,
            regionID: regionID,
            stopID: arrivalDeparture.stopID,
            tripID: arrivalDeparture.tripID,
            serviceDate: arrivalDeparture.serviceDate,
            stopSequence: arrivalDeparture.stopSequence,
            vehicleID: arrivalDeparture.vehicleID,
            destinationStopID: destinationStopID
        )
    }

    public init(title: String, regionID: Int, stopID: StopID, tripID: String, serviceDate: Date, stopSequence: Int, vehicleID: String?, destinationStopID: StopID? = nil) {
        self.title = title
        self.regionID = regionID
        self.stopID = stopID
        self.tripID = tripID
        self.serviceDate = serviceDate
        self.stopSequence = stopSequence
        self.vehicleID = vehicleID
        self.destinationStopID = destinationStopID
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let rhs = object as? ArrivalDepartureDeepLink else { return false }
        // Normalize `serviceDate` via `timeIntervalSince1970` so deep links and enclosing `Alarm`
        // instances remain equal across precision differences between `Date` and epoch doubles.
        return
            title == rhs.title &&
            stopID == rhs.stopID &&
            tripID == rhs.tripID &&
            serviceDate.timeIntervalSince1970 == rhs.serviceDate.timeIntervalSince1970 &&
            stopSequence == rhs.stopSequence &&
            vehicleID == rhs.vehicleID &&
            regionID == rhs.regionID &&
            destinationStopID == rhs.destinationStopID
    }

    override public var hash: Int {
        var hasher = Hasher()
        hasher.combine(title)
        hasher.combine(stopID)
        hasher.combine(tripID)
        hasher.combine(serviceDate.timeIntervalSince1970)
        hasher.combine(stopSequence)
        hasher.combine(vehicleID)
        hasher.combine(regionID)
        hasher.combine(destinationStopID)
        return hasher.finalize()
    }
}
