//
//  StopCacheDatabaseTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import GRDB
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class StopCacheDatabaseTests {

    private func makeTemporaryDatabasePath() -> String {
        let tempDir = FileManager.default.temporaryDirectory
        return tempDir.appendingPathComponent("test_stop_cache_\(UUID().uuidString).sqlite").path
    }

    private func cleanupDatabase(at path: String) {
        try? FileManager.default.removeItem(atPath: path)
        try? FileManager.default.removeItem(atPath: path + "-wal")
        try? FileManager.default.removeItem(atPath: path + "-shm")
    }

    // MARK: - In-Memory Initialization

    @Test func `InMemory initialization executes all migrations`() throws {
        let database = try StopCacheDatabase(inMemory: true)

        let tables = try database.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }

        #expect(tables.contains("cachedStop"))
        #expect(tables.contains("cachedRoute"))
        #expect(tables.contains("regionStopSync"))
        #expect(tables.contains("grdb_migrations"))
    }

    // MARK: - Persistent Initialization & Schema Integrity

    @Test func `Persistent initialization creates file and indexes`() throws {
        let path = makeTemporaryDatabasePath()
        defer { cleanupDatabase(at: path) }

        _ = try StopCacheDatabase(databasePath: path)
        #expect(FileManager.default.fileExists(atPath: path))

        // Open again to verify re-migration is a no-op and safe
        let database = try StopCacheDatabase(databasePath: path)

        let indexes = try database.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        }

        #expect(indexes.contains("idx_cachedStop_location"))
        #expect(indexes.contains("idx_cachedStop_lastUpdated"))
        #expect(indexes.contains("idx_cachedStop_name"))
        #expect(indexes.contains("idx_cachedStop_code"))
        #expect(indexes.contains("idx_cachedStop_code_nocase"))
        #expect(indexes.contains("idx_cachedRoute_lastUpdated"))
        #expect(indexes.contains("idx_cachedStopSync_location"))
        #expect(indexes.contains("idx_cachedStopSync_name"))
        #expect(indexes.contains("idx_cachedStopSync_code"))
        #expect(indexes.contains("idx_cachedStopSync_code_nocase"))
    }

    // MARK: - Corrupted Database Auto-Recovery

    @Test func `Corrupted database file is automatically deleted and recreated`() throws {
        let path = makeTemporaryDatabasePath()
        defer { cleanupDatabase(at: path) }

        // Write non-SQLite garbage bytes
        let garbage = Data("This is definitely not an SQLite database file.".utf8)
        try garbage.write(to: URL(fileURLWithPath: path))
        #expect(FileManager.default.fileExists(atPath: path))

        // Initializing StopCacheDatabase should catch corruption, delete, and recreate
        let database = try StopCacheDatabase(databasePath: path)

        let tables = try database.dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }

        #expect(tables.contains("cachedStop"))
        #expect(tables.contains("cachedRoute"))
        #expect(tables.contains("regionStopSync"))
    }

    // MARK: - Stepwise Migration Verification

    @Test func `Stepwise migration through v1, v2, v3, and v4`() throws {
        let path = makeTemporaryDatabasePath()
        defer { cleanupDatabase(at: path) }

        let v1Db = try StopCacheDatabase(databasePath: path, migratingUpTo: "v1_createCachedStops")
        let v1Columns = try v1Db.dbQueue.read { try $0.columns(in: "cachedStop").map(\.name) }
        #expect(v1Columns.contains("wheelchairBoarding"))
        #expect(v1Columns.contains("routeIDs"))
        #expect(!v1Columns.contains("stopData"))

        let v2Db = try StopCacheDatabase(databasePath: path, migratingUpTo: "v2_stopDataBlob")
        let v2Columns = try v2Db.dbQueue.read { try $0.columns(in: "cachedStop").map(\.name) }
        #expect(v2Columns.contains("stopData"))
        #expect(!v2Columns.contains("wheelchairBoarding"))
        #expect(!v2Columns.contains("name"))

        let v4Db = try StopCacheDatabase(databasePath: path, migratingUpTo: "v4_stagedRegionStopSync")
        let v4Columns = try v4Db.dbQueue.read { try $0.columns(in: "cachedStop").map(\.name) }
        #expect(v4Columns.contains("stopData"))
        #expect(v4Columns.contains("name"))
        #expect(v4Columns.contains("code"))

        let tables = try v4Db.dbQueue.read {
            try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(tables.contains("cachedStopSync"))
        #expect(tables.contains("cachedRouteSync"))
        let syncColumns = try v4Db.dbQueue.read { try $0.columns(in: "regionStopSync").map(\.name) }
        #expect(syncColumns.contains("publishedSyncID"))
    }

    @Test func `Upgrading from v4 to v5 creates code and name indexes without losing data`() throws {
        let path = makeTemporaryDatabasePath()
        defer { cleanupDatabase(at: path) }

        let v4Db = try StopCacheDatabase(databasePath: path, migratingUpTo: "v4_stagedRegionStopSync")
        let v4Indexes = try v4Db.dbQueue.read {
            try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        }
        #expect(!v4Indexes.contains("idx_cachedStopSync_name"))
        #expect(!v4Indexes.contains("idx_cachedStopSync_code"))
        #expect(!v4Indexes.contains("idx_cachedStop_code_nocase"))
        #expect(!v4Indexes.contains("idx_cachedStopSync_code_nocase"))

        try v4Db.dbQueue.write { db in
            let now = Date().timeIntervalSince1970
            try db.execute(
                sql: "INSERT INTO cachedStop (id, regionId, latitude, longitude, lastUpdated, stopData, name, code) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                arguments: ["1_main", 1, 47.6, -122.3, now, Data("{}".utf8), "Main Stop", "75401"]
            )
            try db.execute(
                sql: "INSERT INTO cachedStopSync (syncID, id, regionId, latitude, longitude, lastUpdated, stopData, name, code) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                arguments: ["sync_v4", "1_staged", 1, 47.6, -122.3, now, Data("{}".utf8), "Staged Stop", "75402"]
            )
        }

        let v5Db = try StopCacheDatabase(databasePath: path)
        let v5Indexes = try v5Db.dbQueue.read {
            try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        }
        #expect(v5Indexes.contains("idx_cachedStopSync_name"))
        #expect(v5Indexes.contains("idx_cachedStopSync_code"))
        #expect(v5Indexes.contains("idx_cachedStop_code_nocase"))
        #expect(v5Indexes.contains("idx_cachedStopSync_code_nocase"))

        let (mainCount, stagedCount, mainPlan, stagedPlan) = try v5Db.dbQueue.read { db in
            let mainCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cachedStop WHERE id = '1_main'")
            let stagedCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE id = '1_staged'")
            let mainPlan = try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN SELECT * FROM cachedStop WHERE regionId = ? AND code LIKE ? ESCAPE '\\' ORDER BY code COLLATE NOCASE ASC, id ASC",
                arguments: [1, "754%"]
            ).compactMap { $0["detail"] as String? }.joined(separator: " ")
            let stagedPlan = try Row.fetchAll(
                db,
                sql: "EXPLAIN QUERY PLAN SELECT * FROM cachedStopSync WHERE syncID = ? AND regionId = ? AND code LIKE ? ESCAPE '\\' ORDER BY code COLLATE NOCASE ASC, id ASC",
                arguments: ["sync_v4", 1, "754%"]
            ).compactMap { $0["detail"] as String? }.joined(separator: " ")
            return (mainCount, stagedCount, mainPlan, stagedPlan)
        }
        #expect(mainCount == 1)
        #expect(stagedCount == 1)
        #expect(mainPlan.contains("idx_cachedStop_code_nocase"))
        #expect(stagedPlan.contains("idx_cachedStopSync_code_nocase"))
    }
}
