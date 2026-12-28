//
//  ScheduleViewsTests.swift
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

/// What the stop and route schedule screens show for each load state. Both
/// views switch on `ScheduleContentState`; hosted SwiftUI text can't be read in
/// the test host, so the decision is tested here and each view model's
/// `contentState` is tested in its own suite.
@MainActor
@Suite(.serialized)
struct ScheduleViewsTests {

    private struct LoadFailure: Error {}

    /// A plain name for the state, so a mismatch prints readably.
    private func kind(_ state: ScheduleContentState) -> String {
        switch state {
        case .loading: "loading"
        case .failed: "failed"
        case .content: "content"
        case .empty: "empty"
        }
    }

    // MARK: - Content state

    @Test func `Loading with nothing to show yet shows the spinner`() {
        let state = ScheduleContentState(isLoading: true, hasContent: false, error: nil)
        #expect(kind(state) == "loading")
    }

    /// Changing the date reloads, and the old schedule stays up until the new one lands.
    @Test func `A reload keeps the loaded schedule on screen`() {
        let state = ScheduleContentState(isLoading: true, hasContent: true, error: nil)
        #expect(kind(state) == "content")
    }

    /// The screen's "No schedule data available" message.
    @Test func `Nothing to show once loading ends shows the empty message`() {
        let state = ScheduleContentState(isLoading: false, hasContent: false, error: nil)
        #expect(kind(state) == "empty")
    }

    @Test func `A first load that fails shows the error, not the empty message`() {
        let state = ScheduleContentState(isLoading: false, hasContent: false, error: LoadFailure())
        #expect(kind(state) == "failed")
    }

    @Test func `The error shown is the one the load failed with`() {
        let failure = NSError(domain: "ScheduleViewsTests", code: 42)
        guard case .failed(let shown) = ScheduleContentState(isLoading: false, hasContent: true, error: failure) else {
            Issue.record("Expected the error to be shown")
            return
        }
        #expect((shown as NSError).code == 42)
    }

    // MARK: - Header visibility across load states

    @Test func `Loading keeps the date header hidden before initial load finishes, then keeps it on retry`() {
        let state = ScheduleContentState(isLoading: true, hasContent: false, error: nil)
        #expect(!state.showsDateHeader)
        #expect(!state.showsRouteHeader(showDatePicker: true, hasDirectionControls: false))
        #expect(!state.showsRouteHeader(showDatePicker: false, hasDirectionControls: true))

        // After an initial failed load, picking another date enters .loading without data;
        // keeping the header mounted prevents the DatePicker from vanishing while refetching.
        #expect(state.showsDateHeader(hasCompletedLoad: true))
        #expect(state.showsRouteHeader(showDatePicker: true, hasDirectionControls: false, hasCompletedLoad: true))
        #expect(!state.showsRouteHeader(showDatePicker: false, hasDirectionControls: true, hasCompletedLoad: true))
    }

    @Test func `Failed reload keeps date picker header visible so riders can switch dates`() {
        // Simulates switching from a loaded day to a day whose fetch fails:
        // prior scheduleData may remain loaded (`hasContent: true`), and `error` is non-nil.
        let failedReload = ScheduleContentState(isLoading: false, hasContent: true, error: LoadFailure())
        #expect(!failedReload.isContent)
        #expect(failedReload.showsDateHeader)
        #expect(failedReload.showsRouteHeader(showDatePicker: true, hasDirectionControls: true))
        // Embedded inside ScheduleForStopView, stop view owns the date picker so route view avoids an empty header.
        #expect(!failedReload.showsRouteHeader(showDatePicker: false, hasDirectionControls: true))

        let failedInitialLoad = ScheduleContentState(isLoading: false, hasContent: false, error: LoadFailure())
        #expect(failedInitialLoad.showsDateHeader)
        #expect(failedInitialLoad.showsRouteHeader(showDatePicker: true, hasDirectionControls: false))
    }

    @Test func `Empty state keeps date picker header visible to navigate away from empty date`() {
        let empty = ScheduleContentState(isLoading: false, hasContent: false, error: nil)
        #expect(!empty.isContent)
        #expect(empty.showsDateHeader)
        #expect(empty.showsRouteHeader(showDatePicker: true, hasDirectionControls: false))
        #expect(!empty.showsRouteHeader(showDatePicker: false, hasDirectionControls: true))
    }

    @Test func `Content state shows embedded route header only when direction controls exist`() {
        let content = ScheduleContentState(isLoading: false, hasContent: true, error: nil)
        #expect(content.isContent)
        #expect(content.showsDateHeader)
        #expect(content.showsRouteHeader(showDatePicker: true, hasDirectionControls: false))
        #expect(content.showsRouteHeader(showDatePicker: false, hasDirectionControls: true))
        #expect(!content.showsRouteHeader(showDatePicker: false, hasDirectionControls: false))
    }
}

@MainActor
@Suite(.serialized)
final class ScheduleDateErrorRecoveryTests: OBATestCase {
    private let stopID = "1_75403"
    private let routeID = "1_100223"
    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func createApplication(dataLoader: MockDataLoader) -> Application {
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
            dataLoader: dataLoader
        )

        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        return Application(config: config)
    }

    @Test func `Stop schedule keeps date picker on failed date switch and recovers when switching back`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let goodData = Fixtures.loadData(file: "schedule-for-stop_1_75403.json")

        dataLoader.mock(data: goodData) { [stopID] request in
            guard let url = request.url, url.path.contains("/schedule-for-stop/\(stopID).json") else { return false }
            return url.query?.contains("date=2025-12-06") == true
        }
        dataLoader.mock(data: Data(), statusCode: 500) { [stopID] request in
            guard let url = request.url, url.path.contains("/schedule-for-stop/\(stopID).json") else { return false }
            return url.query?.contains("date=2025-12-07") == true
        }

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day1 = Date(timeIntervalSince1970: 1_765_022_400) // 2025-12-06T12:00:00Z
        let day2 = Date(timeIntervalSince1970: 1_765_108_800) // 2025-12-07T12:00:00Z

        let viewModel = ScheduleForStopViewModel(stopID: stopID, application: app, initialDate: day1)
        await viewModel.fetchSchedule()
        #expect(viewModel.contentState.isContent)
        #expect(viewModel.contentState.showsDateHeader)
        #expect(!viewModel.departuresForSelectedRoute.isEmpty)

        // Switching to a failing date preserves header/date picker visibility.
        viewModel.selectedDate = day2
        await viewModel.fetchSchedule()
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected .failed on failing date, got \(viewModel.contentState)")
            return
        }
        #expect(viewModel.contentState.showsDateHeader)
        #expect(!viewModel.contentState.isContent)

        // Picking the healthy date again on the same view model recovers without dismissing.
        viewModel.selectedDate = day1
        await viewModel.fetchSchedule()
        #expect(viewModel.contentState.isContent)
        #expect(viewModel.error == nil)
        #expect(!viewModel.departuresForSelectedRoute.isEmpty)
    }

    @Test func `Route schedule keeps standalone date picker on failed date switch and recovers without dismissing`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let goodData = Fixtures.loadData(file: "schedule-for-route_1_100223.json")

        dataLoader.mock(data: goodData) { [routeID] request in
            guard let url = request.url, url.path.contains("/schedule-for-route/\(routeID).json") else { return false }
            return url.query?.contains("date=2025-12-06") == true
        }
        dataLoader.mock(data: Data(), statusCode: 500) { [routeID] request in
            guard let url = request.url, url.path.contains("/schedule-for-route/\(routeID).json") else { return false }
            return url.query?.contains("date=2025-12-07") == true
        }

        let app = createApplication(dataLoader: dataLoader)
        app.formatters.timeZone = try #require(TimeZone(identifier: "UTC"))
        let day1 = Date(timeIntervalSince1970: 1_765_022_400) // 2025-12-06T12:00:00Z
        let day2 = Date(timeIntervalSince1970: 1_765_108_800) // 2025-12-07T12:00:00Z

        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app, initialDate: day1)
        await viewModel.fetchSchedule()
        #expect(viewModel.contentState.isContent)
        #expect(!viewModel.departureTimes.isEmpty)

        viewModel.selectedDate = day2
        await viewModel.fetchSchedule()
        guard case .failed = viewModel.contentState else {
            Issue.record("Expected .failed on failing date, got \(viewModel.contentState)")
            return
        }
        #expect(viewModel.contentState.showsRouteHeader(showDatePicker: true, hasDirectionControls: true))
        #expect(!viewModel.contentState.showsRouteHeader(showDatePicker: false, hasDirectionControls: true))

        viewModel.selectedDate = day1
        await viewModel.fetchSchedule()
        #expect(viewModel.contentState.isContent)
        #expect(viewModel.error == nil)
        #expect(!viewModel.departureTimes.isEmpty)
    }

    @Test func `Date switch keeps header visible while hiding prior-date schedule during loading`() {
        let state = ScheduleContentState(isLoading: true, hasContent: false, error: nil)
        #expect(!state.isContent)
        #expect(state.showsDateHeader(hasCompletedLoad: true))
        #expect(state.showsRouteHeader(showDatePicker: true, hasDirectionControls: true, hasCompletedLoad: true))
    }

    @Test func `Empty-trips timetable state keeps route header controls visible`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let baseData = Fixtures.loadData(file: "schedule-for-route_1_100223.json")
        var root = try #require(JSONSerialization.jsonObject(with: baseData) as? [String: Any])
        var dataSection = try #require(root["data"] as? [String: Any])
        var entry = try #require(dataSection["entry"] as? [String: Any])
        let groupings = try #require(entry["stopTripGroupings"] as? [[String: Any]])
        entry["stopTripGroupings"] = groupings.map { grouping in
            var copy = grouping
            copy["tripsWithStopTimes"] = []
            copy["tripIds"] = []
            return copy
        }
        dataSection["entry"] = entry
        root["data"] = dataSection
        let zeroTripsData = try JSONSerialization.data(withJSONObject: root)

        dataLoader.mock(data: zeroTripsData) { [routeID] request in
            request.url?.path.contains("/schedule-for-route/\(routeID).json") ?? false
        }

        let app = createApplication(dataLoader: dataLoader)
        let viewModel = ScheduleForRouteViewModel(routeID: routeID, application: app)
        await viewModel.fetchSchedule()

        #expect(viewModel.contentState.isContent)
        #expect(viewModel.contentState.showsRouteHeader(showDatePicker: true, hasDirectionControls: true))
        #expect(!viewModel.stopNames.isEmpty)
        #expect(viewModel.departureTimesDisplay.isEmpty)
        #expect(viewModel.timetableState == .noTrips)
    }
}
