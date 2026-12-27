//
//  RegionStopSyncServiceTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import GRDB
import Synchronization
import Testing
@testable import OBAKitCore

// swiftlint:disable force_try

@Suite(.serialized)
final class RegionStopSyncServiceTests {
    private let database = try! StopCacheDatabase(inMemory: true)
    private lazy var repository = StopCacheRepository(database: database)
    private let clock = SendableBox(Date(timeIntervalSince1970: 1_790_000_000))
    private let earlier = Date(timeIntervalSince1970: 1_789_000_000)

    private func makeService(batchSize: Int = 500) -> RegionStopSyncService {
        let clock = clock
        return RegionStopSyncService(repository: repository, appVersion: "26.5", now: { clock.value }, batchSize: batchSize)
    }

    private func stop(_ id: StopID) -> Stop {
        Stop(id: id, name: "Stop \(id)", code: id, location: CLLocation(latitude: 27.95, longitude: -82.46), regionIdentifier: 1)
    }

    private func stops(_ ids: StopID...) -> Result<StopsForAgencyResult, any Error> {
        .success(.stops(ids.map(stop), etag: nil, lastModified: nil))
    }

    private func error(_ statusCode: Int, _ contentType: String) -> Result<StopsForAgencyResult, any Error> {
        let response = HTTPURLResponse(url: URL(string: "https://www.example.com")!, statusCode: statusCode, httpVersion: "2", headerFields: ["Content-Type": contentType])!
        return .failure(statusCode == 404 ? APIError.requestNotFound(response) : APIError.requestFailure(response))
    }

    private func cachedIDs(region: Int = 1) throws -> [String] {
        repository.stops(regionId: region, after: nil, limit: 10_000).stops.map(\.id)
    }

    @Test func `A complete sync writes every agency, deletes what the server dropped, and records it`() async throws {
        try repository.writeSyncedStops([stop("1_dropped")], regionId: 1, syncedAt: earlier)
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": stops("1_a", "1_b"), "2": stops("2_c")])

        let wroteStops = await makeService().sync(regionID: 1, using: fetcher)

        #expect(wroteStops)
        #expect(try cachedIDs() == ["1_a", "1_b", "2_c"])
        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.outcome == .complete)
        #expect(state.lastSuccessAt == clock.value)
        #expect(state.etag == nil)
        #expect(await fetcher.calls == ["agencies", "config", "stops 1", "stops 2"])
    }

    /// maglev answers an agency with no stops with `200 []`: still a complete sync.
    @Test func `An agency with no stops still completes`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": stops("1_a"), "2": stops()])

        await makeService().sync(regionID: 1, using: fetcher)

        #expect(try cachedIDs() == ["1_a"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .complete)
    }

    /// Every agency answering `[]` is likelier a server problem than a region
    /// with no stops, so the stops the map cached stay.
    @Test func `Every agency answering with no stops deletes nothing`() async throws {
        try repository.writeSyncedStops([stop("1_kept")], regionId: 1, syncedAt: earlier)
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": stops(), "2": stops()])

        let wroteStops = await makeService().sync(regionID: 1, using: fetcher)

        #expect(!wroteStops)
        #expect(try cachedIDs() == ["1_kept"])
    }

    @Test func `An HTML page from the first agency records unsupported and writes nothing`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": error(404, "text/html;charset=utf-8"), "2": stops("2_c")])

        await makeService().sync(regionID: 1, using: fetcher)

        #expect(try cachedIDs().isEmpty)
        #expect(try repository.syncState(regionId: 1)?.outcome == .unsupported)
        #expect(await fetcher.calls == ["agencies", "config", "stops 1"])
    }

    /// A later agency failing can't mean the endpoint is missing. What arrived
    /// is kept, and nothing is deleted on partial information.
    @Test func `A later agency failing makes the sync partial and deletes nothing`() async throws {
        try repository.writeSyncedStops([stop("1_kept")], regionId: 1, syncedAt: earlier)
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": stops("1_a"), "2": error(429, "application/json")])

        let wroteStops = await makeService().sync(regionID: 1, using: fetcher)

        #expect(wroteStops)
        #expect(try cachedIDs() == ["1_a", "1_kept"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .partial)
    }

    @Test func `Every agency failing records a failure that keeps the last success`() async throws {
        try repository.saveSyncState(RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: earlier, lastSuccessAt: earlier, etag: nil, appVersion: "26.5"))
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": error(404, "application/json")])

        await makeService().sync(regionID: 1, using: fetcher)

        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.outcome == .failed)
        #expect(state.lastSuccessAt == earlier)
    }

    /// The request never leaves the device on Low Data Mode, and the next agency
    /// would be refused the same way, so the sync stops and retries later.
    @Test func `Low Data Mode stops the sync at the first agency`() async throws {
        let constrained = URLError(.notConnectedToInternet, userInfo: [NSURLErrorNetworkUnavailableReasonKey: URLError.NetworkUnavailableReason.constrained.rawValue])
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": .failure(constrained), "2": stops("2_c")])

        await makeService().sync(regionID: 1, using: fetcher)

        #expect(await fetcher.calls == ["agencies", "config", "stops 1"])
        #expect(try cachedIDs().isEmpty)
        #expect(try repository.syncState(regionId: 1)?.outcome == .failed)
    }

    /// Treating no agencies as a complete sync would delete every cached stop.
    @Test func `A server listing no agencies fails without deleting anything`() async throws {
        try repository.writeSyncedStops([stop("1_kept")], regionId: 1, syncedAt: earlier)
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: [], answers: [:])

        await makeService().sync(regionID: 1, using: fetcher)

        #expect(try cachedIDs() == ["1_kept"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .failed)
    }

    @Test func `A maglev region with several agencies is skipped before any stops are fetched`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], maglev: true, answers: ["1": stops("1_a"), "2": stops("2_a")])

        await makeService().sync(regionID: 1, using: fetcher)

        #expect(try cachedIDs().isEmpty)
        #expect(try repository.syncState(regionId: 1)?.outcome == .skippedMultiAgency)
        #expect(await fetcher.calls == ["agencies", "config"])
    }

    /// The next day's check sends the stored fingerprint, and a 304 confirms the
    /// cache without writing anything.
    @Test func `A maglev region keeps its ETag and checks it the next day`() async throws {
        let first = FakeStopsForAgencyFetcher(agencyIDs: ["1"], maglev: true, answers: ["1": .success(.stops([stop("1_a")], etag: "3f9a", lastModified: nil))])
        await makeService().sync(regionID: 1, using: first)
        let firstSync = clock.value
        #expect(try repository.syncState(regionId: 1)?.etag == "3f9a")

        clock.value = clock.value.addingTimeInterval(86_400)
        let second = FakeStopsForAgencyFetcher(agencyIDs: ["1"], maglev: true, answers: ["1": .success(.notModified)])
        let wroteStops = await makeService().sync(regionID: 1, using: second)

        #expect(!wroteStops)
        #expect(await second.calls == ["agencies", "config", "stops 1 if-none-match 3f9a"])
        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.outcome == .complete)
        #expect(state.lastAttemptAt == clock.value)
        #expect(state.lastSuccessAt == firstSync)
        #expect(try cachedIDs() == ["1_a"])
    }

    /// A 304 writes no rows, so it can't stand in for the weekly full sync: the
    /// rows would keep their first stamp until the 30-day purge deleted them.
    @Test func `Daily 304s still leave a full sync every week`() async throws {
        let first = FakeStopsForAgencyFetcher(agencyIDs: ["1"], maglev: true, answers: ["1": .success(.stops([stop("1_a")], etag: "3f9a", lastModified: nil))])
        await makeService().sync(regionID: 1, using: first)
        let firstSync = clock.value

        for _ in 1...6 {
            clock.value = clock.value.addingTimeInterval(86_400)
            let daily = FakeStopsForAgencyFetcher(agencyIDs: ["1"], maglev: true, answers: ["1": .success(.notModified)])
            await makeService().sync(regionID: 1, using: daily)
            #expect(await daily.calls.last == "stops 1 if-none-match 3f9a")
        }

        clock.value = clock.value.addingTimeInterval(86_400)
        let weekly = FakeStopsForAgencyFetcher(agencyIDs: ["1"], maglev: true, answers: ["1": .success(.stops([stop("1_a")], etag: "3f9a", lastModified: nil))])
        await makeService().sync(regionID: 1, using: weekly)

        #expect(await weekly.calls == ["agencies", "config", "stops 1"])
        // Restamped, so the purge 31 days after the first sync keeps it.
        repository.deleteStopsOlderThan(firstSync.addingTimeInterval(86_400), regionId: 1)
        #expect(try cachedIDs() == ["1_a"])
    }

    @Test func `A region that isn't due makes no request`() async throws {
        let yesterday = clock.value.addingTimeInterval(-86_400)
        try repository.saveSyncState(RegionStopSyncState(regionId: 1, outcome: .complete, lastAttemptAt: yesterday, lastSuccessAt: yesterday, etag: nil, appVersion: "26.5"))
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": stops("1_a")])

        let wroteStops = await makeService().sync(regionID: 1, using: fetcher)

        #expect(!wroteStops)
        #expect(await fetcher.calls.isEmpty)
    }

    @Test func `A large agency is written in batches`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": stops("1_1", "1_2", "1_3", "1_4", "1_5")])

        await makeService(batchSize: 2).sync(regionID: 1, using: fetcher)

        #expect(try cachedIDs() == ["1_1", "1_2", "1_3", "1_4", "1_5"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .complete)
    }

    /// The second agency's answer arrives after the sync was cancelled, as after
    /// a region switch: the fetched first agency is not visible because the
    /// complete sync has not committed yet.
    @Test(.timeLimit(.minutes(1))) func `A cancelled sync writes nothing more and records nothing`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": stops("1_a"), "2": stops("2_late")])
        await fetcher.hold(agency: "2")
        let service = makeService()
        let sync = Task { await service.sync(regionID: 1, using: fetcher) }

        await fetcher.waitUntilHolding()
        sync.cancel()
        await fetcher.release()

        #expect(await !sync.value)
        #expect(try cachedIDs().isEmpty)
        #expect(try repository.syncState(regionId: 1) == nil)
    }

    @Test func `A retry after cancellation commits each duplicate stop once`() async throws {
        let firstFetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: [
            "1": stops("1_a", "1_duplicate"),
            "2": stops("1_duplicate", "2_b")
        ])
        await firstFetcher.hold(agency: "2")
        let service = makeService(batchSize: 1)
        let cancelledSync = Task { await service.sync(regionID: 1, using: firstFetcher) }

        await firstFetcher.waitUntilHolding()
        cancelledSync.cancel()
        await firstFetcher.release()
        #expect(await !cancelledSync.value)
        #expect(try cachedIDs().isEmpty)

        let retryFetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: [
            "1": stops("1_a", "1_duplicate"),
            "2": stops("1_duplicate", "2_b")
        ])
        #expect(await service.sync(regionID: 1, using: retryFetcher))
        #expect(try cachedIDs() == ["1_a", "1_duplicate", "2_b"])
    }

    @Test func `A database error during a later batch cleans up earlier staged batches and preserves original rows`() async throws {
        try repository.writeSyncedStops([stop("original")], regionId: 1, syncedAt: earlier)
        #expect(try cachedIDs() == ["original"])

        try await database.dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_staged_stop_batch
                BEFORE INSERT ON cachedStopSync
                WHEN NEW.id = '1_error'
                BEGIN
                    SELECT RAISE(ABORT, 'database error during later batch');
                END
                """)
        }
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": stops("1_first", "1_error")])
        let wroteStops = await makeService(batchSize: 1).sync(regionID: 1, using: fetcher)
        try await database.dbQueue.write { db in
            try db.execute(sql: "DROP TRIGGER fail_staged_stop_batch")
        }

        #expect(!wroteStops)
        #expect(try cachedIDs() == ["original"])
        let stagedCount = try await database.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE regionId = 1")
        }
        #expect(stagedCount == 0)
        #expect(try repository.syncState(regionId: 1)?.outcome == .failed)
    }

    @Test func `A later staged batch failure preserves the previous snapshot`() async throws {
        let initialFetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": stops("old")])
        let service = makeService(batchSize: 1)
        #expect(await service.sync(regionID: 1, using: initialFetcher))
        let initialSyncID = try #require(try repository.syncState(regionId: 1)?.publishedSyncID)
        #expect(try cachedIDs() == ["old"])

        clock.value = clock.value.addingTimeInterval(86_400 * 7)

        try await database.dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_staged_stop_insert
                BEFORE INSERT ON cachedStopSync
                WHEN NEW.id = '1_fail'
                BEGIN
                    SELECT RAISE(ABORT, 'forced staged write failure');
                END
                """)
        }
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": stops("1_good", "1_fail")])
        let wroteStops = await service.sync(regionID: 1, using: fetcher)
        try await database.dbQueue.write { db in
            try db.execute(sql: "DROP TRIGGER fail_staged_stop_insert")
        }

        #expect(!wroteStops)
        #expect(try cachedIDs() == ["old"])
        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.outcome == .failed)
        #expect(state.publishedSyncID == initialSyncID)
    }

    @Test func `A partial sync carries over staged stops from the previous published snapshot`() async throws {
        let initialFetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: [
            "1": stops("1_a"),
            "2": stops("2_b")
        ])
        let service = makeService()
        #expect(await service.sync(regionID: 1, using: initialFetcher))
        let initialSyncID = try #require(try repository.syncState(regionId: 1)?.publishedSyncID)
        #expect(try cachedIDs() == ["1_a", "2_b"])

        clock.value = clock.value.addingTimeInterval(86_400 * 7)

        let partialFetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: [
            "1": stops("1_updated"),
            "2": error(429, "application/json")
        ])
        #expect(await service.sync(regionID: 1, using: partialFetcher))
        let partialState = try #require(try repository.syncState(regionId: 1))
        #expect(partialState.outcome == .partial)
        #expect(partialState.publishedSyncID != initialSyncID)
        #expect(try cachedIDs() == ["1_a", "1_updated", "2_b"])

        let oldStagedCount = try await database.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE syncID = ?", arguments: [initialSyncID])
        }
        #expect(oldStagedCount == 0)
    }

    @Test func `A server listing no agencies preserves existing published syncID`() async throws {
        let initialFetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": stops("1_kept")])
        let service = makeService()
        #expect(await service.sync(regionID: 1, using: initialFetcher))
        let initialSyncID = try #require(try repository.syncState(regionId: 1)?.publishedSyncID)

        clock.value = clock.value.addingTimeInterval(86_400 * 7)

        let emptyFetcher = FakeStopsForAgencyFetcher(agencyIDs: [], answers: [:])
        let wroteStops = await service.sync(regionID: 1, using: emptyFetcher)

        #expect(!wroteStops)
        #expect(try cachedIDs() == ["1_kept"])
        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.outcome == .failed)
        #expect(state.publishedSyncID == initialSyncID)
    }

    /// URLSession fails a cancelled request with URLError.cancelled rather than
    /// CancellationError. That's still a cancelled sync, not a failed agency.
    @Test(.timeLimit(.minutes(1))) func `A request URLSession cancelled records nothing`() async throws {
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": stops("1_a"), "2": stops("2_c")])
        await fetcher.hold(agency: "2", failingWith: URLError(.cancelled))
        let service = makeService()
        let sync = Task { await service.sync(regionID: 1, using: fetcher) }

        await fetcher.waitUntilHolding()
        sync.cancel()
        await fetcher.release()
        await sync.value

        #expect(try cachedIDs().isEmpty)
        #expect(try repository.syncState(regionId: 1) == nil)
    }

    /// The map saves stops while a sync runs. They're newer than the sync's
    /// start, so its sweep keeps them even though the server didn't list them.
    @Test(.timeLimit(.minutes(1))) func `Stops the map saves during a sync survive its sweep`() async throws {
        clock.value = Date()
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: ["1": stops("1_a"), "2": stops("2_c")])
        await fetcher.hold(agency: "2")
        let service = makeService()
        let sync = Task { await service.sync(regionID: 1, using: fetcher) }

        await fetcher.waitUntilHolding()
        repository.saveStops([stop("1_map")], regionId: 1)
        await fetcher.release()
        await sync.value

        #expect(try cachedIDs() == ["1_a", "1_map", "2_c"])
        #expect(try repository.syncState(regionId: 1)?.outcome == .complete)
    }

    @Test func `A partial first sync after upgrade preserves the failed agency's legacy stops`() async throws {
        try repository.writeSyncedStops([stop("1_a"), stop("2_legacy")], regionId: 1, syncedAt: earlier)
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: [
            "1": stops("1_a"),
            "2": error(429, "application/json")
        ])

        let wroteStops = await makeService().sync(regionID: 1, using: fetcher)

        #expect(wroteStops)
        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.outcome == .partial)
        #expect(state.publishedSyncID != nil)
        #expect(try cachedIDs() == ["1_a", "2_legacy"])
    }

    @Test func `A complete sync publication failure discards staged stops and preserves previous snapshot`() async throws {
        let initialFetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": stops("old")])
        let service = makeService()
        #expect(await service.sync(regionID: 1, using: initialFetcher))
        let initialSyncID = try #require(try repository.syncState(regionId: 1)?.publishedSyncID)
        #expect(try cachedIDs() == ["old"])

        clock.value = clock.value.addingTimeInterval(86_400 * 7)

        try await database.dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_complete_publish_insert
                BEFORE INSERT ON regionStopSync
                WHEN NEW.outcome = 'complete'
                BEGIN
                    SELECT RAISE(ABORT, 'forced complete publication failure');
                END;
                CREATE TRIGGER fail_complete_publish_update
                BEFORE UPDATE ON regionStopSync
                WHEN NEW.outcome = 'complete'
                BEGIN
                    SELECT RAISE(ABORT, 'forced complete publication failure');
                END;
                """)
        }
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1"], answers: ["1": stops("new_1", "new_2")])
        let wroteStops = await service.sync(regionID: 1, using: fetcher)
        try await database.dbQueue.write { db in
            try db.execute(sql: """
                DROP TRIGGER fail_complete_publish_insert;
                DROP TRIGGER fail_complete_publish_update;
                """)
        }

        #expect(!wroteStops)
        #expect(try cachedIDs() == ["old"])
        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.publishedSyncID == initialSyncID)

        let stagedStopsFailedCount = try await database.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE regionId = 1 AND syncID != ?", arguments: [initialSyncID])
        }
        #expect(stagedStopsFailedCount == 0)

        let stagedRoutesFailedCount = try await database.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cachedRouteSync WHERE regionId = 1 AND syncID != ?", arguments: [initialSyncID])
        }
        #expect(stagedRoutesFailedCount == 0)
    }

    @Test func `A partial sync publication failure discards staged stops and preserves previous snapshot`() async throws {
        let initialFetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: [
            "1": stops("1_a"),
            "2": stops("2_b")
        ])
        let service = makeService()
        #expect(await service.sync(regionID: 1, using: initialFetcher))
        let initialSyncID = try #require(try repository.syncState(regionId: 1)?.publishedSyncID)
        #expect(try cachedIDs() == ["1_a", "2_b"])

        clock.value = clock.value.addingTimeInterval(86_400 * 7)

        try await database.dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_partial_publish_insert
                BEFORE INSERT ON regionStopSync
                WHEN NEW.outcome = 'partial'
                BEGIN
                    SELECT RAISE(ABORT, 'forced partial publication failure');
                END;
                CREATE TRIGGER fail_partial_publish_update
                BEFORE UPDATE ON regionStopSync
                WHEN NEW.outcome = 'partial'
                BEGIN
                    SELECT RAISE(ABORT, 'forced partial publication failure');
                END;
                """)
        }
        let fetcher = FakeStopsForAgencyFetcher(agencyIDs: ["1", "2"], answers: [
            "1": stops("1_updated"),
            "2": error(429, "application/json")
        ])
        let wroteStops = await service.sync(regionID: 1, using: fetcher)
        try await database.dbQueue.write { db in
            try db.execute(sql: """
                DROP TRIGGER fail_partial_publish_insert;
                DROP TRIGGER fail_partial_publish_update;
                """)
        }

        #expect(!wroteStops)
        #expect(try cachedIDs() == ["1_a", "2_b"])
        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.publishedSyncID == initialSyncID)

        let stagedStopsFailedCount = try await database.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cachedStopSync WHERE regionId = 1 AND syncID != ?", arguments: [initialSyncID])
        }
        #expect(stagedStopsFailedCount == 0)

        let stagedRoutesFailedCount = try await database.dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cachedRouteSync WHERE regionId = 1 AND syncID != ?", arguments: [initialSyncID])
        }
        #expect(stagedRoutesFailedCount == 0)
    }

    // MARK: - Conditional Sync (ETag / Last-Modified) via MockDataLoader

    private func makeRESTService(dataLoader: MockDataLoader, regionID: Int = 1) -> RESTAPIService {
        let config = APIServiceConfiguration(
            baseURL: URL(string: "https://www.example.com")!,
            apiKey: "TEST",
            uuid: "test-uuid",
            appVersion: "26.5",
            regionIdentifier: regionID
        )
        return RESTAPIService(config, dataLoader: dataLoader, retryPolicy: .disabled)
    }

    private func mockResponse(
        on dataLoader: MockDataLoader,
        path: String,
        data: Data,
        statusCode: Int = 200,
        headers: [String: String] = [:],
        onRequest: (@Sendable (URLRequest) -> Void)? = nil
    ) {
        let baseURL = URL(string: "https://www.example.com")!
        var fields = ["Content-Type": "application/json", "Content-Length": String(data.count)]
        fields.merge(headers) { _, new in new }
        let response = HTTPURLResponse(url: baseURL, statusCode: statusCode, httpVersion: "2", headerFields: fields)!
        dataLoader.mock(response: MockDataResponse(data: data, urlResponse: response, error: nil) { request in
            guard request.url?.path.contains(path) ?? false else { return false }
            onRequest?(request)
            return true
        })
    }

    private func emptyAgenciesPayload(ids: [String]) throws -> Data {
        let entries = ids.map { id in
            """
            {"agencyId":"\(id)","lat":27.95,"latSpan":0.1,"lon":-82.46,"lonSpan":0.1}
            """
        }.joined(separator: ",")
        let json = """
        {"code":200,"currentTime":1790000000000,"data":{"limitExceeded":false,"list":[\(entries)],"references":{"agencies":[],"routes":[],"situations":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """
        return Data(json.utf8)
    }

    private func stopPayload(id: String, name: String) -> Data {
        let json = """
        {"code":200,"currentTime":1790000000000,"data":{"limitExceeded":false,"list":[{"code":"\(id)","direction":"N","id":"\(id)","lat":27.95,"locationType":0,"lon":-82.46,"name":"\(name)","routeIds":[],"wheelchairBoarding":"UNKNOWN"}],"references":{"agencies":[],"routes":[],"situations":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """
        return Data(json.utf8)
    }

    @Test func `MockDataLoader verifies conditional headers per agency, 304 refreshes timestamp without DB churn, and 200 replaces ETag atomically`() async throws {
        let dataLoader = MockDataLoader(testName: "conditional-sync")
        let restService = makeRESTService(dataLoader: dataLoader)
        let service = makeService()

        let agenciesData = try emptyAgenciesPayload(ids: ["agency_a", "agency_b"])
        let configJavaData = Fixtures.loadData(file: "config-java.json")
        let stopsADataV1 = stopPayload(id: "agency_a_1", name: "Stop A1")
        let stopsBDataV1 = stopPayload(id: "agency_b_1", name: "Stop B1")

        let initialRequests = Mutex<[String: URLRequest]>([:])
        mockResponse(on: dataLoader, path: "/api/where/agencies-with-coverage.json", data: agenciesData)
        mockResponse(on: dataLoader, path: "/api/where/config.json", data: configJavaData)
        mockResponse(
            on: dataLoader,
            path: "/api/where/stops-for-agency/agency_a.json",
            data: stopsADataV1,
            headers: ["ETag": "\"etag-a-1\"", "Last-Modified": "Mon, 01 Jan 2024 00:00:00 GMT"]
        ) { req in initialRequests.withLock { $0["agency_a"] = req } }
        mockResponse(
            on: dataLoader,
            path: "/api/where/stops-for-agency/agency_b.json",
            data: stopsBDataV1,
            headers: ["ETag": "\"etag-b-1\"", "Last-Modified": "Tue, 02 Jan 2024 00:00:00 GMT"]
        ) { req in initialRequests.withLock { $0["agency_b"] = req } }

        // 1. Initial sync sends no conditional headers and persists per-(region, agency) validators.
        #expect(await service.sync(regionID: 1, using: restService))
        let firstSyncTime = clock.value
        let firstState = try #require(try repository.syncState(regionId: 1))
        let firstSyncID = try #require(firstState.publishedSyncID)
        #expect(firstState.etag == "\"etag-a-1\"")
        #expect(firstState.lastModified == "Mon, 01 Jan 2024 00:00:00 GMT")
        #expect(firstState.agencyValidators["agency_a"] == AgencySyncValidator(etag: "\"etag-a-1\"", lastModified: "Mon, 01 Jan 2024 00:00:00 GMT"))
        #expect(firstState.agencyValidators["agency_b"] == AgencySyncValidator(etag: "\"etag-b-1\"", lastModified: "Tue, 02 Jan 2024 00:00:00 GMT"))
        #expect(initialRequests.withLock { $0["agency_a"]?.value(forHTTPHeaderField: "If-None-Match") } == nil)
        #expect(initialRequests.withLock { $0["agency_b"]?.value(forHTTPHeaderField: "If-Modified-Since") } == nil)
        #expect(try cachedIDs() == ["agency_a_1", "agency_b_1"])

        // 2. Re-sync after 1 day sends If-None-Match and If-Modified-Since for each agency; 304 refreshes lastAttemptAt with zero stop/route DB churn.
        clock.value = clock.value.addingTimeInterval(86_400)
        dataLoader.removeMappedResponses()
        let resyncRequests = Mutex<[String: URLRequest]>([:])
        mockResponse(on: dataLoader, path: "/api/where/agencies-with-coverage.json", data: agenciesData)
        mockResponse(on: dataLoader, path: "/api/where/config.json", data: configJavaData)
        mockResponse(on: dataLoader, path: "/api/where/stops-for-agency/agency_a.json", data: Data(), statusCode: 304) { req in
            resyncRequests.withLock { $0["agency_a"] = req }
        }
        mockResponse(on: dataLoader, path: "/api/where/stops-for-agency/agency_b.json", data: Data(), statusCode: 304) { req in
            resyncRequests.withLock { $0["agency_b"] = req }
        }

        let stopTableObserver = StopTableWriteObserver()
        database.dbQueue.add(transactionObserver: stopTableObserver)

        let wroteOn304 = await service.sync(regionID: 1, using: restService)
        #expect(!wroteOn304)
        #expect(stopTableObserver.stopOrRouteEvents == 0)

        let capturedA = try #require(resyncRequests.withLock { $0["agency_a"] })
        let capturedB = try #require(resyncRequests.withLock { $0["agency_b"] })
        #expect(capturedA.value(forHTTPHeaderField: "If-None-Match") == "\"etag-a-1\"")
        #expect(capturedA.value(forHTTPHeaderField: "If-Modified-Since") == "Mon, 01 Jan 2024 00:00:00 GMT")
        #expect(capturedB.value(forHTTPHeaderField: "If-None-Match") == "\"etag-b-1\"")
        #expect(capturedB.value(forHTTPHeaderField: "If-Modified-Since") == "Tue, 02 Jan 2024 00:00:00 GMT")

        let stateAfter304 = try #require(try repository.syncState(regionId: 1))
        #expect(stateAfter304.outcome == .complete)
        #expect(stateAfter304.lastAttemptAt == clock.value)
        #expect(stateAfter304.lastSuccessAt == firstSyncTime)
        #expect(stateAfter304.publishedSyncID == firstSyncID)
        #expect(stateAfter304.agencyValidators == firstState.agencyValidators)

        // 3. Re-sync another day later with 200 OK replaces ETag, Last-Modified, and stops atomically.
        clock.value = clock.value.addingTimeInterval(86_400)
        dataLoader.removeMappedResponses()
        mockResponse(on: dataLoader, path: "/api/where/agencies-with-coverage.json", data: agenciesData)
        mockResponse(on: dataLoader, path: "/api/where/config.json", data: configJavaData)
        mockResponse(
            on: dataLoader,
            path: "/api/where/stops-for-agency/agency_a.json",
            data: stopPayload(id: "agency_a_2", name: "Stop A2"),
            headers: ["ETag": "\"etag-a-2\"", "Last-Modified": "Wed, 03 Jan 2024 00:00:00 GMT"]
        )
        mockResponse(
            on: dataLoader,
            path: "/api/where/stops-for-agency/agency_b.json",
            data: stopPayload(id: "agency_b_2", name: "Stop B2"),
            headers: ["ETag": "\"etag-b-2\""]
        )

        #expect(await service.sync(regionID: 1, using: restService))
        let stateAfter200 = try #require(try repository.syncState(regionId: 1))
        #expect(stateAfter200.outcome == .complete)
        #expect(stateAfter200.lastAttemptAt == clock.value)
        #expect(stateAfter200.lastSuccessAt == clock.value)
        #expect(stateAfter200.publishedSyncID != firstSyncID)
        #expect(stateAfter200.etag == "\"etag-a-2\"")
        #expect(stateAfter200.lastModified == "Wed, 03 Jan 2024 00:00:00 GMT")
        #expect(stateAfter200.agencyValidators["agency_a"] == AgencySyncValidator(etag: "\"etag-a-2\"", lastModified: "Wed, 03 Jan 2024 00:00:00 GMT"))
        #expect(stateAfter200.agencyValidators["agency_b"] == AgencySyncValidator(etag: "\"etag-b-2\"", lastModified: nil))
        #expect(try cachedIDs() == ["agency_a_2", "agency_b_2"])
    }

    @Test func `A failed 200 publication keeps previous ETag and Last-Modified intact`() async throws {
        let initial = FakeStopsForAgencyFetcher(
            agencyIDs: ["1"],
            answers: ["1": .success(.stops([stop("1_v1")], etag: "\"v1\"", lastModified: "Mon, 01 Jan 2024 00:00:00 GMT"))]
        )
        let service = makeService()
        #expect(await service.sync(regionID: 1, using: initial))

        clock.value = clock.value.addingTimeInterval(86_400)
        try await database.dbQueue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER fail_etag_replace_update
                BEFORE UPDATE ON regionStopSync
                WHEN NEW.outcome = 'complete'
                BEGIN
                    SELECT RAISE(ABORT, 'forced publish abort');
                END
                """)
        }

        let updated = FakeStopsForAgencyFetcher(
            agencyIDs: ["1"],
            answers: ["1": .success(.stops([stop("1_v2")], etag: "\"v2\"", lastModified: "Tue, 02 Jan 2024 00:00:00 GMT"))]
        )
        #expect(await !service.sync(regionID: 1, using: updated))
        try await database.dbQueue.write { db in
            try db.execute(sql: "DROP TRIGGER fail_etag_replace_update")
        }

        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.etag == "\"v1\"")
        #expect(state.lastModified == "Mon, 01 Jan 2024 00:00:00 GMT")
        #expect(state.agencyValidators["1"] == AgencySyncValidator(etag: "\"v1\"", lastModified: "Mon, 01 Jan 2024 00:00:00 GMT"))
        #expect(try cachedIDs() == ["1_v1"])
    }

    @Test func `Mixed multi-agency 304 and 200 carries over unchanged agency stops and updates modified agency validator`() async throws {
        let first = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2"],
            answers: [
                "1": .success(.stops([stop("1_a")], etag: "\"1-v1\"", lastModified: nil)),
                "2": .success(.stops([stop("2_b")], etag: "\"2-v1\"", lastModified: nil))
            ]
        )
        let service = makeService()
        #expect(await service.sync(regionID: 1, using: first))

        clock.value = clock.value.addingTimeInterval(86_400)
        let second = FakeStopsForAgencyFetcher(
            agencyIDs: ["1", "2"],
            answers: [
                "1": .success(.notModified),
                "2": .success(.stops([stop("2_c")], etag: "\"2-v2\"", lastModified: nil))
            ]
        )
        #expect(await service.sync(regionID: 1, using: second))
        #expect(await second.calls == [
            "agencies",
            "config",
            "stops 1 if-none-match \"1-v1\"",
            "stops 2 if-none-match \"2-v1\""
        ])
        #expect(try cachedIDs() == ["1_a", "2_b", "2_c"])

        let state = try #require(try repository.syncState(regionId: 1))
        #expect(state.agencyValidators["1"] == AgencySyncValidator(etag: "\"1-v1\"", lastModified: nil))
        #expect(state.agencyValidators["2"] == AgencySyncValidator(etag: "\"2-v2\"", lastModified: nil))
    }
}

private final class StopTableWriteObserver: TransactionObserver, @unchecked Sendable {
    private let count = Mutex(0)
    private let watchedTables: Set<String> = ["cachedStop", "cachedStopSync", "cachedRoute", "cachedRouteSync"]

    var stopOrRouteEvents: Int {
        count.withLock { $0 }
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        watchedTables.contains(eventKind.tableName)
    }

    func databaseDidChange(with event: DatabaseEvent) {
        if watchedTables.contains(event.tableName) {
            count.withLock { $0 += 1 }
        }
    }

    func databaseDidCommit(_ db: Database) {}
    func databaseDidRollback(_ db: Database) {}
}

// swiftlint:enable force_try
