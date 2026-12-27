//
//  StopCacheRepositoryRoutesTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import GRDB
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class StopCacheRepositoryRoutesTests {

    let database: StopCacheDatabase
    let repository: StopCacheRepository

    init() throws {
        database = try StopCacheDatabase(inMemory: true)
        repository = StopCacheRepository(database: database)
    }

    // MARK: - Helpers

    private func makeRoute(_ id: RouteID, shortName: String? = nil) throws -> Route {
        let dictionary: [String: Any] = ["agencyId": "1", "id": id, "shortName": shortName ?? id, "type": 3]
        return try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: dictionary))
    }

    /// Routes reach the cache as the routes of a stop.
    private func makeStop(_ id: StopID, routes: [Route]) -> Stop {
        let stop = Stop(id: id, name: "Stop \(id)", code: "", location: CLLocation(latitude: 47.6, longitude: -122.3), regionIdentifier: 1)
        stop.routes = routes
        return stop
    }

    private func publish(_ syncID: String, at date: Date) throws {
        try repository.saveSyncState(RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: date, lastSuccessAt: date, etag: nil, appVersion: "test", publishedSyncID: syncID))
    }

    private func allPages(regionId: Int = 1, limit: Int) -> [StopCacheRepository.RoutePage] {
        var pages = [StopCacheRepository.RoutePage]()
        var cursor: RouteID?
        repeat {
            let page = repository.routes(regionId: regionId, after: cursor, limit: limit)
            pages.append(page)
            cursor = page.cursor
        } while cursor != nil && pages.count < 10
        return pages
    }

    // MARK: - Paging

    @Test func `Paged routes return only that region, in id order`() throws {
        let routes = try ["1_e", "1_b", "1_d", "1_a", "1_c"].map { try makeRoute($0) }
        repository.saveStops([makeStop("1_s", routes: routes)], regionId: 1)
        repository.saveStops([makeStop("2_s", routes: [try makeRoute("1_0")])], regionId: 2)

        let pages = allPages(limit: 2)

        #expect(pages.map { $0.routes.map(\.id) } == [["1_a", "1_b"], ["1_c", "1_d"], ["1_e"]])
        #expect(pages.map(\.cursor) == ["1_b", "1_d", nil])
    }

    @Test func `Paged routes retain SQLite order across both tables for Unicode IDs`() throws {
        let decomposedID = "1_e\u{0301}"
        let date = Date(timeIntervalSince1970: 2_000)
        try repository.writeSyncedStops([makeStop("1_a", routes: [try makeRoute(decomposedID)])], regionId: 1, syncedAt: date)
        try repository.stageSyncedStops([makeStop("1_b", routes: [try makeRoute("1_z")])], regionId: 1, syncID: "sync_1", syncedAt: date)
        try publish("sync_1", at: date)

        let pages = allPages(limit: 1)

        #expect(pages.map { $0.routes.map(\.id) } == [[decomposedID], ["1_z"], []])
        #expect(pages.map(\.cursor) == [decomposedID, "1_z", nil])
    }

    /// A published sync's rows are part of the region; an unpublished sync's
    /// aren't yet. Each route is read once, from the newer side.
    @Test func `Paging includes a published sync's routes, once each, and leaves out an unpublished one's`() throws {
        let old = Date(timeIntervalSince1970: 1_000)
        let synced = Date(timeIntervalSince1970: 2_000)
        let newer = Date(timeIntervalSince1970: 3_000)

        try repository.writeSyncedStops([makeStop("1_s1", routes: [try makeRoute("1_a"), try makeRoute("1_b", shortName: "old b")])], regionId: 1, syncedAt: old)
        try repository.stageSyncedStops([makeStop("1_s2", routes: [try makeRoute("1_b", shortName: "synced b"), try makeRoute("1_d", shortName: "synced d")])], regionId: 1, syncID: "sync_1", syncedAt: synced)
        try repository.stageSyncedStops([makeStop("1_s3", routes: [try makeRoute("1_x")])], regionId: 1, syncID: "sync_2", syncedAt: synced)
        try publish("sync_1", at: synced)
        try repository.writeSyncedStops([makeStop("1_s4", routes: [try makeRoute("1_c"), try makeRoute("1_d", shortName: "newer d")])], regionId: 1, syncedAt: newer)

        let pages = allPages(limit: 2)
        let routes = pages.flatMap(\.routes)

        #expect(pages.map { $0.routes.map(\.id) } == [["1_a", "1_b"], ["1_c", "1_d"], []])
        #expect(routes.map(\.shortName) == ["1_a", "synced b", "1_c", "newer d"])
    }

    /// The cursor comes from the rows read, not the routes decoded. Taken from
    /// the decoded routes, a page with none would end paging early.
    @Test func `A page of corrupted route rows doesn't end paging`() throws {
        try database.dbQueue.write { db in
            for id in ["1_a", "1_b"] {
                try db.execute(
                    sql: "INSERT INTO cachedRoute (id, regionId, lastUpdated, routeData) VALUES (?, ?, ?, ?)",
                    arguments: [id, 1, Date().timeIntervalSince1970, Data("NOT_VALID_JSON".utf8)]
                )
            }
        }
        repository.saveStops([makeStop("1_s", routes: [try makeRoute("1_c")])], regionId: 1)

        let pages = allPages(limit: 2)

        #expect(pages.map { $0.routes.map(\.id) } == [[], ["1_c"]])
        #expect(pages.map(\.cursor) == ["1_b", nil])
    }

    // MARK: - One route

    @Test func `A route is read from the region it is cached in`() throws {
        repository.saveStops([makeStop("1_s", routes: [try makeRoute("1_44", shortName: "44")])], regionId: 1)

        #expect(repository.route(id: "1_44", regionId: 1)?.shortName == "44")
        #expect(repository.route(id: "1_44", regionId: 2) == nil)
        #expect(repository.route(id: "1_45", regionId: 1) == nil)
    }

    /// Spotlight's re-index request names routes in its own order and can
    /// repeat one or name one the app no longer has.
    @Test func `Routes looked up by id come in the order asked, once each, from that region`() throws {
        repository.saveStops([makeStop("1_s", routes: try ["1_a", "1_b", "1_c"].map { try makeRoute($0) })], regionId: 1)
        repository.saveStops([makeStop("2_s", routes: [try makeRoute("1_d")])], regionId: 2)

        let routes = repository.routes(routeIDs: ["1_c", "1_a", "1_c", "1_gone", "1_d"], regionId: 1)

        #expect(routes.map(\.id) == ["1_c", "1_a"])
        #expect(repository.routes(routeIDs: [], regionId: 1).isEmpty)
    }

    @Test func `A route only a published sync wrote is read from it`() throws {
        let synced = Date(timeIntervalSince1970: 2_000)
        try repository.stageSyncedStops([makeStop("1_s", routes: [try makeRoute("1_44", shortName: "44")])], regionId: 1, syncID: "sync_1", syncedAt: synced)
        #expect(repository.route(id: "1_44", regionId: 1) == nil)

        try publish("sync_1", at: synced)

        #expect(repository.route(id: "1_44", regionId: 1)?.shortName == "44")
    }
}
