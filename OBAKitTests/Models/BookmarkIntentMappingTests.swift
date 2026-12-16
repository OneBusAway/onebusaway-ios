//
//  BookmarkIntentMappingTests.swift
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

@Suite(.serialized)
final class BookmarkIntentMappingTests: OBATestCase {

    override init() async throws {
        try await super.init()
    }

    /// Whole-stop bookmarks have no single route to Track. Including them in
    /// the Shortcut entity query would offer a start path that cannot build
    /// `TripAttributes.StaticData`. Filter them out and this still fails.
    @Test func `Shortcut entities include trip bookmarks and skip whole-stop bookmarks`() throws {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDep = try #require(stopArrivals.arrivalsAndDepartures.first)
        let stop = try #require(arrivalDep.stop)

        let trip = try #require(Bookmark(
            name: "49 to Downtown",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrivalDep
        ))
        let wholeStop = Bookmark(
            name: "The stop",
            regionIdentifier: pugetSoundRegionIdentifier,
            stop: stop
        )

        let entities = BookmarkIntentMapping.entities(
            from: [wholeStop, trip],
            regionIdentifier: pugetSoundRegionIdentifier
        )
        #expect(entities.map(\.id) == [trip.id])
        #expect(entities.map(\.name) == ["49 to Downtown"])
        #expect(trip.isTripBookmark)
        #expect(!wholeStop.isTripBookmark)
    }

    /// Arrivals are only fetched for the current region. Offering an out-of-
    /// region trip bookmark queues a request `the drain loader` can never
    /// satisfy. Drop the region filter and this fails.
    @Test func `Shortcut entities skip trip bookmarks from other regions`() throws {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDep = try #require(stopArrivals.arrivalsAndDepartures.first)

        let local = try #require(Bookmark(
            name: "Local 49",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrivalDep
        ))
        let other = try #require(Bookmark(
            name: "Other region",
            regionIdentifier: pugetSoundRegionIdentifier + 1,
            arrivalDeparture: arrivalDep
        ))

        let entities = BookmarkIntentMapping.entities(
            from: [local, other],
            regionIdentifier: pugetSoundRegionIdentifier
        )
        #expect(entities.map(\.id) == [local.id])

        let none = BookmarkIntentMapping.entities(
            from: [local, other],
            regionIdentifier: nil
        )
        #expect(none.isEmpty)
    }

    /// The entity query is `nonisolated`. Duplicating the region key as a
    /// string drifted from `RegionsService`. Reading the service's own
    /// `nonisolated` constant is the contract.
    @Test func `Entity query reads the RegionsService current-region key`() {
        #expect(
            BookmarkIntentMapping.regionIdentifierUserDefaultsKey
                == RegionsService.currentRegionIdentifierUserDefaultsKey
        )
    }

    @Test func `Resolving entities by identifier filters by region, trip bookmark, and requested ids`() throws {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDep = try #require(stopArrivals.arrivalsAndDepartures.first)
        let stop = try #require(arrivalDep.stop)

        let trip1 = try #require(Bookmark(name: "49 to Downtown", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDep))
        let trip2 = try #require(Bookmark(name: "8 to Seattle Center", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDep))
        let tripOtherRegion = try #require(Bookmark(name: "Other Region", regionIdentifier: pugetSoundRegionIdentifier + 1, arrivalDeparture: arrivalDep))
        let wholeStop = Bookmark(name: "Stop only", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)

        let allBookmarks = [trip1, trip2, tripOtherRegion, wholeStop]

        // Exact match
        let resolved = BookmarkIntentMapping.entities(
            for: [trip1.id],
            from: allBookmarks,
            regionIdentifier: pugetSoundRegionIdentifier
        )
        #expect(resolved.map(\.id) == [trip1.id])
        #expect(resolved.map(\.name) == ["49 to Downtown"])

        // Multiple identifiers preserving order
        let multiple = BookmarkIntentMapping.entities(
            for: [trip2.id, trip1.id],
            from: allBookmarks,
            regionIdentifier: pugetSoundRegionIdentifier
        )
        #expect(multiple.map(\.id) == [trip2.id, trip1.id])

        // Deleted or non-existent UUID is omitted
        let withNonExistent = BookmarkIntentMapping.entities(
            for: [UUID(), trip1.id],
            from: allBookmarks,
            regionIdentifier: pugetSoundRegionIdentifier
        )
        #expect(withNonExistent.map(\.id) == [trip1.id])

        // Other region or whole-stop bookmarks requested are omitted
        let invalidTargets = BookmarkIntentMapping.entities(
            for: [tripOtherRegion.id, wholeStop.id],
            from: allBookmarks,
            regionIdentifier: pugetSoundRegionIdentifier
        )
        #expect(invalidTargets.isEmpty)

        // Nil region returns empty
        let nilRegion = BookmarkIntentMapping.entities(
            for: [trip1.id],
            from: allBookmarks,
            regionIdentifier: nil
        )
        #expect(nilRegion.isEmpty)
    }

    @Test func `Bookmark search matches name ignoring case and diacritics, capped at 20`() {
        let b1 = BookmarkEntity(id: UUID(), name: "Kraków Express")
        let b2 = BookmarkEntity(id: UUID(), name: "Downtown Line 49")
        let entities = [b1, b2]

        #expect(BookmarkIntentMapping.matching("krakow", in: entities).map(\.id) == [b1.id])
        #expect(BookmarkIntentMapping.matching("LINE 49", in: entities).map(\.id) == [b2.id])
        #expect(BookmarkIntentMapping.matching("nonexistent", in: entities).isEmpty)

        let many = (1...25).map {
            BookmarkEntity(id: UUID(), name: "Route \($0) to Downtown")
        }
        let capped = BookmarkIntentMapping.matching("Downtown", in: many)
        #expect(capped.count == 20)
        #expect(capped.map(\.id) == Array(many.prefix(20)).map(\.id))
    }
}
