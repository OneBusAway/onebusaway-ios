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

        // Partial failure where live stop returns a departure without savedAt on cold start -> updatedAt stays nil.
        var freshTracker = WatchBookmarkOfflineStateTracker()
        let partialBatch = WatchBookmarkDeparturesBatch(
            departures: [bookmarkID: WatchBookmarkDeparture(arrival: savedArrival)],
            totalStopCount: 2,
            failedStopCount: 1,
            offlineStopCount: 0
        )
        let partialEval = freshTracker.evaluate(batch: partialBatch, now: pollNow)
        #expect(partialEval.status == .loaded(stale: true, updatedAt: nil))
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
