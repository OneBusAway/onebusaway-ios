//
//  VehicleFix.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public struct VehicleFix: Sendable {
    /// The estimated arrival time at the stop.
    public let arrivalTime: Date
    /// The estimated departure time from the stop.
    public let departureTime: Date
    /// The estimated server time used for the fix.
    public let serverNow: Date
    /// The vehicle ID associated with this fix.
    public let vehicleID: String

    public init(
        arrivalTime: Date,
        departureTime: Date,
        serverNow: Date,
        vehicleID: String
    ) {
        self.arrivalTime = arrivalTime
        self.departureTime = departureTime
        self.serverNow = serverNow
        self.vehicleID = vehicleID
    }
}