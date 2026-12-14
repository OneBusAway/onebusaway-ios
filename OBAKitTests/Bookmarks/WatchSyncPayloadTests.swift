//
//  WatchSyncPayloadTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
struct WatchSyncPayloadTests {

    // MARK: - Encoding/Decoding Tests

    @Test func `Encode and decode round-trip preserves all fields`() throws {
        let original = try makeSamplePayload()

        let data = try original.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        #expect(decoded.sequenceNumber == original.sequenceNumber)
        #expect(decoded.epoch == original.epoch)
        #expect(decoded.region == original.region)
        #expect(decoded.bookmarks.count == original.bookmarks.count)
        #expect(decoded.stops.count == original.stops.count)
        #expect(decoded.routes.count == original.routes.count)
        #expect(decoded.agencies.count == original.agencies.count)
    }

    @Test func `Encode with nil epoch omits epoch field`() throws {
        let payload = try WatchSyncPayload(
            sequenceNumber: 42,
            epoch: nil,
            region: "test-region",
            bookmarks: [],
            stops: [],
            routes: [],
            agencies: []
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        #expect(decoded.epoch == nil)
    }

    @Test func `Encode with empty arrays produces valid payload`() throws {
        let payload = try WatchSyncPayload(
            sequenceNumber: 1,
            epoch: UUID(),
            region: "test",
            bookmarks: [],
            stops: [],
            routes: [],
            agencies: []
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        #expect(decoded.sequenceNumber == 1)
        #expect(decoded.region == "test")
        #expect(decoded.bookmarks.isEmpty)
        #expect(decoded.stops.isEmpty)
        #expect(decoded.routes.isEmpty)
        #expect(decoded.agencies.isEmpty)
    }

    @Test func `Multiple groups encode and decode correctly`() throws {
        let group1 = WatchSyncPayload.BookmarkGroup(
            id: UUID(),
            name: "Work",
            bookmarkIDs: [UUID(), UUID()],
            sortOrder: 1
        )
        let group2 = WatchSyncPayload.BookmarkGroup(
            id: UUID(),
            name: "Home",
            bookmarkIDs: [UUID()],
            sortOrder: 2
        )

        let payload = try WatchSyncPayload(
            sequenceNumber: 100,
            epoch: UUID(),
            region: "multi-group",
            bookmarks: [],
            stops: [],
            routes: [],
            agencies: [],
            bookmarkGroups: [group1, group2]
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        #expect(decoded.bookmarkGroups.count == 2)
        #expect(decoded.bookmarkGroups[0].name == "Work")
        #expect(decoded.bookmarkGroups[0].bookmarkIDs.count == 2)
        #expect(decoded.bookmarkGroups[1].name == "Home")
        #expect(decoded.bookmarkGroups[1].bookmarkIDs.count == 1)
    }

    @Test func `Legacy payload without bookmarkGroups decodes correctly`() throws {
        // Create a payload without bookmarkGroups (legacy format)
        let legacyData = try makeLegacyPayloadData()

        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: legacyData)

        #expect(decoded.bookmarkGroups == nil)
        #expect(decoded.sequenceNumber == 999)
    }

    @Test func `Decode throws on corrupted data`() {
        let corruptedData = Data([0x00, 0x01, 0x02, 0x03])

        await #expect(throws: (any Error).self) {
            _ = try WatchSyncPayload.decode(fromBinaryPlist: corruptedData)
        }
    }

    @Test func `Decode throws on empty data`() {
        await #expect(throws: (any Error).self) {
            _ = try WatchSyncPayload.decode(fromBinaryPlist: Data())
        }
    }

    // MARK: - Bookmark Tests

    @Test func `Bookmark encodes all fields correctly`() throws {
        let bookmark = WatchSyncPayload.Bookmark(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            stopID: "1_12345",
            name: "Test Stop",
            regionIdentifier: 1,
            routeShortName: "10",
            tripHeadsign: "Downtown",
            routeID: "1_100002",
            sortOrder: 5
        )

        let payload = try WatchSyncPayload(
            sequenceNumber: 1,
            epoch: UUID(),
            region: "test",
            bookmarks: [bookmark],
            stops: [],
            routes: [],
            agencies: []
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        let decodedBookmark = try #require(decoded.bookmarks.first)
        #expect(decodedBookmark.id == bookmark.id)
        #expect(decodedBookmark.stopID == "1_12345")
        #expect(decodedBookmark.name == "Test Stop")
        #expect(decodedBookmark.regionIdentifier == 1)
        #expect(decodedBookmark.routeShortName == "10")
        #expect(decodedBookmark.tripHeadsign == "Downtown")
        #expect(decodedBookmark.routeID == "1_100002")
        #expect(decodedBookmark.sortOrder == 5)
    }

    @Test func `Bookmark with nil optional fields decodes correctly`() throws {
        let bookmark = WatchSyncPayload.Bookmark(
            id: UUID(),
            stopID: "1_99999",
            name: "Stop Only",
            regionIdentifier: 2,
            routeShortName: nil,
            tripHeadsign: nil,
            routeID: nil,
            sortOrder: 0
        )

        let payload = try WatchSyncPayload(
            sequenceNumber: 1,
            epoch: UUID(),
            region: "test",
            bookmarks: [bookmark],
            stops: [],
            routes: [],
            agencies: []
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        let decodedBookmark = try #require(decoded.bookmarks.first)
        #expect(decodedBookmark.routeShortName == nil)
        #expect(decodedBookmark.tripHeadsign == nil)
        #expect(decodedBookmark.routeID == nil)
    }

    // MARK: - Stop Tests

    @Test func `Stop encodes all fields correctly`() throws {
        let stop = WatchSyncPayload.Stop(
            id: "1_12345",
            name: "Test Stop",
            latitude: 47.6062,
            longitude: -122.3321,
            routeIDs: ["1_100002", "1_100003"],
            regionIdentifier: 1
        )

        let payload = try WatchSyncPayload(
            sequenceNumber: 1,
            epoch: UUID(),
            region: "test",
            bookmarks: [],
            stops: [stop],
            routes: [],
            agencies: []
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        let decodedStop = try #require(decoded.stops.first)
        #expect(decodedStop.id == "1_12345")
        #expect(decodedStop.name == "Test Stop")
        #expect(decodedStop.latitude == 47.6062)
        #expect(decodedStop.longitude == -122.3321)
        #expect(decodedStop.routeIDs == ["1_100002", "1_100003"])
        #expect(decodedStop.regionIdentifier == 1)
    }

    @Test func `Stop with empty routeIDs decodes correctly`() throws {
        let stop = WatchSyncPayload.Stop(
            id: "1_99999",
            name: "No Routes Stop",
            latitude: 47.0,
            longitude: -122.0,
            routeIDs: [],
            regionIdentifier: 2
        )

        let payload = try WatchSyncPayload(
            sequenceNumber: 1,
            epoch: UUID(),
            region: "test",
            bookmarks: [],
            stops: [stop],
            routes: [],
            agencies: []
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        let decodedStop = try #require(decoded.stops.first)
        #expect(decodedStop.routeIDs.isEmpty)
    }

    // MARK: - Route Tests

    @Test func `Route encodes all fields correctly`() throws {
        let route = WatchSyncPayload.Route(
            id: "1_100002",
            shortName: "10",
            longName: "Capitol Hill - Downtown",
            color: "#FF0000",
            textColor: "#FFFFFF",
            regionIdentifier: 1
        )

        let payload = try WatchSyncPayload(
            sequenceNumber: 1,
            epoch: UUID(),
            region: "test",
            bookmarks: [],
            stops: [],
            routes: [route],
            agencies: []
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        let decodedRoute = try #require(decoded.routes.first)
        #expect(decodedRoute.id == "1_100002")
        #expect(decodedRoute.shortName == "10")
        #expect(decodedRoute.longName == "Capitol Hill - Downtown")
        #expect(decodedRoute.color == "#FF0000")
        #expect(decodedRoute.textColor == "#FFFFFF")
        #expect(decodedRoute.regionIdentifier == 1)
    }

    // MARK: - Agency Tests

    @Test func `Agency encodes all fields correctly`() throws {
        let agency = WatchSyncPayload.Agency(
            id: "1",
            name: "King County Metro",
            url: "https://metro.kingcounty.gov",
            timezone: "America/Los_Angeles",
            lang: "en",
            phone: "206-555-0100",
            email: "info@metro.kingcounty.gov",
            regionIdentifier: 1
        )

        let payload = try WatchSyncPayload(
            sequenceNumber: 1,
            epoch: UUID(),
            region: "test",
            bookmarks: [],
            stops: [],
            routes: [],
            agencies: [agency]
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        let decodedAgency = try #require(decoded.agencies.first)
        #expect(decodedAgency.id == "1")
        #expect(decodedAgency.name == "King County Metro")
        #expect(decodedAgency.url == "https://metro.kingcounty.gov")
        #expect(decodedAgency.timezone == "America/Los_Angeles")
        #expect(decodedAgency.lang == "en")
        #expect(decodedAgency.phone == "206-555-0100")
        #expect(decodedAgency.email == "info@metro.kingcounty.gov")
        #expect(decodedAgency.regionIdentifier == 1)
    }

    // MARK: - Sequence Number Tests

    @Test func `Sequence number increments correctly`() throws {
        let epoch = UUID()
        let region = "test"

        var previousSequence: Int64 = 0

        for i in 1...10 {
            let payload = try WatchSyncPayload(
                sequenceNumber: Int64(i),
                epoch: epoch,
                region: region,
                bookmarks: [],
                stops: [],
                routes: [],
                agencies: []
            )

            let data = try payload.encodeToBinaryPlist()
            let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

            #expect(decoded.sequenceNumber == Int64(i))
            #expect(decoded.sequenceNumber > previousSequence)
            previousSequence = decoded.sequenceNumber
        }
    }

    // MARK: - Region Tests

    @Test func `Region identifier preserved correctly`() throws {
        let regions = ["puget-sound", "alexandria", "charlevoix", "test-region-123"]

        for region in regions {
            let payload = try WatchSyncPayload(
                sequenceNumber: 1,
                epoch: UUID(),
                region: region,
                bookmarks: [],
                stops: [],
                routes: [],
                agencies: []
            )

            let data = try payload.encodeToBinaryPlist()
            let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

            #expect(decoded.region == region)
        }
    }

    // MARK: - Large Payload Tests

    @Test func `Large payload with many bookmarks encodes and decodes`() throws {
        var bookmarks: [WatchSyncPayload.Bookmark] = []
        var stops: [WatchSyncPayload.Stop] = []

        for i in 1...100 {
            let bookmark = WatchSyncPayload.Bookmark(
                id: UUID(),
                stopID: "1_\(10000 + i)",
                name: "Stop \(i)",
                regionIdentifier: 1,
                routeShortName: "\(i)",
                tripHeadsign: "Destination \(i)",
                routeID: "1_\(100000 + i)",
                sortOrder: i
            )
            bookmarks.append(bookmark)

            let stop = WatchSyncPayload.Stop(
                id: "1_\(10000 + i)",
                name: "Stop \(i)",
                latitude: 47.0 + Double(i) * 0.001,
                longitude: -122.0 - Double(i) * 0.001,
                routeIDs: ["1_\(100000 + i)"],
                regionIdentifier: 1
            )
            stops.append(stop)
        }

        let payload = try WatchSyncPayload(
            sequenceNumber: 9999,
            epoch: UUID(),
            region: "large-test",
            bookmarks: bookmarks,
            stops: stops,
            routes: [],
            agencies: []
        )

        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        #expect(decoded.bookmarks.count == 100)
        #expect(decoded.stops.count == 100)
        #expect(decoded.sequenceNumber == 9999)
    }

    // MARK: - Helpers

    private func makeSamplePayload() throws -> WatchSyncPayload {
        let epoch = UUID(uuidString: "E87AFBD5-6B61-4916-947F-458476ACBF98")!
        let bookmark = WatchSyncPayload.Bookmark(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            stopID: "1_12345",
            name: "Test Stop",
            regionIdentifier: 1,
            routeShortName: "10",
            tripHeadsign: "Downtown",
            routeID: "1_100002",
            sortOrder: 5
        )
        let stop = WatchSyncPayload.Stop(
            id: "1_12345",
            name: "Test Stop",
            latitude: 47.6062,
            longitude: -122.3321,
            routeIDs: ["1_100002"],
            regionIdentifier: 1
        )
        let route = WatchSyncPayload.Route(
            id: "1_100002",
            shortName: "10",
            longName: "Capitol Hill - Downtown",
            color: "#FF0000",
            textColor: "#FFFFFF",
            regionIdentifier: 1
        )
        let agency = WatchSyncPayload.Agency(
            id: "1",
            name: "King County Metro",
            url: "https://metro.kingcounty.gov",
            timezone: "America/Los_Angeles",
            lang: "en",
            phone: "206-555-0100",
            email: "info@metro.kingcounty.gov",
            regionIdentifier: 1
        )

        return try WatchSyncPayload(
            sequenceNumber: 42,
            epoch: epoch,
            region: "puget-sound",
            bookmarks: [bookmark],
            stops: [stop],
            routes: [route],
            agencies: [agency]
        )
    }

    private func makeLegacyPayloadData() throws -> Data {
        // Create a payload without bookmarkGroups (legacy format)
        let plist: [String: Any] = [
            "sequenceNumber": 999,
            "epoch": UUID().uuidString,
            "region": "legacy-test",
            "bookmarks": [],
            "stops": [],
            "routes": [],
            "agencies": []
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }
}