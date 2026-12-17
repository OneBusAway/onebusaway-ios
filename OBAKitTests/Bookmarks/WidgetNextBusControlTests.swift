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

    @Test func `Preserves primary favorite in display order across two groups when adding a bookmark`() throws {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let morningGroup = BookmarkGroup(name: "Morning", sortOrder: 0)
        let workGroup = BookmarkGroup(name: "Work", sortOrder: 1)
        store.upsert(bookmarkGroup: morningGroup)
        store.upsert(bookmarkGroup: workGroup)

        let home = try makeStopBookmark(name: "Home", isFavorite: true)
        let office = try makeStopBookmark(name: "Office", isFavorite: true)
        store.add(home, to: morningGroup)
        store.add(office, to: workGroup)

        #expect(NextBusControlResolver.primaryBookmark(
            from: store.bookmarks,
            groups: store.bookmarkGroups,
            regionIdentifier: regionID
        )?.id == home.id)

        // Adding another bookmark to `morningGroup` moves that group's bookmarks
        // to the end of `store.bookmarks` (after `office`), which must not
        // change the primary bookmark in display order.
        let cafe = try makeStopBookmark(name: "Cafe", isFavorite: true)
        store.add(cafe, to: morningGroup)

        #expect(store.bookmarks.first(where: \.isFavorite)?.id == office.id)
        #expect(NextBusControlResolver.primaryBookmark(
            from: store.bookmarks,
            groups: store.bookmarkGroups,
            regionIdentifier: regionID
        )?.id == home.id)

        // Reordering groups updates which favorite is displayed first.
        store.upsert(bookmarkGroup: BookmarkGroup(name: workGroup.name, id: workGroup.id, sortOrder: 0))
        store.upsert(bookmarkGroup: BookmarkGroup(name: morningGroup.name, id: morningGroup.id, sortOrder: 1))

        #expect(NextBusControlResolver.primaryBookmark(
            from: store.bookmarks,
            groups: store.bookmarkGroups,
            regionIdentifier: regionID
        )?.id == office.id)
    }

    @Test func `Grouped favorite stays ahead of ungrouped favorites when ungrouped bookmarks are added`() throws {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let workGroup = BookmarkGroup(name: "Work", sortOrder: 0)
        store.upsert(bookmarkGroup: workGroup)

        let home = try makeStopBookmark(name: "Home", isFavorite: true)
        let office = try makeStopBookmark(name: "Office", isFavorite: true)
        store.add(home, to: nil)
        store.add(office, to: workGroup)

        #expect(NextBusControlResolver.primaryBookmark(
            from: store.bookmarks,
            groups: store.bookmarkGroups,
            regionIdentifier: regionID
        )?.id == office.id)

        let errands = try makeStopBookmark(name: "Errands", isFavorite: true)
        store.add(errands, to: nil)

        #expect(NextBusControlResolver.primaryBookmark(
            from: store.bookmarks,
            groups: store.bookmarkGroups,
            regionIdentifier: regionID
        )?.id == office.id)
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
            let stopID = note.userInfo?[BookmarkControlOpenRequest.stopIDUserInfoKey] as? StopID
            let regionID = note.userInfo?[BookmarkControlOpenRequest.regionIDUserInfoKey] as? Int
            MainActor.assumeIsolated {
                receivedStopID = stopID
                receivedRegionID = regionID
            }
        }
        defer { center.removeObserver(token) }

        BookmarkControlOpenRequest.post(fav, notificationCenter: center)

        #expect(receivedStopID == fav.stopID)
        #expect(receivedRegionID == fav.regionIdentifier)
    }
}
