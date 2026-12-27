//
//  SavedArrivalsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Saved arrivals: a bookmarked stop's last arrivals response, kept on disk and
/// shown, marked as saved, when the device can't reach the server.
@Suite(.serialized)
final class SavedArrivalsTests: OBATestCase {

    private let arrivalsPath = "/api/where/arrivals-and-departures-for-stop"
    private let fixtureFile = "arrivals-and-departures-for-stop-1_75414.json"
    private let stopID = "1_75414"

    private var directory: URL!
    private var store: SavedArrivalsStore!

    override init() async throws {
        try await super.init()
        directory = FileManager.default.temporaryDirectory.appending(path: "SavedArrivalsTests-\(UUID().uuidString)")
        store = SavedArrivalsStore(directory: directory)
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Helpers

    private func isArrivalsRequest(_ request: URLRequest) -> Bool {
        request.url?.path.contains(arrivalsPath) ?? false
    }

    private func mockArrivals(_ dataLoader: MockDataLoader) {
        dataLoader.mock(data: Fixtures.loadData(file: fixtureFile)) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        }
    }

    private let schedulePath = "/api/where/schedule-for-stop"
    private let scheduleFixture = "schedule-for-stop_1_75403.json"

    /// A good fetch with a store also saves the day's timetable, so every
    /// test where a fetch succeeds needs this too.
    private func mockSchedule(_ dataLoader: MockDataLoader, body: Data? = nil, log: (@Sendable (String) -> Void)? = nil) {
        dataLoader.mock(data: body ?? Fixtures.loadData(file: scheduleFixture)) { [schedulePath] request in
            guard let path = request.url?.path, path.contains(schedulePath) else { return false }
            log?(path)
            return true
        }
    }

    /// The timetable fixture, with its first route renamed to `routeID` and
    /// `headsign` and running at each of `minutesFromNow`, and the second
    /// route's first trip `otherRouteMinutes` from now. Every other trip in the
    /// fixture is from 2025, so has left.
    private func scheduleBody(routeID: String, headsign: String, departingInMinutes minutesFromNow: [Double], otherRouteMinutes: Double = 3, tripIDs: [String]? = nil, dateShiftMinutes: Double = 0, pickupOnlyTripIDs: Set<String> = []) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: scheduleFixture)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        var routes = try #require(entry["stopRouteSchedules"] as? [[String: Any]])
        let nowMS = Date().timeIntervalSince1970 * 1000

        func retimed(_ stopTime: [String: Any], minutes: Double) -> [String: Any] {
            var stopTime = stopTime
            stopTime["arrivalTime"] = Int64(nowMS + minutes * 60_000)
            stopTime["departureTime"] = Int64(nowMS + minutes * 60_000)
            return stopTime
        }

        var first = routes[0]
        var firstDirections = try #require(first["stopRouteDirectionSchedules"] as? [[String: Any]])
        let template = try #require((firstDirections[0]["scheduleStopTimes"] as? [[String: Any]])?.first)
        first["routeId"] = routeID
        firstDirections[0]["tripHeadsign"] = headsign
        firstDirections[0]["scheduleStopTimes"] = minutesFromNow.enumerated().map { index, minutes in
            var stopTime = retimed(template, minutes: minutes)
            let tripID = tripIDs?[index] ?? "trip_\(index)"
            stopTime["tripId"] = tripID
            if pickupOnlyTripIDs.contains(tripID) {
                stopTime["arrivalEnabled"] = false
            }
            return stopTime
        }
        first["stopRouteDirectionSchedules"] = firstDirections
        routes[0] = first

        var second = routes[1]
        var secondDirections = try #require(second["stopRouteDirectionSchedules"] as? [[String: Any]])
        var secondTimes = try #require(secondDirections[0]["scheduleStopTimes"] as? [[String: Any]])
        secondTimes[0] = retimed(secondTimes[0], minutes: otherRouteMinutes)
        secondDirections[0]["scheduleStopTimes"] = secondTimes
        second["stopRouteDirectionSchedules"] = secondDirections
        routes[1] = second

        entry["stopRouteSchedules"] = routes
        if dateShiftMinutes != 0, let date = entry["date"] as? Double {
            entry["date"] = date + dateShiftMinutes * 60_000
        }
        data["entry"] = entry
        root["data"] = data
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func mockArrivalsError(_ dataLoader: MockDataLoader, _ error: Error) {
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: error) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        })
    }

    private func mockArrivalsStatus(_ dataLoader: MockDataLoader, statusCode: Int) {
        dataLoader.mock(data: Data("{}".utf8), statusCode: statusCode) { [arrivalsPath] request in
            request.url?.path.contains(arrivalsPath) ?? false
        }
    }

    /// The fixture's response with its one departure copied to leave at each of
    /// `minutesFromNow`. The fixture itself is from 2018, so as saved it holds
    /// only departures that have left.
    private func savedBody(departingInMinutes minutesFromNow: [Double]) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: fixtureFile)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        let template = try #require((entry["arrivalsAndDepartures"] as? [[String: Any]])?.first)

        let nowMS = Date().timeIntervalSince1970 * 1000
        // Each copy gets its own stop sequence: copies that shared one would be
        // the same visit, and decoding keeps only one of those.
        let baseSequence = template["stopSequence"] as? Int ?? 0
        entry["arrivalsAndDepartures"] = minutesFromNow.enumerated().map { index, minutes in
            var departure = template
            departure["stopSequence"] = baseSequence + index
            let time = Int64(nowMS + minutes * 60_000)
            for key in ["predictedArrivalTime", "predictedDepartureTime", "scheduledArrivalTime", "scheduledDepartureTime"] {
                departure[key] = time
            }
            return departure
        }
        data["entry"] = entry
        root["data"] = data
        root["currentTime"] = Int64(nowMS)
        return try JSONSerialization.data(withJSONObject: root)
    }

    /// The single result the loader streams for `stopID`.
    private func loadOnce(_ loader: BookmarkArrivalsLoader, service: RESTAPIService) async -> Result<[ArrivalDeparture], Error>? {
        var delivered: Result<[ArrivalDeparture], Error>?
        for await (_, result) in loader.arrivals(for: [BookmarkArrivalsRequest(stopID: stopID)], using: service) {
            delivered = result
        }
        return delivered
    }

    // MARK: - Store

    @Test func `A saved body loads back with its save date`() throws {
        let body = Data("{\"hello\":1}".utf8)
        let savedAt = Date(timeIntervalSince1970: 1_800_000_000)

        store.save(body, stopID: stopID, regionID: 1, savedAt: savedAt)

        let loaded = try #require(store.load(stopID: stopID, regionID: 1))
        #expect(loaded.body == body)
        #expect(abs(loaded.savedAt.timeIntervalSince(savedAt)) < 1)

        // Independent kinds (.arrivals and .schedule) load separately for the same stop and region
        let scheduleBody = Data("{\"schedule\":true}".utf8)
        store.save(scheduleBody, kind: .schedule, stopID: stopID, regionID: 1)
        #expect(store.load(kind: .schedule, stopID: stopID, regionID: 1)?.body == scheduleBody)
        #expect(store.load(kind: .arrivals, stopID: stopID, regionID: 1)?.body == body)
    }

    @Test func `A later save replaces the earlier one`() throws {
        store.save(Data("old".utf8), stopID: stopID, regionID: 1)
        store.save(Data("new".utf8), stopID: stopID, regionID: 1)

        #expect(try #require(store.load(stopID: stopID, regionID: 1)).body == Data("new".utf8))
    }

    /// A body only decodes against its own region's service.
    @Test func `Saved bodies are kept apart by region`() {
        store.save(Data("one".utf8), stopID: stopID, regionID: 1)

        #expect(store.load(stopID: stopID, regionID: 2) == nil)
    }

    @Test func `Nothing saved loads nil`() {
        #expect(store.load(stopID: stopID, regionID: 1) == nil)
    }

    @Test func `A stop ID with a slash stays inside the store's folder`() throws {
        let oddStopID = "agency/../stop 1"
        store.save(Data("x".utf8), stopID: oddStopID, regionID: 1)

        #expect(try #require(store.load(stopID: oddStopID, regionID: 1)).body == Data("x".utf8))
        let url = store.fileURL(stopID: oddStopID, regionID: 1)
        #expect(url.deletingLastPathComponent().lastPathComponent == "1")
        #expect(url.path.hasPrefix(directory.path))
    }

    // MARK: - BookmarkArrivalsLoader

    @Test func `A successful fetch saves the response`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockArrivals(dataLoader)
        mockSchedule(dataLoader)
        let service = buildRESTService(dataLoader: dataLoader)

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: service)

        #expect((try? result?.get())?.isEmpty == false)
        let saved = try #require(store.load(stopID: stopID, regionID: pugetSoundRegionIdentifier))
        #expect(saved.body == Fixtures.loadData(file: fixtureFile))
    }

    @Test func `Without a store nothing is saved`() async {
        let dataLoader = MockDataLoader(testName: name)
        mockArrivals(dataLoader)

        _ = await loadOnce(BookmarkArrivalsLoader(), service: buildRESTService(dataLoader: dataLoader))

        #expect(store.load(stopID: stopID, regionID: pugetSoundRegionIdentifier) == nil)
    }

    @Test func `Offline with saved arrivals fails with them as a fallback`() async throws {
        let savedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store.save(try savedBody(departingInMinutes: [5, 15]), stopID: stopID, regionID: pugetSoundRegionIdentifier, savedAt: savedAt)

        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        let fallback = try #require(error as? SavedArrivalsFallback)
        #expect(fallback.arrivals.count == 2)
        #expect(fallback.arrivals.allSatisfy { $0.temporalState == .future })
        #expect(abs(fallback.savedAt.timeIntervalSince(savedAt)) < 1)
        #expect(ErrorClassifier.category(for: fallback.underlyingError) == .offline)
    }

    /// A live fetch never returns a departure that has left; saved ones age.
    @Test func `Saved departures that have left are dropped`() async throws {
        store.save(try savedBody(departingInMinutes: [-10, -2, 0.5, 12]), stopID: stopID, regionID: pugetSoundRegionIdentifier)
        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        let fallback = try #require(error as? SavedArrivalsFallback)
        #expect(fallback.arrivals.count == 2)
        #expect(fallback.arrivals.allSatisfy { $0.temporalState != .past })
    }

    /// A request that times out on a weak signal is as offline as no signal.
    @Test func `A timeout with saved arrivals falls back too`() async throws {
        store.save(Fixtures.loadData(file: fixtureFile), stopID: stopID, regionID: pugetSoundRegionIdentifier)
        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.timedOut))

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        #expect(error is SavedArrivalsFallback)
    }

    @Test func `Offline with nothing saved fails with the original error`() async {
        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        #expect(!(error is SavedArrivalsFallback))
        #expect(ErrorClassifier.category(for: error) == .offline)
    }

    /// The server answered, so its error is the news: saved data would hide it.
    @Test func `A server error does not fall back to saved arrivals`() async {
        store.save(Fixtures.loadData(file: fixtureFile), stopID: stopID, regionID: pugetSoundRegionIdentifier)
        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsStatus(dataLoader, statusCode: 500)

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        #expect(!(error is SavedArrivalsFallback))
    }

    @Test func `A saved body that no longer decodes is ignored`() async {
        store.save(Data("not json".utf8), stopID: stopID, regionID: pugetSoundRegionIdentifier)
        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        #expect(!(error is SavedArrivalsFallback))
    }

    /// A loader with no store, like the widget's, never sees a fallback.
    @Test func `A loader without a store does not fall back`() async {
        store.save(Fixtures.loadData(file: fixtureFile), stopID: stopID, regionID: pugetSoundRegionIdentifier)
        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let result = await loadOnce(BookmarkArrivalsLoader(), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        #expect(!(error is SavedArrivalsFallback))
    }

    // MARK: - Timetable

    /// Sendable request counter for the timetable mock, which runs off the main actor.
    private nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    @Test func `A timetable flattens to departures, soonest first, with route colors`() throws {
        let service = buildRESTService()
        let schedule = try service.decodeKeptBody(ScheduleForStop.self, from: Fixtures.loadData(file: scheduleFixture)).entry

        let departures = schedule.scheduledDepartures

        #expect(departures.count == 67 + 65 + 61)
        #expect(departures.map(\.date) == departures.map(\.date).sorted())
        #expect(Set(departures.map(\.routeID)) == ["1_100225", "1_100259", "1_100214"])
        #expect(departures.allSatisfy { $0.route?.color != nil })
        #expect(departures.first { $0.routeID == "1_100225" }?.tripHeadsign == "Loyal Heights Greenwood")
    }

    @Test func `A good fetch saves today's timetable, once a day`() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var envelope = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: scheduleFixture)) as? [String: Any])
        var data = try #require(envelope["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        entry["date"] = Int64(now.timeIntervalSince1970 * 1000)
        data["entry"] = entry
        envelope["data"] = data
        let body = try JSONSerialization.data(withJSONObject: envelope)

        let dataLoader = MockDataLoader(testName: name)
        let requests = Counter()
        mockArrivals(dataLoader)
        mockSchedule(dataLoader, body: body) { _ in requests.increment() }
        let service = buildRESTService(dataLoader: dataLoader)
        let loader = BookmarkArrivalsLoader(savedArrivals: store, timeZone: .gmt, now: { now })

        _ = await loadOnce(loader, service: service)
        _ = await loadOnce(loader, service: service)

        #expect(requests.count == 1)
        let saved = try #require(store.load(kind: .schedule, stopID: stopID, regionID: pugetSoundRegionIdentifier))
        #expect(saved.body == body)
        #expect(saved.savedAt == now)
    }

    @Test func `A timetable saved yesterday is fetched again`() async throws {
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: Date()))
        store.save(Data("old".utf8), kind: .schedule, stopID: stopID, regionID: pugetSoundRegionIdentifier, savedAt: yesterday)
        let dataLoader = MockDataLoader(testName: name)
        let requests = Counter()
        mockArrivals(dataLoader)
        mockSchedule(dataLoader) { _ in requests.increment() }

        _ = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        #expect(requests.count == 1)
        let saved = try #require(store.load(kind: .schedule, stopID: stopID, regionID: pugetSoundRegionIdentifier))
        #expect(Calendar.current.isDateInToday(saved.savedAt))
    }

    /// The departures are what the rider came for; the timetable is extra.
    @Test func `A failed timetable fetch leaves the arrivals alone`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockArrivals(dataLoader)
        dataLoader.mock(data: Data("{}".utf8), statusCode: 500) { [schedulePath] request in
            request.url?.path.contains(schedulePath) ?? false
        }

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        #expect((try? result?.get())?.isEmpty == false)
        #expect(store.load(kind: .schedule, stopID: stopID, regionID: pugetSoundRegionIdentifier) == nil)
    }

    @Test func `Offline with only a timetable saved falls back to it`() async throws {
        let savedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let body = try scheduleBody(routeID: "1_A", headsign: "Downtown", departingInMinutes: [-3, 5, 20], otherRouteMinutes: 3)
        store.save(body, kind: .schedule, stopID: stopID, regionID: pugetSoundRegionIdentifier, savedAt: savedAt)
        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        let fallback = try #require(error as? SavedArrivalsFallback)
        #expect(fallback.arrivals.isEmpty)
        #expect(abs(fallback.savedAt.timeIntervalSince(savedAt)) < 1)
        // The trip that left 3 minutes ago is gone; the other route's stays.
        #expect(fallback.scheduledDepartures.count == 3)
        #expect(fallback.scheduledDepartures.filter { $0.routeID == "1_A" }.count == 2)
        #expect(fallback.scheduledDepartures.allSatisfy { $0.minutes >= 0 })
    }

    /// A saved trip that has left is dropped from the departures, but its
    /// prediction still counts: if it left ahead of its timetable time, that
    /// time must not bring it back.
    @Test func `The timetable skips saved trips that have already left`() async throws {
        let leftTripID = "1_39683959"
        store.save(try savedBody(departingInMinutes: [-1]), stopID: stopID, regionID: pugetSoundRegionIdentifier)
        let schedule = try scheduleBody(routeID: "1_A", headsign: "Downtown", departingInMinutes: [2, 20], tripIDs: [leftTripID, "later"])
        store.save(schedule, kind: .schedule, stopID: stopID, regionID: pugetSoundRegionIdentifier)
        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let result = await loadOnce(BookmarkArrivalsLoader(savedArrivals: store), service: buildRESTService(dataLoader: dataLoader))

        guard case .failure(let error) = result else {
            Issue.record("Expected a failure, got \(String(describing: result))")
            return
        }
        let fallback = try #require(error as? SavedArrivalsFallback)
        #expect(fallback.arrivals.isEmpty)
        #expect(fallback.scheduledDepartures.contains { $0.tripID == leftTripID } == false)
        #expect(fallback.scheduledDepartures.contains { $0.tripID == "later" })
    }

    // MARK: - BookmarkDataLoader

    @MainActor
    private final class Delegate: NSObject, BookmarkDataDelegate {
        func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader) {}
    }

    @MainActor
    private func makeTripBookmark(application: Application) throws -> Bookmark {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures
        let arrivalDeparture = try #require(arrivals.first)
        let bookmark = try #require(Bookmark(name: "Saved", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture))
        application.userDataStore.add(bookmark, to: nil)
        return bookmark
    }

    /// Offline, the card shows the saved departures with their save date;
    /// back online, live ones replace them and the date clears.
    @Test @MainActor
    func `The data loader shows saved departures offline and live ones after`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let bookmark = try makeTripBookmark(application: application)
        let key = try #require(TripBookmarkKey(bookmark: bookmark))
        let regionID = try #require(application.apiService?.regionIdentifier)

        let savedAt = Date(timeIntervalSince1970: 1_800_000_000)
        store.save(try savedBody(departingInMinutes: [8]), stopID: bookmark.stopID, regionID: regionID, savedAt: savedAt)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let delegate = Delegate()
        let loader = BookmarkDataLoader(
            application: application,
            delegate: delegate,
            bookmarkProvider: { [bookmark] },
            autoRefreshes: false,
            savedArrivals: store
        )

        await loader.loadDataAndWait()

        let offlineDate = try #require(loader.savedArrivalsDate(forStopID: bookmark.stopID))
        #expect(abs(offlineDate.timeIntervalSince(savedAt)) < 1)
        #expect(loader.dataForKey(key).isEmpty == false)
        #expect(loader.lastBatchHadError)

        dataLoader.replaceMappedResponses {
            self.mockArrivals($0)
            self.mockSchedule($0)
        }
        await loader.loadDataAndWait()

        #expect(loader.savedArrivalsDate(forStopID: bookmark.stopID) == nil)
        #expect(loader.hasFetchedData(forStopID: bookmark.stopID))
        #expect(loader.lastBatchHadError == false)
    }

    /// Once the saved real-time departures have all left, the bookmark's own
    /// route and headsign come from the timetable; other routes don't.
    @Test @MainActor
    func `Offline, a bookmark whose saved departures have left gets its timetable`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let bookmark = try makeTripBookmark(application: application)
        let key = try #require(TripBookmarkKey(bookmark: bookmark))
        let regionID = try #require(application.apiService?.regionIdentifier)

        store.save(try savedBody(departingInMinutes: [-10]), stopID: bookmark.stopID, regionID: regionID)
        let schedule = try scheduleBody(routeID: key.routeID, headsign: key.tripHeadsign, departingInMinutes: [6, 21, 36], otherRouteMinutes: 3)
        store.save(schedule, kind: .schedule, stopID: bookmark.stopID, regionID: regionID)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let loader = BookmarkDataLoader(application: application, delegate: Delegate(), bookmarkProvider: { [bookmark] }, autoRefreshes: false, savedArrivals: store)
        await loader.loadDataAndWait()

        #expect(loader.dataForKey(key).isEmpty)
        #expect(loader.savedArrivalsDate(forStopID: bookmark.stopID) != nil)
        let timetable = loader.scheduledDepartures(for: key)
        #expect(timetable.count == 3)
        #expect(timetable.allSatisfy { $0.routeID == key.routeID })

        dataLoader.replaceMappedResponses {
            self.mockArrivals($0)
            self.mockSchedule($0)
            self.stubAgenciesWithCoverage(dataLoader: $0, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        }
        await loader.loadDataAndWait()

        #expect(loader.scheduledDepartures(for: key).isEmpty)
    }

    @MainActor
    private func makeDestinationBookmark(application: Application) throws -> Bookmark {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures
        let arrivalDeparture = try #require(arrivals.first)
        let destinationStop = try #require(try Fixtures.loadSomeStops().first { $0.id != arrivalDeparture.stopID })
        let bookmark = try #require(Bookmark(name: "Commute", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture, destinationStop: destinationStop))
        application.userDataStore.add(bookmark, to: nil)
        return bookmark
    }

    /// Offline, with `origin` saved as a destination bookmark's stop timetable
    /// and `destination`, if given, as its destination's: the trip IDs of the
    /// bookmark's timetable departures, with and without the destination check.
    /// Each trip is a trip ID and its minutes from now.
    @MainActor
    private func offlineDestinationTripIDs(
        origin: [(String, Double)],
        destination: [(String, Double)]?,
        destinationDateShiftMinutes: Double = 0,
        pickupOnlyAtDestination: Set<String> = []
    ) async throws -> (toDestination: [String], all: [String]) {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let bookmark = try makeDestinationBookmark(application: application)
        let key = try #require(TripBookmarkKey(bookmark: bookmark))
        let destinationStopID = try #require(bookmark.destinationStopID)
        let regionID = try #require(application.apiService?.regionIdentifier)

        store.save(try savedBody(departingInMinutes: [-10]), stopID: bookmark.stopID, regionID: regionID)
        let originBody = try scheduleBody(routeID: key.routeID, headsign: key.tripHeadsign, departingInMinutes: origin.map(\.1), tripIDs: origin.map(\.0))
        store.save(originBody, kind: .schedule, stopID: bookmark.stopID, regionID: regionID)
        if let destination {
            let destinationBody = try scheduleBody(
                routeID: key.routeID, headsign: key.tripHeadsign, departingInMinutes: destination.map(\.1), tripIDs: destination.map(\.0),
                dateShiftMinutes: destinationDateShiftMinutes, pickupOnlyTripIDs: pickupOnlyAtDestination
            )
            store.save(destinationBody, kind: .schedule, stopID: destinationStopID, regionID: regionID)
        }
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))

        let loader = BookmarkDataLoader(application: application, delegate: Delegate(), bookmarkProvider: { [bookmark] }, autoRefreshes: false, savedArrivals: store)
        await loader.loadDataAndWait()

        return (
            loader.scheduledDepartures(for: key, destinationStopID: destinationStopID).map(\.tripID),
            loader.scheduledDepartures(for: key).map(\.tripID)
        )
    }

    /// Two trips share the route and headsign, but only one reaches the
    /// destination; a third reaches it before the origin. Offline, the
    /// destination bookmark's timetable keeps only the first.
    @Test @MainActor
    func `Offline, a destination bookmark's timetable leaves out short turns`() async throws {
        let tripIDs = try await offlineDestinationTripIDs(origin: [("full", 6), ("short", 21), ("loop", 36)], destination: [("full", 30), ("loop", 20)])
        #expect(tripIDs.toDestination == ["full"])
        #expect(tripIDs.all == ["full", "short", "loop"])
    }

    /// With no timetable saved for the destination, there is nothing to tell
    /// short turns apart by, so the route and headsign still decide.
    @Test @MainActor
    func `Offline, without the destination's timetable every matching trip stays`() async throws {
        let tripIDs = try await offlineDestinationTripIDs(origin: [("full", 6), ("short", 21)], destination: nil)
        #expect(tripIDs.toDestination == ["full", "short"])
    }

    /// Online, the destination's timetable is saved next to the origin's, so
    /// it is there the next time the device goes offline.
    @Test @MainActor
    func `A good fetch for a destination bookmark saves the destination's timetable`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let bookmark = try makeDestinationBookmark(application: application)
        let destinationStopID = try #require(bookmark.destinationStopID)
        let regionID = try #require(application.apiService?.regionIdentifier)

        mockArrivals(dataLoader)
        mockSchedule(dataLoader)
        // The trip schedule the live destination arrival needs: a failure is fine here.
        dataLoader.mock(data: Data("{}".utf8), statusCode: 404) { request in
            request.url?.path.contains("/api/where/trip-details") ?? false
        }

        let loader = BookmarkDataLoader(application: application, delegate: Delegate(), bookmarkProvider: { [bookmark] }, autoRefreshes: false, savedArrivals: store)
        await loader.loadDataAndWait()

        // The origin's and the destination's timetables are saved by separate
        // tasks that `loadDataAndWait()` doesn't wait for, so wait for both.
        await poll(
            until: {
                self.store.load(kind: .schedule, stopID: destinationStopID, regionID: regionID) != nil
                    && self.store.load(kind: .schedule, stopID: bookmark.stopID, regionID: regionID) != nil
            },
            "the origin's and the destination's timetables were never both saved"
        )
    }

    /// For today's timetable the server sends the time of the request, so the
    /// origin's and the destination's dates differ even on the same day.
    @Test @MainActor
    func `Offline, a destination timetable fetched later the same day still counts`() async throws {
        let tripIDs = try await offlineDestinationTripIDs(origin: [("full", 6), ("short", 21)], destination: [("full", 30)], destinationDateShiftMinutes: -1)
        #expect(tripIDs.toDestination == ["full"])
    }

    /// A trip that only picks riders up at the destination doesn't take a
    /// rider there.
    @Test @MainActor
    func `Offline, a pickup-only visit to the destination doesn't count`() async throws {
        let tripIDs = try await offlineDestinationTripIDs(
            origin: [("full", 6), ("pickup", 21)], destination: [("full", 30), ("pickup", 25)], pickupOnlyAtDestination: ["pickup"]
        )
        #expect(tripIDs.toDestination == ["full"])
    }

    /// A failed save keeps the destination's previous timetable. Its times
    /// are for another day, so they must not drop today's trips.
    @Test @MainActor
    func `Offline, a destination timetable from another day doesn't drop trips`() async throws {
        let tripIDs = try await offlineDestinationTripIDs(origin: [("full", 6), ("short", 21)], destination: [("full", 30 - 1440)], destinationDateShiftMinutes: -1440)
        #expect(tripIDs.toDestination == ["full", "short"])
    }

    /// Departures from an earlier fetch that aren't in the saved set have
    /// left, and must not linger on the card once the stop goes offline.
    @Test @MainActor
    func `Going offline replaces departures from an earlier fetch`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let bookmark = try makeTripBookmark(application: application)
        let key = try #require(TripBookmarkKey(bookmark: bookmark))
        let regionID = try #require(application.apiService?.regionIdentifier)

        let live = try savedBody(departingInMinutes: [10])
        dataLoader.mock(data: live) { [arrivalsPath] request in request.url?.path.contains(arrivalsPath) ?? false }
        mockSchedule(dataLoader)
        let loader = BookmarkDataLoader(application: application, delegate: Delegate(), bookmarkProvider: { [bookmark] }, autoRefreshes: false, savedArrivals: store)
        await loader.loadDataAndWait()
        #expect(loader.dataForKey(key).isEmpty == false)

        store.save(try savedBody(departingInMinutes: [-10]), stopID: bookmark.stopID, regionID: regionID)
        // The timetable mock stays: the first fetch's timetable save runs in
        // the background and may still be in flight.
        dataLoader.replaceMappedResponses {
            self.mockArrivalsError($0, URLError(.notConnectedToInternet))
            self.mockSchedule($0)
        }
        await loader.loadDataAndWait()

        #expect(loader.dataForKey(key).isEmpty)
    }

    /// A saved departure must not stay on the card, now looking live, when the
    /// first fetch back online has nothing for the bookmark.
    @Test @MainActor
    func `Back online, an empty response clears the saved departures`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let bookmark = try makeTripBookmark(application: application)
        let key = try #require(TripBookmarkKey(bookmark: bookmark))
        let regionID = try #require(application.apiService?.regionIdentifier)

        store.save(try savedBody(departingInMinutes: [8]), stopID: bookmark.stopID, regionID: regionID)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))
        let loader = BookmarkDataLoader(application: application, delegate: Delegate(), bookmarkProvider: { [bookmark] }, autoRefreshes: false, savedArrivals: store)
        await loader.loadDataAndWait()
        #expect(loader.dataForKey(key).isEmpty == false)

        let empty = try savedBody(departingInMinutes: [])
        dataLoader.replaceMappedResponses { [arrivalsPath] mock in
            mock.mock(data: empty) { request in request.url?.path.contains(arrivalsPath) ?? false }
            self.mockSchedule(mock)
        }
        await loader.loadDataAndWait()

        #expect(loader.savedArrivalsDate(forStopID: bookmark.stopID) == nil)
        #expect(loader.dataForKey(key).isEmpty)
    }

    // MARK: - Row model and text

    /// The trip schedule a destination arrival needs can't load offline, so the
    /// card must not sit on "Loading arrival…".
    @Test @MainActor
    func `Offline, a destination arrival that can't load shows no spinner`() throws {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures
        let arrivalDeparture = try #require(arrivals.first)
        let destinationStop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = try #require(Bookmark(name: "Home", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture, destinationStop: destinationStop))
        try #require(bookmark.hasDestination)

        let live = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [arrivalDeparture], highlightedTripIDs: [], destinationLookup: { _ in .pending })
        let offline = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [arrivalDeparture], highlightedTripIDs: [], savedArrivalsDate: Date(), destinationLookup: { _ in .pending })

        #expect(live.destinationStatus == .loading)
        #expect(offline.destinationStatus == nil)
    }

    /// A destination time cached from an earlier online fetch is an estimate
    /// for live data, so it stays off the card offline like the spinner does.
    @Test @MainActor
    func `Offline, a cached destination arrival is hidden too`() throws {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures
        let arrivalDeparture = try #require(arrivals.first)
        let destinationStop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = try #require(Bookmark(name: "Home", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture, destinationStop: destinationStop))
        try #require(bookmark.hasDestination)
        let arrival = DestinationArrival(arrivalDate: Date(), scheduledArrivalDate: Date(), isRealTime: true)

        let live = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [arrivalDeparture], highlightedTripIDs: [], destinationLookup: { _ in .arrives(arrival) })
        let offline = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [arrivalDeparture], highlightedTripIDs: [], savedArrivalsDate: Date(), destinationLookup: { _ in .arrives(arrival) })

        #expect(live.destinationStatus == .arrives(arrival))
        #expect(offline.destinationStatus == nil)
        #expect(offline.destinationStopName == bookmark.destinationStopName)
    }

    @Test @MainActor
    func `The card's saved line names the save time, and VoiceOver hears it first`() throws {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures
        let arrivalDeparture = try #require(arrivals.first)
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Work", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture, stop: stop)
        let formatters = Formatters(locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .gregorian), themeColors: ThemeColors.shared)
        let savedAt = Date()
        let time = formatters.timeFormatter.string(from: savedAt)
        // Upcoming: the fixture's own departure is from 2018, and offline a
        // departure that has left isn't shown or spoken.
        let now = Int(Date.timeIntervalSinceReferenceDate)
        let upcoming = try Fixtures.arrivalDeparture(scheduledArrival: now + 600, scheduledDeparture: now + 600, tripID: "upcoming")

        let live = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [arrivalDeparture], highlightedTripIDs: [], hasLoadedArrivalData: true)
        let offline = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [upcoming], highlightedTripIDs: [], savedArrivalsDate: savedAt)
        let offlineEmpty = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [], highlightedTripIDs: [], savedArrivalsDate: savedAt)

        #expect(formatters.savedArrivalsText(for: live) == nil)
        #expect(formatters.savedArrivalsText(for: offline) == "Offline, saved \(time)")
        #expect(formatters.accessibilityValue(for: offline)?.hasPrefix("Offline, saved \(time). ") == true)
        #expect(formatters.accessibilityValue(for: offlineEmpty) == "Offline, saved \(time).")

        // Saved on an earlier day: the date comes first, so the time can't be
        // mistaken for this morning.
        let yesterday = savedAt.addingTimeInterval(-2 * 86_400)
        let older = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [upcoming], highlightedTripIDs: [], savedArrivalsDate: yesterday)
        let olderText = try #require(formatters.savedArrivalsText(for: older))
        #expect(olderText != "Offline, saved \(formatters.timeFormatter.string(from: yesterday))")
        #expect(olderText.hasPrefix("Offline, saved "))
        #expect(olderText.count > "Offline, saved \(time)".count)
    }

    @Test @MainActor
    func `The timetable shows only offline, once the saved departures run out`() throws {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures
        let arrivalDeparture = try #require(arrivals.first)
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let trip = Bookmark(name: "Work", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture, stop: stop)
        let stopOnly = Bookmark(name: "Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let timetable = [ScheduledDeparture(tripID: "t", routeID: "r", tripHeadsign: "h", route: nil, date: Date().addingTimeInterval(600))]
        let now = Int(Date.timeIntervalSinceReferenceDate)
        let coming = try Fixtures.arrivalDeparture(scheduledArrival: now + 300, scheduledDeparture: now + 300, tripID: "coming")
        let left = try Fixtures.arrivalDeparture(scheduledArrival: now - 120, scheduledDeparture: now - 120, tripID: "left")

        let online = BookmarkRowViewModel(bookmark: trip, arrivalDepartures: [], highlightedTripIDs: [], scheduledDepartures: timetable)
        let offlineWithSaved = BookmarkRowViewModel(bookmark: trip, arrivalDepartures: [coming], highlightedTripIDs: [], savedArrivalsDate: Date(), scheduledDepartures: timetable)
        let offlineRunOut = BookmarkRowViewModel(bookmark: trip, arrivalDepartures: [], highlightedTripIDs: [], savedArrivalsDate: Date(), scheduledDepartures: timetable)
        // Its last saved departure left after the row was built: the timetable
        // takes over when drawn, without waiting for the next refresh.
        let offlineJustLeft = BookmarkRowViewModel(bookmark: trip, arrivalDepartures: [left], highlightedTripIDs: [], savedArrivalsDate: Date(), scheduledDepartures: timetable)
        let stopRow = BookmarkRowViewModel(bookmark: stopOnly, arrivalDepartures: [], highlightedTripIDs: [], savedArrivalsDate: Date(), scheduledDepartures: timetable)

        #expect(online.isShowingTimetable == false)
        #expect(offlineWithSaved.isShowingTimetable == false)
        #expect(offlineRunOut.isShowingTimetable)
        #expect(offlineJustLeft.isShowingTimetable)
        #expect(offlineJustLeft.upcomingScheduledDepartures.map(\.tripID) == ["t"])
        #expect(stopRow.isShowingTimetable)
    }

    /// A trip in the saved departures carries a prediction: if it left early,
    /// its timetable time must not bring it back.
    @Test @MainActor
    func `The timetable skips trips that were in the saved departures`() throws {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures
        let real = try #require(arrivals.first)
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let trip = Bookmark(name: "Work", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: real, stop: stop)
        let now = Int(Date.timeIntervalSinceReferenceDate)
        let leftEarly = try Fixtures.arrivalDeparture(scheduledArrival: now - 60, scheduledDeparture: now - 60, tripID: "early")
        let timetable = [
            ScheduledDeparture(tripID: "early", routeID: "r", tripHeadsign: "h", route: nil, date: Date().addingTimeInterval(120)),
            ScheduledDeparture(tripID: "next", routeID: "r", tripHeadsign: "h", route: nil, date: Date().addingTimeInterval(900))
        ]

        let row = BookmarkRowViewModel(bookmark: trip, arrivalDepartures: [leftEarly], highlightedTripIDs: [], savedArrivalsDate: Date(), scheduledDepartures: timetable)

        #expect(row.upcomingScheduledDepartures.map(\.tripID) == ["next"])
    }

    @Test @MainActor
    func `A timetable card says so, and VoiceOver reads the scheduled times`() throws {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures
        let arrivalDeparture = try #require(arrivals.first)
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Work", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture, stop: stop)
        let formatters = Formatters(locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .gregorian), themeColors: ThemeColors.shared)
        let timetable = [6.5, 21.5, 36.5].enumerated().map { index, minutes in
            ScheduledDeparture(tripID: "t\(index)", routeID: "r", tripHeadsign: "h", route: nil, date: Date().addingTimeInterval(minutes * 60))
        }

        let row = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [], highlightedTripIDs: [], savedArrivalsDate: Date(), scheduledDepartures: timetable)
        let value = try #require(formatters.accessibilityValue(for: row))

        #expect(formatters.savedArrivalsText(for: row) == "Offline, scheduled times")
        #expect(value.hasPrefix("Offline, scheduled times. scheduled to depart in 6 minutes at "))
        #expect(value.hasSuffix("Following two departures in 21 minutes and 36 minutes."))
    }

    /// Offline, the card redraws between refreshes, so a saved departure that
    /// leaves in between must go at once rather than read "-1m".
    @Test @MainActor
    func `Offline, a saved departure that has left drops out before the next refresh`() throws {
        let now = Int(Date.timeIntervalSinceReferenceDate)
        let left = try Fixtures.arrivalDeparture(scheduledArrival: now - 120, scheduledDeparture: now - 120, tripID: "left")
        let coming = try Fixtures.arrivalDeparture(scheduledArrival: now + 600, scheduledDeparture: now + 600, tripID: "coming")
        let real = try #require(try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile).arrivalsAndDepartures.first)
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Work", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: real, stop: stop)

        let online = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [left, coming], highlightedTripIDs: [])
        let offline = BookmarkRowViewModel(bookmark: bookmark, arrivalDepartures: [left, coming], highlightedTripIDs: [], savedArrivalsDate: Date())

        #expect(online.upcomingArrivalDepartures.map(\.tripID) == ["left", "coming"])
        #expect(offline.upcomingArrivalDepartures.map(\.tripID) == ["coming"])
    }

    // MARK: - SavedArrivalsStore & ScheduledDeparture Edge Conditions

    @Test
    func `Distinct raw stop IDs with delimiters map to different files and load back separately`() throws {
        let idColon = "agency:100"
        let idSlash = "agency/100"
        let colonData = Data("colon".utf8)
        let slashData = Data("slash".utf8)

        let colonURL = store.fileURL(kind: .arrivals, stopID: idColon, regionID: 1)
        let slashURL = store.fileURL(kind: .arrivals, stopID: idSlash, regionID: 1)
        #expect(colonURL != slashURL)
        #expect(colonURL.lastPathComponent != slashURL.lastPathComponent)

        store.save(colonData, kind: .arrivals, stopID: idColon, regionID: 1)
        store.save(slashData, kind: .arrivals, stopID: idSlash, regionID: 1)

        let loadedColon = try #require(store.load(kind: .arrivals, stopID: idColon, regionID: 1))
        let loadedSlash = try #require(store.load(kind: .arrivals, stopID: idSlash, regionID: 1))
        #expect(loadedColon.body == colonData)
        #expect(loadedSlash.body == slashData)
    }

    @Test
    func `ScheduledDeparture matches key on exact routeID and headsign and rejects partial or case mismatches`() {
        let departure = ScheduledDeparture(
            tripID: "trip_101",
            routeID: "Route_44",
            tripHeadsign: "Downtown Seattle",
            route: nil,
            date: Date()
        )

        let matchingKey = TripBookmarkKey(stopID: "stop_1", routeShortName: "44", routeID: "Route_44", tripHeadsign: "Downtown Seattle")
        let wrongRouteKey = TripBookmarkKey(stopID: "stop_1", routeShortName: "45", routeID: "Route_45", tripHeadsign: "Downtown Seattle")
        let wrongHeadsignKey = TripBookmarkKey(stopID: "stop_1", routeShortName: "44", routeID: "Route_44", tripHeadsign: "U-District")
        let caseMismatchRoute = TripBookmarkKey(stopID: "stop_1", routeShortName: "44", routeID: "route_44", tripHeadsign: "Downtown Seattle")
        let caseMismatchHeadsign = TripBookmarkKey(stopID: "stop_1", routeShortName: "44", routeID: "Route_44", tripHeadsign: "downtown seattle")

        #expect(departure.matches(matchingKey))
        #expect(!departure.matches(wrongRouteKey))
        #expect(!departure.matches(wrongHeadsignKey))
        #expect(!departure.matches(caseMismatchRoute))
        #expect(!departure.matches(caseMismatchHeadsign))
    }

    @Test
    func `ScheduledDeparture minutes floors negative intervals at the departure instant`() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let departure1SecAgo = ScheduledDeparture(tripID: "t0", routeID: "r", tripHeadsign: "h", route: nil, date: now.addingTimeInterval(-1))
        let departure59SecAgo = ScheduledDeparture(tripID: "t1", routeID: "r", tripHeadsign: "h", route: nil, date: now.addingTimeInterval(-59))
        let departure61SecAgo = ScheduledDeparture(tripID: "t2", routeID: "r", tripHeadsign: "h", route: nil, date: now.addingTimeInterval(-61))

        #expect(departure1SecAgo.minutes(from: now) == -1)
        #expect(departure59SecAgo.minutes(from: now) == -1)
        #expect(departure61SecAgo.minutes(from: now) == -2)
    }

    @Test
    func `ScheduleForStop scheduledDepartures prefers arrivalDate when departure is disabled and arrival is enabled`() throws {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: scheduleFixture)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        var routes = try #require(entry["stopRouteSchedules"] as? [[String: Any]])

        let arrivalEpochMs: Int64 = 1_700_000_600_000 // T + 600s
        let departureEpochMs: Int64 = 1_700_001_200_000 // T + 1200s

        // Construct a single route, single direction with drop-off only stop time (departureEnabled: false, arrivalEnabled: true)
        let stopTimeDict: [String: Any] = [
            "tripId": "drop_off_trip",
            "serviceId": "weekday",
            "arrivalTime": arrivalEpochMs,
            "departureTime": departureEpochMs,
            "arrivalEnabled": true,
            "departureEnabled": false,
            "stopHeadsign": "Drop-off Only"
        ]

        var firstRoute = routes[0]
        var firstDirections = try #require(firstRoute["stopRouteDirectionSchedules"] as? [[String: Any]])
        firstDirections[0]["scheduleStopTimes"] = [stopTimeDict]
        firstRoute["stopRouteDirectionSchedules"] = [firstDirections[0]]
        entry["stopRouteSchedules"] = [firstRoute]
        data["entry"] = entry
        root["data"] = data

        let modifiedJSON = try JSONSerialization.data(withJSONObject: root)
        let decoder = JSONDecoder()
        let response = try decoder.decode(RESTAPIResponse<ScheduleForStop>.self, from: modifiedJSON)
        let schedule = response.entry

        let departures = schedule.scheduledDepartures
        #expect(departures.count == 1)
        let departure = try #require(departures.first)
        #expect(departure.tripID == "drop_off_trip")
        #expect(departure.date == Date(timeIntervalSince1970: Double(arrivalEpochMs) / 1000.0))
    }

    @Test
    func `ScheduleForStop scheduledDepartures sorts multiple routes and directions chronologically`() throws {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: scheduleFixture)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        var routes = try #require(entry["stopRouteSchedules"] as? [[String: Any]])

        func makeStopTime(tripID: String, epochSeconds: Double) -> [String: Any] {
            [
                "tripId": tripID,
                "serviceId": "srv",
                "arrivalTime": Int64(epochSeconds * 1000),
                "departureTime": Int64(epochSeconds * 1000),
                "arrivalEnabled": true,
                "departureEnabled": true,
                "stopHeadsign": ""
            ]
        }

        // Route A with direction 1 (trip @ 300s) and direction 2 (trip @ 100s)
        var routeA = routes[0]
        routeA["routeId"] = "Route_A"
        var dirA1 = try #require((routeA["stopRouteDirectionSchedules"] as? [[String: Any]])?.first)
        dirA1["tripHeadsign"] = "Northbound"
        dirA1["scheduleStopTimes"] = [makeStopTime(tripID: "trip_A_300", epochSeconds: 1_700_000_300)]

        var dirA2 = dirA1
        dirA2["tripHeadsign"] = "Southbound"
        dirA2["scheduleStopTimes"] = [makeStopTime(tripID: "trip_A_100", epochSeconds: 1_700_000_100)]
        routeA["stopRouteDirectionSchedules"] = [dirA1, dirA2]

        // Route B with direction 1 (trip @ 200s)
        var routeB = routes[1]
        routeB["routeId"] = "Route_B"
        var dirB = try #require((routeB["stopRouteDirectionSchedules"] as? [[String: Any]])?.first)
        dirB["tripHeadsign"] = "Eastbound"
        dirB["scheduleStopTimes"] = [makeStopTime(tripID: "trip_B_200", epochSeconds: 1_700_000_200)]
        routeB["stopRouteDirectionSchedules"] = [dirB]

        entry["stopRouteSchedules"] = [routeA, routeB]
        data["entry"] = entry
        root["data"] = data

        let modifiedJSON = try JSONSerialization.data(withJSONObject: root)
        let decoder = JSONDecoder()
        let response = try decoder.decode(RESTAPIResponse<ScheduleForStop>.self, from: modifiedJSON)
        let schedule = response.entry

        let sortedTripIDs = schedule.scheduledDepartures.map(\.tripID)
        #expect(sortedTripIDs == ["trip_A_100", "trip_B_200", "trip_A_300"])
    }

    // MARK: - Loop-Route Multi-Visit Timetables

    @Test @MainActor
    func `Offline, caching an earlier loop visit keeps a later visit of the same trip in the timetable`() async throws {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: "arrivals_and_departures_for_stop_hart_6497.json")) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        let rawArrivals = try #require(entry["arrivalsAndDepartures"] as? [[String: Any]])

        let hartTripID = "Hillsborough Area Regional Transit_99905"
        let hartRouteID = "Hillsborough Area Regional Transit_18"
        let hartHeadsign = "South to UATC/Downtown/MTC"
        let hartStopID = "Hillsborough Area Regional Transit_6497"

        let visit11Raw = try #require(rawArrivals.first {
            ($0["tripId"] as? String) == hartTripID && ($0["stopSequence"] as? Int) == 11
        })
        let visit12Raw = try #require(rawArrivals.first {
            ($0["tripId"] as? String) == hartTripID && ($0["stopSequence"] as? Int) == 12
        })
        let visit11OrigMs = try #require((visit11Raw["scheduledDepartureTime"] as? NSNumber)?.int64Value)
        let visit12OrigMs = try #require((visit12Raw["scheduledDepartureTime"] as? NSNumber)?.int64Value)
        let gapMinutes = Double(visit12OrigMs - visit11OrigMs) / 60_000.0
        #expect(gapMinutes == 10.0)

        // Shift both visits together so visit 11 has expired (-1 min) and visit 12 is upcoming (+9 min).
        let nowMS = Date().timeIntervalSince1970 * 1000
        let visit11OffsetMinutes = -1.0
        let visit12OffsetMinutes = visit11OffsetMinutes + gapMinutes

        var shiftedVisit11 = visit11Raw
        let visit11ShiftedMs = Int64(nowMS + visit11OffsetMinutes * 60_000)
        for key in ["predictedArrivalTime", "predictedDepartureTime", "scheduledArrivalTime", "scheduledDepartureTime"] {
            shiftedVisit11[key] = visit11ShiftedMs
        }
        entry["arrivalsAndDepartures"] = [shiftedVisit11]
        data["entry"] = entry
        root["currentTime"] = Int64(nowMS)
        root["data"] = data
        let liveBodyExpiredVisit11 = try JSONSerialization.data(withJSONObject: root)

        let schedule = try scheduleBody(
            routeID: hartRouteID,
            headsign: hartHeadsign,
            departingInMinutes: [visit11OffsetMinutes, visit12OffsetMinutes],
            tripIDs: [hartTripID, hartTripID]
        )

        store.save(liveBodyExpiredVisit11, stopID: hartStopID, regionID: pugetSoundRegionIdentifier)
        store.save(schedule, kind: .schedule, stopID: hartStopID, regionID: pugetSoundRegionIdentifier)

        let dataLoader = MockDataLoader(testName: name)
        mockArrivalsError(dataLoader, URLError(.notConnectedToInternet))
        let service = buildRESTService(dataLoader: dataLoader)

        var delivered: Result<[ArrivalDeparture], Error>?
        for await (_, result) in BookmarkArrivalsLoader(savedArrivals: store).arrivals(for: [BookmarkArrivalsRequest(stopID: hartStopID)], using: service) {
            delivered = result
        }
        guard case .failure(let error) = delivered, let fallback = error as? SavedArrivalsFallback else {
            Issue.record("Expected SavedArrivalsFallback, got \(String(describing: delivered))")
            return
        }

        #expect(fallback.arrivals.isEmpty)
        let loopTimetable = fallback.scheduledDepartures.filter { $0.tripID == hartTripID }
        #expect(loopTimetable.count == 1)
        let keptVisit12 = try #require(loopTimetable.first)
        #expect(keptVisit12.minutes >= 7 && keptVisit12.minutes <= 9)

        // When both loop visits are still upcoming and only visit 11 is cached as live,
        // `BookmarkRowViewModel` must suppress only visit 11 and keep visit 12 in `scheduledDepartures`.
        let upcomingOffset11 = 1.0
        let upcomingOffset12 = upcomingOffset11 + gapMinutes
        var upcomingVisit11Raw = visit11Raw
        let upcoming11Ms = Int64(nowMS + upcomingOffset11 * 60_000)
        for key in ["predictedArrivalTime", "predictedDepartureTime", "scheduledArrivalTime", "scheduledDepartureTime"] {
            upcomingVisit11Raw[key] = upcoming11Ms
        }
        entry["arrivalsAndDepartures"] = [upcomingVisit11Raw]
        data["entry"] = entry
        root["data"] = data
        let upcomingLiveData = try JSONSerialization.data(withJSONObject: root)
        let decodedUpcoming11 = try #require(try service.decodeKeptBody(StopArrivals.self, from: upcomingLiveData).entry.arrivalsAndDepartures.first)

        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Loop Stop", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: decodedUpcoming11, stop: stop)
        let upcomingSchedule = [
            ScheduledDeparture(tripID: hartTripID, routeID: hartRouteID, tripHeadsign: hartHeadsign, route: nil, date: Date(timeIntervalSince1970: Double(upcoming11Ms) / 1000.0)),
            ScheduledDeparture(tripID: hartTripID, routeID: hartRouteID, tripHeadsign: hartHeadsign, route: nil, date: Date(timeIntervalSince1970: (nowMS + upcomingOffset12 * 60_000) / 1000.0))
        ]

        let row = BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: [decodedUpcoming11],
            highlightedTripIDs: [],
            savedArrivalsDate: Date(),
            scheduledDepartures: upcomingSchedule
        )

        #expect(row.scheduledDepartures.count == 1)
        #expect(abs(row.scheduledDepartures[0].date.timeIntervalSince(upcomingSchedule[1].date)) < 1)
    }
}
