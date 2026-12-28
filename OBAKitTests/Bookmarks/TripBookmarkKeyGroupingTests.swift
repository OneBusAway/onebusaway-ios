//
//  TripBookmarkKeyGroupingTests.swift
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

/// Tests for `TripBookmarkKey` construction, hashing equality,
/// and `Sequence<ArrivalDeparture>.tripKeyGroupedElements` grouping & sorting.
@Suite(.serialized)
final class TripBookmarkKeyGroupingTests: OBATestCase {

    private func makeArrivalDeparture(
        stopID: String = "1_100",
        routeShortName: String = "44",
        routeID: String = "1_44",
        tripHeadsign: String? = "UW Station",
        scheduledArrival: Int = 1_700_000_000
    ) throws -> ArrivalDeparture {
        var dict: [String: Any] = [
            "arrivalEnabled": true,
            "blockTripSequence": 1,
            "departureEnabled": true,
            "distanceFromStop": 100.0,
            "lastUpdateTime": scheduledArrival,
            "numberOfStopsAway": 1,
            "predicted": true,
            "routeId": routeID,
            "routeShortName": routeShortName,
            "scheduledArrivalTime": scheduledArrival,
            "scheduledDepartureTime": scheduledArrival + 60,
            "serviceDate": scheduledArrival,
            "situationIds": [],
            "status": "SCHEDULED",
            "stopId": stopID,
            "stopSequence": 1,
            "tripId": "trip_\(scheduledArrival)",
            "vehicleId": "vehicle_1"
        ]
        if let tripHeadsign {
            dict["tripHeadsign"] = tripHeadsign
        }
        return try Fixtures.dictionaryToModel(type: ArrivalDeparture.self, dictionary: dict)
    }

    private func makeReferences(
        routeID: String = "1_44",
        routeShortName: String = "44",
        stopID: String = "1_100",
        tripID: String = "trip_ref",
        tripHeadsign: String? = nil
    ) throws -> References {
        var tripDict: [String: Any] = [
            "id": tripID,
            "blockId": "block_\(tripID)",
            "routeId": routeID,
            "serviceId": "service_ref",
            "routeShortName": routeShortName,
            "tripShortName": "Trip",
            "timeZone": "America/Los_Angeles"
        ]
        if let tripHeadsign {
            tripDict["tripHeadsign"] = tripHeadsign
        }

        let referencesData: [String: Any] = [
            "agencies": [[
                "id": "agency_1",
                "name": "Metro Transit",
                "url": "https://example.com",
                "timezone": "America/Los_Angeles",
                "lang": "en",
                "phone": "555-0123",
                "privateService": false
            ]],
            "routes": [[
                "id": routeID,
                "agencyId": "agency_1",
                "shortName": routeShortName,
                "type": 3
            ]],
            "stops": [[
                "id": stopID,
                "code": "100",
                "name": "Transit Center",
                "lat": 47.6097,
                "lon": -122.3331,
                "locationType": 0,
                "routeIds": [routeID]
            ]],
            "trips": [tripDict]
        ]

        return try Fixtures.dictionaryToModel(type: References.self, dictionary: referencesData)
    }

    // MARK: - Key Equality and Hashing

    @Test func `TripBookmarkKey equality and routeAndHeadsign formatting`() {
        let key1 = TripBookmarkKey(stopID: "stop_1", routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard")
        let key2 = TripBookmarkKey(stopID: "stop_1", routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard")
        let key3 = TripBookmarkKey(stopID: "stop_2", routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard")

        #expect(key1 == key2)
        #expect(key1.hashValue == key2.hashValue)
        #expect(key1 != key3)
        #expect(key1.routeAndHeadsign == "44 - Ballard")
    }

    @Test func `A trip bookmark still matches departures after its route is renamed`() throws {
        let oldName = TripBookmarkKey(stopID: "1_100", routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard")
        let renamed = try makeArrivalDeparture(routeShortName: "44X", routeID: "1_44", tripHeadsign: "Ballard")
        let recycledShortName = try makeArrivalDeparture(routeShortName: "44", routeID: "1_144", tripHeadsign: "Ballard")
        let otherDirection = try makeArrivalDeparture(routeShortName: "44X", routeID: "1_44", tripHeadsign: "UW Station")
        let request = BookmarkArrivalsRequest(stopID: "1_100", tripKey: oldName)
        let matches = request.matching([recycledShortName, renamed, otherDirection])

        #expect(matches == [renamed])
        #expect(TripBookmarkKey(arrivalDeparture: renamed).routeAndHeadsign == "44X - Ballard")
    }

    @Test func `Route variants keep distinct keys and exact matches take priority`() throws {
        let regular = try makeArrivalDeparture(routeShortName: "44", tripHeadsign: "Ballard")
        let express = try makeArrivalDeparture(routeShortName: "44X", tripHeadsign: "Ballard", scheduledArrival: 1_700_000_120)
        let departures = [express, regular]
        let regularKey = TripBookmarkKey(arrivalDeparture: regular)
        let expressKey = TripBookmarkKey(arrivalDeparture: express)
        #expect(regularKey != expressKey)
        #expect(Set(departures.uniqueTripKeys) == [regularKey, expressKey])
        #expect(BookmarkArrivalsRequest(stopID: regular.stopID, tripKey: regularKey).matching(departures) == [regular])
        #expect(BookmarkArrivalsRequest(stopID: express.stopID, tripKey: expressKey).matching(departures) == [express])

        let unknown = TripBookmarkKey(stopID: regular.stopID, routeShortName: "Old 44", routeID: regular.routeID, tripHeadsign: "Ballard")
        #expect(BookmarkArrivalsRequest(stopID: regular.stopID, tripKey: unknown).matching(departures).isEmpty)
    }

    @Test func `TripBookmarkKey initializes from ArrivalDeparture with populated headsign`() throws {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrDep = try #require(stopArrivals.arrivalsAndDepartures.first)
        let headsign = try #require(arrDep.tripHeadsign)
        #expect(headsign == "Downtown Seattle Broadway")

        let key = TripBookmarkKey(arrivalDeparture: arrDep)

        #expect(key.stopID == arrDep.stopID)
        #expect(key.routeShortName == "49")
        #expect(key.routeID == "1_100447")
        #expect(key.tripHeadsign == "Downtown Seattle Broadway")
        #expect(key.routeAndHeadsign == "49 - Downtown Seattle Broadway")
    }

    @Test func `TripBookmarkKey initializes from ArrivalDeparture with fallback for nil headsign`() throws {
        // Build ArrivalDeparture with no tripHeadsign key in payload
        let arrDep = try makeArrivalDeparture(
            stopID: "1_100",
            routeShortName: "44",
            routeID: "1_44",
            tripHeadsign: nil,
            scheduledArrival: 1_700_000_000
        )
        // Load references whose trip has a nil headsign so arrivalDeparture.tripHeadsign
        // evaluates to nil and TripBookmarkKey's ?? "" fallback path is executed.
        let references = try makeReferences(
            routeID: "1_44",
            routeShortName: "44",
            stopID: "1_100",
            tripID: "trip_1700000000",
            tripHeadsign: nil
        )
        arrDep.loadReferences(references, regionIdentifier: 1)

        #expect(arrDep.tripHeadsign == nil)

        let key = TripBookmarkKey(arrivalDeparture: arrDep)
        #expect(key.stopID == "1_100")
        #expect(key.routeShortName == "44")
        #expect(key.routeID == "1_44")
        #expect(key.tripHeadsign == "")
        #expect(key.routeAndHeadsign == "44 - ")
    }

    // MARK: - Sequence Grouping and Sorting

    @Test func `tripKeyGroupedElements separates arrivals by key and sorts each group chronologically`() throws {
        let baseTime: Int = 1_700_000_000

        // Route 44 to Ballard (two departures: later, earlier)
        let d44_late = try makeArrivalDeparture(routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard", scheduledArrival: baseTime + 600)
        let d44_early = try makeArrivalDeparture(routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard", scheduledArrival: baseTime + 120)

        // Route 44 to UW (different headsign -> different key)
        let d44_uw = try makeArrivalDeparture(routeShortName: "44", routeID: "1_44", tripHeadsign: "UW Station", scheduledArrival: baseTime + 300)

        // Route 10 to Capitol Hill (different route)
        let d10 = try makeArrivalDeparture(routeShortName: "10", routeID: "1_10", tripHeadsign: "Capitol Hill", scheduledArrival: baseTime + 240)

        let departures = [d44_late, d10, d44_early, d44_uw]
        let grouped = departures.tripKeyGroupedElements

        #expect(grouped.count == 3)

        let ballardKey = TripBookmarkKey(stopID: "1_100", routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard")
        let ballardGroup = try #require(grouped[ballardKey])
        #expect(ballardGroup.count == 2)
        #expect(ballardGroup[0].scheduledArrival == Date(timeIntervalSinceReferenceDate: TimeInterval(baseTime + 120)))
        #expect(ballardGroup[1].scheduledArrival == Date(timeIntervalSinceReferenceDate: TimeInterval(baseTime + 600)))

        let uwKey = TripBookmarkKey(stopID: "1_100", routeShortName: "44", routeID: "1_44", tripHeadsign: "UW Station")
        #expect(grouped[uwKey]?.count == 1)

        let d10Key = TripBookmarkKey(stopID: "1_100", routeShortName: "10", routeID: "1_10", tripHeadsign: "Capitol Hill")
        #expect(grouped[d10Key]?.count == 1)
    }

    @Test func `uniqueTripKeys deduplicates keys across all arrivals`() throws {
        let arr1 = try makeArrivalDeparture(routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard", scheduledArrival: 1_700_000_100)
        let arr2 = try makeArrivalDeparture(routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard", scheduledArrival: 1_700_000_200)
        let arr3 = try makeArrivalDeparture(routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard", scheduledArrival: 1_700_000_300)

        let list = [arr1, arr2, arr3]
        let keys = list.uniqueTripKeys

        #expect(keys.count == 1)
        #expect(keys.first?.routeShortName == "44")
    }

    @Test func `tripKeyGroupedElements on empty list produces empty dictionary`() {
        let empty: [ArrivalDeparture] = []
        #expect(empty.tripKeyGroupedElements.isEmpty)
        #expect(empty.uniqueTripKeys.isEmpty)
    }

    @Test func `TripBookmarkKey returns nil for bookmark with nil tripHeadsign`() throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let stopBookmark = Bookmark(name: "Stop Bookmark", regionIdentifier: 1, stop: stop)
        #expect(stopBookmark.tripHeadsign == nil)
        #expect(TripBookmarkKey(bookmark: stopBookmark) == nil)
    }

    @Test func `TripBookmarkKeys differing only in headsign are unequal and deduplicate in Set`() {
        let keyA1 = TripBookmarkKey(stopID: "1_100", routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard")
        let keyA2 = TripBookmarkKey(stopID: "1_100", routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard")
        let keyB = TripBookmarkKey(stopID: "1_100", routeShortName: "44", routeID: "1_44", tripHeadsign: "UW Station")

        #expect(keyA1 != keyB)

        let set: Set<TripBookmarkKey> = [keyA1, keyA2, keyB]
        #expect(set.count == 2)
        #expect(set.contains(keyA1))
        #expect(set.contains(keyB))
    }

    @Test func `TripBookmarkKey returns nil when WatchBookmark is missing routeShortName, routeID or tripHeadsign`() {
        let baseWatchBookmark = WatchBookmark(
            id: UUID(),
            name: "Route 44",
            regionIdentifier: 1,
            stopID: "1_100",
            stopName: "Transit Center",
            latitude: 47.6097,
            longitude: -122.3331,
            isFavorite: false,
            routeID: "1_44",
            routeShortName: "44",
            tripHeadsign: "Ballard"
        )
        #expect(TripBookmarkKey(watchBookmark: baseWatchBookmark) != nil)

        // Missing routeShortName
        let missingShortName = WatchBookmark(
            id: UUID(),
            name: "Route 44",
            regionIdentifier: 1,
            stopID: "1_100",
            stopName: "Transit Center",
            latitude: 47.6097,
            longitude: -122.3331,
            isFavorite: false,
            routeID: "1_44",
            routeShortName: nil,
            tripHeadsign: "Ballard"
        )
        #expect(TripBookmarkKey(watchBookmark: missingShortName) == nil)

        // Missing routeID
        let missingRouteID = WatchBookmark(
            id: UUID(),
            name: "Route 44",
            regionIdentifier: 1,
            stopID: "1_100",
            stopName: "Transit Center",
            latitude: 47.6097,
            longitude: -122.3331,
            isFavorite: false,
            routeID: nil,
            routeShortName: "44",
            tripHeadsign: "Ballard"
        )
        #expect(TripBookmarkKey(watchBookmark: missingRouteID) == nil)

        // Missing tripHeadsign
        let missingHeadsign = WatchBookmark(
            id: UUID(),
            name: "Route 44",
            regionIdentifier: 1,
            stopID: "1_100",
            stopName: "Transit Center",
            latitude: 47.6097,
            longitude: -122.3331,
            isFavorite: false,
            routeID: "1_44",
            routeShortName: "44",
            tripHeadsign: nil
        )
        #expect(TripBookmarkKey(watchBookmark: missingHeadsign) == nil)
    }
}
