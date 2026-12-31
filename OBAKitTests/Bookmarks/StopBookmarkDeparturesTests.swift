//
//  StopBookmarkDeparturesTests.swift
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

/// A saved stop's next departures: one request per stop however many bookmarks
/// share it, the stop page's route filters, and what its row shows and
/// VoiceOver reads in each state.
@Suite(.serialized)
final class StopBookmarkDeparturesTests: OBATestCase {

    private let arrivalsPath = "/api/where/arrivals-and-departures-for-stop"
    private let fixtureFile = "arrivals-and-departures-for-stop-1_10914.json"

    // Routes at stop 1_10914 that the fixture's references name.
    private let route43 = "1_100223"
    private let route44 = "1_100224"
    private let route48 = "1_100228"
    private let route49 = "1_100447"

    private var queue: OperationQueue!
    private var formatters: Formatters!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        formatters = Formatters(locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .gregorian), themeColors: ThemeColors.shared)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    @MainActor
    private final class DisplayErrorSpyApplication: Application {
        private(set) var displayErrorCallCount = 0

        override func displayError(_ error: Error) async {
            displayErrorCallCount += 1
        }
    }

    private func stubServices(_ dataLoader: MockDataLoader) {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
    }

    private func buildSpyApplication(dataLoader: MockDataLoader, transport: URLDataLoader? = nil) -> DisplayErrorSpyApplication {
        stubServices(dataLoader)
        let locationManager = MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let config = makeAppConfig(
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: LocationService(userDefaults: userDefaults, locationManager: locationManager),
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            dataLoader: transport ?? dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name,
            retryPolicy: .disabled
        )
        return DisplayErrorSpyApplication(config: config)
    }

    @MainActor
    private final class Delegate: NSObject, BookmarkDataDelegate {
        func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader) {}
    }

    private func makeLoader(_ application: Application, _ bookmarks: [Bookmark], delegate: Delegate, savedArrivals: SavedArrivalsStore? = nil) -> BookmarkDataLoader {
        BookmarkDataLoader(application: application, delegate: delegate, bookmarkProvider: { bookmarks }, autoRefreshes: false, savedArrivals: savedArrivals)
    }

    /// One departure in a response from `arrivalsBody(_:)`.
    private struct Departure {
        let routeID: String
        let minutes: Double
        var predicted = true
        var departureEnabled = true
    }

    /// The 1_10914 fixture's response with `departures` in place of its one,
    /// each `minutes` from now on its own trip. The route's short name comes
    /// from the fixture's references, so route 1_100223 reads "43".
    private func arrivalsBody(_ departures: [Departure]) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: fixtureFile)) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        let template = try #require((entry["arrivalsAndDepartures"] as? [[String: Any]])?.first)
        let nowMS = Date().timeIntervalSince1970 * 1000

        entry["arrivalsAndDepartures"] = departures.enumerated().map { index, departure in
            var copy = template
            copy["routeId"] = departure.routeID
            copy["routeShortName"] = nil
            copy["tripId"] = "trip_\(index)"
            copy["stopSequence"] = index + 1
            copy["predicted"] = departure.predicted
            copy["departureEnabled"] = departure.departureEnabled
            let time = Int64(nowMS + departure.minutes * 60_000)
            copy["scheduledArrivalTime"] = time
            copy["scheduledDepartureTime"] = time
            copy["predictedArrivalTime"] = departure.predicted ? time : 0
            copy["predictedDepartureTime"] = departure.predicted ? time : 0
            return copy
        }
        data["entry"] = entry
        root["data"] = data
        root["currentTime"] = Int64(nowMS)
        return try JSONSerialization.data(withJSONObject: root)
    }

    /// The timetable fixture with its first route (1_100225) leaving
    /// `firstRouteMinutes` from now and its second (1_100259)
    /// `secondRouteMinutes` from now. Its other trips are from 2025.
    private func timetableBody(firstRouteMinutes: Double, secondRouteMinutes: Double) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: "schedule-for-stop_1_75403.json")) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var entry = try #require(data["entry"] as? [String: Any])
        var routes = try #require(entry["stopRouteSchedules"] as? [[String: Any]])
        let nowMS = Date().timeIntervalSince1970 * 1000

        for (index, minutes) in [firstRouteMinutes, secondRouteMinutes].enumerated() {
            var directions = try #require(routes[index]["stopRouteDirectionSchedules"] as? [[String: Any]])
            var times = try #require(directions[0]["scheduleStopTimes"] as? [[String: Any]])
            times[0]["arrivalTime"] = Int64(nowMS + minutes * 60_000)
            times[0]["departureTime"] = Int64(nowMS + minutes * 60_000)
            directions[0]["scheduleStopTimes"] = times
            routes[index]["stopRouteDirectionSchedules"] = directions
        }
        entry["stopRouteSchedules"] = routes
        data["entry"] = entry
        root["data"] = data
        return try JSONSerialization.data(withJSONObject: root)
    }

    /// Matches arrivals requests, for `stopID` only when one is given.
    private func arrivalsMatcher(stopID: StopID? = nil) -> MockDataLoaderMatcher {
        let path = stopID.map { "\(arrivalsPath)/\($0)" } ?? arrivalsPath
        return { $0.url?.path.contains(path) ?? false }
    }

    private func mockArrivals(_ dataLoader: MockDataLoader, _ body: Data, stopID: StopID? = nil) {
        dataLoader.mock(data: body, matcher: arrivalsMatcher(stopID: stopID))
    }

    private func mockArrivalsStatus(_ dataLoader: MockDataLoader, _ statusCode: Int, stopID: StopID? = nil) {
        dataLoader.mock(data: Data(), statusCode: statusCode, matcher: arrivalsMatcher(stopID: stopID))
    }

    private func mockOffline(_ dataLoader: MockDataLoader) {
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet), matcher: arrivalsMatcher()))
    }

    private func arrivalsRequestCount(_ dataLoader: MockDataLoader) -> Int {
        let isArrivals = arrivalsMatcher()
        return dataLoader.recordedRequests.filter(isArrivals).count
    }

    /// Stop 1_10914, with the routes its references give it.
    private func fixtureStop() throws -> Stop {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile)
        let stop = try #require(arrivals.arrivalsAndDepartures.first?.stop)
        try #require(!(stop.routes ?? []).isEmpty)
        return stop
    }

    private func stopBookmark(_ name: String = "Campus Pkwy", stop: Stop) -> Bookmark {
        Bookmark(name: name, regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
    }

    /// A route 49 trip bookmark at stop 1_10914.
    private func tripBookmark() throws -> Bookmark {
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fixtureFile)
        let arrivalDeparture = try #require(arrivals.arrivalsAndDepartures.first)
        return try #require(Bookmark(name: "Route 49", regionIdentifier: pugetSoundRegionIdentifier, arrivalDeparture: arrivalDeparture))
    }

    private func hideRoutes(_ routeIDs: [RouteID], at stop: Stop, application: Application) throws {
        let region = try #require(application.currentRegion)
        application.stopPreferencesDataStore.set(stopPreferences: StopPreferences(sortType: .time, hiddenRoutes: routeIDs), stop: stop, region: region)
    }

    // MARK: - Loading

    /// A saved stop that trip bookmarks also use rides on their request.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `A saved stop and a trip bookmark at the same stop share one request`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let stop = try fixtureStop()
        let trip = try tripBookmark()
        let saved = stopBookmark(stop: stop)
        mockArrivals(dataLoader, try arrivalsBody([Departure(routeID: route49, minutes: 4.5), Departure(routeID: route43, minutes: 9.5)]))

        let delegate = Delegate()
        let loader = makeLoader(application, [trip, saved, stopBookmark("Same stop", stop: stop)], delegate: delegate)
        await loader.loadDataAndWait()

        #expect(arrivalsRequestCount(dataLoader) == 1)
        #expect(loader.isLoading == false)
        let row = BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application)
        #expect(row.upcomingArrivalDepartures.map(\.routeID) == [route49, route43])
        let tripKey = try #require(TripBookmarkKey(bookmark: trip))
        #expect(loader.dataForKey(tripKey).map(\.routeID) == [route49])
    }

    /// Matches the arrivals and timetable requests for any of `stops`.
    private func requestMatcher(forAnyOf stops: [Stop]) -> @Sendable (URLRequest) -> Bool {
        let stopIDs = stops.map(\.id)
        return { request in stopIDs.contains { request.url?.path.hasSuffix("/\($0).json") ?? false } }
    }

    /// Saved stops load at most four at a time, and a turn lasts until the
    /// stop's timetable is saved. Each stop is fetched once, and the batch
    /// still ends, so a pull to refresh returns and no row waits on "Loading...".
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Saved stops load four at a time, timetable saves included`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let stops = Array(try Fixtures.loadSomeStops().prefix(10))
        let gate = GatedDataLoader(dataLoader, gating: requestMatcher(forAnyOf: stops))
        let application = buildSpyApplication(dataLoader: dataLoader, transport: gate)
        mockArrivals(dataLoader, try arrivalsBody([Departure(routeID: route49, minutes: 4.5)]))
        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-stop_1_75403.json")) { $0.url?.path.contains("/api/where/schedule-for-stop") ?? false }

        let delegate = Delegate()
        let bookmarks = stops.map { stopBookmark($0.name, stop: $0) } + [stopBookmark("Same stop", stop: stops[0])]
        let loader = makeLoader(application, bookmarks, delegate: delegate, savedArrivals: makeSavedArrivalsStore())
        loader.loadData()
        await poll(until: { gate.inFlightCount == BookmarkDataLoader.savedStopLoadLimit }, "Saved stops never started")
        try await Task.sleep(for: .milliseconds(200))
        gate.releaseRequest()
        await poll(until: { !loader.isLoading }, "The batch never ended")

        #expect(arrivalsRequestCount(dataLoader) == stops.count)
        #expect(stops.allSatisfy { loader.hasFetchedData(forStopID: $0.id) })
        #expect(gate.maxInFlight == BookmarkDataLoader.savedStopLoadLimit)
    }

    /// What retires a batch while saved stops still wait their turn.
    enum BatchRetirement: CaseIterable, Sendable {
        /// The rider leaves the screen.
        case updatesCancelled
        /// The next refresh starts.
        case newerBatch
    }

    /// Once a batch is retired its results are thrown away, so the saved stops
    /// still waiting their turn must not load for it.
    @Test(.timeLimit(.minutes(1)), arguments: BatchRetirement.allCases) @MainActor
    func `Saved stops still waiting when a batch is retired never load for it`(_ retirement: BatchRetirement) async throws {
        let dataLoader = MockDataLoader(testName: name)
        let stops = Array(try Fixtures.loadSomeStops().prefix(10))
        let gate = GatedDataLoader(dataLoader, gating: requestMatcher(forAnyOf: stops))
        let application = buildSpyApplication(dataLoader: dataLoader, transport: gate)
        mockArrivals(dataLoader, try arrivalsBody([Departure(routeID: route49, minutes: 4.5)]))

        let delegate = Delegate()
        let loader = makeLoader(application, stops.map { stopBookmark($0.name, stop: $0) }, delegate: delegate)
        let limit = BookmarkDataLoader.savedStopLoadLimit
        loader.loadData()
        await poll(until: { gate.inFlightCount == limit }, "Saved stops never started")

        // The gate holds a request even after its task is cancelled, so the
        // retired batch's own four stay counted. A stop starting late joins them.
        let expectedAtGate: Int
        switch retirement {
        case .updatesCancelled:
            loader.cancelUpdates()
            await poll(until: { !loader.isLoading }, "The batch was never retired")
            expectedAtGate = limit
        case .newerBatch:
            loader.loadData()
            await poll(until: { gate.inFlightCount >= limit * 2 }, "The newer batch never started")
            expectedAtGate = limit * 2
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(gate.inFlightCount == expectedAtGate)

        gate.releaseRequest()
        await poll(until: { !loader.isLoading && gate.inFlightCount == 0 }, "The held requests never finished")
        try await Task.sleep(for: .milliseconds(200))

        // Only the newer batch's requests run to the end, one for each stop.
        #expect(arrivalsRequestCount(dataLoader) == (retirement == .newerBatch ? stops.count : 0))
        #expect(stops.allSatisfy { loader.hasFetchedData(forStopID: $0.id) } == (retirement == .newerBatch))
    }

    /// Saved stops waiting their turn don't hold back a trip bookmark's stop.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `A trip bookmark's stop loads while saved stops wait their turn`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let trip = try tripBookmark()
        let stops = Array(try Fixtures.loadSomeStops().filter { $0.id != trip.stopID }.prefix(6))
        let gate = GatedDataLoader(dataLoader, gating: requestMatcher(forAnyOf: stops))
        let application = buildSpyApplication(dataLoader: dataLoader, transport: gate)
        mockArrivals(dataLoader, try arrivalsBody([Departure(routeID: route49, minutes: 4.5)]))

        let delegate = Delegate()
        let loader = makeLoader(application, stops.map { stopBookmark($0.name, stop: $0) } + [trip], delegate: delegate)
        loader.loadData()
        let limit = BookmarkDataLoader.savedStopLoadLimit
        await poll(until: { loader.hasFetchedData(forStopID: trip.stopID) && gate.inFlightCount == limit }, "The trip bookmark's stop waited behind saved stops")
        try await Task.sleep(for: .milliseconds(200))

        #expect(gate.inFlightCount == limit)
        gate.releaseRequest()
        await poll(until: { !loader.isLoading }, "The batch never ended")
        #expect(stops.allSatisfy { loader.hasFetchedData(forStopID: $0.id) })
    }

    /// Only trip bookmarks raised an alert before saved stops loaded anything,
    /// so a stop that only saved stops use says so on its row instead, under
    /// the departures from the fetch before. The next good fetch clears it.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `A saved stop that fails to load says so on its row without an alert`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let stop = try fixtureStop()
        let saved = stopBookmark(stop: stop)
        let body = try arrivalsBody([Departure(routeID: route49, minutes: 4.5)])
        mockArrivals(dataLoader, body)

        let delegate = Delegate()
        let loader = makeLoader(application, [saved], delegate: delegate)
        await loader.loadDataAndWait()
        #expect(!BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application).stopDepartureLines(limit: 3, formatters: formatters).isEmpty)

        dataLoader.replaceMappedResponses { staging in
            self.stubServices(staging)
            self.mockArrivalsStatus(staging, 500)
        }
        await loader.loadDataAndWait()

        #expect(application.displayErrorCallCount == 0)
        #expect(loader.lastBatchHadError)
        #expect(loader.fetchFailed(forStopID: stop.id))
        let failed = BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application)
        let kept = failed.stopDepartureLines(limit: 3, formatters: formatters)
        #expect(kept.map(\.routeAndHeadsign) == ["49 - Downtown Seattle Broadway"])
        #expect(failed.stopStatusText(hasLines: true) == ErrorReport.Subject.arrivalTimes.title)
        #expect(failed.redrawsWithClock)
        #expect(formatters.accessibilityValue(for: failed) == "\(kept[0].spokenText). \(ErrorReport.Subject.arrivalTimes.title)")

        dataLoader.replaceMappedResponses { staging in
            self.stubServices(staging)
            self.mockArrivals(staging, body)
        }
        await loader.loadDataAndWait()

        #expect(loader.fetchFailed(forStopID: stop.id) == false)
        #expect(loader.lastBatchHadError == false)
    }

    /// A stop that a trip bookmark shares still raises the one alert it did.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `A failed stop that a trip bookmark shares raises one alert, as before`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let stop = try fixtureStop()
        mockArrivalsStatus(dataLoader, 500)

        let delegate = Delegate()
        let loader = makeLoader(application, [try tripBookmark(), stopBookmark(stop: stop)], delegate: delegate)
        await loader.loadDataAndWait()

        #expect(arrivalsRequestCount(dataLoader) == 1)
        #expect(application.displayErrorCallCount == 1)
    }

    /// A stop the server no longer has is settled, not failed or loading.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `A saved stop the server no longer has settles on no upcoming departures`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let saved = stopBookmark(stop: try fixtureStop())
        mockArrivalsStatus(dataLoader, 404)

        let delegate = Delegate()
        let loader = makeLoader(application, [saved], delegate: delegate)
        await loader.loadDataAndWait()

        #expect(application.displayErrorCallCount == 0)
        let row = BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application)
        #expect(row.hasLoadedArrivalData)
        #expect(row.fetchFailed == false)
        #expect(row.stopStatusText(hasLines: false) == BookmarkCardView.noDeparturesMessage(hasLoadedArrivalData: true))
    }

    // MARK: - Offline

    /// Offline, a saved stop lists its saved departures, says when they were
    /// saved, and raises no alert.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Offline, a saved stop lists its saved departures without an alert`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let stop = try fixtureStop()
        let saved = stopBookmark(stop: stop)
        let store = makeSavedArrivalsStore()
        let regionID = try #require(application.apiService?.regionIdentifier)
        store.save(try arrivalsBody([Departure(routeID: route43, minutes: 6.5), Departure(routeID: route49, minutes: -2.5)]), stopID: stop.id, regionID: regionID, savedAt: Date().addingTimeInterval(-300))
        mockOffline(dataLoader)

        let delegate = Delegate()
        let loader = makeLoader(application, [saved], delegate: delegate, savedArrivals: store)
        await loader.loadDataAndWait()

        #expect(application.displayErrorCallCount == 0)
        let row = BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application)
        #expect(row.fetchFailed == false)
        #expect(row.savedArrivalsDate != nil)
        #expect(row.upcomingArrivalDepartures.map(\.routeID) == [route43])
        #expect(row.stopStatusText(hasLines: true) == nil)
        #expect(formatters.accessibilityValue(for: row)?.hasPrefix("Offline, saved ") == true)
    }

    /// Once the saved departures have left, the saved timetable stands in,
    /// without the routes the rider hides at the stop.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Offline, a saved stop falls back to the timetable of the routes it shows`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let stop = try fixtureStop()
        let saved = stopBookmark(stop: stop)
        let store = makeSavedArrivalsStore()
        let regionID = try #require(application.apiService?.regionIdentifier)
        store.save(try arrivalsBody([Departure(routeID: route43, minutes: -10)]), stopID: stop.id, regionID: regionID)
        store.save(try timetableBody(firstRouteMinutes: 6.5, secondRouteMinutes: 3.5), kind: .schedule, stopID: stop.id, regionID: regionID)
        mockOffline(dataLoader)

        let delegate = Delegate()
        let loader = makeLoader(application, [saved], delegate: delegate, savedArrivals: store)
        await loader.loadDataAndWait()

        let everyRoute = BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application)
        #expect(everyRoute.upcomingScheduledDepartures.map(\.routeID) == ["1_100259", "1_100225"])

        try hideRoutes(["1_100259"], at: stop, application: application)
        let row = BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application)
        #expect(row.upcomingScheduledDepartures.map(\.routeID) == ["1_100225"])
        let lines = row.stopDepartureLines(limit: 3, formatters: formatters)
        #expect(lines.count == 1)
        #expect(lines.first?.spokenText.hasSuffix(Strings.scheduledNotRealTime) == true)
        #expect(formatters.accessibilityValue(for: row)?.hasPrefix(Formatters.offlineTimetableText) == true)
    }

    // MARK: - Filtering and Order

    /// A saved stop lists what the stop page would, soonest first across
    /// routes: the rider's departure filter and hidden routes apply, unless
    /// every route is hidden, and a trip riders can't board here is left out.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `A saved stop lists boardable departures soonest first across routes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let stop = try fixtureStop()
        let saved = stopBookmark(stop: stop)
        mockArrivals(dataLoader, try arrivalsBody([
            Departure(routeID: route49, minutes: 12.5),
            Departure(routeID: route43, minutes: 5.5),
            Departure(routeID: route44, minutes: 20.5, departureEnabled: false),
            Departure(routeID: route48, minutes: 15.5, predicted: false),
            Departure(routeID: route43, minutes: 30.5),
        ]))

        let delegate = Delegate()
        let loader = makeLoader(application, [saved], delegate: delegate)
        await loader.loadDataAndWait()
        func listed() -> [RouteID] {
            BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application).upcomingArrivalDepartures.map(\.routeID)
        }

        #expect(listed() == [route43, route49, route48, route43])

        try hideRoutes([route43], at: stop, application: application)
        #expect(listed() == [route49, route48])

        try hideRoutes((stop.routes ?? []).map(\.id), at: stop, application: application)
        #expect(listed() == [route43, route49, route48, route43])

        try hideRoutes([], at: stop, application: application)
        application.setArrivalDepartureFilter(.estimatedOnly)
        #expect(listed() == [route43, route49, route43])
    }

    /// Online too, a saved stop's row drops a departure as soon as it has
    /// left; a trip bookmark's card keeps doing what it did.
    @Test @MainActor
    func `A saved stop's row drops a departure that has left`() throws {
        let now = Int(Date.timeIntervalSinceReferenceDate)
        let coming = try Fixtures.arrivalDeparture(scheduledArrival: now + 300, scheduledDeparture: now + 300, tripID: "coming")
        let left = try Fixtures.arrivalDeparture(scheduledArrival: now - 120, scheduledDeparture: now - 120, tripID: "left")

        let stopRow = BookmarkRowViewModel(bookmark: stopBookmark(stop: try fixtureStop()), arrivalDepartures: [left, coming], highlightedTripIDs: [])
        let tripRow = BookmarkRowViewModel(bookmark: try tripBookmark(), arrivalDepartures: [left, coming], highlightedTripIDs: [])

        #expect(stopRow.upcomingArrivalDepartures.map(\.tripID) == ["coming"])
        #expect(tripRow.upcomingArrivalDepartures.map(\.tripID) == ["left", "coming"])
    }

    // MARK: - Row States

    /// With no departures to list, a saved stop's row says why, and VoiceOver
    /// says the same. A trip bookmark's card never says these.
    @Test @MainActor
    func `A saved stop's row says loading, no departures, or that loading failed`() throws {
        let saved = stopBookmark(stop: try fixtureStop())
        let loading = BookmarkRowViewModel(bookmark: saved, arrivalDepartures: [], highlightedTripIDs: [])
        let empty = BookmarkRowViewModel(bookmark: saved, arrivalDepartures: [], highlightedTripIDs: [], hasLoadedArrivalData: true)
        let failed = BookmarkRowViewModel(bookmark: saved, arrivalDepartures: [], highlightedTripIDs: [], hasLoadedArrivalData: true, fetchFailed: true)
        let offline = BookmarkRowViewModel(bookmark: saved, arrivalDepartures: [], highlightedTripIDs: [], hasLoadedArrivalData: true, savedArrivalsDate: Date())

        #expect(loading.stopStatusText(hasLines: false) == BookmarkCardView.noDeparturesMessage(hasLoadedArrivalData: false))
        #expect(empty.stopStatusText(hasLines: false) == BookmarkCardView.noDeparturesMessage(hasLoadedArrivalData: true))
        #expect(failed.stopStatusText(hasLines: false) == ErrorReport.Subject.arrivalTimes.title)
        #expect(failed.stopStatusText(hasLines: true) == ErrorReport.Subject.arrivalTimes.title)
        #expect(offline.stopStatusText(hasLines: false) == nil)
        #expect(empty.stopStatusText(hasLines: true) == nil)

        #expect(formatters.accessibilityValue(for: loading) == BookmarkCardView.noDeparturesMessage(hasLoadedArrivalData: false))
        #expect(formatters.accessibilityValue(for: failed) == ErrorReport.Subject.arrivalTimes.title)

        let trip = BookmarkRowViewModel(bookmark: try tripBookmark(), arrivalDepartures: [], highlightedTripIDs: [], fetchFailed: true)
        #expect(trip.fetchFailed == false)
        #expect(trip.redrawsWithClock == false)
        #expect(trip.stopStatusText(hasLines: false) == nil)
    }

    /// Online rows with departures still tick on the clock so their countdowns
    /// advance across a minute boundary even when a refresh returns an equal
    /// schedule payload and `sections` does not change.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Online whole-stop row ticks with the clock and decrements across a minute boundary`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let saved = stopBookmark(stop: try fixtureStop())
        // 121s remaining starts at 2m with 1s of headroom before dropping to 1m.
        mockArrivals(dataLoader, try arrivalsBody([
            Departure(routeID: route49, minutes: 121.0 / 60.0, predicted: false),
        ]))

        let loader = makeLoader(application, [saved], delegate: Delegate())
        await loader.loadDataAndWait()

        let row = BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application)
        #expect(row.savedArrivalsDate == nil)
        #expect(!row.fetchFailed)
        #expect(row.redrawsWithClock)

        let before = try #require(row.stopDepartureLines(limit: 3, formatters: formatters).first)
        #expect(before.countdown == "2m")

        await poll(
            until: { row.stopDepartureLines(limit: 3, formatters: self.formatters).first?.countdown == "1m" },
            timeout: .seconds(5),
            "Online whole-stop countdown did not decrement across the minute boundary"
        )
    }

    /// VoiceOver reads a saved stop's departures as one value, in the
    /// widget's words: three for a Bookmarks row, two for a home card.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `VoiceOver reads the departures a saved stop's row shows`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let saved = stopBookmark(stop: try fixtureStop())
        mockArrivals(dataLoader, try arrivalsBody([
            Departure(routeID: route43, minutes: 5.5),
            Departure(routeID: route49, minutes: 12.5),
            Departure(routeID: route48, minutes: 15.5, predicted: false),
            Departure(routeID: route43, minutes: 30.5),
        ]))

        let delegate = Delegate()
        let loader = makeLoader(application, [saved], delegate: delegate)
        await loader.loadDataAndWait()
        let row = BookmarkRowViewModel(stopBookmark: saved, loader: loader, application: application)

        let lines = row.stopDepartureLines(limit: 3, formatters: formatters)
        try #require(lines.count == 3)
        let first = try #require(row.upcomingArrivalDepartures.first)
        #expect(lines[0].routeAndHeadsign == "43 - Downtown Seattle Broadway")
        #expect(lines[0].spokenText == "43 - Downtown Seattle Broadway, \(formatters.explanation(from: first)), \(formatters.deviationLabel(for: first))")
        #expect(formatters.accessibilityValue(for: row) == lines.map(\.spokenText).joined(separator: ". "))
        #expect(HomeBookmarkCard.accessibilityValue(for: row, formatters: formatters) == lines.prefix(2).map(\.spokenText).joined(separator: ". "))
    }

    // MARK: - Both Layouts

    /// The Bookmarks list and the home cards build a saved stop's row from
    /// the same fetch, so both show the same departures.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `The Bookmarks list and the home cards both show a saved stop's departures`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        application.userDataStore.add(stopBookmark(stop: try fixtureStop()), to: nil)
        mockArrivals(dataLoader, try arrivalsBody([Departure(routeID: route49, minutes: 12.5), Departure(routeID: route43, minutes: 5.5)]))

        let list = BookmarksViewModel(application: application)
        await list.refreshAndWait()
        let listRow = try #require(list.sections.flatMap(\.rows).first)
        #expect(listRow.upcomingArrivalDepartures.map(\.routeID) == [route43, route49])

        let home = HomeBookmarksSectionModel(application: application, limit: 4)
        #expect(home.loadIfNeeded())
        await poll(until: { home.rows.first?.hasLoadedArrivalData == true }, "The home card never loaded")
        #expect(home.rows.first?.upcomingArrivalDepartures.map(\.routeID) == [route43, route49])
    }

    /// The Bookmarks list builds a saved stop's row the way the stop page
    /// lists it, hidden routes left out, each time it rebuilds. A failed
    /// refresh brings no update, so the row says so as the batch ends.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `The Bookmarks list shows a saved stop's departures, then that a refresh failed`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let stop = try fixtureStop()
        application.userDataStore.add(stopBookmark(stop: stop), to: nil)
        try hideRoutes([route44], at: stop, application: application)
        mockArrivals(dataLoader, try arrivalsBody([Departure(routeID: route49, minutes: 12.5), Departure(routeID: route44, minutes: 3.5), Departure(routeID: route43, minutes: 5.5)]))

        let list = BookmarksViewModel(application: application)
        await list.refreshAndWait()
        list.rebuildSections()
        let row = try #require(list.sections.flatMap(\.rows).first)
        #expect(row.upcomingArrivalDepartures.map(\.routeID) == [route43, route49])

        dataLoader.replaceMappedResponses { staging in
            self.stubServices(staging)
            self.mockArrivalsStatus(staging, 500)
        }
        await list.refreshAndWait()
        let failed = try #require(list.sections.flatMap(\.rows).first)
        #expect(failed.fetchFailed)
        #expect(failed.upcomingArrivalDepartures.map(\.routeID) == [route43, route49])
        #expect(failed.stopStatusText(hasLines: true) == ErrorReport.Subject.arrivalTimes.title)
        #expect(application.displayErrorCallCount == 0)
    }

    /// A failed fetch brings the list no update, so it learns of it as the
    /// batch ends. That refresh rebuilds only saved stops: a trip bookmark's
    /// changed countdown still flashes.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `As a batch ends, the list marks a failed saved stop and a trip bookmark still flashes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        let trip = try tripBookmark()
        let other = try #require(try Fixtures.loadSomeStops().first { $0.id != trip.stopID })
        application.userDataStore.add(trip, to: nil)
        application.userDataStore.add(stopBookmark("Other", stop: other), to: nil)
        mockArrivals(dataLoader, try arrivalsBody([Departure(routeID: route49, minutes: 10.5)]), stopID: trip.stopID)
        mockArrivalsStatus(dataLoader, 500, stopID: other.id)

        let list = BookmarksViewModel(application: application)
        await list.refreshAndWait()

        let failed = try #require(list.sections.flatMap(\.rows).first { !$0.isTripBookmark })
        #expect(failed.fetchFailed)
        #expect(list.lastRefreshHadError)
        #expect(application.displayErrorCallCount == 0)

        let later = try arrivalsBody([Departure(routeID: route49, minutes: 12.5)])
        dataLoader.replaceMappedResponses { staging in
            self.stubServices(staging)
            self.mockArrivals(staging, later, stopID: trip.stopID)
            self.mockArrivalsStatus(staging, 500, stopID: other.id)
        }
        await list.refreshAndWait()

        let tripRow = try #require(list.sections.flatMap(\.rows).first { $0.isTripBookmark })
        #expect(!tripRow.highlightedTripIDs.isEmpty)
    }

    /// The home card learns of a failure as the batch ends, too.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `The home card marks a saved stop whose fetch failed`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildSpyApplication(dataLoader: dataLoader)
        application.userDataStore.add(stopBookmark(stop: try fixtureStop()), to: nil)
        mockArrivalsStatus(dataLoader, 500)

        let home = HomeBookmarksSectionModel(application: application, limit: 4)
        #expect(home.loadIfNeeded())
        await poll(until: { home.rows.first?.fetchFailed == true }, "The home card never showed the failure")
        #expect(application.displayErrorCallCount == 0)
    }
}
