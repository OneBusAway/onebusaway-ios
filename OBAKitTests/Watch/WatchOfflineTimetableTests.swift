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

    private func makeBookmark(regionIdentifier: RegionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier) -> WatchBookmark {
        WatchBookmark(
            id: UUID(),
            name: "Campus Stop",
            regionIdentifier: Int32(regionIdentifier),
            stopID: stopID,
            stopName: "15th Ave NE & NE 40th St",
            latitude: 47.655,
            longitude: -122.312,
            isFavorite: true
        )
    }

    private func makeArrivalsBody(departingInMinutes minutesFromNow: [Double], baseDate: Date) throws -> Data {
        try Self.buildArrivalsBody(
            from: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json"),
            departingInMinutes: minutesFromNow,
            baseDate: baseDate
        )
    }

    private nonisolated static func buildArrivalsBody(
        from fixtureData: Data,
        departingInMinutes minutesFromNow: [Double],
        baseDate: Date
    ) throws -> Data {
        var root = try #require(JSONSerialization.jsonObject(with: fixtureData) as? [String: Any])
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
    func `Watch bookmarks hide the old region before the new region responds`() async throws {
        let puget = Fixtures.pugetSoundRegion
        let tampa = Fixtures.tampaRegion
        let pugetBookmark = makeBookmark(regionIdentifier: puget.id)
        let tampaBookmark = makeBookmark(regionIdentifier: tampa.id)
        let dataLoader = MockDataLoader(testName: name)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        dataLoader.mock(data: try makeArrivalsBody(departingInMinutes: [10], baseDate: now)) {
            $0.url?.path.contains("/arrivals-and-departures-for-stop/") == true
        }
        let tampaHost = tampa.OBABaseURL.host
        let tampaGate = GatedDataLoader(dataLoader) { $0.url?.host == tampaHost }
        defer { tampaGate.releaseRequest() }
        let pugetService = RESTAPIService.standalone(region: puget, apiKey: apiKey, appVersion: appVersion, uuid: "watch-test", dataLoader: dataLoader)
        let tampaService = RESTAPIService.standalone(region: tampa, apiKey: apiKey, appVersion: appVersion, uuid: "watch-test", dataLoader: tampaGate)
        var currentRegion = puget
        let model = WatchBookmarksModel(
            bookmarksProvider: { [pugetBookmark, tampaBookmark] },
            groupsProvider: { [] },
            regionProvider: { currentRegion },
            apiServiceProvider: { currentRegion.id == puget.id ? pugetService : tampaService },
            loader: BookmarkArrivalsLoader(),
            now: { now }
        )
        defer { model.cancel() }
        await model.refreshAndWait()
        guard case .loaded(let firstSections, _) = model.phase else {
            Issue.record("Expected the initial bookmark to load")
            return
        }
        #expect(firstSections.flatMap(\.bookmarks).map(\.id) == [pugetBookmark.id])

        currentRegion = tampa
        let refresh = Task { await model.refreshAndWait() }
        await tampaGate.waitForRequest()
        #expect(model.phase == .loading)
        #expect(model.lastUpdatedAt == nil)

        tampaGate.releaseRequest()
        await refresh.value
        guard case .loaded(let secondSections, _) = model.phase else {
            Issue.record("Expected the new region's bookmark to load")
            return
        }
        #expect(secondSections.flatMap(\.bookmarks).map(\.id) == [tampaBookmark.id])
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
        let arrivalsTemplate = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")
        let scheduleBody = try makeScheduleBody(departingInMinutes: [30, 300], baseDate: baseDate)

        // Replace dynamic response handling via custom URLDataLoader wrapper.
        let switchableLoader = SwitchableDataLoader(
            inner: loader,
            arrivalsHandler: { _ in
                if isOffline.withLock({ $0 }) {
                    throw URLError(.notConnectedToInternet)
                }
                let body = try Self.buildArrivalsBody(
                    from: arrivalsTemplate,
                    departingInMinutes: [10],
                    baseDate: virtualNow()
                )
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
        let arrivalsTemplate = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")
        let scheduleBody = try makeScheduleBody(departingInMinutes: [30, 300], baseDate: baseDate)

        let switchableLoader = SwitchableDataLoader(
            inner: MockDataLoader(testName: name),
            arrivalsHandler: { _ in
                if isOffline.withLock({ $0 }) {
                    throw URLError(.notConnectedToInternet)
                }
                let body = try Self.buildArrivalsBody(
                    from: arrivalsTemplate,
                    departingInMinutes: [10],
                    baseDate: virtualNow()
                )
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

        // 2. Drop offline after 5 minutes: saved arrivals preserved; timetable stays hidden until saved arrivals run out.
        clock.advance(by: .seconds(300))
        isOffline.withLock { $0 = true }
        await model.refreshAndWait()

        guard case .loaded(let offlineArrivals, _, let offlineStale) = model.phase else {
            Issue.record("Expected stale saved arrivals offline, got \(model.phase)")
            return
        }
        #expect(offlineStale)
        #expect(model.isShowingOfflineFallback)
        #expect(model.showsOfflineBanner)
        #expect(!offlineArrivals.isEmpty)
        #expect(model.scheduledDepartures.isEmpty)

        // 3. Advance TestClock past 4h arrivals TTL: saved arrivals expire, timetable at +300m remains!
        clock.advance(by: .seconds(4 * 3600))
        await model.refreshAndWait()

        guard case .loaded(let expiredArrivals, _, let timetableStale) = model.phase else {
            Issue.record("Expected timetable fallback phase when arrivals expired, got \(model.phase)")
            return
        }
        #expect(timetableStale)
        #expect(model.showsOfflineBanner)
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
        #expect(!model.showsOfflineBanner)
        #expect(!recoveredArrivals.isEmpty)
        #expect(model.scheduledDepartures.isEmpty)
    }

    @Test func `StopArrivalsModel caps scheduled fallback departures to maxScheduledDepartures`() throws {
        let store = makeSavedArrivalsStore()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let scheduleBody = try makeScheduleBody(
            departingInMinutes: [10, 20, 30, 40, 50, 60, 70, 80, 90],
            baseDate: baseDate
        )
        store.save(scheduleBody, kind: .schedule, stopID: stopID, regionID: Fixtures.pugetSoundRegion.regionIdentifier, savedAt: baseDate)

        let service = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "stop-cap-test"
        )
        let loader = BookmarkArrivalsLoader(savedArrivals: store, now: { baseDate })
        let fallback = try #require(loader.savedArrivalsFallback(
            stopID: stopID,
            error: URLError(.notConnectedToInternet),
            using: service
        ))
        #expect(fallback.arrivals.isEmpty)
        #expect(fallback.scheduledDepartures.count == 9)

        let model = StopArrivalsModel(stop: makeStop(), apiService: nil, now: { baseDate })
        model.apply(.failure(fallback))

        #expect(model.scheduledDepartures.count == StopArrivalsModel.maxScheduledDepartures)
        #expect(model.scheduledDepartures.map(\.tripID) == Array(fallback.scheduledDepartures.prefix(StopArrivalsModel.maxScheduledDepartures)).map(\.tripID))
    }

    @Test func `StopArrivalsModel shows offline banner only for offline category or saved fallback`() throws {
        let service = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "stop-banner-test"
        )
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let arrivals = try service.decodeKeptBody(
            StopArrivals.self,
            from: try makeArrivalsBody(departingInMinutes: [10], baseDate: baseDate)
        ).entry.arrivalsAndDepartures

        let model = StopArrivalsModel(stop: makeStop(), apiService: nil, now: { baseDate })
        model.apply(.success(arrivals))
        #expect(!model.showsOfflineBanner)

        // Server error -> stale timestamp, but NOT offline banner.
        model.apply(.failure(APIError.serverError(regionName: "Puget Sound")))
        if case .loaded(_, _, let stale) = model.phase {
            #expect(stale)
        } else {
            Issue.record("Expected loaded(stale: true) on server error")
        }
        #expect(model.lastErrorCategory == .server)
        #expect(!model.showsOfflineBanner)

        // Unknown URL error -> stale timestamp, NOT offline banner.
        model.apply(.failure(URLError(.badServerResponse)))
        #expect(model.lastErrorCategory == .unknown)
        #expect(!model.showsOfflineBanner)

        // Decoding error -> stale timestamp, NOT offline banner.
        model.apply(.failure(DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad"))))
        #expect(model.lastErrorCategory == .decoding)
        #expect(!model.showsOfflineBanner)

        // Timeout without saved fallback -> stale timestamp, NOT offline banner.
        model.apply(.failure(URLError(.timedOut)))
        #expect(model.lastErrorCategory == .timeout)
        #expect(!model.showsOfflineBanner)

        // Offline error -> shows offline banner.
        model.apply(.failure(URLError(.notConnectedToInternet)))
        #expect(model.lastErrorCategory == .offline)
        #expect(model.showsOfflineBanner)

        // Recovery clears offline banner and error category.
        model.apply(.success(arrivals))
        #expect(model.lastErrorCategory == nil)
        #expect(!model.showsOfflineBanner)
    }

    @Test func `Expired stale arrivals drop to offline on both offline and timeout errors`() throws {
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let clockNow = Mutex(baseDate)
        let arrivals = try JSONDecoder.RESTDecoder().decode(
            RESTAPIResponse<StopArrivals>.self,
            from: try makeArrivalsBody(departingInMinutes: [10], baseDate: baseDate)
        ).entry.arrivalsAndDepartures

        let offlineModel = StopArrivalsModel(stop: makeStop(), apiService: nil, maxCachedAge: 60, now: { clockNow.withLock { $0 } })
        offlineModel.apply(.success(arrivals))
        let timeoutModel = StopArrivalsModel(stop: makeStop(), apiService: nil, maxCachedAge: 60, now: { clockNow.withLock { $0 } })
        timeoutModel.apply(.success(arrivals))

        clockNow.withLock { $0 = baseDate.addingTimeInterval(61) }
        offlineModel.apply(.failure(URLError(.notConnectedToInternet)))
        timeoutModel.apply(.failure(URLError(.timedOut)))

        #expect(offlineModel.phase == .offline)
        #expect(timeoutModel.phase == .offline)
        #expect(timeoutModel.lastErrorCategory == .timeout)
    }

    @Test func `BookmarkArrivalsLoader fallback keeps present-minute departures matching temporalState`() throws {
        let store = makeSavedArrivalsStore()
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        // -0.25m (-15s -> .past), +0.25m (+15s -> .present), +5m (-> .future)
        let body = try makeArrivalsBody(departingInMinutes: [-0.25, 0.25, 5], baseDate: baseDate)
        store.save(body, kind: .arrivals, stopID: stopID, regionID: Fixtures.pugetSoundRegion.regionIdentifier, savedAt: baseDate)

        let service = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "temporal-test"
        )
        let loader = BookmarkArrivalsLoader(savedArrivals: store, now: { baseDate })
        let fallback = try #require(loader.savedArrivalsFallback(
            stopID: stopID,
            error: URLError(.notConnectedToInternet),
            using: service
        ))

        #expect(fallback.arrivals.map(\.tripID) == ["live_trip_1", "live_trip_2"])
        #expect(fallback.arrivals.allSatisfy { $0.temporalState(at: baseDate) != .past })
    }

    @Test func `BookmarkArrivalsRequest matching filters using injected date instead of real wall clock`() throws {
        let historicalBase = Date(timeIntervalSince1970: 1_500_000_000) // 2017-07-14
        let service = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "clock-test"
        )
        let arrivals = try service.decodeKeptBody(
            StopArrivals.self,
            from: try makeArrivalsBody(departingInMinutes: [-5, 10], baseDate: historicalBase)
        ).entry.arrivalsAndDepartures

        let request = BookmarkArrivalsRequest(stopID: stopID)
        let matched = request.matching(arrivals, at: historicalBase)
        #expect(matched.map(\.tripID) == ["live_trip_1"])
    }

    @Test func `StopArrivalsModel clears stale phase when SavedArrivalsFallback has no departures left`() throws {
        let service = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "empty-fallback-test"
        )
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let arrivals = try service.decodeKeptBody(
            StopArrivals.self,
            from: try makeArrivalsBody(departingInMinutes: [10], baseDate: baseDate)
        ).entry.arrivalsAndDepartures

        let currentNow = Mutex(baseDate)
        let model = StopArrivalsModel(
            stop: makeStop(),
            apiService: nil,
            maxCachedAge: 4 * 3600,
            now: { currentNow.withLock { $0 } }
        )

        model.apply(.success(arrivals))
        // 30 minutes later (< 4h maxCachedAge), all saved arrivals & timetable trips have left.
        currentNow.withLock { $0 = baseDate.addingTimeInterval(30 * 60) }
        let emptyFallback = SavedArrivalsFallback(
            arrivals: [],
            savedAt: baseDate,
            scheduledDepartures: [],
            timetableHeadsigns: [:],
            scheduleDate: nil,
            underlyingError: URLError(.notConnectedToInternet)
        )
        model.apply(.failure(emptyFallback))

        #expect(model.phase == .offline)
        #expect(model.scheduledDepartures.isEmpty)
        #expect(model.offlineSavedAt == nil)
    }

    @Test func `StopArrivalsModel clears offlineSavedAt when server error follows offline fallback`() throws {
        let service = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: "server-after-fallback-test"
        )
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let arrivals = try service.decodeKeptBody(
            StopArrivals.self,
            from: try makeArrivalsBody(departingInMinutes: [10], baseDate: baseDate)
        ).entry.arrivalsAndDepartures

        let model = StopArrivalsModel(stop: makeStop(), apiService: nil, now: { baseDate })
        let fallback = SavedArrivalsFallback(
            arrivals: arrivals,
            savedAt: baseDate,
            scheduledDepartures: [],
            timetableHeadsigns: [:],
            scheduleDate: nil,
            underlyingError: URLError(.notConnectedToInternet)
        )
        model.apply(.failure(fallback))
        #expect(model.offlineSavedAt == baseDate)
        #expect(model.showsOfflineBanner)

        // Subsequent plain server error (after saved cache expired or cleared) must clear offline banner.
        model.apply(.failure(APIError.serverError(regionName: "Puget Sound")))
        #expect(model.offlineSavedAt == nil)
        #expect(model.lastErrorCategory == .server)
        #expect(!model.showsOfflineBanner)
    }

    @Test func `bookmarks.title exists in all 13 OBAKitCore locales`() throws {
        let locales = ["ar", "en", "es", "fil", "fr", "it", "ko", "pl", "pt-BR", "ru", "vi", "zh-Hans", "zh-Hant"]
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        for locale in locales {
            let corePath = repoRoot.appendingPathComponent("OBAKitCore/Strings/\(locale).lproj/Localizable.strings")
            let watchPath = repoRoot.appendingPathComponent("OBAKitWatch/Strings/\(locale).lproj/Localizable.strings")
            let coreDict = try #require(NSDictionary(contentsOf: corePath) as? [String: String])
            let watchDict = try #require(NSDictionary(contentsOf: watchPath) as? [String: String])
            let coreValue = try #require(coreDict["bookmarks.title"], "Missing bookmarks.title in Core \(locale)")
            #expect(!coreValue.isEmpty)
            #expect(coreValue == watchDict["bookmarks.title"])
        }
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
