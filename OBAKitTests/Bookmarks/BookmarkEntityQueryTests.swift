//
//  BookmarkEntityQueryTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite
final class BookmarkEntityQueryTests: OBATestCase {

    override init() async throws {
        try await super.init()
    }

    private func makeQuery() -> BookmarkEntityQuery {
        let suite = userDefaultsSuiteName
        return BookmarkEntityQuery { UserDefaults(suiteName: suite) }
    }

    private func setCurrentRegion(_ regionID: Int?) {
        if let regionID {
            userDefaults.set(regionID, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        } else {
            userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        }
    }

    private func makeStop(id: StopID = "1_10914", name: String = "Pine St", regionID: Int = 1) -> Stop {
        Stop(
            id: id,
            name: name,
            code: "10914",
            location: CLLocation(latitude: 47.6097, longitude: -122.3422),
            regionIdentifier: regionID
        )
    }

    private func makeTripBookmark(
        name: String,
        stop: Stop,
        regionID: Int,
        fixtureName: String = "arrivals-and-departures-for-stop-1_10914.json",
        routeShortName: String? = nil,
        isFavorite: Bool = false
    ) throws -> Bookmark {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: fixtureName
        )
        let arrivalDeparture: ArrivalDeparture? = if let routeShortName {
            stopArrivals.arrivalsAndDepartures.first { $0.routeShortName == routeShortName }
        } else {
            stopArrivals.arrivalsAndDepartures.first
        }
        let resolvedArrival = try #require(arrivalDeparture)
        let bookmark = Bookmark(name: name, regionIdentifier: regionID, arrivalDeparture: resolvedArrival, stop: stop)
        bookmark.isFavorite = isFavorite
        try #require(bookmark.isTripBookmark)
        return bookmark
    }

    @Test func `Missing app group or nil UserDefaults returns empty results`() async throws {
        let query = BookmarkEntityQuery { nil }

        #expect(try await query.suggestedEntities().isEmpty)
        #expect(try await query.entities(for: [UUID()]).isEmpty)
        #expect(try await query.entities(matching: "49").isEmpty)
    }

    @Test func `Missing or non-integer region identifier returns empty results`() async throws {
        let stop = makeStop(regionID: 1)
        let trip = try makeTripBookmark(name: "49 to Downtown", stop: stop, regionID: 1)
        let store = UserDefaultsStore(userDefaults: userDefaults)
        store.add(trip)

        setCurrentRegion(nil)
        let query = makeQuery()

        #expect(try await query.suggestedEntities().isEmpty)
        #expect(try await query.entities(for: [trip.id]).isEmpty)
        #expect(try await query.entities(matching: "49").isEmpty)

        userDefaults.set("1", forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        #expect(try await query.suggestedEntities().isEmpty)
        #expect(try await query.entities(for: [trip.id]).isEmpty)
    }

    @Test func `Empty store and deleted bookmarks return empty results`() async throws {
        setCurrentRegion(1)
        let query = makeQuery()

        #expect(try await query.suggestedEntities().isEmpty)
        #expect(try await query.entities(for: [UUID()]).isEmpty)
        #expect(try await query.entities(matching: "Downtown").isEmpty)

        let store = UserDefaultsStore(userDefaults: userDefaults)
        let trip = try makeTripBookmark(name: "49 to Downtown", stop: makeStop(regionID: 1), regionID: 1)
        store.add(trip)
        #expect(try await query.entities(for: [trip.id]).map(\.id) == [trip.id])

        store.delete(bookmark: trip)
        #expect(try await query.suggestedEntities().isEmpty)
        #expect(try await query.entities(for: [trip.id]).isEmpty)
        #expect(try await query.entities(matching: "49").isEmpty)
    }

    @Test func `Only trip bookmarks in current region are offered and strictly looked up`() async throws {
        setCurrentRegion(1)
        let store = UserDefaultsStore(userDefaults: userDefaults)

        let currentStop = makeStop(id: "1_100", name: "3rd & Pine", regionID: 1)
        let otherRegionStop = makeStop(id: "2_200", name: "Rynek", regionID: 2)

        let wholeStopCurrent = Bookmark(name: "Whole Stop Pine", regionIdentifier: 1, stop: currentStop)
        let tripCurrent = try makeTripBookmark(name: "49 to Downtown", stop: currentStop, regionID: 1)
        let tripOtherRegion = try makeTripBookmark(name: "52 to Centrum", stop: otherRegionStop, regionID: 2)

        store.add(wholeStopCurrent)
        store.add(tripCurrent)
        store.add(tripOtherRegion)

        let query = makeQuery()
        let suggested = try await query.suggestedEntities()
        #expect(suggested.map(\.id) == [tripCurrent.id])
        #expect(suggested.map(\.name) == ["49 to Downtown"])

        let lookedUp = try await query.entities(for: [wholeStopCurrent.id, tripOtherRegion.id, tripCurrent.id])
        #expect(lookedUp.map(\.id) == [tripCurrent.id])

        #expect(try await query.entities(matching: "Whole Stop").isEmpty)
        #expect(try await query.entities(matching: "Centrum").isEmpty)
        #expect(try await query.entities(matching: "Downtown").map(\.id) == [tripCurrent.id])
    }

    @Test func `Unicode, accented, and Polish diacritic names match case- and diacritic-insensitively`() async throws {
        setCurrentRegion(2)
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let stop = makeStop(id: "2_1201", name: "Plac Wolności", regionID: 2)

        let polish = try makeTripBookmark(name: "Zażółć gęślą jaźń — 52", stop: stop, regionID: 2)
        let emoji = try makeTripBookmark(name: "Łódź Kaliska 🚌", stop: stop, regionID: 2)
        let accented = try makeTripBookmark(name: "Café Express", stop: stop, regionID: 2)
        store.add(polish)
        store.add(emoji)
        store.add(accented)

        let query = makeQuery()
        // Combining diacritics (ą, ć, ę, ń, ó, ś, ź, ż, é) fold under localizedStandardContains;
        // stroked Ł/ł has no Unicode decomposition and matches case-insensitively with the stroke.
        #expect(try await query.entities(matching: "gesla").map(\.name) == ["Zażółć gęślą jaźń — 52"])
        #expect(try await query.entities(matching: "GĘŚLĄ").map(\.id) == [polish.id])
        #expect(try await query.entities(matching: "łódź").map(\.id) == [emoji.id])
        #expect(try await query.entities(matching: "ŁODZ").map(\.id) == [emoji.id])
        #expect(try await query.entities(matching: "cafe").map(\.id) == [accented.id])
    }

    @Test func `Unknown UUIDs are dropped and entities(for:) preserves requested order`() async throws {
        setCurrentRegion(1)
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let stop = makeStop(regionID: 1)

        let first = try makeTripBookmark(name: "Route 8", stop: stop, regionID: 1)
        let second = try makeTripBookmark(name: "Route 49", stop: stop, regionID: 1)
        store.add(first)
        store.add(second)

        let query = makeQuery()
        let resolved = try await query.entities(for: [second.id, UUID(), first.id])
        #expect(resolved.map(\.id) == [second.id, first.id])
        #expect(resolved.map(\.name) == ["Route 49", "Route 8"])
    }

    @Test func `Search matching truncates at 20 results while suggestedEntities returns all`() async throws {
        setCurrentRegion(1)
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let stop = makeStop(regionID: 1)

        let bookmarks = try (1...25).map { index in
            try makeTripBookmark(name: "Route \(index) Express", stop: stop, regionID: 1)
        }
        store.bookmarks = bookmarks

        let query = makeQuery()
        let suggested = try await query.suggestedEntities()
        #expect(suggested.map(\.id) == bookmarks.map(\.id))

        let matched = try await query.entities(matching: "Route")
        #expect(matched.count == BookmarkIntentMapping.searchResultLimit)
        #expect(matched.map(\.id) == bookmarks.prefix(20).map(\.id))
        #expect(try await query.entities(matching: "Nonexistent").isEmpty)
    }

    @Test func `EntityPropertyQuery exposes properties, sorting options, and description`() {
        _ = BookmarkEntityQuery.properties
        _ = BookmarkEntityQuery.sortingOptions
        #expect(BookmarkEntityQuery.findIntentDescription != nil)
    }

    @Test func `Bookmark entities populate routeName, stopName, isFavorite, and regionIdentifier`() async throws {
        setCurrentRegion(1)
        let store = UserDefaultsStore(userDefaults: userDefaults)
        let stop = makeStop(id: "1_10914", name: "Pine St & 3rd Ave", regionID: 1)
        let bookmark = try makeTripBookmark(
            name: "Morning 49",
            stop: stop,
            regionID: 1,
            isFavorite: true
        )
        store.add(bookmark)

        let query = makeQuery()
        let entity = try #require(try await query.suggestedEntities().first)
        #expect(entity.id == bookmark.id)
        #expect(entity.name == "Morning 49")
        #expect(entity.routeName == "49")
        #expect(entity.stopName == "Pine St & 3rd Ave")
        #expect(entity.isFavorite == true)
        #expect(entity.regionIdentifier == 1)
    }

    @Test func `Property query filters by routeName, stopName, name, and isFavorite in AND and OR modes`() async throws {
        setCurrentRegion(1)
        let store = UserDefaultsStore(userDefaults: userDefaults)

        let pine = makeStop(id: "1_100", name: "3rd Ave & Pine St", regionID: 1)
        let broadway = makeStop(id: "1_200", name: "Broadway & Pike", regionID: 1)
        let university = makeStop(id: "1_300", name: "UW Station", regionID: 1)

        let b49 = try makeTripBookmark(
            name: "Downtown 49",
            stop: pine,
            regionID: 1,
            fixtureName: "arrivals-and-departures-for-stop-1_10914.json",
            routeShortName: "49",
            isFavorite: true
        )
        let b43 = try makeTripBookmark(
            name: "Capitol Hill 43",
            stop: broadway,
            regionID: 1,
            fixtureName: "arrivals-and-departures_1_29270.json",
            routeShortName: "43",
            isFavorite: false
        )
        let bLink = try makeTripBookmark(
            name: "Light Rail",
            stop: university,
            regionID: 1,
            fixtureName: "arrivals-and-departures_1_1121.json",
            routeShortName: "Link",
            isFavorite: true
        )
        let wholeStop = Bookmark(name: "Whole Stop Pine", regionIdentifier: 1, stop: pine)
        wholeStop.isFavorite = true
        store.bookmarks = [b49, b43, bLink, wholeStop]

        let query = makeQuery()

        // routeName filters
        #expect(try await query.entities(matching: [.routeName(.equalTo("49"))], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b49.id])
        #expect(try await query.entities(matching: [.routeName(.hasPrefix("4"))], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b49.id, b43.id])
        #expect(try await query.entities(matching: [.routeName(.contains("ink"))], mode: .and, sortedBy: [], limit: nil).map(\.id) == [bLink.id])
        #expect(try await query.entities(matching: [.routeName(.notEqualTo("43"))], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b49.id, bLink.id])

        // stopName filters (case/diacritic insensitive)
        #expect(try await query.entities(matching: [.stopName(.contains("pine"))], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b49.id])
        #expect(try await query.entities(matching: [.stopName(.hasSuffix("Pike"))], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b43.id])

        // isFavorite filters
        #expect(try await query.entities(matching: [.isFavorite(true, equal: true)], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b49.id, bLink.id])
        #expect(try await query.entities(matching: [.isFavorite(true, equal: false)], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b43.id])

        // AND combines predicates
        let favorite49 = try await query.entities(
            matching: [.isFavorite(true, equal: true), .routeName(.hasPrefix("4"))],
            mode: .and,
            sortedBy: [],
            limit: nil
        )
        #expect(favorite49.map(\.id) == [b49.id])

        // OR matches any predicate
        let route43OrLink = try await query.entities(
            matching: [.routeName(.equalTo("43")), .name(.contains("Light"))],
            mode: .or,
            sortedBy: [],
            limit: nil
        )
        #expect(route43OrLink.map(\.id) == [b43.id, bLink.id])

        // Empty comparators returns all trip bookmarks in current region (not whole-stop)
        let all = try await query.entities(matching: [], mode: .and, sortedBy: [], limit: nil)
        #expect(all.map(\.id) == [b49.id, b43.id, bLink.id])
    }

    @Test func `Property query respects regionIdentifier comparator and defaults to current region otherwise`() async throws {
        setCurrentRegion(1)
        let store = UserDefaultsStore(userDefaults: userDefaults)

        let stop1 = makeStop(id: "1_100", name: "Seattle Stop", regionID: 1)
        let stop2 = makeStop(id: "2_200", name: "Kraków Stop", regionID: 2)

        let b1 = try makeTripBookmark(name: "Seattle 49", stop: stop1, regionID: 1, isFavorite: true)
        let b2 = try makeTripBookmark(name: "Kraków 49", stop: stop2, regionID: 2, isFavorite: true)
        store.bookmarks = [b1, b2]

        let query = makeQuery()

        // Without regionIdentifier comparator, only current region (1) is searched
        #expect(try await query.entities(matching: [.isFavorite(true, equal: true)], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b1.id])

        // With explicit regionIdentifier comparator, region 2 is returned
        #expect(try await query.entities(matching: [.regionIdentifier(2, equal: true)], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b2.id])
        #expect(try await query.entities(matching: [.regionIdentifier(1, equal: false)], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b2.id])

        // Even with nil current region, explicit regionIdentifier comparator still works
        setCurrentRegion(nil)
        #expect(try await query.entities(matching: [.regionIdentifier(2, equal: true)], mode: .and, sortedBy: [], limit: nil).map(\.id) == [b2.id])
        #expect(try await query.entities(matching: [.isFavorite(true, equal: true)], mode: .and, sortedBy: [], limit: nil).isEmpty)
    }

    @Test func `Property query sorting and limit behave deterministically`() throws {
        let stopA = makeStop(id: "1_1", name: "Alpha Stop", regionID: 1)
        let stopB = makeStop(id: "1_2", name: "Beta Stop", regionID: 2)

        let b1 = try makeTripBookmark(name: "Zebra", stop: stopB, regionID: 2, fixtureName: "arrivals-and-departures_1_29270.json", routeShortName: "8", isFavorite: false)
        let b2 = try makeTripBookmark(name: "Alpha", stop: stopA, regionID: 1, fixtureName: "arrivals-and-departures_1_29270.json", routeShortName: "43", isFavorite: true)
        let b3 = try makeTripBookmark(name: "Middle", stop: stopA, regionID: 1, fixtureName: "arrivals-and-departures-for-stop-1_10914.json", routeShortName: "49", isFavorite: false)

        let bookmarks = [b1, b2, b3]

        let byNameAsc = BookmarkIntentMapping.entities(
            matching: [.regionIdentifier(0, equal: false)],
            mode: .and,
            sortedBy: [(\BookmarkEntity.$name, .ascending)],
            limit: nil,
            from: bookmarks,
            currentRegionIdentifier: 1
        )
        #expect(byNameAsc.map(\.name) == ["Alpha", "Middle", "Zebra"])

        let byRouteDescLimited = BookmarkIntentMapping.entities(
            matching: [],
            mode: .and,
            sortedBy: [(\BookmarkEntity.$routeName, .descending)],
            limit: 1,
            from: bookmarks,
            currentRegionIdentifier: 1
        )
        #expect(byRouteDescLimited.map(\.id) == [b3.id])

        let byFavoriteDescThenStopAsc = BookmarkIntentMapping.entities(
            matching: [.regionIdentifier(0, equal: false)],
            mode: .and,
            sortedBy: [(\BookmarkEntity.$isFavorite, .descending), (\BookmarkEntity.$stopName, .ascending)],
            limit: nil,
            from: bookmarks,
            currentRegionIdentifier: 1
        )
        #expect(byFavoriteDescThenStopAsc.map(\.id) == [b2.id, b3.id, b1.id])

        let zeroLimited = BookmarkIntentMapping.entities(
            matching: [],
            mode: .and,
            sortedBy: [],
            limit: 0,
            from: bookmarks,
            currentRegionIdentifier: 1
        )
        #expect(zeroLimited.isEmpty)
    }
}
