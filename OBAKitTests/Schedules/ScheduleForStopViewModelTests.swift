//
//  ScheduleForStopViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import os
import Testing
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_cast

@Suite(.serialized)
final class ScheduleForStopViewModelTests: OBATestCase {
    let stopID = "1_75403"
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helper Methods

    func createApplication(
        dataLoader: MockDataLoader,
        transport: URLDataLoader? = nil,
        savedArrivals: SavedArrivalsStore? = nil
    ) -> Application {
        stubRegions(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: transport ?? dataLoader,
            fixedRegionName: savedArrivals == nil ? nil : Fixtures.pugetSoundRegion.name,
            savedArrivals: savedArrivals
        )

        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        return Application(config: config)
    }

    func stubScheduleForStop(dataLoader: MockDataLoader) {
        stubScheduleForStop(dataLoader: dataLoader, data: Fixtures.loadData(file: "schedule-for-stop_1_75403.json"))
    }

    /// Serves `data` as this stop's schedule, only on `date` (yyyy-MM-dd) when one is given.
    func stubScheduleForStop(dataLoader: MockDataLoader, data: Data, date: String? = nil) {
        dataLoader.mock(data: data) { [stopID] request in
            guard let url = request.url, url.path.contains("/schedule-for-stop/\(stopID).json") else { return false }
            guard let date else { return true }
            return url.query?.contains("date=\(date)") == true
        }
    }

    /// Route 1_east runs both ways, and 1_west's one departure falls between
    /// two of 1_east's. Each direction lists its own departures in time order,
    /// as the server does, and one of them overrides the headsign at this stop.
    /// The trip IDs sort in neither time order nor listed order.
    private let twoRouteSchedule = Data("""
    {"code":200,"currentTime":1765065600000,"data":{"entry":{"date":1765036800000,"stopId":"1_75403","stopRouteSchedules":[
    {"routeId":"1_east","stopRouteDirectionSchedules":[
    {"tripHeadsign":"Downtown","scheduleFrequencies":[],"scheduleStopTimes":[
    {"tripId":"1_77","serviceId":"1_s","arrivalTime":1765065600000,"departureTime":1765065600000,"arrivalEnabled":true,"departureEnabled":true,"stopHeadsign":"Downtown Express"},
    {"tripId":"1_45","serviceId":"1_s","arrivalTime":1765068000000,"departureTime":1765068000000,"arrivalEnabled":true,"departureEnabled":true,"stopHeadsign":""}]},
    {"tripHeadsign":"Uptown","scheduleFrequencies":[],"scheduleStopTimes":[
    {"tripId":"1_12","serviceId":"1_s","arrivalTime":1765066800000,"departureTime":1765066800000,"arrivalEnabled":true,"departureEnabled":true,"stopHeadsign":""}]}]},
    {"routeId":"1_west","stopRouteDirectionSchedules":[
    {"tripHeadsign":"Ballard","scheduleFrequencies":[],"scheduleStopTimes":[
    {"tripId":"1_90","serviceId":"1_s","arrivalTime":1765066200000,"departureTime":1765066200000,"arrivalEnabled":true,"departureEnabled":true,"stopHeadsign":""}]}]}]},
    "references":{"agencies":[],"routes":[],"situations":[],"stopTimes":[],"stops":[],"trips":[]}},"text":"OK","version":2}
    """.utf8)

    // MARK: - Initialization Tests

    @Test @MainActor
    func `Init sets stop ID`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        #expect(viewModel.stopID == stopID)
    }

    @Test @MainActor
    func `Init sets initial date`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let testDate = Date(timeIntervalSince1970: 1733529600) // 2024-12-07

        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app, initialDate: testDate)

        #expect(Calendar.current.isDate(viewModel.selectedDate, inSameDayAs: testDate))
    }

    @Test @MainActor
    func `Init selected route ID is nil`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        #expect(viewModel.selectedRouteID == nil)
    }

    @Test @MainActor
    func `Init with route ID sets selected route ID`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let testRouteID = "1_100259"

        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: testRouteID, application: app)

        #expect(viewModel.selectedRouteID == testRouteID)
    }

    @Test @MainActor
    func `Fetch schedule preserves preselected route ID if present`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let testRouteID = "1_100259"

        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: testRouteID, application: app)
        await viewModel.fetchSchedule()

        #expect(viewModel.selectedRouteID == testRouteID)
    }

    @Test @MainActor
    func `Offline timetable uses only the saved service day`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { [stopID] request in
            request.url?.path.contains("/schedule-for-stop/\(stopID).json") == true
        })
        let store = makeSavedArrivalsStore()
        let app = createApplication(dataLoader: dataLoader, savedArrivals: store)
        let regionID = Fixtures.pugetSoundRegion.regionIdentifier
        let date = Date(timeIntervalSince1970: 1765036800)
        let savedAt = Date.now.addingTimeInterval(-60)
        store.save(twoRouteSchedule, kind: .schedule, stopID: stopID, regionID: regionID, savedAt: savedAt)

        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: "1_east", application: app, initialDate: date)
        await viewModel.fetchSchedule()

        #expect(viewModel.error == nil)
        let actualSavedAt = try #require(viewModel.savedScheduleAt)
        #expect(abs(actualSavedAt.timeIntervalSince(savedAt)) < 1)
        #expect(viewModel.departuresForSelectedRoute.map(\.tripID) == ["1_77", "1_12", "1_45"])

        viewModel.selectedDate = date.addingTimeInterval(24 * 3600)
        await viewModel.fetchSchedule()

        #expect(viewModel.error != nil)
        #expect(viewModel.departuresForSelectedRoute.isEmpty)
    }

    @Test @MainActor
    func `Today’s timetable is saved without replacing it when another day is viewed`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let store = makeSavedArrivalsStore()
        let app = createApplication(dataLoader: dataLoader, savedArrivals: store)
        let regionID = Fixtures.pugetSoundRegion.regionIdentifier
        let today = Date()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = app.formatters.timeZone
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let stringFormatter = DateFormatter()
        stringFormatter.locale = Locale(identifier: "en_US_POSIX")
        stringFormatter.timeZone = app.formatters.timeZone
        stringFormatter.dateFormat = "yyyy-MM-dd"
        let todayBody = timetableBody(for: today)
        stubScheduleForStop(dataLoader: dataLoader, data: todayBody, date: stringFormatter.string(from: today))
        stubScheduleForStop(dataLoader: dataLoader, data: timetableBody(for: tomorrow), date: stringFormatter.string(from: tomorrow))

        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: "1_east", application: app, initialDate: today)
        await viewModel.fetchSchedule()

        #expect(viewModel.error == nil)
        #expect(viewModel.savedScheduleAt == nil)
        #expect(store.load(kind: .schedule, stopID: stopID, regionID: regionID)?.body == todayBody)

        viewModel.selectedDate = tomorrow
        await viewModel.fetchSchedule()

        #expect(viewModel.error == nil)
        #expect(viewModel.savedScheduleAt == nil)
        #expect(store.load(kind: .schedule, stopID: stopID, regionID: regionID)?.body == todayBody)
    }

    private func timetableBody(for date: Date) -> Data {
        let milliseconds = Int64(date.timeIntervalSince1970 * 1000)
        return Data(String(decoding: twoRouteSchedule, as: UTF8.self)
            .replacingOccurrences(of: "\"date\":1765036800000", with: "\"date\":\(milliseconds)").utf8)
    }

    // MARK: - Stop Name Tests

    @Test @MainActor
    func `Stop name before fetch returns stop ID`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        #expect(viewModel.stopName == stopID)
    }

    // MARK: - Available Routes Tests

    @Test @MainActor
    func `Available routes before fetch is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        #expect(viewModel.availableRoutes.isEmpty)
    }

    // MARK: - Route Selection Tests

    @Test @MainActor
    func `Select route updates selected route ID`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        let testRouteID = "test_route_123"
        viewModel.selectRoute(testRouteID)

        #expect(viewModel.selectedRouteID == testRouteID)
    }

    @Test @MainActor
    func `Select route can be called multiple times`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        viewModel.selectRoute("route_1")
        #expect(viewModel.selectedRouteID == "route_1")

        viewModel.selectRoute("route_2")
        #expect(viewModel.selectedRouteID == "route_2")

        viewModel.selectRoute("route_3")
        #expect(viewModel.selectedRouteID == "route_3")
    }

    // MARK: - Route Validation Tests

    @Test @MainActor
    func `Fetch schedule selects the first route when none is selected`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        await viewModel.fetchSchedule()

        #expect(viewModel.selectedRouteID == "1_100225")
    }

    /// The rider picked a route, then a date that route doesn't run on. The
    /// new date's first route replaces it, rather than an empty list.
    @Test @MainActor
    func `Fetch schedule falls back to the new date's first route when the selected one is missing`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader, data: Fixtures.loadData(file: "schedule-for-stop_1_75403.json"), date: "2025-12-05")
        stubScheduleForStop(dataLoader: dataLoader, data: twoRouteSchedule, date: "2025-12-06")
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))

        let day1 = Date(timeIntervalSince1970: 1_764_950_400) // 2025-12-05 UTC
        let day2 = Date(timeIntervalSince1970: 1_765_036_800) // 2025-12-06 UTC
        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: "1_100259", application: app, initialDate: day1)
        await viewModel.fetchSchedule()
        #expect(viewModel.scheduleData?.stopRouteSchedules.map(\.routeID) == ["1_100225", "1_100259", "1_100214"])
        #expect(viewModel.selectedRouteID == "1_100259")

        viewModel.selectedDate = day2
        await viewModel.fetchSchedule()

        #expect(viewModel.scheduleData?.stopRouteSchedules.map(\.routeID) == ["1_east", "1_west"])
        #expect(viewModel.selectedRouteID == "1_east")
    }

    @Test @MainActor
    func `A fresh timetable clears the preceding feed-expiry notice`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let service = buildRESTService(dataLoader: dataLoader)
        let zone = try #require(TimeZone(secondsFromGMT: 0))
        app.formatters.timeZone = zone
        let date = Date(timeIntervalSince1970: 1_765_065_600)
        let anotherDate = date.addingTimeInterval(86_400)
        let expiredURL = service.urlBuilder.getScheduleForStop(id: stopID, date: date, timeZone: zone)
        let freshURL = service.urlBuilder.getScheduleForStop(id: stopID, date: anotherDate, timeZone: zone)
        dataLoader.mock(url: expiredURL, with: twoRouteSchedule, headers: ["X-Data-Expired": "true"], matchQueryParameters: true)
        dataLoader.mock(url: freshURL, with: twoRouteSchedule, matchQueryParameters: true)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app, initialDate: date, apiServiceProvider: { service })

        await viewModel.fetchSchedule()
        #expect(viewModel.isStaticDataExpired)
        #expect(viewModel.contentState.isContent)

        viewModel.selectedDate = anotherDate
        await viewModel.fetchSchedule()
        #expect(!viewModel.isStaticDataExpired)
        #expect(viewModel.contentState.isContent)
    }

    // MARK: - Departures for Selected Route Tests

    @Test @MainActor
    func `Departures for the selected route merge its directions in time order`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader, data: twoRouteSchedule)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: "1_east", application: app)

        await viewModel.fetchSchedule()
        let departures = viewModel.departuresForSelectedRoute

        #expect(departures.map(\.tripID) == ["1_77", "1_12", "1_45"])
        #expect(departures.map(\.time) == [
            Date(timeIntervalSince1970: 1_765_065_600),
            Date(timeIntervalSince1970: 1_765_066_800),
            Date(timeIntervalSince1970: 1_765_068_000)
        ])
    }

    @Test @MainActor
    func `Departures use the stop headsign, or the direction's when it is blank`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader, data: twoRouteSchedule)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: "1_east", application: app)

        await viewModel.fetchSchedule()

        #expect(viewModel.departuresForSelectedRoute.map(\.headsign) == ["Downtown Express", "Uptown", "Downtown"])
    }

    @Test @MainActor
    func `Departures show only the selected route, and none for a route the schedule lacks`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader, data: twoRouteSchedule)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: "1_east", application: app)
        await viewModel.fetchSchedule()

        viewModel.selectRoute("1_west")
        #expect(viewModel.departuresForSelectedRoute.map(\.tripID) == ["1_90"])

        viewModel.selectRoute("1_missing")
        #expect(viewModel.departuresForSelectedRoute.isEmpty)
    }

    @Test @MainActor
    func `Arrival-only stop time uses arrivalDate, labels as arrival, and skips disabled entries`() async throws {
        // arrivalEpoch = 1_765_066_200_000 (2025-12-07 00:10:00 UTC)
        let scheduleJSON = Data("""
        {"code":200,"currentTime":1765065600000,"data":{"entry":{"date":1765036800000,"stopId":"1_75403","stopRouteSchedules":[
        {"routeId":"1_terminal","stopRouteDirectionSchedules":[
        {"tripHeadsign":"Terminal","scheduleFrequencies":[],"scheduleStopTimes":[
        {"tripId":"1_arr_only","serviceId":"1_s","arrivalTime":1765066200000,"departureTime":0,"arrivalEnabled":true,"departureEnabled":false,"stopHeadsign":""},
        {"tripId":"1_dep_ok","serviceId":"1_s","arrivalTime":0,"departureTime":1765065600000,"arrivalEnabled":false,"departureEnabled":true,"stopHeadsign":""},
        {"tripId":"1_disabled","serviceId":"1_s","arrivalTime":0,"departureTime":0,"arrivalEnabled":false,"departureEnabled":false,"stopHeadsign":""}]}]}]},
        "references":{"agencies":[],"routes":[],"situations":[],"stopTimes":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """.utf8)

        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader, data: scheduleJSON)
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        app.formatters.timeFormatter.locale = Locale(identifier: "en_US")

        let viewModel = ScheduleForStopViewModel(stopID: stopID, routeID: "1_terminal", application: app)
        await viewModel.fetchSchedule()

        let rows = viewModel.departuresForSelectedRoute
        #expect(rows.map(\.tripID) == ["1_dep_ok", "1_arr_only"])

        let savedDepartures = try #require(viewModel.scheduleData?.scheduledDepartures)
        let savedByTrip = Dictionary(uniqueKeysWithValues: savedDepartures.map { ($0.tripID, $0.date) })
        #expect(rows[0].time == Date(timeIntervalSince1970: 1_765_065_600))
        #expect(!rows[0].isArrivalOnly)
        #expect(rows[1].time == Date(timeIntervalSince1970: 1_765_066_200))
        #expect(rows[1].time == savedByTrip["1_arr_only"])
        #expect(rows[1].isArrivalOnly)

        let normalize: (String) -> String = { $0.replacingOccurrences(of: "\u{202F}", with: " ") }
        #expect(normalize(viewModel.formatRowTime(for: rows[0])) == "12:00 AM")
        #expect(normalize(viewModel.formatRowTime(for: rows[1])) == "Arrives 12:10 AM")
    }

    // MARK: - Loading State Tests

    @Test @MainActor
    func `Is loading initially false`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Error initially nil`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        #expect(viewModel.error == nil)
    }

    @Test @MainActor
    func `Schedule data initially nil`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        #expect(viewModel.scheduleData == nil)
    }

    /// `.task(id:)` cancels the in-flight fetch when the date changes.
    /// `URLSession` throws `URLError.cancelled`, which must not become the
    /// visible error or the replacement fetch shows "Unable to load".
    @Test @MainActor
    func `Cancelled fetch does not set error`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        let task = Task { await viewModel.fetchSchedule() }
        task.cancel()
        await task.value

        #expect(!viewModel.isLoading)
        #expect(viewModel.error == nil)
        #expect(viewModel.scheduleData == nil)
        guard case .empty = viewModel.contentState else {
            Issue.record("Expected .empty after cancellation, got \(viewModel.contentState)")
            return
        }
    }

    /// A request can fail with `URLError.cancelled` though the fetch's task
    /// wasn't cancelled. That is a failure with Retry: returning on it showed
    /// "no schedule", with no Retry and no date picker.
    @Test @MainActor
    func `A request cancelled below the model sets error`() async {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) {
            $0.url?.path.contains("/schedule-for-stop/") ?? false
        })
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        await viewModel.fetchSchedule()

        #expect(!viewModel.isLoading)
        #expect(viewModel.error != nil)
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected .failed after a stray cancellation, got \(viewModel.contentState)")
            return
        }
    }

    @Test @MainActor
    func `Cancelling an in-flight fetch clears isLoading`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let gate = GatedDataLoader(dataLoader) { [stopID] request in
            request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        let task = Task { await viewModel.fetchSchedule() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)
        guard case .loading = viewModel.contentState else {
            Issue.record("Expected .loading while in flight, got \(viewModel.contentState)")
            return
        }

        task.cancel()
        gate.releaseRequest()
        await task.value

        #expect(!viewModel.isLoading)
        #expect(viewModel.error == nil)
        #expect(viewModel.scheduleData == nil)
        guard case .empty = viewModel.contentState else {
            Issue.record("Expected .empty after cancellation, got \(viewModel.contentState)")
            return
        }
    }

    @Test @MainActor
    func `Cancelling after server reply clears isLoading and discards response`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let gate = GatedDataLoader(
            dataLoader,
            gating: { [stopID] request in
                request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false
            },
            holdsAfterResponse: true
        )
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        let task = Task { await viewModel.fetchSchedule() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        task.cancel()
        gate.releaseRequest()
        await task.value

        #expect(!viewModel.isLoading)
        #expect(viewModel.error == nil)
        #expect(viewModel.scheduleData == nil)
        guard case .empty = viewModel.contentState else {
            Issue.record("Expected .empty after late cancellation, got \(viewModel.contentState)")
            return
        }
    }

    @Test @MainActor
    func `Cancelling a reload clears isLoading and preserves existing schedule`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let gateReloads = SendableBox(false)
        let gate = GatedDataLoader(dataLoader) { [stopID, gateReloads] request in
            gateReloads.value && (request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        await viewModel.fetchSchedule()
        try #require(viewModel.scheduleData != nil)
        #expect(!viewModel.isLoading)

        gateReloads.value = true
        let reload = Task { await viewModel.fetchSchedule() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        reload.cancel()
        gate.releaseRequest()
        await reload.value

        #expect(!viewModel.isLoading)
        #expect(viewModel.error == nil)
        #expect(viewModel.scheduleData != nil)
        guard case .content = viewModel.contentState else {
            Issue.record("Expected .content when reload cancels, got \(viewModel.contentState)")
            return
        }
    }

    @Test @MainActor
    func `Cancelling a superseded fetch keeps isLoading true until newer fetch finishes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)

        let isStopSchedule: @Sendable (URLRequest) -> Bool = { [stopID] request in
            request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false
        }
        let firstGate = GatedDataLoader(dataLoader, gating: isStopSchedule)
        let secondGate = GatedDataLoader(dataLoader, gating: isStopSchedule)
        let splitLoader = StopScheduleDateSplitLoader(firstDateParam: "2025-12-05", firstGate: firstGate, secondGate: secondGate)

        let app = createApplication(dataLoader: dataLoader, transport: splitLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))

        let day1 = Date(timeIntervalSince1970: 1_764_950_400) // 2025-12-05 16:00 UTC
        let day2 = Date(timeIntervalSince1970: 1_765_036_800) // 2025-12-06 16:00 UTC
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app, initialDate: day1)

        let firstFetch = Task { await viewModel.fetchSchedule() }
        await firstGate.waitForRequest()
        #expect(viewModel.isLoading)

        viewModel.selectedDate = day2
        let secondFetch = Task { await viewModel.fetchSchedule() }
        await secondGate.waitForRequest()
        #expect(viewModel.isLoading)

        firstFetch.cancel()
        firstGate.releaseRequest()
        await firstFetch.value

        #expect(viewModel.isLoading, "Superseded cancellation must not clear loading while newer fetch is active")
        #expect(viewModel.error == nil)

        secondGate.releaseRequest()
        await secondFetch.value

        #expect(!viewModel.isLoading)
        #expect(viewModel.scheduleData != nil)
        #expect(viewModel.error == nil)
    }

    @Test @MainActor
    func `Missing apiService invalidates suspended fetch and clears loading`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let gate = GatedDataLoader(dataLoader) { [stopID] request in
            request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let apiAvailable = SendableBox(true)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app) {
            apiAvailable.value ? app.apiService : nil
        }

        let firstFetch = Task { await viewModel.fetchSchedule() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        apiAvailable.value = false
        await viewModel.fetchSchedule()

        #expect(!viewModel.isLoading)
        #expect(viewModel.error != nil)
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected .failed when apiService is nil, got \(viewModel.contentState)")
            return
        }

        gate.releaseRequest()
        await firstFetch.value

        #expect(!viewModel.isLoading)
        #expect(viewModel.error != nil)
        #expect(viewModel.scheduleData == nil)
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected .failed to persist after late fetch finishes, got \(viewModel.contentState)")
            return
        }
    }

    @Test @MainActor
    func `Missing apiService prevents suspended reload from overwriting prior schedule`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader, data: Fixtures.loadData(file: "schedule-for-stop_1_75403.json"), date: "2025-12-05")
        stubScheduleForStop(dataLoader: dataLoader, data: twoRouteSchedule, date: "2025-12-06")

        let gateDay2 = SendableBox(false)
        let gate = GatedDataLoader(dataLoader) { [stopID, gateDay2] request in
            gateDay2.value && (request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))

        let day1 = Date(timeIntervalSince1970: 1_764_950_400) // 2025-12-05 UTC
        let day2 = Date(timeIntervalSince1970: 1_765_036_800) // 2025-12-06 UTC
        let apiAvailable = SendableBox(true)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app, initialDate: day1) {
            apiAvailable.value ? app.apiService : nil
        }

        await viewModel.fetchSchedule()
        #expect(viewModel.scheduleData?.stopRouteSchedules.map(\.routeID) == ["1_100225", "1_100259", "1_100214"])

        gateDay2.value = true
        viewModel.selectedDate = day2
        let suspendedFetch = Task { await viewModel.fetchSchedule() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        apiAvailable.value = false
        await viewModel.fetchSchedule()

        #expect(!viewModel.isLoading)
        #expect(viewModel.error != nil)
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected .failed on missing apiService, got \(viewModel.contentState)")
            return
        }

        gate.releaseRequest()
        await suspendedFetch.value

        #expect(!viewModel.isLoading)
        #expect(viewModel.error != nil)
        #expect(viewModel.scheduleData?.stopRouteSchedules.map(\.routeID) == ["1_100225", "1_100259", "1_100214"])
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected .failed to persist after late day2 response finishes, got \(viewModel.contentState)")
            return
        }
    }

    // MARK: - Content State

    /// Lets one test serve the schedule and then fail the next request for it.
    /// Written before the second fetch and read by the loader's matchers, never
    /// concurrently.
    private final class FailureSwitch: @unchecked Sendable {
        nonisolated(unsafe) var failing = false
    }

    @Test @MainActor
    func `A loaded stop schedule is shown`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        await viewModel.fetchSchedule()

        guard case .content = viewModel.contentState else {
            Issue.record("Expected the schedule, got \(viewModel.contentState)")
            return
        }
    }

    /// The schedule from the earlier load is still in the view model, but the
    /// rider is shown why the new one didn't load, with a retry.
    @Test @MainActor
    func `A failed reload shows the error instead of the old schedule`() async {
        let dataLoader = MockDataLoader(testName: name)
        let failure = FailureSwitch()
        let scheduleData = Fixtures.loadData(file: "schedule-for-stop_1_75403.json")
        dataLoader.mock(data: Data(), statusCode: 500) { [stopID] request in
            failure.failing && (request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false)
        }
        dataLoader.mock(data: scheduleData) { [stopID] request in
            !failure.failing && (request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false)
        }
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)
        await viewModel.fetchSchedule()
        #expect(viewModel.scheduleData != nil)

        failure.failing = true
        await viewModel.fetchSchedule()

        #expect(viewModel.scheduleData != nil, "The old schedule should still be loaded")
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected the error, got \(viewModel.contentState)")
            return
        }
    }

    @Test @MainActor
    func `Switching to another date hides prior-date rows behind loading until new schedule arrives`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader, data: Fixtures.loadData(file: "schedule-for-stop_1_75403.json"), date: "2025-12-05")
        stubScheduleForStop(dataLoader: dataLoader, data: twoRouteSchedule, date: "2025-12-06")

        let gateDay2 = SendableBox(false)
        let gate = GatedDataLoader(dataLoader) { [stopID, gateDay2] request in
            gateDay2.value && (request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))

        let friday = Date(timeIntervalSince1970: 1_764_950_400) // 2025-12-05 UTC
        let saturday = Date(timeIntervalSince1970: 1_765_036_800) // 2025-12-06 UTC
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app, initialDate: friday)

        await viewModel.fetchSchedule()
        #expect(viewModel.contentState.isContent)
        #expect(!viewModel.departuresForSelectedRoute.isEmpty)

        gateDay2.value = true
        viewModel.selectedDate = saturday
        guard case .loading = viewModel.contentState else {
            Issue.record("Expected .loading immediately on date change, got \(viewModel.contentState)")
            return
        }
        #expect(viewModel.departuresForSelectedRoute.isEmpty)

        let saturdayFetch = Task { await viewModel.fetchSchedule() }
        await gate.waitForRequest()

        guard case .loading = viewModel.contentState else {
            Issue.record("Expected .loading while Saturday is in flight, got \(viewModel.contentState)")
            return
        }
        #expect(viewModel.contentState.showsDateHeader(hasCompletedLoad: true))
        #expect(!viewModel.contentState.isContent)
        #expect(viewModel.departuresForSelectedRoute.isEmpty)

        gate.releaseRequest()
        await saturdayFetch.value

        #expect(viewModel.contentState.isContent)
        #expect(viewModel.selectedRouteID == "1_east")
        #expect(viewModel.departuresForSelectedRoute.map(\.tripID) == ["1_77", "1_12", "1_45"])
    }

    @Test @MainActor
    func `Fetch schedule formats date parameter in formatters timeZone`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
        app.formatters.timeZone = losAngeles

        // 2025-12-06 04:00:00 UTC → 2025-12-05 20:00:00 PST (previous calendar day in LA vs UTC).
        let instant = Date(timeIntervalSince1970: 1_764_993_600)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app, initialDate: instant)

        await viewModel.fetchSchedule()

        let requestURL = try #require(dataLoader.recordedRequestURLs.last { $0.path.contains("/schedule-for-stop/\(stopID).json") })
        let dateParam = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "date" }?.value
        #expect(dateParam == "2025-12-05")
    }

    // MARK: - Formatter Time Zone Tests

    /// Changing the formatter time zone bumps `formattersTimeZoneGeneration`,
    /// which the schedule views include in the `.task(id:)` identity so the
    /// schedule refetches in the new zone (#1978).
    @Test @MainActor
    func `Formatter time zone change bumps the generation`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        #expect(viewModel.formattersTimeZoneGeneration == 0)

        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let newZone = app.formatters.timeZone == losAngeles ? newYork : losAngeles
        app.formatters.timeZone = newZone

        // The time zone task hears the change on a later main-actor turn, so the bump lands
        // asynchronously; wait for it instead of asserting immediately.
        let deadline = Date().addingTimeInterval(2)
        while viewModel.formattersTimeZoneGeneration == 0 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(viewModel.formattersTimeZoneGeneration == 1)

        // Assigning the same zone again must not bump it.
        app.formatters.timeZone = newZone
        try await Task.sleep(for: .milliseconds(100))
        #expect(viewModel.formattersTimeZoneGeneration == 1)
    }

    @Test @MainActor
    func `Format time uses formatters timeZone and updates when zone changes`() throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeFormatter.locale = Locale(identifier: "en_US")

        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let utc = try #require(TimeZone(identifier: "UTC"))

        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        // 2025-12-05 16:00:00 UTC → 8:00 AM PST / 11:00 AM EST / 4:00 PM UTC
        let morningUTC = Date(timeIntervalSince1970: 1_764_950_400)
        // 2025-12-06 05:30:00 UTC → 9:30 PM PST / 12:30 AM EST (crosses midnight between zones)
        let eveningPST = Date(timeIntervalSince1970: 1_764_999_000)

        let normalize: (String) -> String = { $0.replacingOccurrences(of: "\u{202F}", with: " ") }

        app.formatters.timeZone = losAngeles
        #expect(normalize(viewModel.formatTime(morningUTC)) == "8:00 AM")
        #expect(normalize(viewModel.formatTime(eveningPST)) == "9:30 PM")

        app.formatters.timeZone = newYork
        #expect(normalize(viewModel.formatTime(morningUTC)) == "11:00 AM")
        #expect(normalize(viewModel.formatTime(eveningPST)) == "12:30 AM")

        app.formatters.timeZone = utc
        #expect(normalize(viewModel.formatTime(morningUTC)) == "4:00 PM")
    }

    @Test @MainActor
    func `availableRoutes uses displayName fallbacks when shortName is blank`() async throws {
        let baseData = Fixtures.loadData(file: "schedule-for-stop_1_75403.json")
        var root = try #require(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var dataSection = try #require(root["data"] as? [String: Any])
        var references = try #require(dataSection["references"] as? [String: Any])
        var routes = try #require(references["routes"] as? [[String: Any]])

        routes = routes.map { route in
            var copy = route
            switch copy["id"] as? String {
            case "1_100225":
                copy["shortName"] = ""
                copy["longName"] = "San Juan Islands Ferry"
                copy["description"] = "Should Not Override Long Name"
            case "1_100259":
                copy["shortName"] = "   "
                copy["longName"] = ""
                copy["description"] = "Downtown Loop"
            case "1_100214":
                copy["shortName"] = ""
                copy["longName"] = "   "
                copy["description"] = ""
            default:
                break
            }
            return copy
        }

        references["routes"] = routes
        dataSection["references"] = references
        root["data"] = dataSection
        let modifiedData = try JSONSerialization.data(withJSONObject: root)

        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader, data: modifiedData)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        await viewModel.fetchSchedule()

        let byID = Dictionary(uniqueKeysWithValues: viewModel.availableRoutes.map { ($0.id, $0.name) })
        #expect(byID["1_100225"] == "San Juan Islands Ferry")
        #expect(byID["1_100259"] == "Downtown Loop")
        #expect(byID["1_100214"] == "1_100214")
    }

    // MARK: - Observation

    /// Whether `change` told an observer that had run `read` before it. Each test
    /// reads one property, so the property it names is the one being checked.
    private func notifies(reading read: () -> Void, during change: () async throws -> Void) async throws -> Bool {
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking(read) {
            changed.withLock { $0 = true }
        }
        try await change()
        return changed.withLock { $0 }
    }

    /// Waits for work the model does on a later main-actor turn, such as its
    /// time zone task, rather than counting on the order those turns run in.
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The screen shows its spinner while a load is in flight and drops it after.
    @Test @MainActor
    func `Starting and finishing a load reach observers of the load state`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let gate = GatedDataLoader(dataLoader) { [stopID] request in
            request.url?.path.contains("/schedule-for-stop/\(stopID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)

        var load: Task<Void, Never>?
        let started = try await notifies(reading: { _ = viewModel.isLoading }, during: {
            load = Task { await viewModel.fetchSchedule() }
            await gate.waitForRequest()
        })
        let finished = try await notifies(reading: { _ = viewModel.isLoading }, during: {
            gate.releaseRequest()
            await load?.value
        })

        #expect(started)
        #expect(finished)
    }

    /// The departures list and the route picker fill in when the schedule lands,
    /// and the screen swaps in the timetable for the route the load picked.
    @Test @MainActor
    func `A loaded schedule reaches observers of the schedule and of the route it picks`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let forSchedule = ScheduleForStopViewModel(stopID: stopID, application: app)
        let forRoute = ScheduleForStopViewModel(stopID: stopID, application: app)

        let scheduleNotified = try await notifies(reading: { _ = forSchedule.scheduleData }, during: {
            await forSchedule.fetchSchedule()
        })
        let routeNotified = try await notifies(reading: { _ = forRoute.selectedRouteID }, during: {
            await forRoute.fetchSchedule()
        })

        #expect(forSchedule.scheduleData != nil)
        #expect(forRoute.selectedRouteID != nil)
        #expect(scheduleNotified)
        #expect(routeNotified)
    }

    /// The view refetches and redraws on the generation, so its observers have
    /// to hear about a time zone change.
    @Test @MainActor
    func `A time zone change reaches observers of the generation`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)
        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let newZone = app.formatters.timeZone == losAngeles ? newYork : losAngeles

        let notified = try await notifies(reading: { _ = viewModel.formattersTimeZoneGeneration }, during: {
            app.formatters.timeZone = newZone
            try await waitUntil { viewModel.formattersTimeZoneGeneration == 1 }
        })

        #expect(viewModel.formattersTimeZoneGeneration == 1)
        #expect(notified)
    }

    /// The model listens for time zone changes from a task, which must neither
    /// keep the closed screen's model alive nor outlive it.
    @Test @MainActor
    func `A model that goes away is freed and stops listening for time zone changes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForStop(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        weak var weakViewModel: ScheduleForStopViewModel?
        var timeZoneTask: Task<Void, Never>?

        do {
            let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app)
            // Bound first: assigned straight to an optional, #require would accept nil.
            let task = try #require(viewModel.timeZoneTask)
            timeZoneTask = task
            weakViewModel = viewModel
        }
        try await waitUntil { weakViewModel == nil && timeZoneTask?.isCancelled == true }

        #expect(weakViewModel == nil)
        #expect(timeZoneTask?.isCancelled == true)
    }
}

private nonisolated final class StopScheduleDateSplitLoader: NSObject, URLDataLoader, @unchecked Sendable {
    private let firstDateParam: String
    private let firstGate: GatedDataLoader
    private let secondGate: GatedDataLoader

    init(firstDateParam: String, firstGate: GatedDataLoader, secondGate: GatedDataLoader) {
        self.firstDateParam = firstDateParam
        self.firstGate = firstGate
        self.secondGate = secondGate
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.query?.contains("date=\(firstDateParam)") == true {
            return try await firstGate.data(for: request)
        }
        return try await secondGate.data(for: request)
    }
}
