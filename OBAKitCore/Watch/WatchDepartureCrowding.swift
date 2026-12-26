//
//  WatchDepartureCrowding.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

/// Fresh vehicle occupancy that helps someone choose a departure they can board.
public enum WatchDepartureCrowding {
    public static func occupancy(for arrival: ArrivalDeparture, hasFreshArrivals: Bool) -> ArrivalDeparture.OccupancyStatus? {
        guard hasFreshArrivals, arrival.predicted, arrival.departureEnabled else { return nil }
        switch arrival.occupancyStatus {
        case .none, .some(.unknown), .some(.noDataAvailable): return nil
        case .some(let occupancy): return occupancy
        }
    }
}
