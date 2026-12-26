//
//  StopDepartureShareSnapshotTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
import OBAKitCore

@MainActor
struct StopDepartureShareSnapshotTests {
    private let now = Date(timeIntervalSince1970: 1_798_240_800)

    @Test func `Shares the soonest boardable departures using departure times`() throws {
        let now = self.now
        let schedule = (4...9).map { arrival("\($0)", leavesAt: now.addingTimeInterval(Double($0 * 60))) }
        let past = arrival("past", leavesAt: now.addingTimeInterval(-60))
        let dropOff = arrival("drop off", leavesAt: now.addingTimeInterval(60), departureEnabled: false)
        let canceled = arrival("canceled", leavesAt: now.addingTimeInterval(60), status: "CANCELED")
        let predicted = arrival("live", leavesAt: now.addingTimeInterval(600), predictedDeparture: now.addingTimeInterval(120))
        let arrivalPredictionOnly = arrival("scheduled", leavesAt: now.addingTimeInterval(180), predictedArrival: now.addingTimeInterval(60))

        let snapshot = try #require(StopDepartureShareSnapshot(
            stopName: "Pine Street",
            updatedAt: now,
            arrivals: schedule + [past, dropOff, canceled, predicted, arrivalPredictionOnly],
            now: now
        ))
        #expect(snapshot.departures.map(\.routeName) == ["live", "scheduled", "4", "5", "6"])
        #expect(snapshot.departures.map(\.isLive) == [true, false, false, false, false])
        #expect(snapshot.departures[0].date == now.addingTimeInterval(120))
        #expect(snapshot.departures[1].date == now.addingTimeInterval(180))
        #expect(StopDepartureShareSnapshot(stopName: "Pine Street", updatedAt: now, arrivals: [past, dropOff, canceled], now: now) == nil)
    }

    @Test func `Only a prediction at departure counts as a live departure`() throws {
        let live = arrival("live", leavesAt: now.addingTimeInterval(600), predictedDeparture: now.addingTimeInterval(120))
        let arrivalOnly = arrival("schedule", leavesAt: now.addingTimeInterval(180), predictedArrival: now.addingTimeInterval(60))
        let arrivals = [live, arrivalOnly]
        let estimated = try #require(StopDepartureShareSnapshot(stopName: "Pine", updatedAt: now, arrivals: arrivals, now: now, filter: .estimatedOnly))
        let scheduled = try #require(StopDepartureShareSnapshot(stopName: "Pine", updatedAt: now, arrivals: arrivals, now: now, filter: .scheduledOnly))
        #expect(estimated.departures.map(\.routeName) == ["live"])
        #expect(scheduled.departures.map(\.routeName) == ["schedule"])
    }

    @Test func `Snapshot shows the stop update time and timezone with each departure`() throws {
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let snapshot = try #require(StopDepartureShareSnapshot(
            stopName: "Pine Street (W)",
            updatedAt: now.addingTimeInterval(-180),
            arrivals: [arrival("49", leavesAt: now.addingTimeInterval(300))],
            now: now
        ))
        let text = snapshot.text(timeZone: zone, locale: Locale(identifier: "en_US"))
        #expect(text.hasPrefix("Pine Street (W)\n"))
        #expect(text.contains("49 · Downtown"))
        #expect(text.components(separatedBy: "PST").count == 3)
    }

    private func arrival(
        _ route: String,
        leavesAt: Date,
        predictedArrival: Date? = nil,
        predictedDeparture: Date? = nil,
        departureEnabled: Bool = true,
        status: String = "default"
    ) -> ArrivalDeparture {
        ArrivalDeparture(
            departureEnabled: departureEnabled,
            predicted: predictedArrival != nil || predictedDeparture != nil,
            predictedArrival: predictedArrival,
            predictedDeparture: predictedDeparture,
            routeID: route,
            routeShortName: route,
            scheduledArrival: leavesAt.addingTimeInterval(-60),
            scheduledDeparture: leavesAt,
            serviceDate: now,
            status: status,
            stopID: "pine",
            tripHeadsign: "Downtown",
            tripID: route
        )
    }
}
