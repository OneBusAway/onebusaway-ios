//
//  TransferWindowEvaluationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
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

    private func makeRow(date: Date, transferContext: TransferContext?) -> TripStopListModel.Row {
        TripStopListModel.Row(
            id: "0-stop-1",
            stopID: "stop-1",
            name: "Pine St & 3rd Ave",
            coordinate: nil,
            date: date,
            isPassed: false,
            isVehicleHere: false,
            isUserStop: false,
            isTerminal: false,
            transferContext: transferContext
        )
    }

    private func makeList(row: TripStopListModel.Row) -> TripStopListView {
        TripStopListView(
            model: TripStopListModel(rows: [row], vehicleIndex: nil, userIndex: nil),
            adjacentTrips: TripAdjacentTrips(details: nil),
            loadingAdjacentTrip: nil,
            routeColor: .blue,
            routeType: .bus,
            onSelect: { _ in },
            onSelectAdjacentTrip: { _ in }
        )
    }

    @Test func `TripStopListView renders transfer window badge and announces status for rows with TransferContext`() throws {
        let arrival = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let transfer = TransferContext(
            arrivalTime: arrival,
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: "trip-10"
        )

        let plainRow = makeRow(date: arrival.addingTimeInterval(120), transferContext: nil)
        let transferRow = makeRow(date: arrival.addingTimeInterval(120), transferContext: transfer)
        #expect(plainRow.transferFeasibility == nil)
        #expect(transferRow.transferFeasibility == .tight(minutes: 2))

        let plainList = makeList(row: plainRow)
        let transferList = makeList(row: transferRow)

        let plainSize = UIHostingController(rootView: plainList).sizeThatFits(in: CGSize(width: 350, height: 400))
        let transferSize = UIHostingController(rootView: transferList).sizeThatFits(in: CGSize(width: 350, height: 400))
        #expect(transferSize.height > plainSize.height)

        let expectedTitle = TripStopListView.transferWindowBadgeTitle(for: .tight(minutes: 2))
        let label = TripStopRow.accessibilityLabel(for: transferRow, formattedTime: "10:02 AM")
        #expect(label.contains(expectedTitle))
        #expect(TripStopRow.accessibilityLabel(for: plainRow, formattedTime: "10:02 AM").contains(expectedTitle) == false)

        // Verify the rendered row with TransferContext actually paints a visible badge.
        let light = UITraitCollection(userInterfaceStyle: .light)
        let badgeOrange = UIColor.systemOrange.resolvedColor(with: light)
        let plainRender = try HostedRender(plainList, size: CGSize(width: 350, height: 100))
        let transferRender = try HostedRender(transferList, size: CGSize(width: 350, height: 100))
        #expect(try plainRender.boundingBox(of: badgeOrange) == nil)
        #expect(try transferRender.boundingBox(of: badgeOrange) != nil)
    }

    @Test func `transferFeasibility prefers predictedDate over scheduled date and falls back when unpredicted`() {
        let arrival = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let transfer = TransferContext(
            arrivalTime: arrival,
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: "trip-10"
        )

        let scheduledOnly = TripStopListModel.Row(
            id: "0-stop-1",
            stopID: "stop-1",
            name: "Pine St & 3rd Ave",
            coordinate: nil,
            date: arrival.addingTimeInterval(360),
            predictedDate: nil,
            isPassed: false,
            isVehicleHere: false,
            isUserStop: false,
            isTerminal: false,
            transferContext: transfer
        )
        #expect(scheduledOnly.transferFeasibility == .comfortable(minutes: 6))

        let predictedLate = TripStopListModel.Row(
            id: "0-stop-1",
            stopID: "stop-1",
            name: "Pine St & 3rd Ave",
            coordinate: nil,
            date: arrival.addingTimeInterval(360),
            predictedDate: arrival.addingTimeInterval(90),
            isPassed: false,
            isVehicleHere: false,
            isUserStop: false,
            isTerminal: false,
            transferContext: transfer
        )
        #expect(predictedLate.transferFeasibility == .tight(minutes: 1))
    }

    @Test func `TripStopListModel.make wires transferContext onto the boarding stop and uses predicted time`() throws {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let details = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: data).entry
        let stopIndex = 2
        let stopTime = details.stopTimes[stopIndex]
        let scheduled = try #require(stopTime.arrivalDate)
        let predicted = scheduled.addingTimeInterval(300)

        let departure = ArrivalDeparture(
            predicted: true,
            predictedArrival: predicted,
            predictedDeparture: predicted,
            routeID: "1_100002",
            scheduledArrival: scheduled,
            scheduledDeparture: scheduled,
            serviceDate: details.serviceDate,
            stopID: stopTime.stopID,
            stopSequence: stopIndex,
            tripID: details.tripID
        )
        let transferContext = TransferContext(
            arrivalTime: scheduled.addingTimeInterval(60),
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: "trip-10"
        )

        let model = TripStopListModel.make(
            convertible: TripConvertible(arrivalDeparture: departure),
            details: details,
            transferContext: transferContext
        )

        #expect(model.rows[stopIndex].transferContext == transferContext)
        // Scheduled was 1 min before inbound arrival (missed), predicted is 4 min after (comfortable).
        #expect(model.rows[stopIndex].transferFeasibility == .comfortable(minutes: 4))
        #expect(model.rows[0].transferFeasibility == nil)
    }

    @Test func `TripStopListModel.make drops transferContext for the inbound trip itself`() throws {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let details = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: data).entry
        let stopIndex = 2
        let stopTime = details.stopTimes[stopIndex]
        let scheduled = try #require(stopTime.arrivalDate)

        let inboundDeparture = ArrivalDeparture(
            predicted: true,
            predictedArrival: scheduled,
            predictedDeparture: scheduled,
            routeID: "1_100002",
            scheduledArrival: scheduled,
            scheduledDeparture: scheduled,
            serviceDate: details.serviceDate,
            stopID: stopTime.stopID,
            stopSequence: stopIndex,
            tripID: details.tripID
        )
        let selfTransferContext = TransferContext(
            arrivalTime: scheduled,
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: details.tripID
        )

        #expect(selfTransferContext.forConnectingTrip(details.tripID) == nil)
        #expect(selfTransferContext.forConnectingTrip("other-trip") == selfTransferContext)

        let unknownOriginContext = TransferContext(
            arrivalTime: scheduled,
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: nil
        )
        #expect(unknownOriginContext.forConnectingTrip(details.tripID) == unknownOriginContext)

        let model = TripStopListModel.make(
            convertible: TripConvertible(arrivalDeparture: inboundDeparture),
            details: details,
            transferContext: selfTransferContext
        )

        #expect(model.rows.allSatisfy { $0.transferContext == nil })
        #expect(model.rows.allSatisfy { $0.transferFeasibility == nil })
    }
}
