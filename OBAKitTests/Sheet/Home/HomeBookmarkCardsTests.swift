//
//  HomeBookmarkCardsTests.swift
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
final class HomeBookmarkCardsTests: OBATestCase {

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

    private func makeTripBookmark(name: String = "Route 40", isFavorite: Bool = false) throws -> Bookmark {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDeparture = try #require(stopArrivals.arrivalsAndDepartures.first)
        let bookmark = try #require(Bookmark(
            name: name,
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrivalDeparture,
            destinationStop: nil
        ))
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    private func makeDeparture(tripID: String, minutesFromNow: Double) throws -> ArrivalDeparture {
        let scheduled = Date().addingTimeInterval(minutesFromNow * 60)
        let ts = Int(scheduled.timeIntervalSinceReferenceDate)
        return try Fixtures.arrivalDeparture(
            predicted: true,
            scheduledArrival: 0,
            predictedArrival: 0,
            scheduledDeparture: ts,
            predictedDeparture: ts,
            stopSequence: 0,
            tripID: tripID
        )
    }

    private func hostCards(
        rows: [BookmarkRowViewModel],
        dynamicTypeSize: DynamicTypeSize = .large
    ) -> UIHostingController<some View> {
        let view = HomeBookmarkCards(
            rows: rows,
            onSelect: { _ in },
            onTogglePin: { _ in }
        )
        .fixedSize(horizontal: false, vertical: true)
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, formatters)
        .environment(\.dynamicTypeSize, dynamicTypeSize)

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        host.view.layoutIfNeeded()
        return host
    }

    @Test func `HomeBookmarkCards grows height when rows are populated and at accessibility Dynamic Type`() throws {
        let proposal = CGSize(width: 390, height: 600)
        let emptyFitted = hostCards(rows: []).sizeThatFits(in: proposal)

        let bookmark1 = try makeTripBookmark(name: "Route 40", isFavorite: true)
        let bookmark2 = try makeTripBookmark(name: "Route 65", isFavorite: false)
        let dep = try makeDeparture(tripID: "t1", minutesFromNow: 5)
        let liveRow = BookmarkRowViewModel(
            bookmark: bookmark1,
            arrivalDepartures: [dep],
            highlightedTripIDs: ["t1"]
        )
        let offlineRow = BookmarkRowViewModel(
            bookmark: bookmark2,
            arrivalDepartures: [dep],
            highlightedTripIDs: [],
            savedArrivalsDate: Date()
        )

        let largeFitted = hostCards(rows: [liveRow, offlineRow], dynamicTypeSize: .large)
            .sizeThatFits(in: proposal)
        let a11yFitted = hostCards(rows: [liveRow, offlineRow], dynamicTypeSize: .accessibility3)
            .sizeThatFits(in: proposal)

        #expect(largeFitted.height > emptyFitted.height)
        #expect(a11yFitted.height > largeFitted.height)
    }

    @Test func `HomeBookmarkCards renders card for long-name-only route with blank shortName`() throws {
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [
            "agencies": [[
                "id": "95",
                "name": "Washington State Ferries",
                "url": "https://example.com",
                "timezone": "America/Los_Angeles",
                "lang": "en",
                "phone": "555-0195",
                "privateService": false
            ]],
            "routes": [[
                "id": "95_73",
                "agencyId": "95",
                "shortName": "",
                "longName": "Seattle - Bainbridge Island",
                "type": 4
            ]],
            "stops": [[
                "id": "95_pier52",
                "code": "52",
                "name": "Pier 52",
                "lat": 47.602,
                "lon": -122.338,
                "locationType": 0,
                "routeIds": ["95_73"]
            ]]
        ])
        let nowMs = Int64(Date().addingTimeInterval(300).timeIntervalSince1970 * 1000)
        let arrival = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": nowMs,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": "95_73",
            "routeShortName": "",
            "scheduledArrivalTime": nowMs,
            "scheduledDepartureTime": nowMs,
            "serviceDate": nowMs,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": "95_pier52",
            "stopSequence": 1,
            "tripHeadsign": "Bainbridge Island",
            "tripId": "95_trip_1",
            "vehicleId": "95_vessel_1"
        ])
        arrival.loadReferences(references, regionIdentifier: pugetSoundRegionIdentifier)

        let bookmark = try #require(Bookmark(
            name: "Bainbridge Ferry",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrival,
            destinationStop: nil
        ))
        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [arrival],
            highlightedTripIDs: []
        )

        #expect(row.routeBadgeName == "Seattle - Bainbridge Island")
        let fitted = hostCards(rows: [row]).sizeThatFits(in: CGSize(width: 390, height: 600))
        #expect(fitted.height > 0)
    }
}
