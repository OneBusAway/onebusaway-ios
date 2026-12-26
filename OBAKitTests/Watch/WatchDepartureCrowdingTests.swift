//
//  WatchDepartureCrowdingTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import OBAKitCore

struct WatchDepartureCrowdingTests {
    @Test func `Fresh predicted departures report full vehicles and boarding restrictions`() {
        #expect(WatchDepartureCrowding.occupancy(for: arrival(.full), hasFreshArrivals: true) == .full)
        #expect(WatchDepartureCrowding.occupancy(for: arrival(.notAcceptingPassengers), hasFreshArrivals: true) == .notAcceptingPassengers)
    }

    @Test func `Schedule-only stale or alighting-only rows never show crowding`() {
        #expect(WatchDepartureCrowding.occupancy(for: arrival(.full, predicted: false), hasFreshArrivals: true) == nil)
        #expect(WatchDepartureCrowding.occupancy(for: arrival(.full), hasFreshArrivals: false) == nil)
        #expect(WatchDepartureCrowding.occupancy(for: arrival(.full, departureEnabled: false), hasFreshArrivals: true) == nil)
    }

    @Test func `Unknown missing and historical occupancy never show a crowding badge`() {
        let unreported: [ArrivalDeparture.OccupancyStatus?] = [nil, .unknown, .noDataAvailable]
        for reported in unreported {
            #expect(WatchDepartureCrowding.occupancy(for: arrival(reported), hasFreshArrivals: true) == nil)
        }
    }

    private func arrival(_ occupancy: ArrivalDeparture.OccupancyStatus?, predicted: Bool = true, departureEnabled: Bool = true) -> ArrivalDeparture {
        let date = Date(timeIntervalSince1970: 1_798_240_800)
        return ArrivalDeparture(
            departureEnabled: departureEnabled,
            predicted: predicted,
            routeID: "1_49",
            scheduledArrival: date,
            scheduledDeparture: date,
            serviceDate: date,
            stopID: "pine",
            tripID: "test",
            occupancyStatus: occupancy,
            historicalOccupancyStatus: .fewSeatsAvailable
        )
    }
}
