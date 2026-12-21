//
//  WatchBookmarkOfflineTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WatchBookmarkOfflineTests: OBATestCase {

    private func makeBookmark(id: UUID = UUID(), stopID: StopID = "1_11420") -> WatchBookmark {
        WatchBookmark(
            id: id,
            name: "15th & E Galer",
            regionIdentifier: 1,
            stopID: stopID,
            stopName: "15th Ave E & E Galer St",
            latitude: 47.632,
            longitude: -122.312,
            isFavorite: true
        )
    }

    private func makeArrival(minutesFromNow: TimeInterval, now: Date) throws -> ArrivalDeparture {
        var root = try #require(
            JSONSerialization.jsonObject(
                with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")
            ) as? [String: Any]
        )
        var dataSection = try #require(root["data"] as? [String: Any])
        var entry = try #require(dataSection["entry"] as? [String: Any])
        var arrivals = try #require(entry["arrivalsAndDepartures"] as? [[String: Any]])
        var first = try #require(arrivals.first)
        let targetMillis = Int64(now.addingTimeInterval(minutesFromNow * 60).timeIntervalSince1970 * 1000)
        for key in ["predictedArrivalTime", "predictedDepartureTime", "scheduledArrivalTime", "scheduledDepartureTime"] {
            first[key] = targetMillis
        }
        arrivals[0] = first
        entry["arrivalsAndDepartures"] = arrivals
        dataSection["entry"] = entry
        root["data"] = dataSection
        let body = try JSONSerialization.data(withJSONObject: root)
        let service = buildRESTService(dataLoader: MockDataLoader(testName: name))
        return try #require(service.decodeKeptBody(StopArrivals.self, from: body).entry.arrivalsAndDepartures.first)
    }

    @Test func `phase transitions loaded to loaded stale then offline and recovers on retry`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmarkID = UUID()
        let arrival = try makeArrival(minutesFromNow: 10, now: now)
        var tracker = WatchBookmarkOfflineStateTracker(maxRetainedOfflineFailures: 1)

        // 1. Live fetch -> loaded(stale: false)
        let liveBatch = WatchBookmarkDeparturesBatch(
            departures: [bookmarkID: WatchBookmarkDeparture(arrival: arrival)],
            totalStopCount: 1,
            failedStopCount: 0,
            offlineStopCount: 0
        )
        let liveEval = tracker.evaluate(batch: liveBatch, now: now)
        #expect(liveEval.status == .loaded(stale: false, updatedAt: now))
        #expect(liveEval.departures[bookmarkID]?.arrival?.tripID == arrival.tripID)

        // 2. First transient offline loss -> loaded(stale: true), last-good arrival retained.
        let offlineBatch = WatchBookmarkDeparturesBatch(
            departures: [:],
            totalStopCount: 1,
            failedStopCount: 1,
            offlineStopCount: 1
        )
        let staleEval = tracker.evaluate(batch: offlineBatch, now: now.addingTimeInterval(60))
        #expect(staleEval.status == .loaded(stale: true, updatedAt: now))
        #expect(staleEval.departures[bookmarkID]?.arrival?.tripID == arrival.tripID)
        #expect(staleEval.departures[bookmarkID]?.savedAt == now)

        // 3. Consecutive offline loss -> transitions to offline.
        let offlineEval = tracker.evaluate(batch: offlineBatch, now: now.addingTimeInterval(120))
        #expect(offlineEval.status == .offline)
        #expect(offlineEval.departures.isEmpty)

        // 4. Retry succeeds -> recovers back to loaded(stale: false).
        let retryTime = now.addingTimeInterval(180)
        let recoveredEval = tracker.evaluate(batch: liveBatch, now: retryTime)
        #expect(recoveredEval.status == .loaded(stale: false, updatedAt: retryTime))
        #expect(recoveredEval.departures[bookmarkID]?.savedAt == nil)
    }

    @Test func `initial offline failure without cached departures transitions directly to offline`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = WatchBookmarkOfflineStateTracker()

        let offlineBatch = WatchBookmarkDeparturesBatch(
            departures: [:],
            totalStopCount: 2,
            failedStopCount: 2,
            offlineStopCount: 2
        )
        let eval = tracker.evaluate(batch: offlineBatch, now: now)
        #expect(eval.status == .offline)
        #expect(eval.departures.isEmpty)
    }

    @Test func `switching regions while offline does not show the old region's last live time`() throws {
        let liveNow = Date(timeIntervalSince1970: 1_700_000_000)
        let savedAt = liveNow.addingTimeInterval(-3_600)
        let offlineNow = liveNow.addingTimeInterval(60)
        let oldRegionArrival = try makeArrival(minutesFromNow: 10, now: liveNow)
        let savedArrival = try makeArrival(minutesFromNow: 15, now: offlineNow)
        let newRegionBookmarkID = UUID()

        let liveBatch = WatchBookmarkDeparturesBatch(
            departures: [UUID(): WatchBookmarkDeparture(arrival: oldRegionArrival)],
            totalStopCount: 1,
            failedStopCount: 0,
            offlineStopCount: 0
        )
        let savedBatch = WatchBookmarkDeparturesBatch(
            departures: [newRegionBookmarkID: WatchBookmarkDeparture(arrival: savedArrival, savedAt: savedAt)],
            totalStopCount: 1,
            failedStopCount: 1,
            offlineStopCount: 1,
            offlineBookmarkIDs: [newRegionBookmarkID]
        )

        var tracker = WatchBookmarkOfflineStateTracker()
        tracker.setRegion(1)
        _ = tracker.evaluate(batch: liveBatch, now: liveNow)

        // Same region: the last live time still applies.
        var sameRegion = tracker
        sameRegion.setRegion(1)
        #expect(sameRegion.evaluate(batch: savedBatch, now: offlineNow).status == .loaded(stale: true, updatedAt: liveNow))

        // New region: only its own saved time applies.
        tracker.setRegion(2)
        let eval = tracker.evaluate(batch: savedBatch, now: offlineNow)
        #expect(eval.status == .loaded(stale: true, updatedAt: savedAt))
        #expect(Set(eval.departures.keys) == [newRegionBookmarkID])
    }

    @Test func `batch loader reports offline stop count when network fails`() async {
        let loader = MockDataLoader(testName: name)
        loader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.notConnectedToInternet)
        ) { _ in true })
        let apiService = buildRESTService(dataLoader: loader)

        let bookmark = makeBookmark()
        let arrivalsLoader = BookmarkArrivalsLoader()
        var batches: [WatchBookmarkDeparturesBatch] = []
        for await batch in arrivalsLoader.nextDepartureBatchByWatchBookmark(for: [bookmark], using: apiService) {
            batches.append(batch)
        }

        #expect(batches.count == 1)
        #expect(batches[0].totalStopCount == 1)
        #expect(batches[0].failedStopCount == 1)
        #expect(batches[0].offlineStopCount == 1)
        #expect(batches[0].offlineBookmarkIDs == [bookmark.id])
        #expect(batches[0].allStopsFailedOffline)
    }

    @Test func `cold start while offline with saved fallback never stamps updatedAt with now`() throws {
        let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let pollNow = savedAt.addingTimeInterval(1_800)
        let bookmarkID = UUID()
        let savedArrival = try makeArrival(minutesFromNow: 15, now: pollNow)

        var tracker = WatchBookmarkOfflineStateTracker()
        let savedFallbackBatch = WatchBookmarkDeparturesBatch(
            departures: [bookmarkID: WatchBookmarkDeparture(arrival: savedArrival, savedAt: savedAt)],
            totalStopCount: 1,
            failedStopCount: 1,
            offlineStopCount: 1
        )
        let eval = tracker.evaluate(batch: savedFallbackBatch, now: pollNow)
        #expect(eval.status == .loaded(stale: true, updatedAt: savedAt))
    }

    @Test func `non offline partial failure treats live departures as fresh and advances updatedAt`() throws {
        let initialNow = Date(timeIntervalSince1970: 1_700_000_000)
        let pollNow = initialNow.addingTimeInterval(60)
        let liveBookmarkID = UUID()
        let failingBookmarkID = UUID()
        let liveArrival = try makeArrival(minutesFromNow: 15, now: pollNow)
        let priorArrival = try makeArrival(minutesFromNow: 20, now: pollNow)

        // Cold start: 1 of 2 stops fails with a non-offline error (e.g. 404/500), 1 returns live.
        var freshTracker = WatchBookmarkOfflineStateTracker()
        let coldPartialBatch = WatchBookmarkDeparturesBatch(
            departures: [liveBookmarkID: WatchBookmarkDeparture(arrival: liveArrival)],
            totalStopCount: 2,
            failedStopCount: 1,
            offlineStopCount: 0,
            firstFailureMessage: "HTTP 404"
        )
        let coldEval = freshTracker.evaluate(batch: coldPartialBatch, now: pollNow)
        #expect(coldEval.status == .loaded(stale: false, updatedAt: pollNow))
        #expect(coldEval.departures[liveBookmarkID]?.savedAt == nil)

        // Warm cache: stop 2 fails with a non-offline error after succeeding previously.
        // Live list remains non-stale, updatedAt advances to pollNow, and the non-offline
        // failing stop is dropped rather than mislabeled as "Offline, saved".
        var warmTracker = WatchBookmarkOfflineStateTracker()
        let initialBatch = WatchBookmarkDeparturesBatch(
            departures: [
                liveBookmarkID: WatchBookmarkDeparture(arrival: liveArrival),
                failingBookmarkID: WatchBookmarkDeparture(arrival: priorArrival)
            ],
            totalStopCount: 2,
            failedStopCount: 0,
            offlineStopCount: 0
        )
        _ = warmTracker.evaluate(batch: initialBatch, now: initialNow)

        let warmPartialEval = warmTracker.evaluate(batch: coldPartialBatch, now: pollNow)
        #expect(warmPartialEval.status == .loaded(stale: false, updatedAt: pollNow))
        #expect(warmPartialEval.departures[liveBookmarkID]?.savedAt == nil)
        #expect(warmPartialEval.departures[failingBookmarkID] == nil)

        // All stops returning non-offline errors after a good poll transition to .failed with no rows.
        let allServerErrorBatch = WatchBookmarkDeparturesBatch(
            departures: [:],
            totalStopCount: 2,
            failedStopCount: 2,
            offlineStopCount: 0,
            firstFailureMessage: "HTTP 500"
        )
        let allFailedEval = warmTracker.evaluate(batch: allServerErrorBatch, now: pollNow.addingTimeInterval(60))
        #expect(allFailedEval.status == .failed)
        #expect(allFailedEval.departures.isEmpty)
    }

    @Test func `offline partial failure shows stale banner and retains only offline bookmark`() throws {
        let initialNow = Date(timeIntervalSince1970: 1_700_000_000)
        let pollNow = initialNow.addingTimeInterval(60)
        let liveBookmarkID = UUID()
        let offlineBookmarkID = UUID()
        let serverErrorBookmarkID = UUID()
        let liveArrival = try makeArrival(minutesFromNow: 15, now: pollNow)
        let priorArrival = try makeArrival(minutesFromNow: 20, now: pollNow)

        var tracker = WatchBookmarkOfflineStateTracker()
        let initialBatch = WatchBookmarkDeparturesBatch(
            departures: [
                liveBookmarkID: WatchBookmarkDeparture(arrival: liveArrival),
                offlineBookmarkID: WatchBookmarkDeparture(arrival: priorArrival),
                serverErrorBookmarkID: WatchBookmarkDeparture(arrival: priorArrival)
            ],
            totalStopCount: 3,
            failedStopCount: 0,
            offlineStopCount: 0
        )
        _ = tracker.evaluate(batch: initialBatch, now: initialNow)

        let partialOfflineBatch = WatchBookmarkDeparturesBatch(
            departures: [liveBookmarkID: WatchBookmarkDeparture(arrival: liveArrival)],
            totalStopCount: 3,
            failedStopCount: 2,
            offlineStopCount: 1,
            offlineBookmarkIDs: [offlineBookmarkID],
            firstFailureMessage: "HTTP 500"
        )
        let eval = tracker.evaluate(batch: partialOfflineBatch, now: pollNow)
        #expect(eval.status == .loaded(stale: true, updatedAt: pollNow))
        #expect(eval.departures[liveBookmarkID]?.savedAt == nil)
        #expect(eval.departures[offlineBookmarkID]?.savedAt == initialNow)
        #expect(eval.departures[serverErrorBookmarkID] == nil)
    }

    @Test func `batch loader records offlineBookmarkIDs only for connectivity failures`() async {
        let offlineStopID: StopID = "1_11420"
        let serverErrorStopID: StopID = "1_75414"
        let loader = MockDataLoader(testName: name)
        loader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.notConnectedToInternet)
        ) { request in
            request.url?.path.contains(offlineStopID) == true
        })
        loader.mock(response: MockDataResponse(
            data: Data(),
            urlResponse: HTTPURLResponse(
                url: URL(string: "https://example.com")!,
                statusCode: 500,
                httpVersion: nil,
                headerFields: nil
            ),
            error: nil
        ) { request in
            request.url?.path.contains(serverErrorStopID) == true
        })
        let apiService = buildRESTService(dataLoader: loader)

        let offlineBookmark = makeBookmark(stopID: offlineStopID)
        let serverErrorBookmark = makeBookmark(stopID: serverErrorStopID)
        let arrivalsLoader = BookmarkArrivalsLoader()
        var batches: [WatchBookmarkDeparturesBatch] = []
        for await batch in arrivalsLoader.nextDepartureBatchByWatchBookmark(
            for: [offlineBookmark, serverErrorBookmark],
            using: apiService
        ) {
            batches.append(batch)
        }

        #expect(batches.count == 1)
        #expect(batches[0].totalStopCount == 2)
        #expect(batches[0].failedStopCount == 2)
        #expect(batches[0].offlineStopCount == 1)
        #expect(batches[0].offlineBookmarkIDs == [offlineBookmark.id])
    }

    @Test func `non connectivity server failure with empty departures transitions to failed`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = WatchBookmarkOfflineStateTracker()

        let serverErrorBatch = WatchBookmarkDeparturesBatch(
            departures: [:],
            totalStopCount: 1,
            failedStopCount: 1,
            offlineStopCount: 0,
            firstFailureMessage: "HTTP 500"
        )
        let eval = tracker.evaluate(batch: serverErrorBatch, now: now)
        #expect(eval.status == .failed)
        #expect(eval.departures.isEmpty)
    }
}
