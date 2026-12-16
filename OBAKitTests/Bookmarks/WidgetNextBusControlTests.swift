//
//  WidgetNextBusControlTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WidgetNextBusControlTests: OBATestCase {
    private let regionID = Fixtures.pugetSoundRegion.regionIdentifier

    private func makeStopBookmark(name: String, isFavorite: Bool, regionIdentifier: Int? = nil) throws -> Bookmark {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(
            name: name,
            regionIdentifier: regionIdentifier ?? regionID,
            stop: stop
        )
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    private func makeTripBookmark(
        name: String,
        routeShortName: String,
        tripHeadsign: String,
        isFavorite: Bool = true
    ) throws -> Bookmark {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        var root = try #require(
            JSONSerialization.jsonObject(
                with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")
            ) as? [String: Any]
        )
        var dataSection = try #require(root["data"] as? [String: Any])
        var entry = try #require(dataSection["entry"] as? [String: Any])
        var arrivals = try #require(entry["arrivalsAndDepartures"] as? [[String: Any]])
        var first = try #require(arrivals.first)
        first["routeShortName"] = routeShortName
        first["tripHeadsign"] = tripHeadsign
        arrivals[0] = first
        entry["arrivalsAndDepartures"] = arrivals
        dataSection["entry"] = entry
        root["data"] = dataSection
        let body = try JSONSerialization.data(withJSONObject: root)
        let service = buildRESTService(dataLoader: MockDataLoader(testName: name))
        let arrival = try #require(service.decodeKeptBody(StopArrivals.self, from: body).entry.arrivalsAndDepartures.first)

        let bookmark = Bookmark(
            name: name,
            regionIdentifier: regionID,
            arrivalDeparture: arrival,
            stop: stop
        )
        bookmark.isFavorite = isFavorite
        return bookmark
    }

    // MARK: - Value Resolution

    @Test func `Prioritizes favorite bookmark in active region`() throws {
        let otherRegionFav = try makeStopBookmark(name: "Other Region", isFavorite: true, regionIdentifier: regionID + 1)
        let nonFav = try makeStopBookmark(name: "Regular", isFavorite: false)
        let fav = try makeStopBookmark(name: "Morning Bus", isFavorite: true)

        let resolved = NextBusControlResolver.primaryBookmark(
            from: [otherRegionFav, nonFav, fav],
            regionIdentifier: regionID
        )
        #expect(resolved?.id == fav.id)
    }

    @Test func `Empty bookmarks or nil region resolves placeholder state`() throws {
        let fav = try makeStopBookmark(name: "Morning Bus", isFavorite: true)

        let state = NextBusControlResolver.resolve(
            bookmarks: [fav],
            regionIdentifier: nil,
            emptyTitle: "Primary Bookmark",
            emptySubtitle: "Add a bookmark"
        )

        #expect(state.bookmarkID == nil)
        #expect(state.title == "Primary Bookmark")
        #expect(state.subtitle == "Add a bookmark")
    }

    @Test func `Whole-stop bookmark resolves stop name without arrival lookups`() throws {
        let fav = try makeStopBookmark(name: "Morning Commute", isFavorite: true)

        let state = NextBusControlResolver.resolve(
            bookmarks: [fav],
            regionIdentifier: regionID,
            emptyTitle: "Primary Bookmark",
            emptySubtitle: "Add a bookmark"
        )

        #expect(state.bookmarkID == fav.id)
        #expect(state.title == "Morning Commute")
        #expect(state.subtitle == fav.stop.name)
    }

    @Test func `Trip bookmark resolves fixed route and headsign`() throws {
        let tripBookmark = try makeTripBookmark(
            name: "15th & Galer",
            routeShortName: "49",
            tripHeadsign: "Downtown"
        )

        let state = NextBusControlResolver.resolve(
            bookmarks: [tripBookmark],
            regionIdentifier: regionID,
            emptyTitle: "Primary Bookmark",
            emptySubtitle: "Add a bookmark"
        )

        #expect(state.bookmarkID == tripBookmark.id)
        #expect(state.title == "15th & Galer")
        #expect(state.subtitle == "49 · Downtown")
    }

    @Test func `Trip bookmark with blank headsign shows route short name`() throws {
        let tripBookmark = try makeTripBookmark(
            name: "Campus Bus",
            routeShortName: "44",
            tripHeadsign: "   "
        )

        let state = NextBusControlResolver.resolve(
            bookmarks: [tripBookmark],
            regionIdentifier: regionID,
            emptyTitle: "Primary Bookmark",
            emptySubtitle: "Add a bookmark"
        )

        #expect(state.bookmarkID == tripBookmark.id)
        #expect(state.title == "Campus Bus")
        #expect(state.subtitle == "44")
    }

    // MARK: - Intent Action Invocation

    @Test func `Posting BookmarkControlOpenRequest for resolved bookmark delivers stop and region`() throws {
        let fav = try makeStopBookmark(name: "15th & Galer", isFavorite: true)
        let center = NotificationCenter()
        var receivedStopID: StopID?
        var receivedRegionID: Int?

        let token = center.addObserver(forName: .bookmarkControlOpenRequested, object: nil, queue: nil) { note in
            receivedStopID = note.userInfo?[BookmarkControlOpenRequest.stopIDUserInfoKey] as? StopID
            receivedRegionID = note.userInfo?[BookmarkControlOpenRequest.regionIDUserInfoKey] as? Int
        }
        defer { center.removeObserver(token) }

        BookmarkControlOpenRequest.post(fav, notificationCenter: center)

        #expect(receivedStopID == fav.stopID)
        #expect(receivedRegionID == fav.regionIdentifier)
    }
}
