//
//  WatchOfflineTimetableTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Synchronization
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WatchOfflineTimetableTests: OBATestCase {

    private let stopID: StopID = "1_75414"

    private func makeStop() -> Stop {
        Stop(
            id: stopID,
            name: "15th Ave NE & NE 40th St",
            direction: "S",
            location: CLLocation(latitude: 47.655, longitude: -122.312)
        )
    }

    private func makeBookmark() -> WatchBookmark {
        WatchBookmark(
            id: UUID(),
            name: "Campus Stop",
            regionIdentifier: Int32(Fixtures.pugetSoundRegion.regionIdentifier),
            stopID: stopID,
            stopName: "15th Ave NE & NE 40th St",
            latitude: 47.655,
            longitude: -122.312,
            isFavorite: true
        )
    }

    private func makeArrivalsBody(departingInMinutes minutesFromNow: [Double], baseDate: Date) throws -> Data {
        var root = try #require(
            JSONSerialization.jsonObject(
                with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")
            ) as? [String: Any]
        )
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        let arrivals = try #require(entry["arrivalsAndDepartures"] as? [[String: Any]])
        let template = try #require(arrivals.first)

        let baseMS = baseDate.timeIntervalSince1970 * 1000
        root["currentTime"] = Int64(baseMS)
        entry["arrivalsAndDepartures"] = minutesFromNow.enumerated().map { index, minutes in
            var copy = template
            let departureMS = Int64(baseMS + minutes * 60_000)
            copy["tripId"] = "live_trip_\(index)"
            copy["scheduledArrivalTime"] = departureMS
            copy["predictedArrivalTime"] = departureMS
            copy["scheduledDepartureTime"] = departureMS
            copy["predictedDepartureTime"] = departureMS
            return copy
        }
        data["entry"] = entry
        root["data"] = data
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func makeScheduleBody(departingInMinutes minutesFromNow: [Double], baseDate: Date) throws -> Data {
        var root = try #require(
            JSONSerialization.jsonObject(
                with: Fixtures.loadData(file: "schedule-for-stop_1_75403.json")
            ) as? [String: Any]
        )
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        var routes = try #require(entry["stopRouteSchedules"] as? [[String: Any]])

        let baseMS = baseDate.timeIntervalSince1970 * 1000
        root["currentTime"] = Int64(baseMS)
        entry["date"] = Int64(baseMS)

        var first = routes[0]
        var firstDirections = try #require(first["stopRouteDirectionSchedules"] as? [[String: Any]])
        let template = try #require((firstDirections[0]["scheduleStopTimes"] as? [[String: Any]])?.first)
        firstDirections[0]["scheduleStopTimes"] = minutesFromNow.enumerated().map { index, minutes in
            var stopTime = template
            let timeMS = Int64(baseMS + minutes * 60_000)
            stopTime["tripId"] = "sched_trip_\(index)"
            stopTime["arrivalTime"] = timeMS
            stopTime["departureTime"] = timeMS
            stopTime["arrivalEnabled"] = true
            stopTime["departureEnabled"] = true
            return stopTime
        }
        first["stopRouteDirectionSchedules"] = firstDirections
        routes[0] = first
        // Clear second route so only controlled future timetable entries remain.
        if routes.count > 1 {
            routes = [first]
        }

        entry["stopRouteSchedules"] = routes
        data["entry"] = entry
        root["data"] = data
        return try JSONSerialization.data(withJSONObject: root)
    }

    @Test func `SavedArrivalsStore expires entries older than maxAge`() {
        let store = makeSavedArrivalsStore()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let body = Data("{}".utf8)

        store.save(body, kind: .arrivals, stopID: stopID, regionID: 1, savedAt: baseDate)

        // Fresh at +3 hours
        #expect(store.load(kind: .arrivals, stopID: stopID, regionID: 1, maxAge: 4 * 3600, now: baseDate.addingTimeInterval(3 * 3600)) != nil)
        // Expired at +5 hours
        #expect(store.load(kind: .arrivals, stopID: stopID, regionID: 1, maxAge: 4 * 3600, now: baseDate.addingTimeInterval(5 * 3600)) == nil)
        // Unbounded load still reads it
        #expect(store.load(kind: .arrivals, stopID: stopID, regionID: 1, maxAge: nil, now: baseDate.addingTimeInterval(5 * 3600)) != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `WatchBookmarksModel preserves cached arrivals and falls back to timetable across online offline recovery`() async throws {
        let store = makeSavedArrivalsStore()
        let clock = TestClock()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let virtualNow: @Sendable () -> Date = {
            baseDate.addingTimeInterval(Double(clock.now.offset.components.seconds))
        }

        let isOffline = Mutex(false)
        let loader = MockDataLoader(testName: name)
        let liveBody = try makeArrivalsBody(departingInMinutes: [10], baseDate: baseDate)
        let scheduleBody = try makeScheduleBody(departingInMinutes: [30, 300], baseDate: baseDate)
        let recoveredBody = try makeArrivalsBody(departingInMinutes: [320], baseDate: baseDate)

        let arrivalsCount = Mutex(0)
        loader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: nil,
            matcher: { request in request.url?.path.contains("arrivals-and-departures-for-stop") == true }
        ))
        // Replace dynamic response handling via custom URLDataLoader wrapper.
        let switchableLoader = SwitchableDataLoader(
            inner: loader,
            arrivalsHandler: { _ in
                if isOffline.withLock({ $0 }) {
                    throw URLError(.notConnectedToInternet)
                }
                let call = arrivalsCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                let body = call == 1 ? liveBody : recoveredBody
                let url = URL(string: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/\(self.stopID).json")!
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (body, resp)
            },
            scheduleHandler: { _ in
                let url = URL(string: "https://api.pugetsound.onebusaway.org/api/where/schedule-for-stop/\(self.stopID).json")!
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (scheduleBody, resp)
            }
        )

        let apiService = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "watch-test",
            dataLoader: switchableLoader
        )
        let bookmark = makeBookmark()
        let arrivalsLoader = BookmarkArrivalsLoader(
            savedArrivals: store,
            maxSavedArrivalsAge: 4 * 3600,
            maxSavedScheduleAge: 24 * 3600,
            now: virtualNow
        )

        let model = WatchBookmarksModel(
            bookmarksProvider: { [bookmark] },
            groupsProvider: { [] },
            regionProvider: { Fixtures.pugetSoundRegion },
            apiServiceProvider: { apiService },
            loader: arrivalsLoader,
            clock: clock,
            now: virtualNow
        )
        defer { model.cancel() }

        // 1. Online initial load caches arrivals + timetable.
        await model.refreshAndWait()
        guard case .loaded(let onlineSections, let onlineStale) = model.phase else {
            Issue.record("Expected loaded online phase, got \(model.phase)")
            return
        }
        #expect(!onlineStale)
        #expect(onlineSections.first?.bookmarks.first?.nextArrival != nil)
        #expect(onlineSections.first?.bookmarks.first?.savedAt == nil)

        // Wait until background timetable save lands.
        await poll(until: { store.load(kind: .schedule, stopID: self.stopID, regionID: Fixtures.pugetSoundRegion.regionIdentifier) != nil })

        // 2. Drop offline after 2 minutes: saved arrival (in 10m -> 8m left) must be preserved, not empty!
        clock.advance(by: .seconds(120))
        isOffline.withLock { $0 = true }
        await model.refreshAndWait()

        guard case .loaded(let offlineSections, let offlineStale) = model.phase else {
            Issue.record("Expected stale cached arrivals while offline, got \(model.phase)")
            return
        }
        #expect(offlineStale)
        let offlineItem = try #require(offlineSections.first?.bookmarks.first)
        #expect(offlineItem.nextArrival != nil)
        #expect(offlineItem.savedAt != nil)

        // 3. Advance TestClock past 4h arrivals TTL (saved real-time arrivals expire; timetable at +300m remains!).
        clock.advance(by: .seconds(4 * 3600 + 60))
        await model.refreshAndWait()

        guard case .loaded(let timetableSections, let timetableStale) = model.phase else {
            Issue.record("Expected scheduled timetable fallback after arrivals expired, got \(model.phase)")
            return
        }
        #expect(timetableStale)
        let timetableItem = try #require(timetableSections.first?.bookmarks.first)
        #expect(timetableItem.nextArrival == nil)
        #expect(timetableItem.nextScheduledDeparture != nil)
        #expect(timetableItem.savedAt != nil)

        // 4. Connection recovers: live arrivals return and clear stale state.
        isOffline.withLock { $0 = false }
        await model.refreshAndWait()

        guard case .loaded(let recoveredSections, let recoveredStale) = model.phase else {
            Issue.record("Expected recovered live loaded phase, got \(model.phase)")
            return
        }
        #expect(!recoveredStale)
        let recoveredItem = try #require(recoveredSections.first?.bookmarks.first)
        #expect(recoveredItem.nextArrival != nil)
        #expect(recoveredItem.savedAt == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func `StopArrivalsModel uses SavedArrivalsStore fallback and TestClock cache expiration`() async throws {
        let store = makeSavedArrivalsStore()
        let clock = TestClock()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let virtualNow: @Sendable () -> Date = {
            baseDate.addingTimeInterval(Double(clock.now.offset.components.seconds))
        }

        let isOffline = Mutex(false)
        let liveBody = try makeArrivalsBody(departingInMinutes: [10], baseDate: baseDate)
        let scheduleBody = try makeScheduleBody(departingInMinutes: [30, 300], baseDate: baseDate)

        let switchableLoader = SwitchableDataLoader(
            inner: MockDataLoader(testName: name),
            arrivalsHandler: { _ in
                if isOffline.withLock({ $0 }) {
                    throw URLError(.notConnectedToInternet)
                }
                let url = URL(string: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/\(self.stopID).json")!
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (liveBody, resp)
            },
            scheduleHandler: { _ in
                let url = URL(string: "https://api.pugetsound.onebusaway.org/api/where/schedule-for-stop/\(self.stopID).json")!
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (scheduleBody, resp)
            }
        )

        let apiService = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "stop-watch-test",
            dataLoader: switchableLoader
        )
        let poller = StopArrivalsPoller(
            savedArrivals: store,
            maxSavedArrivalsAge: 4 * 3600,
            maxSavedScheduleAge: 24 * 3600,
            now: virtualNow
        )

        let model = StopArrivalsModel(
            stop: makeStop(),
            apiService: apiService,
            interval: .seconds(30),
            poller: poller,
            clock: clock,
            maxCachedAge: 4 * 3600,
            now: virtualNow
        )
        defer { model.stopPolling() }

        // 1. Online poll succeeds and caches arrivals + timetable.
        model.startPolling()
        await poll(until: {
            if case .loaded(_, _, let stale) = model.phase, !stale { return true }
            return false
        })
        await poll(until: { store.load(kind: .schedule, stopID: self.stopID, regionID: Fixtures.pugetSoundRegion.regionIdentifier) != nil })
        #expect(!model.isShowingOfflineFallback)

        // 2. Drop offline after 5 minutes: saved arrivals & timetable preserved.
        clock.advance(by: .seconds(300))
        isOffline.withLock { $0 = true }
        await model.refreshAndWait()

        guard case .loaded(let offlineArrivals, _, let offlineStale) = model.phase else {
            Issue.record("Expected stale saved arrivals offline, got \(model.phase)")
            return
        }
        #expect(offlineStale)
        #expect(model.isShowingOfflineFallback)
        #expect(!offlineArrivals.isEmpty)
        #expect(!model.scheduledDepartures.isEmpty)

        // 3. Advance TestClock past 4h arrivals TTL: saved arrivals expire, timetable at +300m remains!
        clock.advance(by: .seconds(4 * 3600))
        await model.refreshAndWait()

        guard case .loaded(let expiredArrivals, _, let timetableStale) = model.phase else {
            Issue.record("Expected timetable fallback phase when arrivals expired, got \(model.phase)")
            return
        }
        #expect(timetableStale)
        #expect(expiredArrivals.isEmpty)
        #expect(!model.scheduledDepartures.isEmpty)

        // 4. Advance TestClock past 24h schedule TTL: both expire -> .offline (never false "No departures").
        clock.advance(by: .seconds(24 * 3600))
        await model.refreshAndWait()
        #expect(model.phase == .offline)

        // 5. Connection recovers -> live arrivals restore cleanly.
        isOffline.withLock { $0 = false }
        await model.refreshAndWait()
        guard case .loaded(let recoveredArrivals, _, let recoveredStale) = model.phase else {
            Issue.record("Expected live recovery phase, got \(model.phase)")
            return
        }
        #expect(!recoveredStale)
        #expect(!model.isShowingOfflineFallback)
        #expect(!recoveredArrivals.isEmpty)
        #expect(model.scheduledDepartures.isEmpty)
    }
}

private nonisolated final class SwitchableDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
    private let inner: MockDataLoader
    private let arrivalsHandler: @Sendable (URLRequest) throws -> (Data, URLResponse)
    private let scheduleHandler: @Sendable (URLRequest) throws -> (Data, URLResponse)

    init(
        inner: MockDataLoader,
        arrivalsHandler: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse),
        scheduleHandler: @escaping @Sendable (URLRequest) throws -> (Data, URLResponse)
    ) {
        self.inner = inner
        self.arrivalsHandler = arrivalsHandler
        self.scheduleHandler = scheduleHandler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let path = request.url?.path ?? ""
        if path.contains("arrivals-and-departures-for-stop") {
            return try arrivalsHandler(request)
        }
        if path.contains("schedule-for-stop") {
            return try scheduleHandler(request)
        }
        return try await inner.data(for: request)
    }
}
