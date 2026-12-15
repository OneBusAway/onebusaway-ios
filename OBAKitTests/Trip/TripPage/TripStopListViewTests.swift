//
//  TripStopListViewTests.swift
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

@Suite(.serialized)
@MainActor
final class TripStopListViewTests: OBATestCase {

    private var formatters: Formatters!

    override init() async throws {
        try await super.init()
        formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        formatters.timeFormatter.timeZone = TimeZone(identifier: "America/Los_Angeles")
    }

    private func makeTripDetails() throws -> TripDetails {
        try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_18196913.json")
    }

    private func hostList(
        model: TripStopListModel,
        adjacentTrips: TripAdjacentTrips = TripAdjacentTrips(details: nil),
        loadingAdjacentTrip: TripAdjacentTrips.Order? = nil,
        dynamicTypeSize: DynamicTypeSize = .large,
        layoutDirection: LayoutDirection = .leftToRight
    ) -> UIHostingController<some View> {
        let view = TripStopListView(
            model: model,
            adjacentTrips: adjacentTrips,
            loadingAdjacentTrip: loadingAdjacentTrip,
            routeColor: Color(uiColor: ThemeColors.shared.brand),
            routeType: .bus,
            onSelect: { _ in },
            onSelectAdjacentTrip: { _ in }
        )
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, formatters)
        .environment(\.dynamicTypeSize, dynamicTypeSize)
        .environment(\.layoutDirection, layoutDirection)

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        host.view.layoutIfNeeded()
        return host
    }

    @Test func `TripStopListView grows height when adjacent trips are present`() throws {
        let tripDetails = try makeTripDetails()
        let model = TripStopListModel.make(
            stopTimes: tripDetails.stopTimes,
            userStopID: nil,
            userStopSequence: nil,
            closestStopID: nil,
            sharedDestinationStopID: nil
        )

        let plainFitted = hostList(model: model).sizeThatFits(in: CGSize(width: 390, height: 4000))

        let withAdjacent = TripAdjacentTrips(details: tripDetails)
        let adjacentFitted = hostList(
            model: model,
            adjacentTrips: withAdjacent,
            loadingAdjacentTrip: .next
        ).sizeThatFits(in: CGSize(width: 390, height: 4000))

        if withAdjacent.previous != nil || withAdjacent.next != nil {
            #expect(adjacentFitted.height > plainFitted.height)
        } else {
            #expect(adjacentFitted.height == plainFitted.height)
        }
    }

    @Test func `TripStopListView grows height at accessibility Dynamic Type and renders in RTL`() throws {
        let tripDetails = try makeTripDetails()
        let model = TripStopListModel.make(
            stopTimes: tripDetails.stopTimes,
            userStopID: nil,
            userStopSequence: nil,
            closestStopID: nil,
            sharedDestinationStopID: nil
        )

        let largeFitted = hostList(model: model, dynamicTypeSize: .large)
            .sizeThatFits(in: CGSize(width: 390, height: 6000))
        let a11yFitted = hostList(model: model, dynamicTypeSize: .accessibility3, layoutDirection: .rightToLeft)
            .sizeThatFits(in: CGSize(width: 390, height: 6000))

        #expect(a11yFitted.height > largeFitted.height)
    }

    @Test func `TripStopListView shrinks height in compactMode`() throws {
        let tripDetails = try makeTripDetails()
        let model = TripStopListModel.make(
            stopTimes: tripDetails.stopTimes,
            userStopID: nil,
            userStopSequence: nil,
            closestStopID: nil,
            sharedDestinationStopID: nil
        )

        let normalFitted = hostList(model: model)
            .sizeThatFits(in: CGSize(width: 390, height: 4000))

        userDefaults.set(true, forKey: UserDefaultsStore.stopTripCompactModeKey)
        let compactFitted = hostList(model: model)
            .sizeThatFits(in: CGSize(width: 390, height: 4000))

        #expect(compactFitted.height < normalFitted.height)
    }
}
