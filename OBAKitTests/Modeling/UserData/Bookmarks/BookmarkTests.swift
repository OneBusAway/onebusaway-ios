//
//  BookmarkTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
import CoreLocation
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_try

@Suite(.serialized)
final class BookmarkTests: OBATestCase {

    var region: Region!
    var stops: [Stop]!

    override init() async throws {
        try await super.init()

        region = try! Fixtures.loadSomeRegions()[1]
        stops = try! Fixtures.loadSomeStops()
    }

    @Test func `Bookmark notes round trip and old bookmarks remain readable`() throws {
        let stop = Stop(id: "pine", name: "Pine Street")
        let bookmark = Bookmark(name: "Commute", regionIdentifier: 1, stop: stop)
        let encoder = PropertyListEncoder()
        let decoder = PropertyListDecoder()
        let original = try decoder.decode(Bookmark.self, from: encoder.encode(bookmark))
        #expect(original.note == nil)

        bookmark.note = "Use the north entrance."
        let updated = try decoder.decode(Bookmark.self, from: encoder.encode(bookmark))
        #expect(updated.note == "Use the north entrance.")
        #expect(bookmark == updated)
        #expect(original != updated)
        #expect(original.isEqualish(updated))
    }

    @Test func creation() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, stop: stop)
        #expect(bookmark.name == "BM 1")
        #expect(bookmark.regionIdentifier == region.regionIdentifier)
        #expect(bookmark.stopID == stop.id)
        #expect(bookmark.stop == stop)
    }

    @Test func `Codable roundtripping`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, stop: stop)
        let roundtripped = try! Fixtures.roundtripCodable(type: Bookmark.self, model: bookmark)
        #expect(roundtripped.name == "BM 1")
        #expect(roundtripped.regionIdentifier == region.regionIdentifier)
        #expect(roundtripped.stopID == stop.id)
        #expect(roundtripped.stop == stop)
    }

    /// `dateCreated` survives the store's encoder, since the home sheet's
    /// most-recent-first ordering reads it back off persisted bookmarks.
    @Test func `Codable roundtripping preserves dateCreated`() {
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmark = Bookmark(
            name: "BM 1",
            regionIdentifier: region.regionIdentifier,
            stop: stops[0],
            dateCreated: created
        )

        let roundtripped = try! Fixtures.roundtripCodable(type: Bookmark.self, model: bookmark)

        #expect(roundtripped.dateCreated.timeIntervalSince1970 == created.timeIntervalSince1970)
    }

    /// Bookmarks written before `dateCreated` existed have no such key. They must
    /// decode as `.distantPast` rather than throwing or defaulting to "now" —
    /// "now" would make every stored bookmark look freshly created on the first
    /// launch after upgrading and scramble most-recent-first ordering.
    @Test func `Decoding a bookmark saved without dateCreated yields distantPast`() throws {
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, stop: stops[0])

        // Encode, then strip the key to reproduce a pre-upgrade payload.
        let encoded = try PropertyListEncoder().encode(bookmark)
        var plist = try #require(
            try PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any]
        )
        try #require(plist.removeValue(forKey: "dateCreated") != nil, "Expected dateCreated in the encoded form")

        let legacy = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let decoded = try PropertyListDecoder().decode(Bookmark.self, from: legacy)

        #expect(decoded.dateCreated == .distantPast)
        #expect(decoded.id == bookmark.id)
        #expect(decoded.name == "BM 1")
    }

    /// Pinning is persisted state, so it has to survive the store's encoder.
    @Test func `Codable roundtripping preserves isPinned`() {
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, stop: stops[0])
        #expect(bookmark.isPinned == false, "New bookmarks start unpinned")

        bookmark.isPinned = true
        let roundtripped = try! Fixtures.roundtripCodable(type: Bookmark.self, model: bookmark)

        #expect(roundtripped.isPinned)
    }

    /// Bookmarks written before pinning existed have no `isPinned` key. Nothing
    /// was pinned then, so `false` is the truthful default — and decoding must
    /// not throw.
    @Test func `Decoding a bookmark saved without isPinned yields false`() throws {
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, stop: stops[0])
        bookmark.isPinned = true

        let encoded = try PropertyListEncoder().encode(bookmark)
        var plist = try #require(
            try PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any]
        )
        try #require(plist.removeValue(forKey: "isPinned") != nil, "Expected isPinned in the encoded form")

        let legacy = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let decoded = try PropertyListDecoder().decode(Bookmark.self, from: legacy)

        #expect(decoded.isPinned == false)
        #expect(decoded.id == bookmark.id)
    }

    @Test func `Updating stop property with right stop`() {
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, stop: stops[0])
        #expect(bookmark.stop.routes.count > 1)
        let stop = stops[0]
        stop.routes = []
        bookmark.stop = stop

        #expect(bookmark.stop.routes.count == 0)
    }

    @Test func `Updating stop property with wrong stop`() {
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, stop: stops[0])
        bookmark.stop = stops[1]

        #expect(bookmark.stop.id == stops[0].id)
    }

    @Test func `Stop bookmark is not a trip bookmark`() {
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, stop: stops[0])
        #expect(!bookmark.isTripBookmark)
    }

    @Test func `Trip bookmark is a trip bookmark`() throws {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrDep = try #require(stopArrivals.arrivalsAndDepartures.first)
        let bookmark = try #require(Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, arrivalDeparture: arrDep))
        #expect(bookmark.isTripBookmark)
        #expect(bookmark.hasDestination == false)
    }

    // MARK: - Destination (#1080)

    private func makeArrivalDeparture() throws -> ArrivalDeparture {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        return try #require(stopArrivals.arrivalsAndDepartures.first)
    }

    @Test func `Trip bookmark with a destination records it`() throws {
        let destination = stops[1]
        let bookmark = try #require(Bookmark(name: "Commute", regionIdentifier: region.regionIdentifier, arrivalDeparture: try makeArrivalDeparture(), destinationStop: destination))

        #expect(bookmark.hasDestination)
        #expect(bookmark.destinationStopID == destination.id)
        #expect(bookmark.destinationStopName == destination.name)
    }

    /// A destination only means something for a trip; a stop bookmark drops it.
    @Test func `Stop bookmark ignores a destination`() {
        let bookmark = Bookmark(name: "BM 1", regionIdentifier: region.regionIdentifier, arrivalDeparture: nil, stop: stops[0], destinationStop: stops[1])

        #expect(bookmark.hasDestination == false)
        #expect(bookmark.destinationStopID == nil)
        #expect(bookmark.destinationStopName == nil)
    }

    @Test func `Codable roundtripping preserves the destination`() throws {
        let bookmark = try #require(Bookmark(name: "Commute", regionIdentifier: region.regionIdentifier, arrivalDeparture: try makeArrivalDeparture(), destinationStop: stops[1]))

        let roundtripped = try Fixtures.roundtripCodable(type: Bookmark.self, model: bookmark)

        #expect(roundtripped.destinationStopID == stops[1].id)
        #expect(roundtripped.destinationStopName == stops[1].name)
        #expect(roundtripped.hasDestination)
        #expect(roundtripped == bookmark)
    }

    /// Trip bookmarks saved before destinations existed have neither key, and
    /// must keep decoding as ordinary trip bookmarks.
    @Test func `Decoding a trip bookmark saved without a destination yields none`() throws {
        let bookmark = try #require(Bookmark(name: "Commute", regionIdentifier: region.regionIdentifier, arrivalDeparture: try makeArrivalDeparture(), destinationStop: stops[1]))

        let encoded = try PropertyListEncoder().encode(bookmark)
        var plist = try #require(
            try PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String: Any]
        )
        try #require(plist.removeValue(forKey: "destinationStopID") != nil, "Expected destinationStopID in the encoded form")
        try #require(plist.removeValue(forKey: "destinationStopName") != nil, "Expected destinationStopName in the encoded form")

        let legacy = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let decoded = try PropertyListDecoder().decode(Bookmark.self, from: legacy)

        #expect(decoded.isTripBookmark)
        #expect(decoded.hasDestination == false)
        #expect(decoded.destinationStopID == nil)
    }

    /// The same route to two different destinations is two different
    /// commutes, so it must not trip the duplicate-bookmark alert.
    @Test func `Bookmarks differing only by destination are not duplicates`() throws {
        let arrDep = try makeArrivalDeparture()
        let toWork = try #require(Bookmark(name: "Commute", regionIdentifier: region.regionIdentifier, arrivalDeparture: arrDep, destinationStop: stops[1]))
        let toHome = try #require(Bookmark(name: "Commute", regionIdentifier: region.regionIdentifier, arrivalDeparture: arrDep, destinationStop: stops[2]))
        let noDestination = try #require(Bookmark(name: "Commute", regionIdentifier: region.regionIdentifier, arrivalDeparture: arrDep))
        let toWorkAgain = try #require(Bookmark(name: "Commute", regionIdentifier: region.regionIdentifier, arrivalDeparture: arrDep, destinationStop: stops[1]))

        #expect(toWork.isEqualish(toHome) == false)
        #expect(toWork.isEqualish(noDestination) == false)
        #expect(toWork.isEqualish(toWorkAgain))
    }
}
