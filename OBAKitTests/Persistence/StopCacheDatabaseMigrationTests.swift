//
//  StopCacheDatabaseMigrationTests.swift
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

/// Backward-compatibility migration tests upgrading real SQLite databases from
/// every historical schema generation (`v1` through current) without data loss.
@Suite(.serialized)
final class StopCacheDatabaseMigrationTests: OBATestCase {

    private func dbPath(named filename: String) -> String {
        temporaryDirectory.appendingPathComponent(filename).path
    }

    @Test func `Upgrade from v1_createCachedStops to current schema creates all tables and indexes`() throws {
        let path = dbPath(named: "v1_upgrade.sqlite")

        // Create and populate v1 schema directly, then close it before running forward migrations.
        do {
            let v1 = try StopCacheDatabase(databasePath: path, migratingUpTo: "v1_createCachedStops", userDefaults: userDefaults)
            try v1.dbQueue.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO cachedStop (id, regionId, code, name, latitude, longitude, direction, locationType, wheelchairBoarding, routeIDs, lastUpdated)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: ["1_100", 1, "100", "Legacy V1 Stop", 47.6, -122.3, "N", 0, "1", "[]", 1_700_000_000.0]
                )
            }
        }

        let upgraded = try StopCacheDatabase(databasePath: path, userDefaults: userDefaults)
        try upgraded.dbQueue.read { db in
            let hasCachedStop = try db.tableExists("cachedStop")
            let hasCachedRoute = try db.tableExists("cachedRoute")
            let hasRegionStopSync = try db.tableExists("regionStopSync")
            let hasCachedStopSync = try db.tableExists("cachedStopSync")
            let hasCachedRouteSync = try db.tableExists("cachedRouteSync")
            #expect(hasCachedStop)
            #expect(hasCachedRoute)
            #expect(hasRegionStopSync)
            #expect(hasCachedStopSync)
            #expect(hasCachedRouteSync)

            let stopColumns = try db.columns(in: "cachedStop").map(\.name)
            #expect(stopColumns.contains("stopData"))
            #expect(stopColumns.contains("name"))
            #expect(stopColumns.contains("code"))

            let indexes = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
            #expect(indexes.contains("idx_cachedStop_code_nocase"))
            #expect(indexes.contains("idx_cachedStopSync_code_nocase"))
            #expect(indexes.contains("idx_cachedStopSync_agency"))
            #expect(indexes.contains("idx_cachedRouteSync_agency"))

            let stagedStopColumns = try db.columns(in: "cachedStopSync").map(\.name)
            #expect(stagedStopColumns.contains("agencyId"))
            let stagedRouteColumns = try db.columns(in: "cachedRouteSync").map(\.name)
            #expect(stagedRouteColumns.contains("agencyId"))
        }
    }

    @Test func `Upgrade from v2_stopDataBlob preserves existing cached stops through v5`() throws {
        let path = dbPath(named: "v2_upgrade.sqlite")
        let stop = Stop(
            id: "1_75403",
            name: "3rd Ave & Pine St",
            code: "75403",
            location: CLLocation(latitude: 47.61, longitude: -122.33),
            regionIdentifier: 1
        )
        let stopData = try JSONEncoder().encode(stop)

        do {
            let v2 = try StopCacheDatabase(databasePath: path, migratingUpTo: "v2_stopDataBlob", userDefaults: userDefaults)
            try v2.dbQueue.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO cachedStop (id, regionId, latitude, longitude, lastUpdated, stopData)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [stop.id, 1, 47.61, -122.33, Date().timeIntervalSince1970, stopData]
                )
            }
        }

        let upgraded = try StopCacheDatabase(databasePath: path, userDefaults: userDefaults)
        let repository = StopCacheRepository(database: upgraded)
        let loaded = try repository.readStops(stopIDs: [stop.id], regionId: 1)
        #expect(loaded.map(\.id) == [stop.id])
        #expect(loaded.first?.name == "3rd Ave & Pine St")
    }

    @Test func `Upgrade from v3_regionStopSync preserves sync state and adds staged snapshot columns`() throws {
        let path = dbPath(named: "v3_upgrade.sqlite")

        do {
            let v3 = try StopCacheDatabase(databasePath: path, migratingUpTo: "v3_regionStopSync", userDefaults: userDefaults)
            try v3.dbQueue.write { db in
                try db.execute(
                    sql: """
                    INSERT INTO regionStopSync (regionId, outcome, lastAttemptAt, lastSuccessAt, etag, appVersion)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [1, "complete", 1_700_000_000.0, 1_700_000_000.0, "\"etag-1\"", "2026.1"]
                )
            }
        }

        let upgraded = try StopCacheDatabase(databasePath: path, userDefaults: userDefaults)
        try upgraded.dbQueue.read { db in
            let columns = try db.columns(in: "regionStopSync").map(\.name)
            #expect(columns.contains("publishedSyncID"))
            #expect(columns.contains("lastModified"))
            #expect(columns.contains("agencyValidators"))
            let stagedStopColumns = try db.columns(in: "cachedStopSync").map(\.name)
            #expect(stagedStopColumns.contains("agencyId"))
            let stagedRouteColumns = try db.columns(in: "cachedRouteSync").map(\.name)
            #expect(stagedRouteColumns.contains("agencyId"))
            let outcome = try String.fetchOne(db, sql: "SELECT outcome FROM regionStopSync WHERE regionId = 1")
            #expect(outcome == "complete")
        }
        let state = try StopCacheRepository(database: upgraded).syncState(regionId: 1)
        #expect(state?.etag == "\"etag-1\"")
        #expect(state?.lastModified == nil)
        #expect(state?.agencyValidators.isEmpty == true)
    }

    @Test func `Upgrade from v4_stagedRegionStopSync adds case-insensitive prefix indexes cleanly`() throws {
        let path = dbPath(named: "v4_upgrade.sqlite")
        _ = try StopCacheDatabase(databasePath: path, migratingUpTo: "v4_stagedRegionStopSync", userDefaults: userDefaults)

        let upgraded = try StopCacheDatabase(databasePath: path, userDefaults: userDefaults)
        try upgraded.dbQueue.read { db in
            let indexes = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
            #expect(indexes.contains("idx_cachedStop_code_nocase"))
            #expect(indexes.contains("idx_cachedStopSync_code_nocase"))
            #expect(indexes.contains("idx_cachedStopSync_agency"))
            #expect(indexes.contains("idx_cachedRouteSync_agency"))

            let stagedStopColumns = try db.columns(in: "cachedStopSync").map(\.name)
            #expect(stagedStopColumns.contains("agencyId"))
            let stagedRouteColumns = try db.columns(in: "cachedRouteSync").map(\.name)
            #expect(stagedRouteColumns.contains("agencyId"))
        }
    }

    @Test func `Corrupted SQLite database file is recreated cleanly on open`() throws {
        let path = dbPath(named: "corrupt_stop_cache.sqlite")
        try Data("not-a-valid-sqlite-database".utf8).write(to: URL(fileURLWithPath: path))

        let recovered = try StopCacheDatabase(databasePath: path, userDefaults: userDefaults)
        try recovered.dbQueue.read { db in
            let hasCachedStop = try db.tableExists("cachedStop")
            #expect(hasCachedStop)
        }
    }
}
