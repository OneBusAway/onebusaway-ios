//
//  TransferWindowEvaluationTests.swift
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
struct TransferWindowEvaluationTests {

    @Test func `TransferContext feasibility classifies tight, comfortable, and missed connections deterministically`() {
        let arrival = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let context = TransferContext(
            arrivalTime: arrival,
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: "trip-10"
        )

        #expect(context.feasibility(for: arrival.addingTimeInterval(90)) == .tight(minutes: 1))
        #expect(context.feasibility(for: arrival.addingTimeInterval(360)) == .comfortable(minutes: 6))
        #expect(context.feasibility(for: arrival.addingTimeInterval(-120)) == .missed(minutesLate: 2))

        #expect(TripStopListView.transferWindowSymbolName(for: .tight(minutes: 1)) == "exclamationmark.triangle.fill")
        #expect(TripStopListView.transferWindowSymbolName(for: .comfortable(minutes: 6)) == "checkmark.circle.fill")
        #expect(TripStopListView.transferWindowSymbolName(for: .missed(minutesLate: 2)) == "xmark.octagon.fill")
        #expect(TripStopListView.transferWindowBadgeTitle(for: .missed(minutesLate: 2)) == "Missed connection")
    }
}
