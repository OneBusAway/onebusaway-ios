//
//  OccupancyCardConsistencyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
struct OccupancyCardConsistencyTests {

    private func makeDeparture(predicted: Bool, occupancy: ArrivalDeparture.OccupancyStatus?) -> ArrivalDeparture {
        let now = Date()
        return ArrivalDeparture(
            lastUpdated: now,
            numberOfStopsAway: 3,
            predicted: predicted,
            predictedArrival: predicted ? now.addingTimeInterval(300) : nil,
            predictedDeparture: predicted ? now.addingTimeInterval(300) : nil,
            routeID: "r1",
            routeShortName: "44",
            scheduledArrival: now.addingTimeInterval(300),
            scheduledDeparture: now.addingTimeInterval(300),
            serviceDate: now,
            stopID: "s1",
            tripID: "t1",
            occupancyStatus: occupancy
        )
    }

    @Test func `HomeBookmarkCard shows live known occupancy and hides unknown or offline timetable occupancy`() {
        let liveFull = makeDeparture(predicted: true, occupancy: .fewSeatsAvailable)
        let liveUnknown = makeDeparture(predicted: true, occupancy: .unknown)
        let offlineScheduled = makeDeparture(predicted: false, occupancy: .manySeatsAvailable)

        let liveStatus = DepartureStatus(arrivalDeparture: liveFull)
        #expect(HomeBookmarkCard.visibleOccupancy(for: liveFull, status: liveStatus, isSavedOffline: false) == .fewSeatsAvailable)
        #expect(HomeBookmarkCard.visibleOccupancy(for: liveFull, status: liveStatus, isSavedOffline: true) == nil)
        #expect(HomeBookmarkCard.visibleOccupancy(for: liveUnknown, status: liveStatus, isSavedOffline: false) == nil)

        let scheduledStatus = DepartureStatus(arrivalDeparture: offlineScheduled)
        #expect(HomeBookmarkCard.visibleOccupancy(for: offlineScheduled, status: scheduledStatus, isSavedOffline: false) == nil)
    }
}
