//
//  RouteSpotlightIndexerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import CoreSpotlight
import Foundation
import GRDB
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class RouteSpotlightIndexerTests: OBATestCase {

    private let puget = Fixtures.pugetSoundRegion
    private let tampa = Fixtures.tampaRegion

    private func route(_ id: RouteID, _ shortName: String, description: String? = nil) throws -> Route {
        try RouteEntityMappingTests.makeRoute(id: id, shortName: shortName, description: description)
    }

    private func entityID(_ routeID: RouteID, in region: Region) -> String {
        RouteEntityMapping.identifier(regionID: region.regionIdentifier, routeID: routeID)
    }

    private func makeStop(_ id: StopID, routes: [Route] = [], in region: Region) -> Stop {
        let stop = Stop(id: id, name: "Stop \(id)", code: id, location: CLLocation(latitude: 47.6, longitude: -122.3), regionIdentifier: region.regionIdentifier)
        stop.routes = routes
        return stop
    }

    /// A trip bookmark on `route`, at a stop that serves it. `Bookmark` takes
    /// its route only from an arrival, so this sets the trip keys on a stop
    /// bookmark's encoding.
    private func tripBookmark(on route: Route, in region: Region) throws -> Bookmark {
        let stop = makeStop("\(region.regionIdentifier)_stop_\(route.id)", routes: [route], in: region)
        let plain = Bookmark(name: "\(route.displayName) to Downtown", regionIdentifier: region.regionIdentifier, stop: stop)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        json["routeID"] = route.id
        json["routeShortName"] = route.displayName
        json["tripHeadsign"] = "Downtown"
        let bookmark = try JSONDecoder().decode(Bookmark.self, from: JSONSerialization.data(withJSONObject: json))
        try #require(bookmark.isTripBookmark)
        return bookmark
    }

    /// Filled before the indexer exists, because adding a bookmark posts
    /// `.bookmarksDidChange`, which the indexer answers.
    private func makeStore(_ bookmarks: [Bookmark] = []) -> UserDefaultsStore {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        for bookmark in bookmarks {
            store.add(bookmark)
        }
        return store
    }

    /// Caches `routes` as the map and a region sync do: as a stop's routes.
    private func makeCache(_ routes: [Route], region: Region) throws -> StopCacheRepository {
        let cache = StopCacheRepository(database: try StopCacheDatabase(inMemory: true))
        cache.saveStops([makeStop("\(region.regionIdentifier)_cached", routes: routes, in: region)], regionId: region.regionIdentifier)
        return cache
    }

    // MARK: - Launch helpers

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400

    /// Every indexer in a test shares the suite's `userDefaults`, so a new one
    /// sees what an earlier one remembered, as the next launch would.
    private func makeIndexer(_ index: any RouteEntityIndexing, store: UserDataStore, cache: StopCacheRepository? = nil, region: Region, now: Date, batchSize: Int = 1_000) -> RouteSpotlightIndexer {
        RouteSpotlightIndexer(index: index, userDataStore: store, routeCache: cache, userDefaults: userDefaults, currentRegion: { region }, isIndexingAvailable: { true }, now: { now }, batchSize: batchSize)
    }

    /// Runs a replace of `region` to the end at `date`, as an earlier launch,
    /// region change or sync would have.
    private func finishReplace(of region: Region, store: UserDataStore, at date: Date) async {
        let indexer = makeIndexer(FakeRouteIndex(), store: store, region: region, now: date)
        indexer.replaceAll()
        _ = await indexer.currentRun?.result
        // The run records itself through a weak reference to the indexer.
        withExtendedLifetime(indexer) {}
    }

    /// Launches a new indexer at `date` and returns what it did to the index.
    private func launch(in region: Region, store: UserDataStore, cache: StopCacheRepository? = nil, at date: Date) async -> [FakeRouteIndex.Call] {
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, cache: cache, region: region, now: date)
        indexer.indexOrReplace()
        _ = await indexer.currentRun?.result
        withExtendedLifetime(indexer) {}
        return await index.log
    }

    // MARK: - Replace

    /// 1_44 has two trip bookmarks and is cached too, so it is indexed once, at
    /// 2. A stop bookmark adds no route, and Tampa's trip bookmark is left out.
    @Test func `Replace clears, then indexes trip-bookmark routes at 2 and the other cached routes at 1, each once`() async throws {
        let route44 = try route("1_44", "44", description: "Ballard - Montlake")
        let route8 = try route("1_8", "8")
        let route10 = try route("1_10", "10")
        let store = makeStore([
            try tripBookmark(on: route44, in: puget),
            Bookmark(name: "Home", regionIdentifier: puget.regionIdentifier, stop: makeStop("1_home", routes: [route10], in: puget)),
            try tripBookmark(on: route44, in: puget),
            try tripBookmark(on: try route("0_7", "7"), in: tampa)
        ])
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, cache: try makeCache([route8, route44, route10], region: puget), region: puget, now: start)

        indexer.replaceAll()
        _ = await indexer.currentRun?.result

        #expect(await index.log == [
            .deleteAll,
            .index([entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_10", in: puget), entityID("1_8", in: puget)], priority: 1)
        ])
        #expect(await index.indexed.flatMap { $0.entities }.map(\.title) == ["44", "10", "8"])
        #expect(await index.indexed.first?.entities.first?.subtitle == "Ballard - Montlake")
    }

    @Test func `Cached routes are indexed in pages`() async throws {
        let ids = ["1_c1", "1_c2", "1_c3", "1_c4", "1_c5"]
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: makeStore(), cache: try makeCache(try ids.map { try route($0, $0) }, region: puget), region: puget, now: start, batchSize: 2)

        indexer.replaceAll()
        _ = await indexer.currentRun?.result

        #expect(await index.log == [
            .deleteAll,
            .index([entityID("1_c1", in: puget), entityID("1_c2", in: puget)], priority: 1),
            .index([entityID("1_c3", in: puget), entityID("1_c4", in: puget)], priority: 1),
            .index([entityID("1_c5", in: puget)], priority: 1)
        ])
    }

    /// The last call is the positive control: without it, an empty
    /// `replaceAll()` would pass the first two checks.
    @Test func `Nothing happens without a region or without indexing, and both together do`() async throws {
        var region: Region?
        var available = true
        let index = FakeRouteIndex()
        let indexer = RouteSpotlightIndexer(index: index, userDataStore: makeStore(), routeCache: try makeCache([try route("1_44", "44")], region: puget), userDefaults: userDefaults, currentRegion: { region }, isIndexingAvailable: { available })

        indexer.replaceAll()
        #expect(indexer.currentRun == nil)

        region = puget
        available = false
        indexer.replaceAll()
        #expect(indexer.currentRun == nil)

        available = true
        indexer.replaceAll()
        _ = await indexer.currentRun?.result
        #expect(await index.log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 1)])
    }

    /// Indexing on top of a failed clear would mix the old entries with the new.
    @Test func `A failed clear indexes nothing`() async throws {
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: makeStore(), cache: try makeCache([try route("1_44", "44")], region: puget), region: puget, now: start)
        await index.failNextDelete()

        indexer.replaceAll()
        _ = await indexer.currentRun?.result

        #expect(await index.log == [.deleteAllFailed])
    }

    /// Puget's trip-bookmark batch is held while the region changes. The new
    /// run waits for it before deleting, and the old run stops instead of going
    /// on to Puget's cached routes.
    @Test(.timeLimit(.minutes(1))) func `A region switch mid-replace leaves only the new region`() async throws {
        var region = puget
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget), try tripBookmark(on: try route("0_7", "7"), in: tampa)])
        let index = FakeRouteIndex()
        let indexer = RouteSpotlightIndexer(index: index, userDataStore: store, routeCache: try makeCache([try route("1_8", "8")], region: puget), userDefaults: userDefaults, currentRegion: { region }, isIndexingAvailable: { true })

        await index.hold(next: .index)
        indexer.replaceAll()
        await index.waitUntilHolding()

        region = tampa
        indexer.replaceAll()
        await index.release()
        _ = await indexer.currentRun?.result

        #expect(await index.log == [
            .deleteAll,
            .index([entityID("1_44", in: puget)], priority: 2),
            .deleteAll,
            .index([entityID("0_7", in: tampa)], priority: 2)
        ])
    }

    /// Three replaces in a row: the middle one is cancelled while it waits,
    /// and stops before its delete instead of clearing the index again.
    @Test(.timeLimit(.minutes(1))) func `Rapid region switches skip the runs they replace`() async throws {
        var region = puget
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget), try tripBookmark(on: try route("0_7", "7"), in: tampa)])
        let index = FakeRouteIndex()
        let indexer = RouteSpotlightIndexer(index: index, userDataStore: store, routeCache: nil, userDefaults: userDefaults, currentRegion: { region }, isIndexingAvailable: { true })

        await index.hold(next: .deleteAll)
        indexer.replaceAll()
        await index.waitUntilHolding()

        region = tampa
        indexer.replaceAll()
        indexer.replaceAll()
        await index.release()
        _ = await indexer.currentRun?.result

        #expect(await index.log == [
            .deleteAll,
            .deleteAll,
            .index([entityID("0_7", in: tampa)], priority: 2)
        ])
    }

    // MARK: - Bookmarks

    @Test func `A new trip bookmark upserts the bookmarked routes at 2 without clearing`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, region: puget, now: start)

        store.add(try tripBookmark(on: try route("1_8", "8"), in: puget))
        await poll(until: { indexer.currentRun != nil }, timeout: .seconds(30), "The bookmark change never reached the indexer")
        _ = await indexer.currentRun?.result

        #expect(await index.log == [.index([entityID("1_44", in: puget), entityID("1_8", in: puget)], priority: 2)])
    }

    /// Without the drop, 1_44 would keep priority 2 until the next replace.
    @Test func `A route that loses its trip bookmark drops to 1`() async throws {
        let route44 = try route("1_44", "44")
        let store = makeStore([try tripBookmark(on: route44, in: puget), try tripBookmark(on: try route("1_8", "8"), in: puget)])
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, region: puget, now: start)
        indexer.replaceAll()
        let replace = indexer.currentRun
        _ = await replace?.result

        store.delete(bookmark: try #require(store.bookmarks.first { $0.routeID == "1_44" }))
        await poll(until: { indexer.currentRun != replace }, timeout: .seconds(30), "The bookmark change never reached the indexer")
        _ = await indexer.currentRun?.result

        #expect(await index.log == [
            .deleteAll,
            .index([entityID("1_44", in: puget), entityID("1_8", in: puget)], priority: 2),
            .index([entityID("1_8", in: puget)], priority: 2),
            .index([entityID("1_44", in: puget)], priority: 1)
        ])
    }

    /// 1_44 keeps priority 2 through its trip bookmark once it's no longer saved.
    /// 1_8 has no other bookmark, so it drops.
    @Test func `Saving a route indexes it at 2, and deleting it drops it to 1 unless a trip bookmark keeps it`() async throws {
        let route44 = try route("1_44", "44")
        let store = makeStore([try tripBookmark(on: route44, in: puget)])
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, region: puget, now: start)
        let saved = try [("1_44", "44"), ("1_8", "8")].map { try SavedRoutesStoreTests.makeSavedRoute($0.0, region: puget.regionIdentifier, shortName: $0.1) }

        func afterNextRun(_ change: () -> Void) async {
            let previous = indexer.currentRun
            change()
            await poll(until: { indexer.currentRun != previous }, timeout: .seconds(30), "The change never reached the indexer")
            _ = await indexer.currentRun?.result
        }
        await afterNextRun { store.add(savedRoute: saved[0]) }
        await afterNextRun { store.add(savedRoute: saved[1]) }
        await afterNextRun { store.delete(savedRoute: saved[0]) }
        await afterNextRun { store.delete(savedRoute: saved[1]) }

        #expect(await index.log == [
            .index([entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_8", in: puget), entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_8", in: puget), entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_8", in: puget)], priority: 1)
        ])
    }

    /// The replace took its snapshot before 1_8 was bookmarked. Run beside it,
    /// the upsert would land before the replace's delete and 1_8 would be lost.
    @Test(.timeLimit(.minutes(1))) func `A bookmark change during a replace runs after it`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, region: puget, now: start)

        await index.hold(next: .deleteAll)
        indexer.replaceAll()
        let replace = indexer.currentRun
        await index.waitUntilHolding()

        store.add(try tripBookmark(on: try route("1_8", "8"), in: puget))
        await poll(until: { indexer.currentRun != replace }, timeout: .seconds(30), "The bookmark change never reached the indexer")
        await index.release()
        _ = await indexer.currentRun?.result

        #expect(await index.log == [
            .deleteAll,
            .index([entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_44", in: puget), entityID("1_8", in: puget)], priority: 2)
        ])
    }

    // MARK: - Launch

    @Test func `A relaunch in the region last replaced keeps Spotlight full`() async throws {
        let route44 = try route("1_44", "44")
        let store = makeStore([try tripBookmark(on: route44, in: puget)])
        await finishReplace(of: puget, store: store, at: start)

        let log = await launch(in: puget, store: store, cache: try makeCache([route44, try route("1_8", "8")], region: puget), at: start.addingTimeInterval(day))

        #expect(log == [
            .index([entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_8", in: puget)], priority: 1)
        ])
    }

    @Test func `A first launch, with no replace remembered, clears first`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])

        let log = await launch(in: puget, store: store, at: start)

        #expect(log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2)])
    }

    /// The other region's routes are still in Spotlight, so indexing on top
    /// would mix the two.
    @Test func `A launch in another region than the last replace clears first`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])
        await finishReplace(of: tampa, store: store, at: start)

        let log = await launch(in: puget, store: store, at: start.addingTimeInterval(day))

        #expect(log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2)])
    }

    /// The routes keep their own record. Sharing the stops' would let a launch
    /// skip clearing routes that were never replaced.
    @Test func `A finished stop replace doesn't stand in for a route replace`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])
        let stopIndexer = StopSpotlightIndexer(index: FakeStopIndex(), userDataStore: store, stopCache: nil, userDefaults: userDefaults, currentRegion: { self.puget }, isIndexingAvailable: { true }, now: { self.start })
        stopIndexer.replaceAll()
        _ = await stopIndexer.currentRun?.result
        withExtendedLifetime(stopIndexer) {}

        let log = await launch(in: puget, store: store, at: start.addingTimeInterval(day))

        #expect(log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2)])
    }

    /// The failed replace comes after one that finished, so only forgetting the
    /// last replace when a new one starts makes the next launch clear.
    @Test func `A launch after a failed clear clears again`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])
        await finishReplace(of: puget, store: store, at: start)

        let failing = FakeRouteIndex()
        await failing.failNextDelete()
        let indexer = makeIndexer(failing, store: store, region: puget, now: start.addingTimeInterval(3_600))
        indexer.replaceAll()
        _ = await indexer.currentRun?.result
        #expect(await failing.log == [.deleteAllFailed])

        let log = await launch(in: puget, store: store, at: start.addingTimeInterval(2 * 3_600))

        #expect(log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2)])
    }

    /// The first replace is held at its last batch while a second one, which
    /// fails, cancels it. Released, the first finishes its work, but it was
    /// cancelled, so it must not record itself over the second one's start.
    @Test(.timeLimit(.minutes(1))) func `A replace cancelled at its last batch is redone on the next launch`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, region: puget, now: start)

        await index.hold(next: .index)
        indexer.replaceAll()
        await index.waitUntilHolding()
        await index.failNextDelete()
        indexer.replaceAll()
        await index.release()
        _ = await indexer.currentRun?.result
        withExtendedLifetime(indexer) {}
        #expect(await index.log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2), .deleteAllFailed])

        let log = await launch(in: puget, store: store, at: start.addingTimeInterval(day))

        #expect(log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2)])
    }

    /// Both sides of the boundary, each after its own replace, so the first
    /// launch can't affect the second.
    @Test func `A launch a week after the last replace clears first`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])

        await finishReplace(of: puget, store: store, at: start)
        let justUnderAWeek = await launch(in: puget, store: store, at: start.addingTimeInterval(7 * day - 1))
        #expect(justUnderAWeek == [.index([entityID("1_44", in: puget)], priority: 2)])

        await finishReplace(of: puget, store: store, at: start)
        let aWeek = await launch(in: puget, store: store, at: start.addingTimeInterval(7 * day))
        #expect(aWeek == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2)])
    }

    /// A replace dated after the launch, from a clock set back since, isn't
    /// recent: its age is unknown.
    @Test func `A launch dated before the last replace clears first`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])
        await finishReplace(of: puget, store: store, at: start)

        let log = await launch(in: puget, store: store, at: start.addingTimeInterval(-1))

        #expect(log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2)])
    }

    /// Only a replace removes stale routes, so a launch that kept the index
    /// mustn't push the next replace back.
    @Test func `A launch that keeps the index doesn't restart the week`() async throws {
        let store = makeStore([try tripBookmark(on: try route("1_44", "44"), in: puget)])
        await finishReplace(of: puget, store: store, at: start)

        let midweek = await launch(in: puget, store: store, at: start.addingTimeInterval(3 * day))
        #expect(midweek == [.index([entityID("1_44", in: puget)], priority: 2)])

        let log = await launch(in: puget, store: store, at: start.addingTimeInterval(7 * day))

        #expect(log == [.deleteAll, .index([entityID("1_44", in: puget)], priority: 2)])
    }

    // MARK: - Re-index requests (iOS 27)

    /// 1_10 is cached here but asked for in Tampa, so it is skipped, as are a
    /// route that left the app and an id that doesn't parse.
    @Test func `Re-indexing some routes indexes each one asked for at its tier, without clearing`() async throws {
        let route44 = try route("1_44", "44")
        let store = makeStore([try tripBookmark(on: route44, in: puget)])
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, cache: try makeCache([route44, try route("1_8", "8"), try route("1_10", "10")], region: puget), region: puget, now: start)

        try await indexer.reindex(.routes([
            entityID("1_44", in: puget),
            entityID("1_8", in: puget),
            entityID("1_10", in: tampa),
            entityID("1_gone", in: puget),
            "not_a_route"
        ]))

        #expect(await index.log == [
            .index([entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_8", in: puget)], priority: 1)
        ])
    }

    @Test func `Re-indexing every route replaces`() async throws {
        let route44 = try route("1_44", "44")
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: makeStore([try tripBookmark(on: route44, in: puget)]), cache: try makeCache([route44, try route("1_8", "8")], region: puget), region: puget, now: start)

        try await indexer.reindex(.all)

        #expect(await index.log == [
            .deleteAll,
            .index([entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_8", in: puget)], priority: 1)
        ])
    }

    /// On a Spotlight launch, the request's replace forgets the last one, so
    /// a region sync finishing meanwhile replaces again and cancels it. That
    /// replace clears the index again, so the request must wait for its refill.
    @Test(.timeLimit(.minutes(1))) func `Re-indexing every route waits for a sync's replace that cancels it`() async throws {
        let route44 = try route("1_44", "44")
        let store = makeStore([try tripBookmark(on: route44, in: puget)])
        await finishReplace(of: puget, store: store, at: start)
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: store, cache: try makeCache([route44, try route("1_8", "8")], region: puget), region: puget, now: start.addingTimeInterval(day))

        await index.hold(next: .index)
        let request = Task {
            try await indexer.reindex(.all)
            return await index.log
        }
        await index.waitUntilHolding()
        indexer.indexOrReplace()
        await index.release()
        let logWhenRequestReturned = try await request.value

        #expect(logWhenRequestReturned == [
            .deleteAll,
            .index([entityID("1_44", in: puget)], priority: 2),
            .deleteAll,
            .index([entityID("1_44", in: puget)], priority: 2),
            .index([entityID("1_8", in: puget)], priority: 1)
        ])
    }

    /// Nothing else re-indexes these routes, so Spotlight has to hear of it.
    @Test func `Re-indexing some routes throws when indexing them fails`() async throws {
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: makeStore(), cache: try makeCache([try route("1_8", "8")], region: puget), region: puget, now: start)
        await index.failNextIndex()

        await #expect(throws: FakeRouteIndex.IndexFailed.self) { try await indexer.reindex(.routes([entityID("1_8", in: puget)])) }
        #expect(await index.log == [.indexFailed([entityID("1_8", in: puget)], priority: 1)])
    }

    // MARK: - Failed cache reads

    /// Breaks every later read of the cache's routes, as a failing database would.
    private func breakRouteReads(of cache: StopCacheRepository) throws {
        try cache.database.dbQueue.write { db in
            try db.drop(table: "cachedRoute")
        }
    }

    private func hasRouteTable(in cache: StopCacheRepository) async throws -> Bool {
        try await cache.database.dbQueue.read { db in
            try db.tableExists("cachedRoute")
        }
    }

    /// The first page is indexed, then the read of the second fails. Read as the
    /// end of the cache, that would leave a cleared index holding one page and
    /// record the replace as finished.
    @Test func `A cache read that fails partway through a replace fails the run and isn't recorded`() async throws {
        let ids = ["1_c1", "1_c2", "1_c3", "1_c4", "1_c5"]
        let cache = try makeCache(try ids.map { try route($0, $0) }, region: puget)
        let store = makeStore()
        let index = FakeRouteIndex()
        let breaking = BreakingRouteIndex(index, breaking: cache)
        let indexer = makeIndexer(breaking, store: store, cache: cache, region: puget, now: start, batchSize: 2)

        indexer.replaceAll()
        let result = await indexer.currentRun?.result
        withExtendedLifetime(indexer) {}

        guard case .failure = result else {
            Issue.record("The run finished although a cache read failed.")
            return
        }
        // The failure came from the read of the second page, not from the break itself.
        let hasTable = try await hasRouteTable(in: cache)
        #expect(!hasTable)
        #expect(await index.log == [
            .deleteAll,
            .index([entityID("1_c1", in: puget), entityID("1_c2", in: puget)], priority: 1)
        ])

        // The replace wasn't recorded, so the next launch clears again.
        let log = await launch(in: puget, store: store, at: start.addingTimeInterval(3_600))

        #expect(log == [.deleteAll])
    }

    /// Spotlight is asking for the index to be rebuilt, so it has to hear that it wasn't.
    @Test func `Re-indexing every route throws when a cache read fails partway through`() async throws {
        let ids = ["1_c1", "1_c2", "1_c3", "1_c4", "1_c5"]
        let cache = try makeCache(try ids.map { try route($0, $0) }, region: puget)
        let index = FakeRouteIndex()
        let breaking = BreakingRouteIndex(index, breaking: cache)
        let indexer = makeIndexer(breaking, store: makeStore(), cache: cache, region: puget, now: start, batchSize: 2)

        await #expect(throws: (any Error).self) { try await indexer.reindex(.all) }
        // The break took effect, so the error came from the read of the second page.
        let hasTable = try await hasRouteTable(in: cache)
        #expect(!hasTable)
        #expect(await index.log == [
            .deleteAll,
            .index([entityID("1_c1", in: puget), entityID("1_c2", in: puget)], priority: 1)
        ])
    }

    @Test func `Re-indexing some routes throws when the cache read fails`() async throws {
        let index = FakeRouteIndex()
        let cache = try makeCache([try route("1_8", "8")], region: puget)
        let indexer = makeIndexer(index, store: makeStore(), cache: cache, region: puget, now: start)
        try breakRouteReads(of: cache)

        await #expect(throws: (any Error).self) { try await indexer.reindex(.routes([entityID("1_8", in: puget)])) }
        #expect(await index.log == [])
    }

    /// Installs `indexer` as the one Spotlight's requests reach, for `body` only.
    private func withCurrentIndexer(_ indexer: RouteSpotlightIndexer?, _ body: () async throws -> Void) async rethrows {
        let previous = RouteSpotlightIndexer.current
        RouteSpotlightIndexer.current = indexer
        defer { RouteSpotlightIndexer.current = previous }
        try await body()
    }

    /// The system keeps the app alive only until the query returns, so it must
    /// return after the replace. The delete is held until the replace has
    /// started, so a query that returned early reads an empty log.
    @available(iOS 27.0, *)
    @Test(.timeLimit(.minutes(1))) func `Spotlight's request to re-index every route returns once the replace has finished`() async throws {
        let route44 = try route("1_44", "44")
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: makeStore([try tripBookmark(on: route44, in: puget)]), cache: try makeCache([route44, try route("1_8", "8")], region: puget), region: puget, now: start)

        try await withCurrentIndexer(indexer) {
            await index.hold(next: .deleteAll)
            let query = Task {
                try await RouteEntityQuery().reindexAllEntities(indexDescription: CSSearchableIndexDescription())
                return await index.log
            }
            await index.waitUntilHolding()
            await index.release()
            let logWhenQueryReturned = try await query.value

            #expect(logWhenQueryReturned == [
                .deleteAll,
                .index([entityID("1_44", in: puget)], priority: 2),
                .index([entityID("1_8", in: puget)], priority: 1)
            ])
        }
    }

    @available(iOS 27.0, *)
    @Test(.timeLimit(.minutes(1))) func `Spotlight's request to re-index some routes returns once they are indexed`() async throws {
        let route44 = try route("1_44", "44")
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: makeStore([try tripBookmark(on: route44, in: puget)]), cache: try makeCache([route44, try route("1_8", "8")], region: puget), region: puget, now: start)

        try await withCurrentIndexer(indexer) {
            await index.hold(next: .index)
            let query = Task {
                try await RouteEntityQuery().reindexEntities(for: [entityID("1_8", in: puget), entityID("1_44", in: puget)], indexDescription: CSSearchableIndexDescription())
                return await index.log
            }
            await index.waitUntilHolding()
            await index.release()
            let logWhenQueryReturned = try await query.value

            #expect(logWhenQueryReturned == [
                .index([entityID("1_44", in: puget)], priority: 2),
                .index([entityID("1_8", in: puget)], priority: 1)
            ])
        }
    }

    /// Reporting success would tell Spotlight the routes are indexed when nothing ran.
    @available(iOS 27.0, *)
    @Test func `Spotlight's request fails before the app has started indexing routes`() async {
        await withCurrentIndexer(nil) {
            await #expect(throws: RouteSpotlightIndexer.NotStarted.self) {
                try await RouteEntityQuery().reindexAllEntities(indexDescription: CSSearchableIndexDescription())
            }
        }
    }

    // MARK: - Application

    /// A region change is where the previous region's routes leave Spotlight.
    /// The first replace makes a refresh skip the clear, so calling
    /// `indexOrReplace()` there instead would fail this too.
    @Test func `A region change replaces the route index`() async throws {
        let app = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name))
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: app.userDataStore, cache: try makeCache([try route("1_44", "44")], region: puget), region: puget, now: start)
        app.routeSpotlightIndexer = indexer
        indexer.replaceAll()
        _ = await indexer.currentRun?.result

        app.regionsService(app.regionsService, updatedRegion: puget)
        _ = await indexer.currentRun?.result

        let indexed = FakeRouteIndex.Call.index([entityID("1_44", in: puget)], priority: 1)
        #expect(await index.log == [.deleteAll, indexed, .deleteAll, indexed])
    }

    /// A sync of the current region adds its routes without emptying
    /// Spotlight. Another region's sync is ignored; the second call is the
    /// positive control.
    @Test func `A sync of the current region indexes its routes without clearing Spotlight`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        app.regionsService.currentRegion = puget
        let index = FakeRouteIndex()
        let indexer = makeIndexer(index, store: app.userDataStore, cache: try makeCache([try route("1_44", "44")], region: puget), region: puget, now: start)
        app.routeSpotlightIndexer = indexer
        indexer.replaceAll()
        let replace = indexer.currentRun
        _ = await replace?.result

        app.regionStopSyncWroteStops(regionID: tampa.regionIdentifier)
        #expect(indexer.currentRun == replace)

        app.regionStopSyncWroteStops(regionID: puget.regionIdentifier)
        _ = await indexer.currentRun?.result
        let indexed = FakeRouteIndex.Call.index([entityID("1_44", in: puget)], priority: 1)
        #expect(await index.log == [.deleteAll, indexed, indexed])
    }

    // MARK: - Entity

    /// Spotlight may search only the title, so the number and where the
    /// route goes are keywords too.
    @Test func `A route's number and where it goes are Spotlight keywords`() throws {
        let entity = RouteEntityMapping.entity(for: try route("1_44", "44", description: "Ballard - Montlake"), regionID: 1)
        #expect(entity.attributeSet.keywords == ["44", "Ballard - Montlake"])

        let bare = RouteEntity(regionID: 1, routeID: "1_44", name: nil, shortName: nil, summary: nil, agencyName: nil)
        #expect(bare.attributeSet.keywords?.isEmpty ?? true)
    }
}

/// Passes every call to `index`, and once the first batch is indexed breaks
/// `cache`'s route reads, so the read for the next page throws: a read that
/// fails partway through a replace.
private nonisolated struct BreakingRouteIndex: RouteEntityIndexing {
    let wrapped: FakeRouteIndex
    let cache: StopCacheRepository

    init(_ index: FakeRouteIndex, breaking cache: StopCacheRepository) {
        self.wrapped = index
        self.cache = cache
    }

    func deleteAll() async throws {
        try await wrapped.deleteAll()
    }

    func index(_ entities: [RouteEntity], priority: Int) async throws {
        try await wrapped.index(entities, priority: priority)
        guard await wrapped.indexed.count == 1 else { return }
        try await cache.database.dbQueue.write { db in
            try db.drop(table: "cachedRoute")
        }
    }
}
