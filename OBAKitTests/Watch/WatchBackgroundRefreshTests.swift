//
//  WatchBackgroundRefreshTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import Testing
@testable import OBAKitCore

@Suite("Watch Background Refresh Tests")
final class WatchBackgroundRefreshTests: OBATestCase {
    private let arrivalsPath = "/api/where/arrivals-and-departures-for-stop"
    private let schedulePath = "/api/where/schedule-for-stop"
    private let fixtureFile = "arrivals-and-departures-for-stop-1_75414.json"
    private let scheduleFixture = "schedule-for-stop_1_75403.json"

    private func makeBookmark(
        name: String,
        stopID: StopID = "1_75414",
        regionIdentifier: Int32 = 1,
        isFavorite: Bool,
        routeID: RouteID? = "1_100269",
        routeShortName: String? = "75",
        tripHeadsign: String? = "Northgate Lake City"
    ) -> WatchBookmark {
        WatchBookmark(
            id: UUID(),
            name: name,
            regionIdentifier: regionIdentifier,
            stopID: stopID,
            stopName: "Stop \(name)",
            latitude: 47.6,
            longitude: -122.3,
            isFavorite: isFavorite,
            routeID: routeID,
            routeShortName: routeShortName,
            tripHeadsign: tripHeadsign
        )
    }

    private func makeWatchAPIService(region: Region, dataLoader: URLDataLoader) -> RESTAPIService {
        RESTAPIService.standalone(
            region: region,
            apiKey: "TEST",
            appVersion: "26.5.0",
            uuid: UUID().uuidString,
            dataLoader: dataLoader
        )
    }

    private func arrivalsBody(departingInMinutes minutesFromNow: [Double], referenceNow: Date) throws -> Data {
        var root = try #require(JSONSerialization.jsonObject(with: Fixtures.loadData(file: fixtureFile)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        let template = try #require((entry["arrivalsAndDepartures"] as? [[String: Any]])?.first)
        let nowMS = referenceNow.timeIntervalSince1970 * 1000
        let baseSequence = template["stopSequence"] as? Int ?? 0
        entry["arrivalsAndDepartures"] = minutesFromNow.enumerated().map { index, minutes in
            var departure = template
            departure["stopSequence"] = baseSequence + index
            departure["tripId"] = "trip_\(index)"
            let departureMS = Int64(nowMS + minutes * 60 * 1000)
            departure["scheduledArrivalTime"] = departureMS
            departure["predictedArrivalTime"] = departureMS
            departure["scheduledDepartureTime"] = departureMS
            departure["predictedDepartureTime"] = departureMS
            return departure
        }
        data["entry"] = entry
        root["currentTime"] = Int64(nowMS)
        root["data"] = data
        return try JSONSerialization.data(withJSONObject: root)
    }

    // MARK: - Bookmark Prioritization

    @Test func `Target bookmark selection prioritizes favorites within active region and caps count`() {
        let fav1 = makeBookmark(name: "Fav 1", regionIdentifier: 1, isFavorite: true)
        let fav2 = makeBookmark(name: "Fav 2", regionIdentifier: 1, isFavorite: true)
        let fav3 = makeBookmark(name: "Fav 3", regionIdentifier: 1, isFavorite: true)
        let favOtherRegion = makeBookmark(name: "Other Region", regionIdentifier: 2, isFavorite: true)
        let regular1 = makeBookmark(name: "Regular 1", regionIdentifier: 1, isFavorite: false)
        let regular2 = makeBookmark(name: "Regular 2", regionIdentifier: 1, isFavorite: false)

        let selected = WatchBackgroundRefreshCoordinator.targetBookmarks(
            from: [regular1, favOtherRegion, fav1, regular2, fav2, fav3],
            regionIdentifier: 1,
            maxCount: 4
        )
        #expect(selected.map(\.name) == ["Fav 1", "Fav 2", "Fav 3", "Regular 1"])
    }

    // MARK: - App Group Persistence & Next Refresh Scheduling

    @Test func `Background refresh pre-fetches top favorites, persists cached arrivals to app group, and schedules next refresh window`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let savedArrivals = SavedArrivalsStore(directory: savedArrivalsDirectory)

        let dataLoader = MockDataLoader(testName: name)
        let responseBody = try arrivalsBody(departingInMinutes: [6], referenceNow: Date())
        dataLoader.mock(data: responseBody) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: scheduleFixture)) { [schedulePath] request in
            request.url?.path.contains(schedulePath) ?? false
        }

        let apiService = makeWatchAPIService(region: region, dataLoader: dataLoader)
        let scheduledDates = Mutex<[Date]>([])
        let loader = BookmarkArrivalsLoader(savedArrivals: savedArrivals, agencyTimeZoneProvider: .shared)

        let coordinator = WatchBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            clock: ContinuousClock(),
            now: { fixedNow },
            budgetDuration: .milliseconds(7500),
            refreshInterval: 15 * 60,
            maxPrefetchBookmarks: 4,
            fetchDepartures: { bookmarks, service, onUpdate in
                for await batch in loader.nextDepartureBatchByWatchBookmark(for: bookmarks, using: service) {
                    onUpdate(batch.departures)
                }
            },
            scheduleRefresh: { date, _ in
                scheduledDates.withLock { $0.append(date) }
            }
        )

        let favBookmark = makeBookmark(
            name: "75 Favorite",
            stopID: "1_75414",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )

        let outcome = await coordinator.performRefresh(
            bookmarks: [favBookmark],
            region: region,
            apiService: apiService
        )

        #expect(outcome.status == .completed)
        #expect(outcome.cachedBookmarkCount == 1)
        #expect(outcome.scheduledNextRefreshDate == fixedNow.addingTimeInterval(15 * 60))
        #expect(scheduledDates.withLock { $0 } == [fixedNow.addingTimeInterval(15 * 60)])

        let snapshot = try #require(WatchBackgroundArrivalsSnapshot.load(from: userDefaults))
        #expect(snapshot.regionIdentifier == region.regionIdentifier)
        #expect(snapshot.updatedAt == fixedNow)
        #expect(snapshot.departures.count == 1)
        #expect(snapshot.departures.first?.bookmarkID == favBookmark.id)
        #expect(snapshot.departures.first?.stopID == "1_75414")
        #expect(snapshot.departures.first?.routeShortName == "75")
        #expect(savedArrivals.load(kind: .arrivals, stopID: "1_75414", regionID: region.regionIdentifier) != nil)
    }

    // MARK: - Strict Runtime Budget & Cancellation Enforcement

    @Test func `Slow refresh terminates early at 7.5s, cancels fetch, persists partial cache, and reschedules`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let apiService = makeWatchAPIService(region: region, dataLoader: MockDataLoader(testName: name))
        let testClock = TestClock()
        let scheduledDates = Mutex<[Date]>([])
        let fetchCancelled = Mutex(false)
        let partialStarted = AsyncStream<Void>.makeStream()

        let partialBookmark = makeBookmark(
            name: "Fav Fast",
            stopID: "1_100",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )
        let slowBookmark = makeBookmark(
            name: "Fav Slow",
            stopID: "1_200",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )

        let body = try arrivalsBody(departingInMinutes: [8], referenceNow: Date())
        let partialArrivals = try apiService.decodeKeptBody(StopArrivals.self, from: body).entry.arrivalsAndDepartures.first

        let coordinator = WatchBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            clock: testClock,
            now: { fixedNow },
            budgetDuration: WatchBackgroundRefreshCoordinator.earlyTerminationBudget,
            refreshInterval: 15 * 60,
            maxPrefetchBookmarks: 4,
            fetchDepartures: { _, _, onUpdate in
                if let partialArrivals {
                    onUpdate([partialBookmark.id: WatchBookmarkDeparture(arrival: partialArrivals)])
                }
                partialStarted.continuation.yield()
                await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(30))
                    }
                } onCancel: {
                    fetchCancelled.withLock { $0 = true }
                }
            },
            scheduleRefresh: { date, _ in
                scheduledDates.withLock { $0.append(date) }
            }
        )

        let refreshTask = Task {
            await coordinator.performRefresh(
                bookmarks: [partialBookmark, slowBookmark],
                region: region,
                apiService: apiService
            )
        }

        // Wait until the budget sleep (7.5s) and partial arrival delivery are registered.
        await testClock.waitForSleepers(count: 1)
        var partialIterator = partialStarted.stream.makeAsyncIterator()
        await partialIterator.next()

        // Just before 7.5s (at 7.4s), the timeout must not fire yet.
        testClock.advance(by: .milliseconds(7400))
        await Task.yield()
        #expect(!fetchCancelled.withLock { $0 })

        // Crossing 7.5s triggers early termination strictly inside the 8s ceiling.
        testClock.advance(by: .milliseconds(100))
        let outcome = await refreshTask.value

        #expect(outcome.status == .timedOutEarly)
        #expect(outcome.cachedBookmarkCount == 1)
        #expect(outcome.scheduledNextRefreshDate == fixedNow.addingTimeInterval(15 * 60))
        #expect(fetchCancelled.withLock { $0 })
        #expect(scheduledDates.withLock { $0 } == [fixedNow.addingTimeInterval(15 * 60)])

        let snapshot = try #require(WatchBackgroundArrivalsSnapshot.load(from: userDefaults))
        #expect(snapshot.departures.map(\.bookmarkID) == [partialBookmark.id])
    }

    @Test func `Refresh returns at its budget while a cancelled loader is still unwinding`() async {
        let region = Fixtures.pugetSoundRegion
        let apiService = makeWatchAPIService(region: region, dataLoader: MockDataLoader(testName: name))
        let clock = TestClock()
        let started = AsyncStream<Void>.makeStream()
        let fetchFinished = Mutex(false)
        let coordinator = WatchBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            clock: clock,
            fetchDepartures: { _, _, _ in
                started.continuation.yield()
                await Task.detached { try? await Task.sleep(for: .seconds(1)) }.value
                fetchFinished.withLock { $0 = true }
            },
            scheduleRefresh: { _, _ in }
        )
        let bookmark = makeBookmark(name: "Slow stop", isFavorite: true)
        let refresh = Task {
            await coordinator.performRefresh(bookmarks: [bookmark], region: region, apiService: apiService)
        }
        await clock.waitForSleepers(count: 1)
        var starts = started.stream.makeAsyncIterator()
        _ = await starts.next()
        clock.advance(by: WatchBackgroundRefreshCoordinator.earlyTerminationBudget)

        let outcome = await refresh.value
        #expect(outcome.status == .timedOutEarly)
        #expect(!fetchFinished.withLock { $0 })
    }

    @Test func `Parent task cancellation cancels in-flight fetch via withTaskCancellationHandler`() async {
        let region = Fixtures.pugetSoundRegion
        let apiService = makeWatchAPIService(region: region, dataLoader: MockDataLoader(testName: name))
        let testClock = TestClock()
        let fetchCancelled = Mutex(false)
        let fetchStarted = AsyncStream<Void>.makeStream()

        let coordinator = WatchBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            clock: testClock,
            budgetDuration: .seconds(20), // Deliberately exceeds 8s; coordinator clamps to 8s hard limit.
            refreshInterval: 15 * 60,
            maxPrefetchBookmarks: 4,
            fetchDepartures: { _, _, _ in
                fetchStarted.continuation.yield()
                await withTaskCancellationHandler {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(30))
                    }
                } onCancel: {
                    fetchCancelled.withLock { $0 = true }
                }
            },
            scheduleRefresh: { _, _ in }
        )

        let bookmark = makeBookmark(
            name: "Fav Cancelled",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )

        let refreshTask = Task {
            await coordinator.performRefresh(bookmarks: [bookmark], region: region, apiService: apiService)
        }

        await testClock.waitForSleepers(count: 1)
        var startedIter = fetchStarted.stream.makeAsyncIterator()
        await startedIter.next()

        refreshTask.cancel()
        let outcome = await refreshTask.value

        #expect(outcome.status == .cancelled)
        #expect(fetchCancelled.withLock { $0 })
    }

    @Test func `Missing region or empty bookmarks still schedules next refresh window cleanly`() async {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let scheduledDates = Mutex<[Date]>([])
        let coordinator = WatchBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            now: { fixedNow },
            refreshInterval: 20 * 60,
            fetchDepartures: { _, _, _ in
                Issue.record("fetchDepartures must not run when region or bookmarks are unavailable")
            },
            scheduleRefresh: { date, _ in
                scheduledDates.withLock { $0.append(date) }
            }
        )

        let noRegion = await coordinator.performRefresh(bookmarks: [], region: nil, apiService: nil)
        #expect(noRegion.status == .skippedMissingRegionOrService)
        #expect(noRegion.cachedBookmarkCount == 0)

        let region = Fixtures.pugetSoundRegion
        let service = makeWatchAPIService(region: region, dataLoader: MockDataLoader(testName: name))
        let noBookmarks = await coordinator.performRefresh(bookmarks: [], region: region, apiService: service)
        #expect(noBookmarks.status == .skippedNoBookmarks)
        #expect(noBookmarks.cachedBookmarkCount == 0)

        let expected = fixedNow.addingTimeInterval(20 * 60)
        #expect(scheduledDates.withLock { $0 } == [expected, expected])
    }

    @Test func `Scheduling passes the registered appRefresh task identifier`() async {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let scheduled = Mutex<[(Date, String)]>([])
        let expectedIdentifier = WatchBackgroundRefreshCoordinator.taskIdentifier(for: .main)

        let coordinator = WatchBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            clock: ContinuousClock(),
            now: { fixedNow },
            refreshInterval: 15 * 60,
            fetchDepartures: { _, _, _ in },
            scheduleRefresh: { date, taskIdentifier in
                scheduled.withLock { $0.append((date, taskIdentifier)) }
            }
        )

        coordinator.scheduleNextRefresh()
        _ = await coordinator.performRefresh(bookmarks: [], region: nil, apiService: nil)

        let recorded = scheduled.withLock { $0 }
        #expect(recorded.count == 2)
        #expect(recorded.allSatisfy { $0.1 == expectedIdentifier })
    }

    @Test func `Background refresh output in shared SavedArrivalsStore is read by offline bookmarks loader`() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let region = Fixtures.pugetSoundRegion
        let sharedStore = SavedArrivalsStore(directory: savedArrivalsDirectory)

        let onlineDataLoader = MockDataLoader(testName: "\(name)-online")
        let responseBody = try arrivalsBody(departingInMinutes: [12], referenceNow: Date())
        onlineDataLoader.mock(data: responseBody) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        }
        onlineDataLoader.mock(data: Fixtures.loadData(file: scheduleFixture)) { [schedulePath] request in
            request.url?.path.contains(schedulePath) ?? false
        }
        let onlineService = makeWatchAPIService(region: region, dataLoader: onlineDataLoader)

        let scheduledIdentifiers = Mutex<[String]>([])
        let coordinator = WatchBackgroundRefreshCoordinator(
            userDefaults: userDefaults,
            savedArrivals: sharedStore,
            scheduleRefresh: { _, taskIdentifier in
                scheduledIdentifiers.withLock { $0.append(taskIdentifier) }
            }
        )

        let favBookmark = makeBookmark(
            name: "75 Favorite",
            stopID: "1_75414",
            regionIdentifier: Int32(region.regionIdentifier),
            isFavorite: true
        )

        let outcome = await coordinator.performRefresh(
            bookmarks: [favBookmark],
            region: region,
            apiService: onlineService
        )
        #expect(outcome.status == .completed)
        #expect(outcome.cachedBookmarkCount == 1)
        #expect(scheduledIdentifiers.withLock { $0 } == [WatchBackgroundRefreshCoordinator.taskIdentifier(for: .main)])

        // Now read from the same shared SavedArrivalsStore using the offline bookmarks loader path.
        let offlineDataLoader = MockDataLoader(testName: "\(name)-offline")
        offlineDataLoader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.notConnectedToInternet)
        ) { _ in true })
        let offlineService = makeWatchAPIService(region: region, dataLoader: offlineDataLoader)

        let modelLoader = BookmarkArrivalsLoader(savedArrivals: sharedStore, agencyTimeZoneProvider: .shared)
        var latestBatch: WatchBookmarkDeparturesBatch?
        for await batch in modelLoader.nextDepartureBatchByWatchBookmark(for: [favBookmark], using: offlineService) {
            latestBatch = batch
        }

        let batch = try #require(latestBatch)
        var tracker = WatchBookmarkOfflineStateTracker()
        tracker.setRegion(region.regionIdentifier)
        let evaluation = tracker.evaluate(batch: batch, now: fixedNow)

        guard case .loaded(let stale, _) = evaluation.status else {
            Issue.record("Expected stale loaded status from shared background cache, got \(evaluation.status)")
            return
        }
        #expect(stale)
        let departure = try #require(evaluation.departures[favBookmark.id])
        #expect(departure.arrival?.tripID == "trip_0")
        #expect(departure.savedAt != nil)
    }
}
