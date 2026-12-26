//
//  RouteTimetableStopTests.swift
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

struct RouteTimetableStopTests {
    private let pine = Stop(id: "pine", name: "Pine Street", code: "425")
    private let oak = Stop(id: "oak", name: "Oak Street", code: "678")

    @Test func `Stop references stay aligned and loop visits can be selected separately`() {
        let stops = RouteTimetableStop.aligned(
            stopIDs: [pine.id, "unknown", oak.id, pine.id],
            referencesByID: [oak.id: oak, pine.id: pine]
        )
        #expect(stops.map(\.name) == ["Pine Street", "unknown", "Oak Street", "Pine Street"])
        #expect(stops.map(\.id.visit) == [1, 1, 1, 2])
        #expect(Set(stops.map(\.id)).count == 4)
        #expect(stops.filter { $0.matches(" 425 ") }.map(\.id.visit) == [1, 2])
        #expect(stops.filter { $0.matches("Oak Street") }.map(\.id.stopID) == [oak.id])
        #expect(stops.filter { $0.matches("unknown") }.map(\.name) == ["unknown"])
    }

    @Test func `Selected visit shows only its known times in chronological order`() {
        let stops = RouteTimetableStop.aligned(stopIDs: [pine.id, oak.id, pine.id], referencesByID: [pine.id: pine, oak.id: oak])
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let early = time.addingTimeInterval(-60)
        let later = time.addingTimeInterval(60)
        let rows: [[Date?]] = [[early, nil, later], [time, nil, nil], [nil, nil, time], [early]]

        #expect(RouteTimetableStop.times(for: stops[2].id, in: stops, rows: rows) == [time, later])
        #expect(RouteTimetableStop.times(for: stops[0].id, in: stops, rows: rows) == [early, early, time])
        #expect(RouteTimetableStop.times(for: stops[1].id, in: stops, rows: rows).isEmpty)
    }
}
