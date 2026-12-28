//
//  ScheduleForRouteViewModelTests.swift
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
final class ScheduleForRouteViewModelTests: OBATestCase {
    let routeID = "1_100223"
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

    func createApplication(dataLoader: MockDataLoader, transport: URLDataLoader? = nil) -> Application {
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
            dataLoader: transport ?? dataLoader
        )

        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        return Application(config: config)
    }

    func stubScheduleForRoute(dataLoader: MockDataLoader) {
        dataLoader.mock(
            URLString: "https://www.example.com/api/where/schedule-for-route/\(routeID).json",
            with: Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        )
    }

    private func stubRouteScheduleResponse(on dataLoader: MockDataLoader) {
        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-route_1_100223.json")) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
    }

    // MARK: - Initialization Tests

    @Test @MainActor
    func `Init sets route ID`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.routeID == routeID)
    }

    @Test @MainActor
    func `Init sets initial date`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let testDate = Date(timeIntervalSince1970: 1733529600) // 2024-12-07

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: testDate)

        #expect(Calendar.current.isDate(viewModel.selectedDate, inSameDayAs: testDate))
    }

    @Test @MainActor
    func `Init defaults selected direction index to zero`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.selectedDirectionIndex == 0)
    }

    // MARK: - Route Name Tests

    @Test @MainActor
    func `Route name before fetch returns route ID`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.routeName == routeID)
    }

    // MARK: - Directions Tests

    @Test @MainActor
    func `Directions before fetch is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.directions.isEmpty)
    }

    @Test @MainActor
    func `Current direction before fetch returns nil`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.currentDirection == nil)
    }

    // MARK: - Headsign Tests

    @Test @MainActor
    func `Current headsign before fetch is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.currentHeadsign.isEmpty)
    }

    // MARK: - Stop Names and IDs Tests

    @Test @MainActor
    func `Stop names before fetch is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.stopNames.isEmpty)
    }

    @Test @MainActor
    func `Stop IDs before fetch is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.stopIDs.isEmpty)
    }

    // MARK: - Departure Times Tests

    @Test @MainActor
    func `Departure times before fetch is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.departureTimes.isEmpty)
    }

    @Test @MainActor
    func `Sorted departure times before fetch is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.sortedDepartureTimes.isEmpty)
    }

    @Test @MainActor
    func `Departure times display before fetch is empty`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.departureTimesDisplay.isEmpty)
    }

    @Test @MainActor
    func `Route timetable uses arrivalTime for arrival-only terminal stops and omits disabled entries`() async throws {
        // 2025-12-06T00:00:00Z = 1_764_979_200; times in seconds since midnight.
        let scheduleJSON = Data("""
        {"code":200,"currentTime":1765022400000,"data":{"entry":{
        "routeId":"1_100223","scheduleDate":1764979200000,"serviceIds":["1_s"],
        "stopTripGroupings":[{
          "directionId":"0",
          "stopIds":["1_s1","1_s2","1_s3"],
          "tripHeadsigns":["Terminal"],
          "tripIds":["1_t_early","1_t_late"],
          "tripsWithStopTimes":[
            {"tripId":"1_t_late","stopTimes":[
              {"stopId":"1_s1","tripId":"1_t_late","arrivalTime":0,"departureTime":32400,"arrivalEnabled":false,"departureEnabled":true,"serviceId":"","stopHeadsign":""},
              {"stopId":"1_s2","tripId":"1_t_late","arrivalTime":0,"departureTime":0,"arrivalEnabled":false,"departureEnabled":false,"serviceId":"","stopHeadsign":""},
              {"stopId":"1_s3","tripId":"1_t_late","arrivalTime":33300,"departureTime":0,"arrivalEnabled":true,"departureEnabled":false,"serviceId":"","stopHeadsign":""}
            ]},
            {"tripId":"1_t_early","stopTimes":[
              {"stopId":"1_s1","tripId":"1_t_early","arrivalTime":28800,"departureTime":28800,"arrivalEnabled":true,"departureEnabled":true,"serviceId":"","stopHeadsign":""},
              {"stopId":"1_s2","tripId":"1_t_early","arrivalTime":29100,"departureTime":29100,"arrivalEnabled":true,"departureEnabled":true,"serviceId":"","stopHeadsign":""},
              {"stopId":"1_s3","tripId":"1_t_early","arrivalTime":29700,"departureTime":0,"arrivalEnabled":true,"departureEnabled":false,"serviceId":"","stopHeadsign":""}
            ]}
          ]
        }]},
        "references":{"agencies":[],"routes":[],"situations":[],"stopTimes":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """.utf8)

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: scheduleJSON) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: Date(timeIntervalSince1970: 1_765_022_400))

        await viewModel.fetchSchedule()

        let sorted = viewModel.departureTimesDisplay
        #expect(sorted.count == 2)
        // `1_t_early` (08:00) must sort before `1_t_late` (09:00), not after `departureTime == 0`.
        #expect(sorted[0][0] == Date(timeIntervalSince1970: 1_764_979_200 + 28_800))
        #expect(sorted[0][1] == Date(timeIntervalSince1970: 1_764_979_200 + 29_100))
        #expect(sorted[0][2] == Date(timeIntervalSince1970: 1_764_979_200 + 29_700))

        #expect(sorted[1][0] == Date(timeIntervalSince1970: 1_764_979_200 + 32_400))
        #expect(sorted[1][1] == nil) // Disabled entry omitted
        #expect(sorted[1][2] == Date(timeIntervalSince1970: 1_764_979_200 + 33_300))
    }

    @Test @MainActor
    func `A pass through a loop stop keeps the later departure in its own column`() async throws {
        let scheduleDate = Date(timeIntervalSince1970: 1_764_979_200)
        let scheduleJSON = Data("""
        {"code":200,"version":2,"data":{"entry":{"routeId":"1_100223","scheduleDate":1764979200000,"serviceIds":["1_s"],"stopTripGroupings":[{
          "directionId":"0","stopIds":["1_a","1_b","1_a","1_c"],"tripHeadsigns":["Loop"],"tripIds":["1_t"],
          "tripsWithStopTimes":[{"tripId":"1_t","stopTimes":[
            {"stopId":"1_a","tripId":"1_t","arrivalTime":28800,"departureTime":28800,"arrivalEnabled":false,"departureEnabled":false},
            {"stopId":"1_a","tripId":"1_t","arrivalTime":30000,"departureTime":30000,"arrivalEnabled":true,"departureEnabled":true},
            {"stopId":"1_c","tripId":"1_t","arrivalTime":31200,"departureTime":31200,"arrivalEnabled":true,"departureEnabled":true}
          ]}]
        }]}}}
        """.utf8)
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: scheduleJSON) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: scheduleDate)
        await viewModel.fetchSchedule()

        let row = try #require(viewModel.departureTimesDisplay.first)
        #expect(row == [nil, nil, scheduleDate.addingTimeInterval(30_000), scheduleDate.addingTimeInterval(31_200)])
    }

    @Test @MainActor
    func `Zero-time unserved visits keep loop departures in order`() async throws {
        let scheduleDate = Date(timeIntervalSince1970: 1_764_979_200)
        let scheduleJSON = Data("""
        {"code":200,"version":2,"data":{"entry":{"routeId":"1_100223","scheduleDate":1764979200000,"serviceIds":["1_s"],"stopTripGroupings":[{
          "directionId":"0","stopIds":["1_a","1_b","1_c","1_a"],"tripHeadsigns":["Loop"],"tripIds":["1_t"],
          "tripsWithStopTimes":[{"tripId":"1_t","stopTimes":[
            {"stopId":"1_a","tripId":"1_t","arrivalTime":28800,"departureTime":28800,"arrivalEnabled":true,"departureEnabled":true},
            {"stopId":"1_b","tripId":"1_t","arrivalTime":0,"departureTime":0,"arrivalEnabled":false,"departureEnabled":false},
            {"stopId":"1_c","tripId":"1_t","arrivalTime":0,"departureTime":0,"arrivalEnabled":false,"departureEnabled":false},
            {"stopId":"1_a","tripId":"1_t","arrivalTime":30600,"departureTime":30600,"arrivalEnabled":true,"departureEnabled":true}
          ]}]
        }]}}}
        """.utf8)
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: scheduleJSON) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: scheduleDate)
        await viewModel.fetchSchedule()

        let row = try #require(viewModel.departureTimesDisplay.first)
        #expect(row == [scheduleDate.addingTimeInterval(28_800), nil, nil, scheduleDate.addingTimeInterval(30_600)])
    }

    // MARK: - Time Formatting Tests

    @Test @MainActor
    func `Format time with date returns formatted string`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        // A 24-hour locale, so the expected shape doesn't depend on the host's settings.
        viewModel.timeFormatter.locale = Locale(identifier: "en_GB")

        // Create a date at 8:30 AM UTC (since tests run in UTC)
        let date = Date(timeIntervalSince1970: 30600) // 8:30 AM on Jan 1, 1970

        let result = viewModel.formatTime(date)

        #expect(result.contains(":"))
        #expect(result != "-")
        #expect(!result.contains("AM"))
        #expect(!result.contains("PM"))
        #expect(result.count == 5)
    }

    @Test @MainActor
    func `Format time midnight returns 0000`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        // Construct midnight using the same timezone the formatter uses.
        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current
        let date = calendar.startOfDay(for: Date())

        viewModel.timeFormatter.locale = Locale(identifier: "en_GB")
        #expect(viewModel.formatTime(date) == "00:00")
    }

    @Test @MainActor
    func `Format time noon returns 1200`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        // Construct noon using the same timezone the formatter uses.
        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current
        let date = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!

        viewModel.timeFormatter.locale = Locale(identifier: "en_GB")
        #expect(viewModel.formatTime(date) == "12:00")
    }

    @Test @MainActor
    func `Format time follows a 12-hour locale`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        var calendar = Calendar.current
        calendar.timeZone = TimeZone.current
        let date = calendar.date(bySettingHour: 13, minute: 5, second: 0, of: Date())!

        viewModel.timeFormatter.locale = Locale(identifier: "en_US")
        // The formatter separates the day period with a narrow no-break space.
        let result = viewModel.formatTime(date).replacingOccurrences(of: "\u{202F}", with: " ")
        #expect(result == "1:05 PM")
    }

    @Test @MainActor
    func `Format time nil date returns dash`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        let result = viewModel.formatTime(nil)

        #expect(result == "-")
    }

    @Test @MainActor
    func `Format time accessible with date returns readable time`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        let date = Date(timeIntervalSince1970: 30600) // 8:30 AM

        let result = viewModel.formatTimeAccessible(date)

        // Locale-aware format contains colon and readable time
        #expect(result.contains(":"))
        #expect(!result.isEmpty)
        #expect(result != "-")
    }

    @Test @MainActor
    func `Format time accessible nil date returns no departure text`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        let result = viewModel.formatTimeAccessible(nil)

        // Should return the localized "No departure" string
        #expect(!result.isEmpty)
        #expect(result != "-")
    }

    @Test @MainActor
    func `Timetable CSV escapes stop names and retains empty visits and overnight dates`() throws {
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let sameDay = Date(timeIntervalSince1970: 1_765_090_800)  // Dec 6, 11:00 PM PST
        let afterMidnight = sameDay.addingTimeInterval(2 * 3600)
        let values = RouteTimetableCSV.Snapshot(
            stopNames: ["Pine, Bay \"A\"", "Transfer", "= Street"],
            departures: [[sameDay, nil, afterMidnight]],
            timeZone: pacific
        )

        #expect(String(decoding: values.data, as: UTF8.self) == "\"Pine, Bay \"\"A\"\"\",\"Transfer\",\"'= Street\"\r\n\"2025-12-06T23:00:00-08:00\",,\"2025-12-07T01:00:00-08:00\"\r\n")
        #expect(RouteTimetableCSV.filename(routeID: "1/40", date: sameDay, direction: 1, timeZone: pacific) == "timetable-1-40-2025-12-06-2.csv")
    }

    @Test @MainActor
    func `Timetable CSV is offered only for the loaded date and direction`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)
        #expect(viewModel.csvExport == nil)

        await viewModel.fetchSchedule()

        let export = try #require(viewModel.csvExport)
        let snapshot = try export.load()
        #expect(snapshot.stopNames == viewModel.stopNames)
        #expect(snapshot.departures == viewModel.departureTimesDisplay)
        viewModel.selectedDate = viewModel.selectedDate.addingTimeInterval(24 * 3600)
        #expect(viewModel.csvExport == nil)
        #expect(throws: CocoaError.self) { try export.load() }
    }

    // MARK: - Loading State Tests

    @Test @MainActor
    func `Is loading initially false`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Error initially nil`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.error == nil)
    }

    @Test @MainActor
    func `Schedule data initially nil`() {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        #expect(viewModel.scheduleData == nil)
    }

    /// `.task(id:)` cancels the in-flight fetch when the date changes.
    /// `URLSession` throws `URLError.cancelled`, which must not become the
    /// visible error or the replacement fetch shows "Unable to load".
    @Test @MainActor
    func `Cancelled fetch does not set error`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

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
            $0.url?.path.contains("/schedule-for-route/") ?? false
        })
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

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
        stubRouteScheduleResponse(on: dataLoader)
        let gate = GatedDataLoader(dataLoader) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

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
        stubRouteScheduleResponse(on: dataLoader)
        let gate = GatedDataLoader(
            dataLoader,
            gating: { [routeID] request in
                request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
            },
            holdsAfterResponse: true
        )
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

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
        stubRouteScheduleResponse(on: dataLoader)
        let gateReloads = SendableBox(false)
        let gate = GatedDataLoader(dataLoader) { [routeID, gateReloads] request in
            gateReloads.value && (request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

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
        stubRouteScheduleResponse(on: dataLoader)

        let isRouteSchedule: @Sendable (URLRequest) -> Bool = { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let firstGate = GatedDataLoader(dataLoader, gating: isRouteSchedule)
        let secondGate = GatedDataLoader(dataLoader, gating: isRouteSchedule)
        let splitLoader = DateSplitLoader(firstDateParam: "2025-12-05", firstGate: firstGate, secondGate: secondGate)

        let app = createApplication(dataLoader: dataLoader, transport: splitLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))

        let day1 = Date(timeIntervalSince1970: 1_764_950_400) // 2025-12-05 16:00 UTC
        let day2 = Date(timeIntervalSince1970: 1_765_036_800) // 2025-12-06 16:00 UTC
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: day1)

        let firstFetch = Task { await viewModel.fetchSchedule() }
        await firstGate.waitForRequest()
        #expect(viewModel.isLoading)

        viewModel.selectedDate = day2
        let secondFetch = Task { await viewModel.fetchSchedule() }
        await secondGate.waitForRequest()
        #expect(viewModel.isLoading)

        // Cancel the superseded first request while the second is still in flight.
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
        stubRouteScheduleResponse(on: dataLoader)
        let gate = GatedDataLoader(dataLoader) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        let apiAvailable = SendableBox(true)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app) {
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
        let day1Data = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        let day2Data = try fixtureScheduleData { Array($0.prefix(1)) }
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-06", responseData: day1Data)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: day2Data)

        let gateDay2 = SendableBox(false)
        let gate = GatedDataLoader(dataLoader) { [routeID, gateDay2] request in
            gateDay2.value && (request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))

        let day1 = Date(timeIntervalSince1970: 1_765_022_400) // 2025-12-06 12:00 UTC
        let day2 = Date(timeIntervalSince1970: 1_765_108_800) // 2025-12-07 12:00 UTC
        let apiAvailable = SendableBox(true)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: day1) {
            apiAvailable.value ? app.apiService : nil
        }

        await viewModel.fetchSchedule()
        #expect(viewModel.directions.count == 2)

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
        #expect(viewModel.directions.count == 2)
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected .failed to persist after late day2 response finishes, got \(viewModel.contentState)")
            return
        }
    }

    // MARK: - Content State

    @Test @MainActor
    func `A loaded route schedule shows the timetable`() async {
        let dataLoader = MockDataLoader(testName: name)
        // `stubScheduleForRoute` matches one exact URL, without the query a real fetch sends.
        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-route_1_100223.json")) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()

        guard case .content = viewModel.contentState else {
            Issue.record("Expected the timetable, got \(viewModel.contentState)")
            return
        }
    }

    @Test @MainActor
    func `A route schedule that fails to load shows the error`() async {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Data(), statusCode: 500) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()

        guard case .failed = viewModel.contentState else {
            Issue.record("Expected the error, got \(viewModel.contentState)")
            return
        }
    }

    @Test @MainActor
    func `Switching to another date hides prior-date timetable behind loading until new schedule arrives`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let saturdayData = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        let sundayData = try fixtureScheduleData { groupings in
            groupings.map { grouping in
                var copy = grouping
                if let trips = copy["tripsWithStopTimes"] as? [[String: Any]], let firstTrip = trips.first {
                    copy["tripsWithStopTimes"] = [firstTrip]
                }
                if let tripIDs = copy["tripIds"] as? [String], let firstID = tripIDs.first {
                    copy["tripIds"] = [firstID]
                }
                return copy
            }
        }
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-06", responseData: saturdayData)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: sundayData)

        let gateDay2 = SendableBox(false)
        let gate = GatedDataLoader(dataLoader) { [routeID, gateDay2] request in
            gateDay2.value && (request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))

        let saturday = Date(timeIntervalSince1970: 1_765_022_400) // 2025-12-06 UTC (Saturday)
        let sunday = Date(timeIntervalSince1970: 1_765_108_800) // 2025-12-07 UTC (Sunday)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: saturday)

        await viewModel.fetchSchedule()
        #expect(viewModel.contentState.isContent)
        #expect(viewModel.departureTimesDisplay.count > 1)

        gateDay2.value = true
        viewModel.selectedDate = sunday
        guard case .loading = viewModel.contentState else {
            Issue.record("Expected .loading immediately on date change, got \(viewModel.contentState)")
            return
        }
        #expect(viewModel.departureTimesDisplay.isEmpty)

        let sundayFetch = Task { await viewModel.fetchSchedule() }
        await gate.waitForRequest()

        guard case .loading = viewModel.contentState else {
            Issue.record("Expected .loading while Sunday is in flight, got \(viewModel.contentState)")
            return
        }
        #expect(viewModel.contentState.showsRouteHeader(showDatePicker: true, hasDirectionControls: true, hasCompletedLoad: true))
        #expect(!viewModel.contentState.isContent)
        #expect(viewModel.departureTimesDisplay.isEmpty)

        gate.releaseRequest()
        await sundayFetch.value

        #expect(viewModel.contentState.isContent)
        #expect(viewModel.departureTimesDisplay.count == 1)
    }

    @Test @MainActor
    func `Direction with stops and zero trips reports noTrips timetable state`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let zeroTripsData = try fixtureScheduleData { groupings in
            groupings.enumerated().map { index, grouping in
                var copy = grouping
                if index == 0 {
                    // Keep existing stops (`stopIds`) while clearing trips on this date.
                    copy["tripsWithStopTimes"] = []
                    copy["tripIds"] = []
                }
                return copy
            }
        }
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: zeroTripsData)

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let sunday = Date(timeIntervalSince1970: 1_765_108_800) // 2025-12-07 UTC
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: sunday)

        await viewModel.fetchSchedule()

        #expect(viewModel.contentState.isContent)
        #expect(viewModel.stopNames.count >= 2)
        #expect(viewModel.departureTimesDisplay.isEmpty)
        #expect(viewModel.timetableState == .noTrips)

        // Switching to the other direction that still has trips restores `.timetable`.
        viewModel.selectedDirectionIndex = 1
        #expect(viewModel.timetableState == .timetable)
        #expect(!viewModel.departureTimesDisplay.isEmpty)
    }

    @Test @MainActor
    func `Fetch schedule formats date parameter in formatters timeZone`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-route_1_100223.json")) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
        app.formatters.timeZone = losAngeles

        // 2025-12-06 04:00:00 UTC → 2025-12-05 20:00:00 PST (previous calendar day in LA vs UTC).
        let instant = Date(timeIntervalSince1970: 1_764_993_600)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: instant)

        await viewModel.fetchSchedule()

        let requestURL = try #require(dataLoader.recordedRequestURLs.last { $0.path.contains("/schedule-for-route/\(routeID).json") })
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
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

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

    // MARK: - Direction Selection Updates

    private func fixtureScheduleData(
        transformGroupings: ([[String: Any]]) -> [[String: Any]]
    ) throws -> Data {
        let baseData = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        var root = try #require(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var dataSection = try #require(root["data"] as? [String: Any])
        var entry = try #require(dataSection["entry"] as? [String: Any])
        let groupings = try #require(entry["stopTripGroupings"] as? [[String: Any]])

        entry["stopTripGroupings"] = transformGroupings(groupings)
        dataSection["entry"] = entry
        root["data"] = dataSection
        return try JSONSerialization.data(withJSONObject: root)
    }

    private func mockSchedule(
        dataLoader: MockDataLoader,
        dateQueryValue: String,
        responseData: Data
    ) {
        dataLoader.mock(data: responseData) { [routeID] request in
            guard let url = request.url,
                  url.path.contains("/schedule-for-route/\(routeID).json") else {
                return false
            }
            let dateParam = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?
                .first { $0.name == "date" }?
                .value
            return dateParam == dateQueryValue
        }
    }

    @Test @MainActor
    func `Fetching a schedule with fewer directions resets out-of-bounds selectedDirectionIndex`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let twoDirections = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        let oneDirection = try fixtureScheduleData { Array($0.prefix(1)) }

        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-06", responseData: twoDirections)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: oneDirection)

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day1 = Date(timeIntervalSince1970: 1_765_022_400) // 2025-12-06 12:00 UTC
        let day2 = Date(timeIntervalSince1970: 1_765_108_800) // 2025-12-07 12:00 UTC

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: day1)
        await viewModel.fetchSchedule()
        #expect(viewModel.directions.count == 2)

        viewModel.selectedDirectionIndex = 1
        #expect(viewModel.currentDirection?.directionID == "1")

        viewModel.selectedDate = day2
        await viewModel.fetchSchedule()

        #expect(viewModel.directions.count == 1)
        #expect(viewModel.selectedDirectionIndex == 0)
        #expect(viewModel.currentDirection?.directionID == "0")
        #expect(!viewModel.stopNames.isEmpty)
    }

    @Test @MainActor
    func `Fetching a schedule with reordered directions follows the selected directionID`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let originalOrder = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        let reversedOrder = try fixtureScheduleData { Array($0.reversed()) }

        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-06", responseData: originalOrder)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: reversedOrder)

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day1 = Date(timeIntervalSince1970: 1_765_022_400)
        let day2 = Date(timeIntervalSince1970: 1_765_108_800)

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: day1)
        await viewModel.fetchSchedule()
        viewModel.selectedDirectionIndex = 1
        #expect(viewModel.currentDirection?.directionID == "1")

        viewModel.selectedDate = day2
        await viewModel.fetchSchedule()

        #expect(viewModel.selectedDirectionIndex == 0)
        #expect(viewModel.currentDirection?.directionID == "1")
    }

    @Test @MainActor
    func `Fetching a schedule with more directions preserves the selected direction`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let twoDirections = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        let threeDirections = try fixtureScheduleData { groupings in
            var extra = groupings[0]
            extra["directionId"] = "2"
            return groupings + [extra]
        }

        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-06", responseData: twoDirections)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: threeDirections)

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day1 = Date(timeIntervalSince1970: 1_765_022_400)
        let day2 = Date(timeIntervalSince1970: 1_765_108_800)

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: day1)
        await viewModel.fetchSchedule()
        viewModel.selectedDirectionIndex = 1

        viewModel.selectedDate = day2
        await viewModel.fetchSchedule()

        #expect(viewModel.directions.count == 3)
        #expect(viewModel.selectedDirectionIndex == 1)
        #expect(viewModel.currentDirection?.directionID == "1")
    }

    @Test @MainActor
    func `Fetching a schedule with zero directions resets selectedDirectionIndex to zero`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let twoDirections = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        let noDirections = try fixtureScheduleData { _ in [] }

        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-06", responseData: twoDirections)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: noDirections)

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day1 = Date(timeIntervalSince1970: 1_765_022_400)
        let day2 = Date(timeIntervalSince1970: 1_765_108_800)

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: day1)
        await viewModel.fetchSchedule()
        viewModel.selectedDirectionIndex = 1

        viewModel.selectedDate = day2
        await viewModel.fetchSchedule()

        #expect(viewModel.directions.isEmpty)
        #expect(viewModel.selectedDirectionIndex == 0)
        #expect(viewModel.currentDirection == nil)
    }

    @Test @MainActor
    func `Empty directionIDs fall back to index bounds when schedule changes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let twoEmptyIDs = try fixtureScheduleData { groupings in
            groupings.map { grouping in
                var copy = grouping
                copy["directionId"] = ""
                return copy
            }
        }
        let oneEmptyID = try fixtureScheduleData { groupings in
            var first = groupings[0]
            first["directionId"] = ""
            return [first]
        }

        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-06", responseData: twoEmptyIDs)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: twoEmptyIDs)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-08", responseData: oneEmptyID)

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day1 = Date(timeIntervalSince1970: 1_765_022_400)
        let day2 = Date(timeIntervalSince1970: 1_765_108_800)
        let day3 = Date(timeIntervalSince1970: 1_765_195_200)

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: day1)
        await viewModel.fetchSchedule()
        viewModel.selectedDirectionIndex = 1

        // 2 -> 2 with empty directionIDs preserves index 1.
        viewModel.selectedDate = day2
        await viewModel.fetchSchedule()
        #expect(viewModel.selectedDirectionIndex == 1)

        // 2 -> 1 with empty directionIDs resets out-of-bounds index 1 to 0.
        viewModel.selectedDate = day3
        await viewModel.fetchSchedule()
        #expect(viewModel.selectedDirectionIndex == 0)
        #expect(!viewModel.stopNames.isEmpty)
    }

    @Test @MainActor
    func `Negative selectedDirectionIndex returns nil for currentDirection`() async {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-route_1_100223.json")) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()
        viewModel.selectedDirectionIndex = -1

        #expect(viewModel.currentDirection == nil)
    }

    // MARK: - Circular / Loop Routes

    private func makeStopTimeJSON(
        stopID: String,
        tripID: String,
        departureSeconds: Int
    ) -> [String: Any] {
        [
            "stopId": stopID,
            "tripId": tripID,
            "arrivalTime": departureSeconds,
            "departureTime": departureSeconds,
            "arrivalEnabled": true,
            "departureEnabled": true,
            "serviceId": "",
            "stopHeadsign": ""
        ]
    }

    private func makeScheduleData(
        stopIDs: [String],
        trips: [(tripID: String, stopTimes: [(stopID: String, departureSeconds: Int)])]
    ) throws -> Data {
        try fixtureScheduleData { groupings in
            var first = groupings[0]
            first["stopIds"] = stopIDs
            first["tripIds"] = trips.map(\.tripID)
            first["tripHeadsigns"] = Array(repeating: "Loop", count: trips.count)
            first["tripsWithStopTimes"] = trips.map { trip in
                [
                    "tripId": trip.tripID,
                    "stopTimes": trip.stopTimes.map { entry in
                        makeStopTimeJSON(
                            stopID: entry.stopID,
                            tripID: trip.tripID,
                            departureSeconds: entry.departureSeconds
                        )
                    }
                ] as [String: Any]
            }
            return [first]
        }
    }

    @Test @MainActor
    func `Circular route preserves distinct departure times for repeated stop columns`() async throws {
        let stopA = "1_41902"
        let stopB = "1_41904"
        let stopC = "1_41908"
        let responseData = try makeScheduleData(
            stopIDs: [stopA, stopB, stopC, stopA],
            trips: [
                (
                    tripID: "loop_trip_1",
                    stopTimes: [
                        (stopA, 28_800), // 08:00
                        (stopB, 29_700), // 08:15
                        (stopC, 30_600), // 08:30
                        (stopA, 31_500)  // 08:45
                    ]
                )
            ]
        )

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: responseData) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()

        let row = try #require(viewModel.departureTimes.first)
        #expect(row.count == 4)
        let scheduleDate = try #require(viewModel.scheduleData?.scheduleDate)
        let stopTimes = try #require(viewModel.currentDirection?.tripsWithStopTimes.first?.stopTimes)
        let expected = stopTimes.map { $0.departureDate(for: scheduleDate, timeZone: app.formatters.timeZone) }
        #expect(row == expected)
        #expect(row[0] != row[3])
    }

    @Test @MainActor
    func `Short-turn trips on circular route align departure times to visited columns only`() async throws {
        let stopA = "1_41902"
        let stopB = "1_41904"
        let stopC = "1_41908"
        let responseData = try makeScheduleData(
            stopIDs: [stopA, stopB, stopC, stopA],
            trips: [
                (
                    tripID: "mid_loop_to_terminus",
                    stopTimes: [
                        (stopB, 29_700), // 08:15
                        (stopC, 30_600), // 08:30
                        (stopA, 31_500)  // 08:45 (second stopA column, not first)
                    ]
                ),
                (
                    tripID: "start_to_mid_loop",
                    stopTimes: [
                        (stopA, 32_400), // 09:00 (first stopA column, not second)
                        (stopB, 33_300)  // 09:15
                    ]
                )
            ]
        )

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: responseData) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()

        let rows = viewModel.departureTimes
        try #require(rows.count == 2)
        let scheduleDate = try #require(viewModel.scheduleData?.scheduleDate)
        let trips = try #require(viewModel.currentDirection?.tripsWithStopTimes)

        let firstTripTimes = trips[0].stopTimes.map { $0.departureDate(for: scheduleDate, timeZone: app.formatters.timeZone) }
        #expect(rows[0] == [nil, firstTripTimes[0], firstTripTimes[1], firstTripTimes[2]])

        let secondTripTimes = trips[1].stopTimes.map { $0.departureDate(for: scheduleDate, timeZone: app.formatters.timeZone) }
        #expect(rows[1] == [secondTripTimes[0], secondTripTimes[1], nil, nil])
    }

    @Test @MainActor
    func `Out-of-order and unknown stop times map cleanly without duplicating columns`() async throws {
        let stopA = "1_41902"
        let stopB = "1_41904"
        let stopC = "1_41908"
        let responseData = try makeScheduleData(
            stopIDs: [stopA, stopB, stopC, stopA],
            trips: [
                (
                    tripID: "out_of_order_loop_trip",
                    stopTimes: [
                        (stopB, 29_700),      // 08:15
                        ("1_unknown", 29_100),
                        (stopA, 28_800),      // 08:00 (must land in first stopA column)
                        (stopC, 30_600),      // 08:30
                        (stopA, 31_500)       // 08:45 (must land in second stopA column)
                    ]
                )
            ]
        )

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: responseData) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()

        let row = try #require(viewModel.departureTimes.first)
        let scheduleDate = try #require(viewModel.scheduleData?.scheduleDate)
        let stopTimes = try #require(viewModel.currentDirection?.tripsWithStopTimes.first?.stopTimes)
        #expect(row == [
            stopTimes[2].departureDate(for: scheduleDate, timeZone: app.formatters.timeZone),
            stopTimes[0].departureDate(for: scheduleDate, timeZone: app.formatters.timeZone),
            stopTimes[3].departureDate(for: scheduleDate, timeZone: app.formatters.timeZone),
            stopTimes[4].departureDate(for: scheduleDate, timeZone: app.formatters.timeZone)
        ])
    }

    /// A stop time whose columns are all behind the forward cursor goes into an
    /// earlier column that is still empty, and is dropped rather than overwrite
    /// one that isn't.
    @Test @MainActor
    func `Stop times that run against the column order fill only an empty earlier column`() async throws {
        let stopA = "1_41902"
        let stopB = "1_41904"
        let stopC = "1_41908"
        let responseData = try makeScheduleData(
            stopIDs: [stopA, stopB, stopC, stopA],
            trips: [
                (
                    tripID: "against_column_order",
                    stopTimes: [
                        (stopC, 28_800), // 08:00, moves the cursor past both stopA columns...
                        (stopB, 29_700)  // 08:15, ...so this lands in the empty stopB column behind it
                    ]
                ),
                (
                    tripID: "extra_visit",
                    stopTimes: [
                        (stopA, 32_400), // 09:00
                        (stopB, 33_300), // 09:15
                        (stopC, 34_200), // 09:30
                        (stopA, 35_100), // 09:45
                        (stopB, 36_000)  // 10:00, the only stopB column is taken
                    ]
                )
            ]
        )

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: responseData) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()

        let rows = viewModel.departureTimes
        try #require(rows.count == 2)
        let scheduleDate = try #require(viewModel.scheduleData?.scheduleDate)
        let trips = try #require(viewModel.currentDirection?.tripsWithStopTimes)
        let first = trips[0].stopTimes.map { $0.departureDate(for: scheduleDate, timeZone: app.formatters.timeZone) }
        let second = trips[1].stopTimes.map { $0.departureDate(for: scheduleDate, timeZone: app.formatters.timeZone) }

        #expect(rows[0] == [nil, first[1], first[0], nil])
        #expect(rows[1] == [second[0], second[1], second[2], second[3]])
    }

    @Test @MainActor
    func `Missing stop references preserve stopNames column alignment with departureTimes`() async throws {
        let stopA = "1_41902"
        let missingStop = "1_missing_stop"
        let stopB = "1_41904"
        let responseData = try makeScheduleData(
            stopIDs: [stopA, missingStop, stopB, stopA],
            trips: [
                (
                    tripID: "missing_ref_trip",
                    stopTimes: [
                        (stopA, 28_800),
                        (missingStop, 29_100),
                        (stopB, 29_700),
                        (stopA, 31_500)
                    ]
                )
            ]
        )

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: responseData) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()

        let stopsByID = Dictionary(
            (viewModel.currentDirection?.stops ?? []).map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        let stopAName = try #require(stopsByID[stopA])
        let stopBName = try #require(stopsByID[stopB])

        #expect(viewModel.stopNames == [stopAName, missingStop, stopBName, stopAName])
        #expect(viewModel.stopNames.count == viewModel.stopIDs.count)

        let row = try #require(viewModel.departureTimes.first)
        #expect(row.count == viewModel.stopNames.count)
    }

    @Test @MainActor
    func `All missing stop references fall back to stopIDs instead of hiding timetable`() async throws {
        let missingA = "1_missing_a"
        let missingB = "1_missing_b"
        let responseData = try makeScheduleData(
            stopIDs: [missingA, missingB],
            trips: [
                (
                    tripID: "all_missing_refs_trip",
                    stopTimes: [
                        (missingA, 28_800),
                        (missingB, 29_400)
                    ]
                )
            ]
        )

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: responseData) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        await viewModel.fetchSchedule()

        #expect(viewModel.currentDirection?.stops.isEmpty == true)
        #expect(viewModel.stopNames == [missingA, missingB])
        #expect(viewModel.departureTimes.first?.count == 2)
    }

    // MARK: - Route Display Name Fallbacks

    private func makeRouteMetadataScheduleData(
        shortName: String,
        longName: String,
        description: String
    ) throws -> Data {
        let baseData = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        var root = try #require(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var dataSection = try #require(root["data"] as? [String: Any])
        var references = try #require(dataSection["references"] as? [String: Any])
        var routes = try #require(references["routes"] as? [[String: Any]])
        routes = routes.map { route in
            var copy = route
            if copy["id"] as? String == routeID {
                copy["shortName"] = shortName
                copy["longName"] = longName
                copy["description"] = description
            }
            return copy
        }
        references["routes"] = routes
        dataSection["references"] = references
        root["data"] = dataSection
        return try JSONSerialization.data(withJSONObject: root)
    }

    @Test @MainActor
    func `routeName uses displayName fallbacks when shortName is blank`() async throws {
        let cases: [(shortName: String, longName: String, description: String, expected: String)] = [
            ("", "Amtrak Cascades", "Ignored Description", "Amtrak Cascades"),
            ("   ", "Bainbridge Ferry", "", "Bainbridge Ferry"),
            ("", "   ", "Port Townsend Ferry", "Port Townsend Ferry"),
            ("", "", "   ", routeID)
        ]

        for testCase in cases {
            let responseData = try makeRouteMetadataScheduleData(
                shortName: testCase.shortName,
                longName: testCase.longName,
                description: testCase.description
            )
            let dataLoader = MockDataLoader(testName: name)
            dataLoader.mock(data: responseData) { [routeID] request in
                request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
            }
            let app = createApplication(dataLoader: dataLoader)
            let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

            await viewModel.fetchSchedule()

            #expect(viewModel.routeName == testCase.expected)
        }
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

    /// The screen swaps its spinner for the timetable when the schedule lands.
    @Test @MainActor
    func `A loaded schedule reaches observers of the schedule`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRouteScheduleResponse(on: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)

        let notified = try await notifies(reading: { _ = viewModel.scheduleData }, during: {
            await viewModel.fetchSchedule()
        })

        #expect(viewModel.scheduleData != nil)
        #expect(notified)
    }

    /// The direction picker and the timetable follow the direction the rider
    /// chose when a new date lists the directions in another order.
    @Test @MainActor
    func `A schedule that moves the chosen direction reaches observers of the direction`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let originalOrder = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        let reversedOrder = try fixtureScheduleData { Array($0.reversed()) }
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-06", responseData: originalOrder)
        mockSchedule(dataLoader: dataLoader, dateQueryValue: "2025-12-07", responseData: reversedOrder)

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: Date(timeIntervalSince1970: 1_765_022_400))
        await viewModel.fetchSchedule()
        viewModel.selectedDirectionIndex = 1
        viewModel.selectedDate = Date(timeIntervalSince1970: 1_765_108_800)

        let notified = try await notifies(reading: { _ = viewModel.selectedDirectionIndex }, during: {
            await viewModel.fetchSchedule()
        })

        #expect(viewModel.selectedDirectionIndex == 0)
        #expect(notified)
    }

    /// The views refetch and redraw on the generation, so its observers have to
    /// hear about a time zone change.
    @Test @MainActor
    func `A time zone change reaches observers of the generation`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)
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
        stubScheduleForRoute(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        weak var weakViewModel: ScheduleForRouteViewModel?
        var timeZoneTask: Task<Void, Never>?

        do {
            let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)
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

private nonisolated final class DateSplitLoader: NSObject, URLDataLoader, @unchecked Sendable {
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
