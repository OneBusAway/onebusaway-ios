//
//  BookmarkCardViewTests.swift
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
final class BookmarkCardViewTests: OBATestCase {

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

    private func makeTripBookmark(
        name: String = "Route 40",
        isFavorite: Bool = false,
        withDestination: Bool = false
    ) throws -> Bookmark {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDeparture = try #require(stopArrivals.arrivalsAndDepartures.first)
        let destinationStop = withDestination ? try #require(try Fixtures.loadSomeStops().first) : nil
        let bookmark = try #require(Bookmark(
            name: name,
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrivalDeparture,
            destinationStop: destinationStop
        ))
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    private func makeDeparture(
        tripID: String,
        minutesFromNow: Double,
        isRealTime: Bool = true
    ) throws -> ArrivalDeparture {
        let scheduled = Date().addingTimeInterval(minutesFromNow * 60)
        let ts = Int(scheduled.timeIntervalSinceReferenceDate)
        return try Fixtures.arrivalDeparture(
            predicted: isRealTime,
            scheduledArrival: 0,
            predictedArrival: 0,
            scheduledDeparture: ts,
            predictedDeparture: isRealTime ? ts : 0,
            stopSequence: 0,
            tripID: tripID
        )
    }

    private func hostCard(
        row: BookmarkRowViewModel,
        dynamicTypeSize: DynamicTypeSize = .large,
        layoutDirection: LayoutDirection = .leftToRight
    ) -> UIHostingController<some View> {
        let view = BookmarkCardView(row: row)
            .defaultAppStorage(userDefaults)
            .environment(\.obaFormatters, formatters)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.layoutDirection, layoutDirection)
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 200)
        host.view.layoutIfNeeded()
        return host
    }

    @Test func `BookmarkCardView grows height at accessibility Dynamic Type`() throws {
        let bookmark = try makeTripBookmark()
        let dep1 = try makeDeparture(tripID: "t1", minutesFromNow: 4)
        let dep2 = try makeDeparture(tripID: "t2", minutesFromNow: 14)
        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep1, dep2],
            highlightedTripIDs: []
        )

        let largeHost = hostCard(row: row, dynamicTypeSize: .large)
        let largeFitted = largeHost.sizeThatFits(in: CGSize(width: 390, height: 600))

        let a11yHost = hostCard(row: row, dynamicTypeSize: .accessibility3)
        let a11yFitted = a11yHost.sizeThatFits(in: CGSize(width: 390, height: 600))

        #expect(a11yFitted.height > largeFitted.height)
    }

    /// A stop bookmark row's height, for a stop bookmark named `name`.
    private func stopRowHeight(name: String, dynamicTypeSize: DynamicTypeSize) throws -> CGFloat {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let stop = try #require(stopArrivals.arrivalsAndDepartures.first?.stop)
        let bookmark = Bookmark(name: name, regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let row = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [], highlightedTripIDs: [])
        let view = StopBookmarkRow(row: row)
            .environment(\.obaFormatters, formatters)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
        return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 390, height: 2000)).height
    }

    /// Both names run past two lines at every size. Below the accessibility sizes
    /// two lines is all either gets; at them, the longer one is taller.
    @Test func `A stop bookmark's name stops at two lines below the accessibility sizes and wraps at them`() throws {
        let long = "Northeast 45th Street and Roosevelt Way Northeast, Bay 3, by the Light Rail"
        let longer = long + ", across from the University District Farmers Market and the library"

        #expect(try stopRowHeight(name: longer, dynamicTypeSize: .large) == stopRowHeight(name: long, dynamicTypeSize: .large))
        #expect(try stopRowHeight(name: longer, dynamicTypeSize: .accessibility3) > stopRowHeight(name: long, dynamicTypeSize: .accessibility3))
    }

    @Test func `BookmarkCardView renders live, offline saved, and offline timetable states`() throws {
        let bookmark = try makeTripBookmark(isFavorite: true)
        let now = Date()
        let dep = try makeDeparture(tripID: "t1", minutesFromNow: 5)

        let liveRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: ["t1"]
        )
        let liveFitted = hostCard(row: liveRow).sizeThatFits(in: CGSize(width: 390, height: 400))

        let savedRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: [],
            savedArrivalsDate: now
        )
        let savedFitted = hostCard(row: savedRow).sizeThatFits(in: CGSize(width: 390, height: 400))

        let d1 = ScheduledDeparture(tripID: "s1", routeID: "r1", tripHeadsign: "Downtown", route: nil, date: now.addingTimeInterval(300))
        let d2 = ScheduledDeparture(tripID: "s2", routeID: "r1", tripHeadsign: "Downtown", route: nil, date: now.addingTimeInterval(900))
        let timetableRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: [],
            savedArrivalsDate: now,
            scheduledDepartures: [d1, d2]
        )
        let timetableFitted = hostCard(row: timetableRow).sizeThatFits(in: CGSize(width: 390, height: 400))

        #expect(savedFitted.height > liveFitted.height)
        #expect(timetableFitted.height > liveFitted.height)
    }

    @Test func `BookmarkCardView adds height for destination line and renders in RTL`() throws {
        let bookmark = try makeTripBookmark(withDestination: true)
        let now = Date()
        let dep = try makeDeparture(tripID: "t1", minutesFromNow: 6)
        let arrivalDate = now.addingTimeInterval(1200)
        let arrival = DestinationArrival(arrivalDate: arrivalDate, scheduledArrivalDate: arrivalDate, isRealTime: true)

        let plainRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: []
        )
        let plainFitted = hostCard(row: plainRow).sizeThatFits(in: CGSize(width: 390, height: 400))

        let destRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [dep],
            highlightedTripIDs: [],
            destinationLookup: { _ in .arrives(arrival) }
        )
        let destFitted = hostCard(row: destRow, layoutDirection: .rightToLeft).sizeThatFits(in: CGSize(width: 390, height: 400))

        #expect(destFitted.height > plainFitted.height)
    }

    @Test func `routeBadgeName falls back to route display name when routeShortName is blank`() throws {
        let ferryRouteDict: [String: Any] = [
            "id": "95_73",
            "agencyId": "95",
            "shortName": "",
            "longName": "Seattle - Bainbridge Island",
            "type": 4
        ]
        let referencesDict: [String: Any] = [
            "agencies": [[
                "id": "95",
                "name": "Washington State Ferries",
                "url": "https://example.com",
                "timezone": "America/Los_Angeles",
                "lang": "en",
                "phone": "555-0195",
                "privateService": false
            ]],
            "routes": [ferryRouteDict],
            "stops": [[
                "id": "95_pier52",
                "code": "52",
                "name": "Pier 52",
                "lat": 47.602,
                "lon": -122.338,
                "locationType": 0,
                "routeIds": ["95_73"]
            ]]
        ]
        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: referencesDict)
        let ferryRoute = try #require(references.routeWithID("95_73"))

        let nowMs = Int64(Date().addingTimeInterval(300).timeIntervalSince1970 * 1000)
        let depDict: [String: Any] = [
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
        ]
        let ferryDep = try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: depDict)
        ferryDep.loadReferences(references, regionIdentifier: pugetSoundRegionIdentifier)

        let bookmark = try #require(Bookmark(
            name: "Bainbridge Ferry",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: ferryDep,
            destinationStop: nil
        ))

        let liveRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [ferryDep],
            highlightedTripIDs: []
        )
        #expect(liveRow.routeBadgeName == "Seattle - Bainbridge Island")
        let renderedLive = hostCard(row: liveRow).sizeThatFits(in: CGSize(width: 390, height: 400))
        #expect(renderedLive.height > 0)

        let scheduled = ScheduledDeparture(
            tripID: "95_trip_1",
            routeID: "95_73",
            tripHeadsign: "Bainbridge Island",
            route: ferryRoute,
            date: Date().addingTimeInterval(600)
        )
        let offlineRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: [],
            savedArrivalsDate: Date(),
            scheduledDepartures: [scheduled]
        )
        #expect(offlineRow.routeBadgeName == "Seattle - Bainbridge Island")

        let emptyRow = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [],
            highlightedTripIDs: []
        )
        #expect(emptyRow.routeBadgeName == "Bainbridge Ferry")

        let shortBookmark = try makeTripBookmark(name: "Route 40")
        let expectedShortName = try #require(String.nilifyBlankValue(shortBookmark.routeShortName))
        let normalRow = BookmarkRowViewModel(
            bookmark: shortBookmark,
            arrivalDepartures: [],
            highlightedTripIDs: []
        )
        #expect(normalRow.routeBadgeName == expectedShortName)
    }
}
