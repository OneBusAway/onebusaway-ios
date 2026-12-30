//
//  StopCacheRepositoryTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import CoreLocation
import GRDB
@testable import OBAKitCore

// swiftlint:disable force_try

@MainActor
@Suite(.serialized)
final class StopCacheRepositoryTests {

    let database: StopCacheDatabase
    let repository: StopCacheRepository

    init() {
        database = try! StopCacheDatabase(inMemory: true)
        repository = StopCacheRepository(database: database)
    }

    // `tearDown` nilled both properties out. That was housekeeping XCTest
    // needed because it keeps test-case instances alive for the whole run;
    // Swift Testing releases the suite instance after each test, so letting
    // ARC do it is equivalent — and a `deinit` that only assigns nil to
    // properties of the object being destroyed is a no-op anyway.

    // MARK: - Helpers

    /// Creates a test Stop by decoding from a dictionary, matching the real Stop.init(from:) path.
    private func makeStop(
        id: String,
        code: String = "0000",
        name: String = "Test Stop",
        lat: Double = 47.6062,
        lon: Double = -122.3321,
        direction: String? = "N",
        locationType: Int = 0,
        routeIDs: [String] = ["1_100"],
        wheelchairBoarding: String = "unknown"
    ) -> Stop {
        var dict: [String: Any] = [
            "id": id,
            "code": code,
            "name": name,
            "lat": lat,
            "lon": lon,
            "locationType": locationType,
            "routeIds": routeIDs,
            "wheelchairBoarding": wheelchairBoarding
        ]
        if let direction {
            dict["direction"] = direction
        }

        let data = try! JSONSerialization.data(withJSONObject: dict)
        return try! JSONDecoder().decode(Stop.self, from: data)
    }

    private func saveSuccessfulSync(at date: Date) throws {
        try repository.saveSyncState(RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: date,
            lastSuccessAt: date,
            etag: nil,
            appVersion: "test"
        ))
    }

    // MARK: - Save and Retrieve

    @Test func `Save and retrieve stops round trips correctly`() {
        let stop = makeStop(id: "1_75403", code: "75403", name: "E Pine St & 15th Ave", lat: 47.6153, lon: -122.3148, direction: "W", routeIDs: ["1_10", "1_49"])

        repository.saveStops([stop], regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)

        #expect(results.count == 1)

        let cached = results[0]
        #expect(cached.id == "1_75403")
        #expect(cached.code == "75403")
        #expect(cached.name == "E Pine St & 15th Ave")
        expectClose(cached.location.coordinate.latitude, 47.6153, within: 0.0001)
        expectClose(cached.location.coordinate.longitude, -122.3148, within: 0.0001)
        #expect(cached.direction == .w)
        #expect(cached.locationType == .stop)
        #expect(cached.routeIDs == ["1_10", "1_49"])
        #expect(cached.wheelchairBoarding == .unknown)
        #expect(cached.regionIdentifier == 1)
    }

    @Test func `Save stops upserts on composite key`() {
        let original = makeStop(id: "1_100", name: "Original Name", lat: 47.6, lon: -122.3)
        repository.saveStops([original], regionId: 1)

        let updated = makeStop(id: "1_100", name: "Updated Name", lat: 47.6, lon: -122.3)
        repository.saveStops([updated], regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)
        #expect(results[0].name == "Updated Name")
    }

    @Test func `Empty cache is expired`() {
        #expect(repository.cacheFreshness(regionId: 1, now: Date(timeIntervalSince1970: 2_000_000_000)) == .expired)
    }

    @Test func `Cache is fresh before seven days`() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let syncedAt = now.addingTimeInterval(-7 * 86_400 + 1)
        try repository.writeSyncedStops([makeStop(id: "fresh")], regionId: 1, syncedAt: syncedAt)
        try saveSuccessfulSync(at: syncedAt)

        #expect(repository.cacheFreshness(regionId: 1, now: now) == .fresh)
    }

    @Test func `Cache is stale at seven days and remains stale at thirty days`() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let sevenDaysAgo = now.addingTimeInterval(-7 * 86_400)
        try repository.writeSyncedStops([makeStop(id: "stale")], regionId: 1, syncedAt: sevenDaysAgo)
        try saveSuccessfulSync(at: sevenDaysAgo)
        #expect(repository.cacheFreshness(regionId: 1, now: now) == .stale)

        repository.clearCache(regionId: 1)
        let thirtyDaysAgo = now.addingTimeInterval(-30 * 86_400)
        try repository.writeSyncedStops([makeStop(id: "stale-at-expiry")], regionId: 1, syncedAt: thirtyDaysAgo)
        try saveSuccessfulSync(at: thirtyDaysAgo)
        #expect(repository.cacheFreshness(regionId: 1, now: now) == .stale)
    }

    @Test func `Cache is expired after thirty days`() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let syncedAt = now.addingTimeInterval(-30 * 86_400 - 1)
        try repository.writeSyncedStops([makeStop(id: "expired")], regionId: 1, syncedAt: syncedAt)
        try saveSuccessfulSync(at: syncedAt)

        #expect(repository.cacheFreshness(regionId: 1, now: now) == .expired)
    }

    @Test func `A later map write does not refresh an old region sync`() throws {
        let now = Date()
        let syncedAt = now.addingTimeInterval(-10 * 86_400)
        try repository.writeSyncedStops([makeStop(id: "synced")], regionId: 1, syncedAt: syncedAt)
        try saveSuccessfulSync(at: syncedAt)

        // MapRegionManager uses this path while panning. Its fresh row must not
        // make the region-wide sync look fresh.
        repository.saveStops([makeStop(id: "map-row")], regionId: 1)

        #expect(repository.cacheFreshness(regionId: 1, now: now) == .stale)
    }

    @Test func `Same stop id different regions stored separately`() {
        let stop = makeStop(id: "1_100", name: "Seattle Stop", lat: 47.6, lon: -122.3)
        repository.saveStops([stop], regionId: 1)

        let sameIdDifferentRegion = makeStop(id: "1_100", name: "Tampa Stop", lat: 27.9, lon: -82.5)
        repository.saveStops([sameIdDifferentRegion], regionId: 2)

        let seattleResults = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(seattleResults.count == 1)
        #expect(seattleResults[0].name == "Seattle Stop")

        let tampaResults = repository.stopsInRegion(minLat: 27.0, maxLat: 28.0, minLon: -83.0, maxLon: -82.0, regionId: 2)
        #expect(tampaResults.count == 1)
        #expect(tampaResults[0].name == "Tampa Stop")
    }

    // MARK: - Bounding Box Query

    @Test func `Stops in region only returns stops within bounds`() {
        let inside = makeStop(id: "inside", lat: 47.61, lon: -122.33)
        let outside = makeStop(id: "outside", lat: 48.50, lon: -121.00)

        repository.saveStops([inside, outside], regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.5, maxLat: 47.7, minLon: -122.5, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)
        #expect(results[0].id == "inside")
    }

    @Test func `Stops in region returns empty for no matches`() {
        let stop = makeStop(id: "1_100", lat: 47.6, lon: -122.3)
        repository.saveStops([stop], regionId: 1)

        let results = repository.stopsInRegion(minLat: 0.0, maxLat: 1.0, minLon: 0.0, maxLon: 1.0, regionId: 1)
        #expect(results.count == 0)
    }

    @Test func `Stops in region filters by region id`() {
        let stop = makeStop(id: "1_100", lat: 47.6, lon: -122.3)
        repository.saveStops([stop], regionId: 1)

        // Same bounding box, different region — should return nothing
        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 999)
        #expect(results.count == 0)
    }

    @Test func `Stops in region includes stops on boundary`() {
        let edgeStop = makeStop(id: "edge", lat: 47.5, lon: -122.5)
        repository.saveStops([edgeStop], regionId: 1)

        // Query with bounds exactly matching the stop's coordinates
        let results = repository.stopsInRegion(minLat: 47.5, maxLat: 47.5, minLon: -122.5, maxLon: -122.5, regionId: 1)
        #expect(results.count == 1)
        #expect(results[0].id == "edge")
    }

    // MARK: - Purge Stale Data

    @Test func `Delete stops older than removes stale entries`() {
        let stop = makeStop(id: "old_stop", lat: 47.6, lon: -122.3)
        repository.saveStops([stop], regionId: 1)

        // Delete stops older than 1 second in the future — should remove everything
        let futureDate = Date().addingTimeInterval(1)
        repository.deleteStopsOlderThan(futureDate, regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 0)
    }

    @Test func `Delete stops older than preserves fresh entries`() {
        let stop = makeStop(id: "fresh_stop", lat: 47.6, lon: -122.3)
        repository.saveStops([stop], regionId: 1)

        // Delete stops older than a date in the distant past — should keep everything
        let pastDate = Date(timeIntervalSince1970: 0)
        repository.deleteStopsOlderThan(pastDate, regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)
        #expect(results[0].id == "fresh_stop")
    }

    @Test func `Delete stops older than scoped to region`() {
        let stop1 = makeStop(id: "1_100", lat: 47.6, lon: -122.3)
        let stop2 = makeStop(id: "2_100", lat: 27.9, lon: -82.5)

        repository.saveStops([stop1], regionId: 1)
        repository.saveStops([stop2], regionId: 2)

        let futureDate = Date().addingTimeInterval(1)
        repository.deleteStopsOlderThan(futureDate, regionId: 1)

        // Region 1 should be empty
        let region1Results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(region1Results.count == 0)

        // Region 2 should be untouched
        let region2Results = repository.stopsInRegion(minLat: 27.0, maxLat: 28.0, minLon: -83.0, maxLon: -82.0, regionId: 2)
        #expect(region2Results.count == 1)
    }

    // MARK: - Clear Cache

    @Test func `Clear cache removes all stops for region and preserves other regions`() {
        let region1Stops = (1...5).map { makeStop(id: "stop_\($0)", lat: 47.6 + Double($0) * 0.001, lon: -122.3) }
        repository.saveStops(region1Stops, regionId: 1)

        let region2Stop = makeStop(id: "region2_stop", lat: 27.9, lon: -82.5)
        repository.saveStops([region2Stop], regionId: 2)

        repository.clearCache(regionId: 1)

        let region1Results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(region1Results.count == 0)

        // Region 2 should be untouched
        let region2Results = repository.stopsInRegion(minLat: 27.0, maxLat: 28.0, minLon: -83.0, maxLon: -82.0, regionId: 2)
        #expect(region2Results.count == 1)
        #expect(region2Results[0].id == "region2_stop")
    }

    // MARK: - Direction Handling

    @Test func `Stop with nil direction round trips as unknown`() {
        let stop = makeStop(id: "no_dir", direction: nil)
        repository.saveStops([stop], regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)
        #expect(results[0].direction == .unknown)
    }

    @Test func `All directions round trip correctly`() {
        let directions = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let expectedDirections: [Direction] = [.n, .ne, .e, .se, .s, .sw, .w, .nw]

        for (index, dir) in directions.enumerated() {
            let stop = makeStop(id: "dir_\(dir)", direction: dir)
            repository.saveStops([stop], regionId: 1)

            let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
            let match = results.first { $0.id == "dir_\(dir)" }
            #expect(match != nil, "Stop with direction \(dir) should exist in cache")
            #expect(match?.direction == expectedDirections[index], "Direction \(dir) should round-trip to \(expectedDirections[index])")
        }
    }

    // MARK: - Routes Safety

    @Test func `Cached stop routes is not nil after round trip`() {
        let stop = makeStop(id: "1_100")
        repository.saveStops([stop], regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)

        // Stop.routes is [Route]! — if this is nil, the next line would crash.
        #expect(results[0].routes != nil)
        // Accessing prioritizedRouteTypeForDisplay exercises routes.map internally.
        #expect(results[0].prioritizedRouteTypeForDisplay == .unknown)
    }

    @Test func `Cached stop empty route IDs round trips correctly`() {
        let stop = makeStop(id: "no_routes", routeIDs: [])
        repository.saveStops([stop], regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)
        #expect(results[0].routes != nil)
        #expect(results[0].routeIDs == [])
    }

    // MARK: - Corrupted Data

    @Test func `Stops in region gracefully handles corrupted stop data`() throws {
        // Insert a record with invalid blob data directly via GRDB
        try database.dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO cachedStop (id, regionId, latitude, longitude, lastUpdated, stopData)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                arguments: ["corrupt_1", 1, 47.6, -122.3, Date().timeIntervalSince1970, Data("NOT_VALID_JSON".utf8)]
            )
        }

        // Also insert a valid stop
        let validStop = makeStop(id: "valid_1", lat: 47.6, lon: -122.3)
        repository.saveStops([validStop], regionId: 1)

        // The corrupted record should be silently filtered out by compactMap in stopsInRegion
        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)
        #expect(results[0].id == "valid_1")
    }

    // MARK: - Paged Reads

    /// Every page of a region's stops, stopping after 10 so a cursor that
    /// fails to advance fails the test instead of hanging it.
    private func allPages(regionId: Int, limit: Int) -> [StopCacheRepository.Page] {
        var pages = [StopCacheRepository.Page]()
        var cursor: StopID?
        repeat {
            let page = repository.stops(regionId: regionId, after: cursor, limit: limit)
            pages.append(page)
            cursor = page.cursor
        } while cursor != nil && pages.count < 10
        return pages
    }

    @Test func `Paged stops return only that region, in id order`() {
        let ids = ["1_e", "1_b", "1_d", "1_a", "1_c"]
        repository.saveStops(ids.map { makeStop(id: $0) }, regionId: 1)
        repository.saveStops([makeStop(id: "1_0")], regionId: 2)

        let pages = allPages(regionId: 1, limit: 2)
        #expect(pages.map { $0.stops.map(\.id) } == [["1_a", "1_b"], ["1_c", "1_d"], ["1_e"]])
        #expect(pages.last?.cursor == nil)
    }

    /// A full last page can't tell whether more rows follow, so it costs one
    /// extra, empty read. An empty region needs exactly one.
    @Test func `Paging ends on an empty region and after an exact multiple of the limit`() {
        let empty = allPages(regionId: 1, limit: 2)
        #expect(empty.map { $0.stops.map(\.id) } == [[]])
        #expect(empty.map(\.cursor) == [nil])

        repository.saveStops(["1_a", "1_b", "1_c", "1_d"].map { makeStop(id: $0) }, regionId: 1)
        let exact = allPages(regionId: 1, limit: 2)
        #expect(exact.map { $0.stops.map(\.id) } == [["1_a", "1_b"], ["1_c", "1_d"], []])
        #expect(exact.map(\.cursor) == ["1_b", "1_d", nil])
    }

    /// The cursor comes from the rows read, not the stops decoded. Taken from
    /// the decoded stops, a page with none would end paging early and `1_c`
    /// would never be read.
    @Test func `A page of corrupted rows doesn't end paging`() throws {
        try database.dbQueue.write { db in
            for id in ["1_a", "1_b"] {
                try db.execute(
                    sql: """
                        INSERT INTO cachedStop (id, regionId, latitude, longitude, lastUpdated, stopData)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [id, 1, 47.6, -122.3, Date().timeIntervalSince1970, Data("NOT_VALID_JSON".utf8)]
                )
            }
        }
        repository.saveStops([makeStop(id: "1_c")], regionId: 1)

        let pages = allPages(regionId: 1, limit: 2)
        #expect(pages.map { $0.stops.map(\.id) } == [[], ["1_c"]])
        #expect(pages.map(\.cursor) == ["1_b", nil])
    }

    // MARK: - Nil Direction / WheelchairBoarding

    @Test func `Stop with nil direction and wheelchair boarding round trips correctly`() {
        // direction=nil and wheelchairBoarding=nil should round-trip cleanly
        // through Stop's own Codable (no manual dictionary involved).
        let dict: [String: Any] = [
            "id": "nil_fields",
            "code": "0000",
            "name": "Nil Fields Stop",
            "lat": 47.6,
            "lon": -122.3,
            "locationType": 0,
            "routeIds": ["1_100"]
        ]
        // Explicitly omit direction and wheelchairBoarding
        let data = try! JSONSerialization.data(withJSONObject: dict)
        let stop = try! JSONDecoder().decode(Stop.self, from: data)

        repository.saveStops([stop], regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)
        #expect(results[0].id == "nil_fields")
        #expect(results[0].direction == .unknown)
    }

    // MARK: - Limited Reads (#1555)

    /// At 60°N a degree of longitude is half a degree of latitude, so the stop
    /// 0.015° east is nearer than the one 0.01° north. Without that scaling the
    /// two would swap.
    @Test func `A limited read returns the nearest stops first`() {
        repository.saveStops([
            makeStop(id: "north", lat: 60.010, lon: 10.000),
            makeStop(id: "east", lat: 60.000, lon: 10.015),
            makeStop(id: "near", lat: 60.002, lon: 10.000),
            makeStop(id: "far", lat: 60.040, lon: 10.000)
        ], regionId: 1)
        repository.saveStops([makeStop(id: "other_region", lat: 60.000, lon: 10.000)], regionId: 2)

        let results = repository.stopsInRegion(minLat: 59.95, maxLat: 60.05, minLon: 9.95, maxLon: 10.05, regionId: 1, limit: 3)
        #expect(results.map(\.id) == ["near", "east", "north"])
    }

    // MARK: - Routes Stored Once (#1555)

    private func makeRoute(id: String, shortName: String) -> Route {
        let dict: [String: Any] = ["agencyId": "1", "id": id, "shortName": shortName, "type": 3]
        let data = try! JSONSerialization.data(withJSONObject: dict)
        return try! JSONDecoder().decode(Route.self, from: data)
    }

    private func makeStop(id: String, code: String? = nil, name: String? = nil, routes: [Route]) -> Stop {
        let stop = makeStop(id: id, code: code ?? id, name: name ?? "Stop \(id)", routeIDs: routes.map(\.id))
        stop.routes = routes
        return stop
    }

    private func count(_ table: String) throws -> Int {
        try database.dbQueue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") } ?? -1
    }

    /// A route serving many stops used to be stored once per stop, with its
    /// agency, which made a synced region several times larger.
    @Test func `A cached stop stores its routes once, outside its blob`() throws {
        let r10 = makeRoute(id: "1_10", shortName: "10")
        let r49 = makeRoute(id: "1_49", shortName: "49")
        repository.saveStops([makeStop(id: "1_a", routes: [r49]), makeStop(id: "1_b", routes: [r49, r10])], regionId: 1)

        #expect(try count("cachedRoute") == 2)
        let blobs = try database.dbQueue.read { try Data.fetchAll($0, sql: "SELECT stopData FROM cachedStop") }
        for blob in blobs {
            let json = try #require(try JSONSerialization.jsonObject(with: blob) as? [String: Any])
            #expect(json["routes"] == nil)
        }
        let names = try database.dbQueue.read { try String.fetchAll($0, sql: "SELECT name FROM cachedStop ORDER BY id") }
        let codes = try database.dbQueue.read { try String.fetchAll($0, sql: "SELECT code FROM cachedStop ORDER BY id") }
        #expect(names == ["Stop 1_a", "Stop 1_b"])
        #expect(codes == ["1_a", "1_b"])

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1).sorted { $0.id < $1.id }
        #expect(results.map { $0.routes.map(\.id) } == [["1_49"], ["1_10", "1_49"]])
        #expect(results.last?.routes.map(\.shortName) == ["10", "49"])
    }

    /// Recent stops and bookmarks encode stops too, and must keep their routes.
    @Test func `Stops encoded outside the cache keep their routes`() throws {
        let stop = makeStop(id: "1_a", routes: [makeRoute(id: "1_49", shortName: "49")])
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(stop)) as? [String: Any])
        #expect((json["routes"] as? [[String: Any]])?.count == 1)
    }

    /// v3 adds columns rather than rebuilding the table, so the stops a rider's
    /// map already cached survive the upgrade, and still read with the routes
    /// their pre-v3 blobs embed.
    @Test func `Upgrading a v2 cache keeps its stops and their embedded routes`() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("stop_cache_v2_\(UUID().uuidString).sqlite").path
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: path + suffix)
            }
        }
        let stop = makeStop(id: "1_old", routes: [makeRoute(id: "1_49", shortName: "49")])
        do {
            let v2 = try StopCacheDatabase(databasePath: path, migratingUpTo: "v2_stopDataBlob")
            try v2.dbQueue.write { db in
                try db.execute(
                    sql: "INSERT INTO cachedStop (id, regionId, latitude, longitude, lastUpdated, stopData) VALUES (?, ?, ?, ?, ?, ?)",
                    arguments: ["1_old", 1, 47.6062, -122.3321, Date().timeIntervalSince1970, try JSONEncoder().encode(stop)]
                )
            }
        }

        let upgraded = try StopCacheDatabase(databasePath: path)
        let repository = StopCacheRepository(database: upgraded)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.map(\.id) == ["1_old"])
        #expect(results.map { $0.routes.map(\.id) } == [["1_49"]])
        let unnamed = try upgraded.dbQueue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedStop WHERE name IS NULL AND code IS NULL") }
        #expect(unnamed == 1)
        #expect(try repository.syncState(regionId: 1) == nil)
    }

    @Test func `A stop whose route row is gone reads with no routes rather than nil`() throws {
        repository.saveStops([makeStop(id: "1_a", routes: [makeRoute(id: "1_49", shortName: "49")])], regionId: 1)
        try database.dbQueue.write { try $0.execute(sql: "DELETE FROM cachedRoute") }

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 1)
        #expect(results.first?.routes.isEmpty == true)
    }

    // MARK: - Region Sync Writes (#1555)

    @Test func `Synced stops and their routes carry the sync's start time`() throws {
        let syncStart = Date(timeIntervalSince1970: 1_790_000_000)
        try repository.writeSyncedStops([makeStop(id: "1_a", routes: [makeRoute(id: "1_49", shortName: "49")])], regionId: 1, syncedAt: syncStart)

        let stamps = try database.dbQueue.read {
            try Double.fetchAll($0, sql: "SELECT lastUpdated FROM cachedStop UNION ALL SELECT lastUpdated FROM cachedRoute")
        }
        #expect(stamps == [1_790_000_000, 1_790_000_000])
    }

    /// The issue's rule: the 30-day purge never evicts what a sync wrote within
    /// the last 30 days.
    @Test func `The 30-day purge keeps stops a recent sync wrote`() throws {
        let now = Date()
        try repository.writeSyncedStops([makeStop(id: "1_recent", routes: [])], regionId: 1, syncedAt: now.addingTimeInterval(-1 * 86_400))
        try repository.writeSyncedStops([makeStop(id: "1_stale", routes: [])], regionId: 1, syncedAt: now.addingTimeInterval(-31 * 86_400))

        repository.deleteStopsOlderThan(now.addingTimeInterval(-StopCacheFreshnessPolicy.expirationInterval), regionId: 1)

        let stops = try database.dbQueue.read { try String.fetchAll($0, sql: "SELECT id FROM cachedStop") }
        #expect(stops == ["1_recent"])
    }

    @Test func `The 30-day purge unpublishes and purges synced stops older than expiration interval`() throws {
        let now = Date()
        let expiredDate = now.addingTimeInterval(-31 * 86_400)
        let state = RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: expiredDate,
            lastSuccessAt: expiredDate,
            etag: nil,
            appVersion: "1.0",
            publishedSyncID: "sync_old"
        )
        try repository.saveSyncState(state)
        try repository.stageSyncedStops([makeStop(id: "1_expired", routes: [])], regionId: 1, syncID: "sync_old", syncedAt: expiredDate)

        #expect(repository.stops(regionId: 1, after: nil, limit: 10).stops.contains { $0.id == "1_expired" })

        repository.deleteStopsOlderThan(now.addingTimeInterval(-StopCacheFreshnessPolicy.expirationInterval), regionId: 1)

        #expect(!repository.stops(regionId: 1, after: nil, limit: 10).stops.contains { $0.id == "1_expired" })
        let updatedState = try repository.syncState(regionId: 1)
        #expect(updatedState?.publishedSyncID == nil)
    }

    @Test func `Sync state round-trips, and clearing the cache forgets it`() throws {
        let state = RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: Date(timeIntervalSince1970: 1_790_000_000),
            lastSuccessAt: Date(timeIntervalSince1970: 1_790_000_000),
            etag: "3f9a",
            appVersion: "26.5"
        )
        try repository.saveSyncState(state)
        #expect(try repository.syncState(regionId: 1) == state)
        #expect(try repository.syncState(regionId: 2) == nil)

        repository.clearCache(regionId: 1)
        #expect(try repository.syncState(regionId: 1) == nil)
    }

    // MARK: - Failable Init

    @Test func `Save stops persists all valid stops`() {
        // Verifies the failable CachedStop.init? doesn't accidentally skip valid stops.
        // Note: The encoding-failure path (init? returning nil) isn't practically testable
        // because Stop always encodes successfully. The read-side filtering of corrupted
        // data is covered by test_stopsInRegion_gracefullyHandlesCorruptedStopData.
        let stops = (1...5).map { makeStop(id: "stop_\($0)", lat: 47.6 + Double($0) * 0.001, lon: -122.3) }
        repository.saveStops(stops, regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 5)
    }

    // MARK: - Staged Cache and Duplicate Resolution

    @Test func `Visible stops preserves newer main cache updates over staged cache`() throws {
        let oldDate = Date(timeIntervalSince1970: 1_000)
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let newDate = Date(timeIntervalSince1970: 3_000)

        let syncID = "sync_1"
        let stagedStop = makeStop(id: "stop_1", name: "Staged Stop Name")
        try repository.stageSyncedStops([stagedStop], regionId: 1, syncID: syncID, syncedAt: syncDate)
        let syncState = RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: syncDate, lastSuccessAt: syncDate, etag: nil, appVersion: "26.5", publishedSyncID: syncID)
        try repository.saveSyncState(syncState)

        // 1. When main has older stop, staged stop name wins
        let olderMainStop = makeStop(id: "stop_1", name: "Older Main Name")
        try repository.writeSyncedStops([olderMainStop], regionId: 1, syncedAt: oldDate)
        var results = repository.stopsInRegion(minLat: 40.0, maxLat: 50.0, minLon: -130.0, maxLon: -120.0, regionId: 1)
        #expect(results.first?.name == "Staged Stop Name")

        // 2. When main has newer stop (e.g. from map saveStops), main stop name wins
        let newerMainStop = makeStop(id: "stop_1", name: "Newer Main Name")
        try repository.writeSyncedStops([newerMainStop], regionId: 1, syncedAt: newDate)
        results = repository.stopsInRegion(minLat: 40.0, maxLat: 50.0, minLon: -130.0, maxLon: -120.0, regionId: 1)
        #expect(results.first?.name == "Newer Main Name")
    }

    @Test func `Spatial query excludes shadowed older main rows and honors limit`() throws {
        let oldDate = Date(timeIntervalSince1970: 1_000)
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let syncID = "sync_1"

        let stagedStops = (1...5).map { makeStop(id: "stop_\($0)", name: "Staged \($0)", lat: 47.6 + Double($0) * 0.001, lon: -122.3) }
        try repository.stageSyncedStops(stagedStops, regionId: 1, syncID: syncID, syncedAt: syncDate)
        let syncState = RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: syncDate, lastSuccessAt: syncDate, etag: nil, appVersion: "26.5", publishedSyncID: syncID)
        try repository.saveSyncState(syncState)

        let oldStops = [
            makeStop(id: "stop_1", name: "Old 1", lat: 47.601, lon: -122.3),
            makeStop(id: "stop_2", name: "Old 2", lat: 47.602, lon: -122.3),
            makeStop(id: "stop_old", name: "Old Unsynced", lat: 47.6001, lon: -122.3)
        ]
        try repository.writeSyncedStops(oldStops, regionId: 1, syncedAt: oldDate)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1, limit: 3)
        #expect(results.count == 3)
        let ids = results.map(\.id)
        #expect(ids.contains("stop_old"))
        #expect(ids.contains("stop_1"))
        #expect(results.first(where: { $0.id == "stop_1" })?.name == "Staged 1")
    }

    @Test func `Visible routes preserves newer main cache updates over staged cache`() throws {
        let oldDate = Date(timeIntervalSince1970: 1_000)
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let newDate = Date(timeIntervalSince1970: 3_000)
        let syncID = "sync_1"

        let routeStaged = makeRoute(id: "route_1", shortName: "Staged")
        let stopStaged = makeStop(id: "stop_1", routes: [routeStaged])
        try repository.stageSyncedStops([stopStaged], regionId: 1, syncID: syncID, syncedAt: syncDate)
        let syncState = RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: syncDate, lastSuccessAt: syncDate, etag: nil, appVersion: "26.5", publishedSyncID: syncID)
        try repository.saveSyncState(syncState)

        // 1. Older main route is overridden by staged route
        let routeOlder = makeRoute(id: "route_1", shortName: "Older")
        let stopOlder = makeStop(id: "stop_1", routes: [routeOlder])
        try repository.writeSyncedStops([stopOlder], regionId: 1, syncedAt: oldDate)

        var loadedStop = repository.stops(regionId: 1, after: nil, limit: 10).stops.first
        #expect(loadedStop?.routes?.first?.shortName == "Staged")

        // 2. Newer main route takes precedence over staged route
        let routeNewer = makeRoute(id: "route_1", shortName: "Newer")
        let stopNewer = makeStop(id: "stop_1", routes: [routeNewer])
        try repository.writeSyncedStops([stopNewer], regionId: 1, syncedAt: newDate)

        loadedStop = repository.stops(regionId: 1, after: nil, limit: 10).stops.first
        #expect(loadedStop?.routes?.first?.shortName == "Newer")
    }

    @Test func `Carry over staged stops copies older snapshot stops not present in newer snapshot`() throws {
        let stop1 = makeStop(id: "stop_1", routes: [makeRoute(id: "route_1", shortName: "1")])
        let stop2 = makeStop(id: "stop_2", routes: [makeRoute(id: "route_2", shortName: "2")])
        try repository.stageSyncedStops([stop1, stop2], regionId: 1, syncID: "sync_old", syncedAt: Date())

        let stop2New = makeStop(id: "stop_2", routes: [makeRoute(id: "route_2", shortName: "2_new")])
        try repository.stageSyncedStops([stop2New], regionId: 1, syncID: "sync_new", syncedAt: Date())

        try repository.carryOverStagedStops(regionId: 1, fromSyncID: "sync_old", toSyncID: "sync_new")

        let syncState = RegionStopSyncState(regionId: 1, outcome: .partial, lastAttemptAt: Date(), lastSuccessAt: nil, etag: nil, appVersion: "26.5", publishedSyncID: "sync_new")
        try repository.saveSyncState(syncState)

        let stops = repository.stops(regionId: 1, after: nil, limit: 10).stops
        #expect(stops.count == 2)
        #expect(stops.first(where: { $0.id == "stop_1" })?.routes?.first?.shortName == "1")
        #expect(stops.first(where: { $0.id == "stop_2" })?.routes?.first?.shortName == "2_new")

        try repository.purgeSupersededStagedStops(regionId: 1, currentSyncID: "sync_new")
        let oldCount = try database.dbQueue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE syncID = 'sync_old'") }
        #expect(oldCount == 0)
    }

    @Test func `Purge superseded staged stops with purgeLegacyOlderThan purges older legacy rows`() throws {
        let oldDate = Date(timeIntervalSince1970: 1_000)
        let newDate = Date(timeIntervalSince1970: 2_000)
        try repository.writeSyncedStops([makeStop(id: "legacy_old", routes: [])], regionId: 1, syncedAt: oldDate)
        try repository.writeSyncedStops([makeStop(id: "legacy_new", routes: [])], regionId: 1, syncedAt: newDate)

        try repository.purgeSupersededStagedStops(regionId: 1, currentSyncID: "sync_active", purgeLegacyOlderThan: newDate)

        let remainingLegacy = try database.dbQueue.read { try String.fetchAll($0, sql: "SELECT id FROM cachedStop WHERE regionId = 1 ORDER BY id") }
        #expect(remainingLegacy == ["legacy_new"])
    }

    @Test func `Spatial query excludes staged rows superseded by newer main rows before limit`() throws {
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let newDate = Date(timeIntervalSince1970: 3_000)
        let syncID = "sync_1"

        // Staged has two stops: stop_superseded is closest to query center, stop_valid is farther
        let supersededStaged = makeStop(id: "stop_superseded", name: "Staged Old", lat: 47.601, lon: -122.3)
        let validStaged = makeStop(id: "stop_valid", name: "Staged Valid", lat: 47.605, lon: -122.3)
        try repository.stageSyncedStops([supersededStaged, validStaged], regionId: 1, syncID: syncID, syncedAt: syncDate)

        let syncState = RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: syncDate, lastSuccessAt: syncDate, etag: nil, appVersion: "26.5", publishedSyncID: syncID)
        try repository.saveSyncState(syncState)

        // Main cache has a newer version of stop_superseded, but moved outside the spatial query box
        let newerMain = makeStop(id: "stop_superseded", name: "Main Newer", lat: 50.0, lon: -122.3)
        try repository.writeSyncedStops([newerMain], regionId: 1, syncedAt: newDate)

        // Query with limit: 1. Because stop_superseded in staged is superseded by newer main row,
        // it must be excluded before spatial filtering / limit. stop_valid must be returned.
        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1, limit: 1)
        #expect(results.count == 1)
        #expect(results.first?.id == "stop_valid")
        #expect(results.first?.name == "Staged Valid")
    }

    @Test func `Paged query excludes staged rows superseded by newer main rows before limit`() throws {
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let newDate = Date(timeIntervalSince1970: 3_000)
        let syncID = "sync_1"

        let staged1 = makeStop(id: "stop_1", name: "Staged 1")
        let staged2 = makeStop(id: "stop_2", name: "Staged 2")
        try repository.stageSyncedStops([staged1, staged2], regionId: 1, syncID: syncID, syncedAt: syncDate)

        let syncState = RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: syncDate, lastSuccessAt: syncDate, etag: nil, appVersion: "26.5", publishedSyncID: syncID)
        try repository.saveSyncState(syncState)

        // Main has newer version of stop_1
        let newerMain1 = makeStop(id: "stop_1", name: "Newer Main 1")
        try repository.writeSyncedStops([newerMain1], regionId: 1, syncedAt: newDate)

        // Query page with limit 2: stop_1 is excluded from staged, main provides newer stop_1,
        // and staged provides stop_2 without being crowded out by superseded row.
        let page = repository.stops(regionId: 1, after: nil, limit: 2)
        #expect(page.stops.count == 2)
        #expect(page.stops[0].id == "stop_1")
        #expect(page.stops[0].name == "Newer Main 1")
        #expect(page.stops[1].id == "stop_2")
        #expect(page.stops[1].name == "Staged 2")
    }

    @Test func `Stops and their routes decode together in single database read`() throws {
        let route = makeRoute(id: "route_99", shortName: "99")
        let stop = makeStop(id: "stop_single_read", routes: [route])
        repository.saveStops([stop], regionId: 1)

        // Both stopsInRegion and paged stops decode routes via active DB connection
        let inRegion = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(inRegion.count == 1)
        #expect(inRegion.first?.routes?.first?.id == "route_99")
        #expect(inRegion.first?.routes?.first?.shortName == "99")

        let paged = repository.stops(regionId: 1, after: nil, limit: 5)
        #expect(paged.stops.count == 1)
        #expect(paged.stops.first?.routes?.first?.id == "route_99")
        #expect(paged.stops.first?.routes?.first?.shortName == "99")
    }

    @Test func `Discard staged stops deletes multiple batches and empties tables`() throws {
        let syncID = "sync_discard"
        let stops = (1...15).map {
            makeStop(
                id: "stop_\($0)",
                routes: [makeRoute(id: "route_\($0)", shortName: "\($0)")]
            )
        }
        try repository.stageSyncedStops(stops, regionId: 1, syncID: syncID, syncedAt: Date())

        let otherSyncID = "sync_keep"
        let otherStop = makeStop(id: "stop_other", routes: [makeRoute(id: "route_other", shortName: "O")])
        try repository.stageSyncedStops([otherStop], regionId: 1, syncID: otherSyncID, syncedAt: Date())

        let stagedStopCount = try database.dbQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE syncID = ?", arguments: [syncID])
        }
        let stagedRouteCount = try database.dbQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedRouteSync WHERE syncID = ?", arguments: [syncID])
        }
        #expect(stagedStopCount == 15)
        #expect(stagedRouteCount == 15)

        // Batch size 5 forces 3 batches for 15 rows
        try repository.discardStagedStops(regionId: 1, syncID: syncID, batchSize: 5)

        let remainingStops = try database.dbQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE syncID = ?", arguments: [syncID])
        }
        let remainingRoutes = try database.dbQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedRouteSync WHERE syncID = ?", arguments: [syncID])
        }
        #expect(remainingStops == 0)
        #expect(remainingRoutes == 0)

        let otherStops = try database.dbQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE syncID = ?", arguments: [otherSyncID])
        }
        #expect(otherStops == 1)
    }

    @Test func `Carry over staged stops in small batches across multiple iterations`() throws {
        let fromSyncID = "sync_from_batched"
        let toSyncID = "sync_to_batched"

        let stops = (1...12).map {
            makeStop(
                id: "stop_\($0)",
                routes: [makeRoute(id: "route_\($0)", shortName: "\($0)")]
            )
        }
        try repository.stageSyncedStops(stops, regionId: 1, syncID: fromSyncID, syncedAt: Date())

        // Pre-stage stop_1 and route_1 in toSyncID so it is not carried over again
        let existingStop = makeStop(id: "stop_1", name: "Pre-existing Stop 1", routes: [makeRoute(id: "route_1", shortName: "1_already")])
        try repository.stageSyncedStops([existingStop], regionId: 1, syncID: toSyncID, syncedAt: Date())

        // Batch size 4 forces multiple iterations over 11 remaining stops/routes
        try repository.carryOverStagedStops(regionId: 1, fromSyncID: fromSyncID, toSyncID: toSyncID, batchSize: 4)

        let carriedStops = try database.dbQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE syncID = ?", arguments: [toSyncID])
        }
        let carriedRoutes = try database.dbQueue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM cachedRouteSync WHERE syncID = ?", arguments: [toSyncID])
        }

        #expect(carriedStops == 12)
        #expect(carriedRoutes == 12)

        let syncState = RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: Date(), lastSuccessAt: Date(), etag: nil, appVersion: "26.5", publishedSyncID: toSyncID)
        try repository.saveSyncState(syncState)

        let paged = repository.stops(regionId: 1, after: nil, limit: 20)
        #expect(paged.stops.count == 12)
        let resolvedStop1 = paged.stops.first(where: { $0.id == "stop_1" })
        #expect(resolvedStop1?.name == "Pre-existing Stop 1")
        #expect(resolvedStop1?.routes?.first?.shortName == "1_already")
    }

    @Test func `Carry over staged stops scoped to agency IDs preserves only matching agencies and drops deleted stops`() throws {
        let fromSyncID = "sync_from_scoped"
        let toSyncID = "sync_to_scoped"

        let agency1Stops = [
            makeStop(id: "1_a", routes: [makeRoute(id: "1_r1", shortName: "10")]),
            makeStop(id: "1_b", routes: [makeRoute(id: "1_r2", shortName: "11")])
        ]
        let agency2Stops = [
            makeStop(id: "2_deleted", routes: [makeRoute(id: "2_r_old", shortName: "20")]),
            makeStop(id: "2_kept", routes: [makeRoute(id: "2_r_kept", shortName: "21")])
        ]
        try repository.stageSyncedStops(agency1Stops, regionId: 1, syncID: fromSyncID, syncedAt: Date(), agencyID: "1")
        try repository.stageSyncedStops(agency2Stops, regionId: 1, syncID: fromSyncID, syncedAt: Date(), agencyID: "2")

        // Agency 2 answered 200 without 2_deleted and with new stop 2_added.
        let agency2Updated = [
            makeStop(id: "2_kept", routes: [makeRoute(id: "2_r_kept", shortName: "21")]),
            makeStop(id: "2_added", routes: [makeRoute(id: "2_r_new", shortName: "22")])
        ]
        try repository.stageSyncedStops(agency2Updated, regionId: 1, syncID: toSyncID, syncedAt: Date(), agencyID: "2")

        let copied = try repository.carryOverStagedStops(
            regionId: 1,
            fromSyncID: fromSyncID,
            toSyncID: toSyncID,
            agencyIDs: ["1"],
            batchSize: 1
        )
        #expect(copied)

        let syncState = RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: Date(), lastSuccessAt: Date(), etag: nil, appVersion: "26.5", publishedSyncID: toSyncID)
        try repository.saveSyncState(syncState)

        let paged = repository.stops(regionId: 1, after: nil, limit: 20)
        #expect(paged.stops.map(\.id) == ["1_a", "1_b", "2_added", "2_kept"])
        #expect(paged.stops.first { $0.id == "1_a" }?.routes?.map(\.id) == ["1_r1"])

        let toRouteIDs = try database.dbQueue.read {
            try String.fetchAll($0, sql: "SELECT id FROM cachedRouteSync WHERE syncID = ? ORDER BY id", arguments: [toSyncID])
        }
        #expect(toRouteIDs == ["1_r1", "1_r2", "2_r_kept", "2_r_new"])

        let carriedAgencyIDs = try database.dbQueue.read {
            try String.fetchAll($0, sql: "SELECT agencyId FROM cachedStopSync WHERE syncID = ? AND id IN ('1_a', '1_b') ORDER BY id", arguments: [toSyncID])
        }
        #expect(carriedAgencyIDs == ["1", "1"])
    }

    // MARK: - Multiple Stops

    @Test func `Save multiple stops all persisted`() {
        let stops = (1...50).map {
            makeStop(id: "stop_\($0)", lat: 47.6 + Double($0) * 0.001, lon: -122.3)
        }
        repository.saveStops(stops, regionId: 1)

        let results = repository.stopsInRegion(minLat: 47.0, maxLat: 48.0, minLon: -123.0, maxLon: -122.0, regionId: 1)
        #expect(results.count == 50)
    }

    @Test func `Paging cursor advances across corrupted stop rows without stalling or ending early`() throws {
        // Insert 2 valid stops and 1 corrupted blob stop in between in id alphabetical order:
        // "stop_a" (valid), "stop_b" (corrupt blob), "stop_c" (valid)
        let stopA = makeStop(id: "stop_a", name: "Stop A")
        let stopC = makeStop(id: "stop_c", name: "Stop C")
        repository.saveStops([stopA, stopC], regionId: 1)

        try database.dbQueue.write { db in
            try db.execute(
                sql: "INSERT INTO cachedStop (id, regionId, latitude, longitude, lastUpdated, stopData) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: ["stop_b", 1, 47.6, -122.3, 100.0, Data([0xFF, 0xFE, 0x00])]
            )
        }

        // Page with limit 2: fetches "stop_a" and "stop_b".
        // Decoded stops should only contain "stop_a", but cursor must advance to "stop_b"
        let page1 = repository.stops(regionId: 1, after: nil, limit: 2)
        #expect(page1.stops.map(\.id) == ["stop_a"])
        #expect(page1.cursor == "stop_b")

        // Next page with after: "stop_b": fetches "stop_c".
        let page2 = repository.stops(regionId: 1, after: page1.cursor, limit: 2)
        #expect(page2.stops.map(\.id) == ["stop_c"])
        #expect(page2.cursor == nil)

        // Reading a single-row page that hits only the corrupted row ("stop_b") returns no stops
        // but advances cursor to "stop_b", allowing the subsequent read to fetch "stop_c".
        let corruptOnlyPage = repository.stops(regionId: 1, after: "stop_a", limit: 1)
        #expect(corruptOnlyPage.stops.isEmpty)
        #expect(corruptOnlyPage.cursor == "stop_b")

        let resumedPage = repository.stops(regionId: 1, after: corruptOnlyPage.cursor, limit: 1)
        #expect(resumedPage.stops.map(\.id) == ["stop_c"])
        #expect(resumedPage.cursor == "stop_c")
    }

    // MARK: - Freshness Policy Classification

    @Test func `StopCacheFreshnessPolicy classifies boundary timestamps accurately`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // Nil sync date is expired
        #expect(StopCacheFreshnessPolicy.classify(lastSuccessfulSyncAt: nil, now: now) == .expired)

        // 1 second before freshInterval is fresh
        let freshDate = now.addingTimeInterval(-(StopCacheFreshnessPolicy.freshInterval - 1.0))
        #expect(StopCacheFreshnessPolicy.classify(lastSuccessfulSyncAt: freshDate, now: now) == .fresh)

        // Exactly at freshInterval (7 days) is stale
        let exactFreshBoundary = now.addingTimeInterval(-StopCacheFreshnessPolicy.freshInterval)
        #expect(StopCacheFreshnessPolicy.classify(lastSuccessfulSyncAt: exactFreshBoundary, now: now) == .stale)

        // Exactly at expirationInterval (30 days) is still stale
        let exactExpirationBoundary = now.addingTimeInterval(-StopCacheFreshnessPolicy.expirationInterval)
        #expect(StopCacheFreshnessPolicy.classify(lastSuccessfulSyncAt: exactExpirationBoundary, now: now) == .stale)

        // 1 second past expirationInterval is expired
        let expiredDate = now.addingTimeInterval(-(StopCacheFreshnessPolicy.expirationInterval + 1.0))
        #expect(StopCacheFreshnessPolicy.classify(lastSuccessfulSyncAt: expiredDate, now: now) == .expired)
    }

    // MARK: - Bounds and Zero Limit Edge Cases

    @Test func `Stops in region with zero limit returns empty array`() {
        let stop = makeStop(id: "stop_zero_limit", lat: 47.6062, lon: -122.3321)
        repository.saveStops([stop], regionId: 1)

        let populatedResults = repository.stopsInRegion(
            minLat: 47.0,
            maxLat: 48.0,
            minLon: -123.0,
            maxLon: -122.0,
            regionId: 1
        )
        #expect(populatedResults.map(\.id) == ["stop_zero_limit"])

        let zeroLimitResults = repository.stopsInRegion(
            minLat: 47.0,
            maxLat: 48.0,
            minLon: -123.0,
            maxLon: -122.0,
            regionId: 1,
            limit: 0
        )
        #expect(zeroLimitResults.isEmpty)
    }

    @Test func `Stops in region with inverted bounds returns empty array`() {
        let stop = makeStop(id: "stop_inverted", lat: 47.6062, lon: -122.3321)
        repository.saveStops([stop], regionId: 1)

        let populatedResults = repository.stopsInRegion(
            minLat: 47.0,
            maxLat: 48.0,
            minLon: -123.0,
            maxLon: -122.0,
            regionId: 1
        )
        #expect(populatedResults.map(\.id) == ["stop_inverted"])

        // minLat > maxLat
        let invertedResults = repository.stopsInRegion(
            minLat: 48.0,
            maxLat: 47.0,
            minLon: -123.0,
            maxLon: -122.0,
            regionId: 1
        )
        #expect(invertedResults.isEmpty)
    }

    // MARK: - Direct Primary-Key Stop Lookup

    @Test func `Direct stop lookup by primary key returns cached stop from main table`() {
        let stop = makeStop(
            id: "1_75403",
            code: "75403",
            name: "E Pine St & 15th Ave",
            lat: 47.6153,
            lon: -122.3148,
            direction: "W",
            routeIDs: ["1_10", "1_49"]
        )
        repository.saveStops([stop], regionId: 1)

        let cached = repository.stop(stopID: "1_75403", regionId: 1)
        #expect(cached != nil)
        #expect(cached?.id == "1_75403")
        #expect(cached?.code == "75403")
        #expect(cached?.name == "E Pine St & 15th Ave")
        expectClose(cached!.location.coordinate.latitude, 47.6153, within: 0.0001)
        expectClose(cached!.location.coordinate.longitude, -122.3148, within: 0.0001)
        #expect(cached?.direction == .w)
        #expect(cached?.locationType == .stop)
        #expect(cached?.routeIDs == ["1_10", "1_49"])
        #expect(cached?.regionIdentifier == 1)

        // Querying different region returns nil
        #expect(repository.stop(stopID: "1_75403", regionId: 999) == nil)
    }

    @Test func `Direct stop lookup by primary key returns cached stop from staged table`() throws {
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let syncID = "sync_staged_lookup"
        let stagedStop = makeStop(id: "staged_1", code: "S1", name: "Staged Stop 1", lat: 47.61, lon: -122.33)
        try repository.stageSyncedStops([stagedStop], regionId: 1, syncID: syncID, syncedAt: syncDate)

        // Before publishing, staged stop is invisible
        #expect(repository.stop(stopID: "staged_1", regionId: 1) == nil)

        // After publishing, staged stop resolves cleanly
        let syncState = RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: syncDate,
            lastSuccessAt: syncDate,
            etag: nil,
            appVersion: "26.5",
            publishedSyncID: syncID
        )
        try repository.saveSyncState(syncState)

        let resolved = repository.stop(stopID: "staged_1", regionId: 1)
        #expect(resolved?.id == "staged_1")
        #expect(resolved?.code == "S1")
        #expect(resolved?.name == "Staged Stop 1")
        #expect(resolved?.regionIdentifier == 1)
    }

    @Test func `Direct stop lookup resolves precedence between main and staged tables`() throws {
        let oldDate = Date(timeIntervalSince1970: 1_000)
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let newDate = Date(timeIntervalSince1970: 3_000)
        let syncID = "sync_precedence"

        let stagedStop = makeStop(id: "stop_conflict", name: "Staged Stop Name")
        try repository.stageSyncedStops([stagedStop], regionId: 1, syncID: syncID, syncedAt: syncDate)
        let syncState = RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: syncDate,
            lastSuccessAt: syncDate,
            etag: nil,
            appVersion: "26.5",
            publishedSyncID: syncID
        )
        try repository.saveSyncState(syncState)

        // 1. Staged stop is newer than older main stop -> staged wins
        let olderMain = makeStop(id: "stop_conflict", name: "Older Main Name")
        try repository.writeSyncedStops([olderMain], regionId: 1, syncedAt: oldDate)
        #expect(repository.stop(stopID: "stop_conflict", regionId: 1)?.name == "Staged Stop Name")

        // 2. Main stop is newer than staged stop -> main wins
        let newerMain = makeStop(id: "stop_conflict", name: "Newer Main Name")
        try repository.writeSyncedStops([newerMain], regionId: 1, syncedAt: newDate)
        #expect(repository.stop(stopID: "stop_conflict", regionId: 1)?.name == "Newer Main Name")
    }

    @Test func `Direct stop lookup hydrates routes from main and staged route tables`() throws {
        let routeMain = makeRoute(id: "route_main", shortName: "M1")
        let stopMain = makeStop(id: "stop_with_routes", routes: [routeMain])
        repository.saveStops([stopMain], regionId: 1)

        let loadedMain = repository.stop(stopID: "stop_with_routes", regionId: 1)
        #expect(loadedMain?.routes?.count == 1)
        #expect(loadedMain?.routes?.first?.id == "route_main")
        #expect(loadedMain?.routes?.first?.shortName == "M1")

        // Staged routes hydration
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let syncID = "sync_routes"
        let routeStaged = makeRoute(id: "route_staged", shortName: "S1")
        let stopStaged = makeStop(id: "stop_staged_routes", routes: [routeStaged])
        try repository.stageSyncedStops([stopStaged], regionId: 1, syncID: syncID, syncedAt: syncDate)
        try repository.saveSyncState(RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: syncDate,
            lastSuccessAt: syncDate,
            etag: nil,
            appVersion: "26.5",
            publishedSyncID: syncID
        ))

        let loadedStaged = repository.stop(stopID: "stop_staged_routes", regionId: 1)
        #expect(loadedStaged?.routes?.count == 1)
        #expect(loadedStaged?.routes?.first?.id == "route_staged")
        #expect(loadedStaged?.routes?.first?.shortName == "S1")
    }

    @Test func `Missing stop returns nil`() {
        let otherStops = (1...10).map { makeStop(id: "stop_\($0)") }
        repository.saveStops(otherStops, regionId: 1)

        let missing = repository.stop(stopID: "non_existent_stop", regionId: 1)
        #expect(missing == nil)
    }

    @Test func `Batch stop lookup returns matching stops in requested order`() {
        let stops = [
            makeStop(id: "stop_1", name: "Stop One"),
            makeStop(id: "stop_2", name: "Stop Two"),
            makeStop(id: "stop_3", name: "Stop Three"),
            makeStop(id: "stop_4", name: "Stop Four")
        ]
        repository.saveStops(stops, regionId: 1)

        let requestedIDs = ["stop_3", "stop_1", "stop_missing", "stop_3", "stop_4"]
        let results = repository.stops(stopIDs: requestedIDs, regionId: 1)

        // Preserves requested order, omits missing, deduplicates duplicate requests
        #expect(results.map(\.id) == ["stop_3", "stop_1", "stop_4"])
        #expect(results.map(\.name) == ["Stop Three", "Stop One", "Stop Four"])
    }

    /// One ID takes the single-stop lookup and more than one the batch query,
    /// so this checks both, and asks each region for the other's stop as well.
    @Test func `Batch stop lookup isolates by regionId`() {
        let stopRegion1 = makeStop(id: "stop_common", name: "Region 1 Stop")
        let stopRegion2 = makeStop(id: "stop_common", name: "Region 2 Stop")
        repository.saveStops([stopRegion1, makeStop(id: "stop_region1", name: "Region 1 Only")], regionId: 1)
        repository.saveStops([stopRegion2, makeStop(id: "stop_region2", name: "Region 2 Only")], regionId: 2)

        let region1Results = repository.stops(stopIDs: ["stop_common"], regionId: 1)
        #expect(region1Results.count == 1)
        #expect(region1Results.first?.name == "Region 1 Stop")
        #expect(region1Results.first?.regionIdentifier == 1)

        let region2Results = repository.stops(stopIDs: ["stop_common"], regionId: 2)
        #expect(region2Results.count == 1)
        #expect(region2Results.first?.name == "Region 2 Stop")
        #expect(region2Results.first?.regionIdentifier == 2)

        let requestedIDs = ["stop_common", "stop_region1", "stop_region2"]

        let region1Batch = repository.stops(stopIDs: requestedIDs, regionId: 1)
        #expect(region1Batch.map(\.id) == ["stop_common", "stop_region1"])
        #expect(region1Batch.map(\.name) == ["Region 1 Stop", "Region 1 Only"])
        #expect(region1Batch.map(\.regionIdentifier) == [1, 1])

        let region2Batch = repository.stops(stopIDs: requestedIDs, regionId: 2)
        #expect(region2Batch.map(\.id) == ["stop_common", "stop_region2"])
        #expect(region2Batch.map(\.name) == ["Region 2 Stop", "Region 2 Only"])
        #expect(region2Batch.map(\.regionIdentifier) == [2, 2])
    }

    @Test func `Batch stop lookup merges main and staged snapshots across multiple stops`() throws {
        let oldDate = Date(timeIntervalSince1970: 1_000)
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let newDate = Date(timeIntervalSince1970: 3_000)
        let syncID = "sync_batch"

        // Stop A: in main only
        let stopA = makeStop(id: "stop_a", name: "Main Only A")
        // Stop B: in staged only
        let stopB = makeStop(id: "stop_b", name: "Staged Only B")
        // Stop C: in both, staged newer
        let stopCOld = makeStop(id: "stop_c", name: "Old Main C")
        let stopCNew = makeStop(id: "stop_c", name: "New Staged C")
        // Stop D: in both, main newer
        let stopDOld = makeStop(id: "stop_d", name: "Old Staged D")
        let stopDNew = makeStop(id: "stop_d", name: "New Main D")

        try repository.writeSyncedStops([stopA, stopCOld], regionId: 1, syncedAt: oldDate)
        try repository.stageSyncedStops([stopB, stopCNew, stopDOld], regionId: 1, syncID: syncID, syncedAt: syncDate)
        try repository.writeSyncedStops([stopDNew], regionId: 1, syncedAt: newDate)
        try repository.saveSyncState(RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: syncDate,
            lastSuccessAt: syncDate,
            etag: nil,
            appVersion: "26.5",
            publishedSyncID: syncID
        ))

        let results = repository.stops(stopIDs: ["stop_a", "stop_b", "stop_c", "stop_d"], regionId: 1)
        #expect(results.count == 4)
        #expect(results.first(where: { $0.id == "stop_a" })?.name == "Main Only A")
        #expect(results.first(where: { $0.id == "stop_b" })?.name == "Staged Only B")
        #expect(results.first(where: { $0.id == "stop_c" })?.name == "New Staged C")
        #expect(results.first(where: { $0.id == "stop_d" })?.name == "New Main D")
    }

    @Test func `Batch stop lookup with empty stopIDs returns empty array`() {
        let results = repository.stops(stopIDs: [], regionId: 1)
        #expect(results.isEmpty)
    }

    // MARK: - Stop Code Prefix Search

    @Test func `Stop code prefix lookup matches exact and prefix codes in deterministic order`() {
        let stops = [
            makeStop(id: "stop_3", code: "75403", name: "E Pine St"),
            makeStop(id: "stop_1", code: "754", name: "Exact Match"),
            makeStop(id: "stop_2", code: "75401", name: "First Extended"),
            makeStop(id: "stop_4", code: "75500", name: "Different Prefix"),
            makeStop(id: "stop_alpha_upper", code: "AB10", name: "Upper Alpha"),
            makeStop(id: "stop_alpha_lower", code: "ab02", name: "Lower Alpha")
        ]
        repository.saveStops(stops, regionId: 1)
        repository.saveStops([makeStop(id: "other_region", code: "75401", name: "Other Region")], regionId: 2)

        let exact = repository.stops(codePrefix: "75403", regionId: 1)
        #expect(exact.map(\.id) == ["stop_3"])

        let prefixMatches = repository.stops(codePrefix: "754", regionId: 1)
        #expect(prefixMatches.map(\.id) == ["stop_1", "stop_2", "stop_3"])
        #expect(prefixMatches.map(\.code) == ["754", "75401", "75403"])

        let limitedMatches = repository.stops(codePrefix: "754", regionId: 1, limit: 2)
        #expect(limitedMatches.map(\.id) == ["stop_1", "stop_2"])

        let caseInsensitiveMatches = repository.stops(codePrefix: "Ab", regionId: 1)
        #expect(caseInsensitiveMatches.map(\.id) == ["stop_alpha_lower", "stop_alpha_upper"])
    }

    @Test func `Stop code prefix lookup handles empty, whitespace, non-matching, wildcard, and zero-limit queries`() {
        repository.saveStops([
            makeStop(id: "stop_underscore", code: "1_23"),
            makeStop(id: "stop_digit", code: "1023"),
            makeStop(id: "stop_percent", code: "100%"),
            makeStop(id: "stop_plain", code: "1000")
        ], regionId: 1)

        #expect(repository.stops(codePrefix: "", regionId: 1).isEmpty)
        #expect(repository.stops(codePrefix: "   \n\t ", regionId: 1).isEmpty)
        #expect(repository.stops(codePrefix: "999", regionId: 1).isEmpty)
        #expect(repository.stops(codePrefix: "10", regionId: 1, limit: 0).isEmpty)
        #expect(repository.stops(codePrefix: "10", regionId: 1, limit: -1).isEmpty)
        #expect(repository.stops(codePrefix: "10", regionId: 999).isEmpty)

        // SQL LIKE wildcards in the query must be escaped, not treated as wildcards
        #expect(repository.stops(codePrefix: "1_", regionId: 1).map(\.id) == ["stop_underscore"])
        #expect(repository.stops(codePrefix: "100%", regionId: 1).map(\.id) == ["stop_percent"])
        #expect(repository.stops(codePrefix: "%", regionId: 1).isEmpty)
        #expect(repository.stops(codePrefix: "_", regionId: 1).isEmpty)
    }

    @Test func `Stop code prefix lookup respects staged snapshot publication, precedence, and routes`() throws {
        let oldDate = Date(timeIntervalSince1970: 1_000)
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let newDate = Date(timeIntervalSince1970: 3_000)
        let syncID = "sync_code_prefix"

        let routeMain = makeRoute(id: "route_main", shortName: "M1")
        let routeStaged = makeRoute(id: "route_staged", shortName: "S1")

        // Main cache has:
        // - stop_main_only (75401)
        // - stop_superseded_by_staged (75402 at oldDate)
        // - stop_reclassified_in_staged (75403 at oldDate)
        let mainWithRoute = makeStop(id: "stop_main_only", code: "75401", name: "Main Only", routes: [routeMain])
        try repository.writeSyncedStops([
            mainWithRoute,
            makeStop(id: "stop_superseded_by_staged", code: "75402", name: "Old Main"),
            makeStop(id: "stop_reclassified_in_staged", code: "75403", name: "Old Main Code")
        ], regionId: 1, syncedAt: oldDate)

        // Stage snapshot:
        // - stop_staged_only (75404) with routeStaged
        // - stop_superseded_by_staged (75402, Staged Newer)
        // - stop_reclassified_in_staged (moved to 88800 so it must NOT match 754 after publish)
        // - stop_reclassified_in_main (75400 in staged, will be superseded by newer main moving it to 88801)
        let stagedOnly = makeStop(id: "stop_staged_only", code: "75404", routes: [routeStaged])
        try repository.stageSyncedStops([
            stagedOnly,
            makeStop(id: "stop_superseded_by_staged", code: "75402", name: "Staged Newer"),
            makeStop(id: "stop_reclassified_in_staged", code: "88800", name: "Moved Out"),
            makeStop(id: "stop_reclassified_in_main", code: "75400", name: "Stale Staged")
        ], regionId: 1, syncID: syncID, syncedAt: syncDate)

        // Before publishing, staged rows are invisible
        let beforePublish = repository.stops(codePrefix: "754", regionId: 1)
        #expect(beforePublish.map(\.id) == ["stop_main_only", "stop_superseded_by_staged", "stop_reclassified_in_staged"])
        #expect(beforePublish.first(where: { $0.id == "stop_superseded_by_staged" })?.name == "Old Main")

        // Publish snapshot and write a newer main override for stop_reclassified_in_main
        try repository.saveSyncState(RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: syncDate,
            lastSuccessAt: syncDate,
            etag: nil,
            appVersion: "26.5",
            publishedSyncID: syncID
        ))
        try repository.writeSyncedStops([
            makeStop(id: "stop_reclassified_in_main", code: "88801", name: "Main Moved Out")
        ], regionId: 1, syncedAt: newDate)

        let afterPublish = repository.stops(codePrefix: "754", regionId: 1)
        #expect(afterPublish.map(\.id) == ["stop_main_only", "stop_superseded_by_staged", "stop_staged_only"])
        #expect(afterPublish.first(where: { $0.id == "stop_main_only" })?.routes?.map(\.shortName) == ["M1"])
        #expect(afterPublish.first(where: { $0.id == "stop_superseded_by_staged" })?.name == "Staged Newer")
        #expect(afterPublish.first(where: { $0.id == "stop_staged_only" })?.routes?.map(\.shortName) == ["S1"])

        // Limit must not be crowded out by superseded staged rows (stop_reclassified_in_main had code 75400)
        let limitedAfterPublish = repository.stops(codePrefix: "754", regionId: 1, limit: 2)
        #expect(limitedAfterPublish.map(\.id) == ["stop_main_only", "stop_superseded_by_staged"])
    }

    @Test func `Stop code prefix lookup applies default limit when omitted`() {
        let totalStops = StopCacheRepository.defaultCodePrefixLimit + 15
        let stops = (1...totalStops).map { index in
            makeStop(id: String(format: "stop_%03d", index), code: String(format: "7%03d", index))
        }
        repository.saveStops(stops, regionId: 1)

        let defaultResults = repository.stops(codePrefix: "7", regionId: 1)
        #expect(defaultResults.count == StopCacheRepository.defaultCodePrefixLimit)
        #expect(defaultResults.first?.code == "7001")
    }

    // MARK: - Stop Name Text Search

    @Test func `Stop name search matches case- and diacritic-insensitively with prefix ranked before substring`() {
        let stops = [
            makeStop(id: "sub_middle", name: "E Café Royale & 4th"),
            makeStop(id: "pre_accent", name: "Café du Nord"),
            makeStop(id: "pre_plain", name: "Cafe Express"),
            makeStop(id: "pre_decomposed", name: "Cafe\u{0301} Plaza"),
            makeStop(id: "sub_end", name: "South of the Café"),
            makeStop(id: "non_match", name: "Broadway & Pine")
        ]
        repository.saveStops(stops, regionId: 1)
        repository.saveStops([makeStop(id: "other_region", name: "Café Station")], regionId: 2)

        let plainQueryMatches = repository.stops(matchingName: "cafe", regionId: 1)
        #expect(plainQueryMatches.map(\.id) == [
            "pre_accent",
            "pre_plain",
            "pre_decomposed",
            "sub_middle",
            "sub_end"
        ])

        let accentedQueryMatches = repository.stops(matchingName: "  CAFÉ\t", regionId: 1)
        #expect(accentedQueryMatches.map(\.id) == plainQueryMatches.map(\.id))

        let multiWordMatches = repository.stops(matchingName: "du   nord", regionId: 1)
        #expect(multiWordMatches.map(\.id) == ["pre_accent"])
    }

    @Test func `Stop name search ranks by distance within prefix and substring tiers when reference location is provided`() {
        let reference = CLLocation(latitude: 47.6100, longitude: -122.3300)
        let stops = [
            // Prefix matches at different distances (~1.47 km, ~80 m, ~410 m)
            makeStop(id: "pre_far", name: "Pine St & 15th Ave", lat: 47.6153, lon: -122.3120),
            makeStop(id: "pre_near", name: "Pine St & 2nd Ave", lat: 47.6102, lon: -122.3310),
            makeStop(id: "pre_mid", name: "Pine St & 6th Ave", lat: 47.6115, lon: -122.3350),
            // Substring match closer than all prefix matches: still ranks after prefix tier
            makeStop(id: "sub_very_near", name: "3rd Ave & Pine St", lat: 47.6101, lon: -122.3301),
            // Substring match farther out
            makeStop(id: "sub_far", name: "12th Ave & E Pine St", lat: 47.6150, lon: -122.3160)
        ]
        repository.saveStops(stops, regionId: 1)

        let results = repository.stops(matchingName: "pine", regionId: 1, near: reference)
        #expect(results.map(\.id) == [
            "pre_near",
            "pre_mid",
            "pre_far",
            "sub_very_near",
            "sub_far"
        ])
    }

    @Test func `Stop name search caps results and applies default limit`() {
        let totalStops = StopCacheRepository.defaultNameSearchLimit + 12
        let stops = (1...totalStops).map { index in
            makeStop(
                id: String(format: "stop_%03d", index),
                name: String(format: "Pike Station %03d", index),
                lat: 47.6100 + Double(index) * 0.001,
                lon: -122.3300
            )
        }
        repository.saveStops(stops, regionId: 1)

        let defaultResults = repository.stops(matchingName: "pike", regionId: 1)
        #expect(defaultResults.count == StopCacheRepository.defaultNameSearchLimit)
        #expect(defaultResults.first?.id == "stop_001")

        let cappedNearest = repository.stops(
            matchingName: "station",
            regionId: 1,
            near: CLLocation(latitude: 47.6720, longitude: -122.3300),
            limit: 3
        )
        #expect(cappedNearest.map(\.id) == ["stop_062", "stop_061", "stop_060"])
    }

    @Test func `Stop name search handles empty, non-positive limits, invalid reference location, and staged snapshots`() throws {
        let oldDate = Date(timeIntervalSince1970: 1_000)
        let syncDate = Date(timeIntervalSince1970: 2_000)
        let newDate = Date(timeIntervalSince1970: 3_000)
        let syncID = "sync_name_search"

        let routeMain = makeRoute(id: "route_m", shortName: "10")
        let routeStaged = makeRoute(id: "route_s", shortName: "49")

        try repository.writeSyncedStops([
            makeStop(id: "stop_main", name: "Union Station", routes: [routeMain]),
            makeStop(id: "stop_renamed_staged", name: "Union Bay Old"),
            makeStop(id: "stop_superseded", name: "Union St Old")
        ], regionId: 1, syncedAt: oldDate)

        try repository.stageSyncedStops([
            makeStop(id: "stop_staged_only", name: "Unión Terrace", routes: [routeStaged]),
            makeStop(id: "stop_renamed_staged", name: "Moved Out"),
            makeStop(id: "stop_superseded", name: "Union St Newer"),
            makeStop(id: "stop_renamed_main", name: "Union St Stale")
        ], regionId: 1, syncID: syncID, syncedAt: syncDate)

        // Unpublished staged snapshot is invisible
        let beforePublish = repository.stops(matchingName: "union", regionId: 1)
        #expect(beforePublish.map(\.id) == ["stop_renamed_staged", "stop_superseded", "stop_main"])

        try repository.saveSyncState(RegionStopSyncState(
            regionId: 1,
            outcome: .complete,
            lastAttemptAt: syncDate,
            lastSuccessAt: syncDate,
            etag: nil,
            appVersion: "26.5",
            publishedSyncID: syncID
        ))
        try repository.writeSyncedStops([
            makeStop(id: "stop_renamed_main", name: "Montlake Terminal")
        ], regionId: 1, syncedAt: newDate)

        let afterPublish = repository.stops(matchingName: "union", regionId: 1)
        #expect(afterPublish.map(\.id) == ["stop_superseded", "stop_main", "stop_staged_only"])
        #expect(afterPublish.first(where: { $0.id == "stop_superseded" })?.name == "Union St Newer")
        #expect(afterPublish.first(where: { $0.id == "stop_main" })?.routes?.map(\.shortName) == ["10"])
        #expect(afterPublish.first(where: { $0.id == "stop_staged_only" })?.routes?.map(\.shortName) == ["49"])

        // Invalid reference location falls back gracefully to deterministic alphabetical order
        let invalidLocation = CLLocation(latitude: .nan, longitude: .nan)
        let withInvalidLocation = repository.stops(matchingName: "union", regionId: 1, near: invalidLocation)
        #expect(withInvalidLocation.map(\.id) == afterPublish.map(\.id))

        #expect(repository.stops(matchingName: "", regionId: 1).isEmpty)
        #expect(repository.stops(matchingName: "   \n\t", regionId: 1).isEmpty)
        #expect(repository.stops(matchingName: "union", regionId: 1, limit: 0).isEmpty)
        #expect(repository.stops(matchingName: "union", regionId: 1, limit: -5).isEmpty)
        #expect(repository.stops(matchingName: "union", regionId: 999).isEmpty)
    }
}

// swiftlint:enable force_try
