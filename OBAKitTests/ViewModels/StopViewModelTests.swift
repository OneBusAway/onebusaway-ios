//
//  StopViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import os
import Testing
import CoreLocation
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_cast force_try

/// Tests for `StopViewModel`. Regression tests for review issues #1, #2, and #8.
@Suite(.serialized)
final class StopViewModelTests: OBATestCase {
    let testStopID = "1_TEST"
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Application Builder

    /// Builds an `Application` whose REST API service routes through the supplied `MockDataLoader`.
    /// Locks the current region to Puget Sound so the API base URL is deterministic.
    ///
    /// Pass `bundledRegionsFixture: "regions-puget-sound-no-sidecar.json"` for a Puget
    /// Sound with no `sidecarBaseURL`, which leaves `application.obacoService` nil —
    /// the configuration the alarm paths have to survive.
    private func createApplication(
        dataLoader: MockDataLoader,
        analytics: AnalyticsMock,
        locationManager: LocationManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        ),
        surveyHitCounter: SurveyHitCounter? = nil,
        arrivalsFixture: String = "arrivals_and_departures_empty.json",
        arrivalsData: Data? = nil,
        arrivalsFailureStatusCode: Int? = nil,
        bundledRegionsFixture: String? = nil,
        defaultArrivalDepartureFilter: ArrivalDepartureFilter = .all,
        transport: URLDataLoader? = nil,
        retryPolicy: RetryPolicy = .standard
    ) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        if let arrivalsFailureStatusCode {
            // Empty (non-nil) data: `MockDataLoader.data(for:)` fatal-errors on nil data,
            // and `APIService+GetData` branches on `httpResponse.statusCode` before it
            // ever tries to decode a body.
            dataLoader.mock(data: Data(), statusCode: arrivalsFailureStatusCode) { request in
                request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
            }
        } else if let arrivalsData {
            dataLoader.mock(data: arrivalsData) { request in
                request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
            }
        } else {
            stubArrivalsAndDepartures(dataLoader: dataLoader, fixture: arrivalsFixture)
        }
        if let surveyHitCounter {
            stubSurveys(dataLoader: dataLoader, counter: surveyHitCounter)
        } else {
            stubSurveys(dataLoader: dataLoader)
        }

        let locationService = LocationService(userDefaults: userDefaults, locationManager: locationManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: analytics,
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsFixture.map { Fixtures.path(to: $0) } ?? bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: transport ?? dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name,
            defaultArrivalDepartureFilter: defaultArrivalDepartureFilter,
            retryPolicy: retryPolicy
        )

        return Application(config: config)
    }

    // MARK: - Review Prompt Builders

    /// Builds a `StopViewModel` backed by a real `Application` whose arrivals fetch
    /// returns `arrivalsFixture`. Returns the `Application` alongside the view model
    /// so tests can assert on `application.reviewPromptPolicy`/`promptCoordinator`.
    @MainActor
    private func buildViewModel(arrivalsFixture: String) -> (StopViewModel, Application) {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock(), arrivalsFixture: arrivalsFixture)
        let viewModel = StopViewModel(application: app, stopID: testStopID)
        return (viewModel, app)
    }

    /// Builds a `StopViewModel` backed by a real `Application` whose arrivals fetch
    /// fails with `statusCode` (no body).
    @MainActor
    private func buildViewModelWithFailingArrivals(statusCode: Int, bookmarkContext: Bookmark? = nil) -> (StopViewModel, Application) {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock(), arrivalsFailureStatusCode: statusCode)
        let viewModel = StopViewModel(application: app, stopID: testStopID, bookmarkContext: bookmarkContext)
        return (viewModel, app)
    }

    /// Builds a `StopViewModel` whose arrivals fetch answers HTTP 200 with the literal
    /// body `null` — what OBA servers that cannot 404 send for a stop that isn't there.
    /// `APIService+GetData` throws that as `invalidContentType(_, "json", "nothing")`.
    @MainActor
    private func buildViewModelWithNullArrivals(bookmarkContext: Bookmark? = nil) -> (StopViewModel, Application) {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock(), arrivalsData: Data("null".utf8))
        Fixtures.stubMissingStop(dataLoader: dataLoader)
        let viewModel = StopViewModel(application: app, stopID: testStopID, bookmarkContext: bookmarkContext)
        return (viewModel, app)
    }

    /// A minimal `Stop`, decoded rather than constructed: `Stop` has no public
    /// memberwise initializer, and both the preferences setter and
    /// `ProximityAlert` take the real model.
    private func makeStop(id: StopID, routeIDs: [String] = ["1_R1"]) throws -> Stop {
        let routes = routeIDs.map { "\"\($0)\"" }.joined(separator: ",")
        let json = #"{"id":"\#(id)","code":"TEST","name":"Test Stop","lat":47.6,"lon":-122.3,"locationType":0,"routeIds":[\#(routes)],"direction":""}"#
        return try JSONDecoder().decode(Stop.self, from: Data(json.utf8))
    }

    /// Hides every route present in `arrivals_and_departures_for_stop_1_10020.json`
    /// (routes `1_30` and `1_65`) so the rider never sees a real-time row from that
    /// fixture. Writes straight to the view model's in-memory `stopPreferences` via
    /// `updateStopPreferences`, which assigns unconditionally before its `stop`/`region`
    /// persistence guard — so this works even pre-refresh, when `stop` is still nil.
    @MainActor
    private func hideAllRoutes(in viewModel: StopViewModel) {
        var prefs = viewModel.stopPreferences
        prefs.hiddenRoutes = ["1_30", "1_65"]
        viewModel.updateStopPreferences(prefs)
    }

    /// `RegionsService` prefers the on-disk regions file over the bundled one, and a
    /// prior run in the same simulator can leave a copy that *does* have a sidecar URL.
    /// Wipe it so a no-sidecar bundled fixture actually reaches `currentRegion`.
    private func removeStoredRegionsFile() {
        guard let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return }

        try? FileManager.default.removeItem(
            at: appSupport.appendingPathComponent("Regions/default-regions.json")
        )
    }

    /// Stubs every `arrivals-and-departures-for-stop` call with the given fixture.
    /// The matcher is path-based, so the same stub serves every minutesAfter value the VM walks through.
    private func stubArrivalsAndDepartures(dataLoader: MockDataLoader, fixture: String = "arrivals_and_departures_empty.json") {
        let data = Fixtures.loadData(file: fixture)
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        }
    }

    /// Stubs the surveys endpoint with an empty-list payload so `refreshSurveys()` succeeds
    /// (routing nothing to `lastError`) instead of leaving the request unmocked.
    private func stubSurveys(dataLoader: MockDataLoader) {
        let emptySurveys = #"{"surveys":[],"region":{"id":1,"name":"Puget Sound"}}"#.data(using: .utf8)!
        dataLoader.mock(data: emptySurveys) { request in
            request.url?.path.contains("/surveys.json") ?? false
        }
    }

    /// Counter for `/surveys.json` requests. `MockDataLoader` matchers are evaluated on the
    /// data-loader's serial queue, so a non-isolated `var` is safe.
    private final class SurveyHitCounter: @unchecked Sendable {
        nonisolated(unsafe) var hits = 0
    }

    /// Same as `stubSurveys` but increments `counter.hits` on each matched request, so a
    /// test can assert how many times `refreshSurveys()` reached the wire.
    private func stubSurveys(dataLoader: MockDataLoader, counter: SurveyHitCounter) {
        let emptySurveys = #"{"surveys":[],"region":{"id":1,"name":"Puget Sound"}}"#.data(using: .utf8)!
        dataLoader.mock(data: emptySurveys) { request in
            guard request.url?.path.contains("/surveys.json") ?? false else { return false }
            counter.hits += 1
            return true
        }
    }

    // MARK: - Auto-Extend / Cap (issues #2, #8)

    /// Empty results should drive the auto-extend recursion all the way to the 720-minute cap,
    /// monotonically increase `minutesAfter`, and flip `isLoadMoreExhausted` to true.
    @Test @MainActor
    func `Auto extend walks to cap and flips exhausted`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics)

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        await viewModel.refresh()

        let requestedMinutesAfter: [UInt] = dataLoader.recordedRequestURLs.compactMap { url in
            guard url.path.contains("/api/where/arrivals-and-departures-for-stop"),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let raw = components.queryItems?.first(where: { $0.name == "minutesAfter" })?.value
            else { return nil }
            return UInt(raw)
        }

        // Must walk every intermediate extension hop rather than jumping straight to the cap.
        #expect(requestedMinutesAfter == [35, 95, 155, 215, 275, 395, 515, 635, 720])
        #expect(viewModel.minutesAfter == 720)
        #expect(viewModel.isLoadMoreExhausted)
    }

    @Test @MainActor
    func `Status timer ticks advance statusTickGeneration even when statusText is unchanged`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubArrivalsAndDepartures(dataLoader: dataLoader, fixture: "arrivals-and-departures-for-stop-1_10914.json")
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        await viewModel.refresh()
        let baselineText = viewModel.statusText
        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = viewModel.statusTickGeneration
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        viewModel.arrivalsStore.updateStatus()

        #expect(viewModel.statusText == baselineText)
        #expect(changes.withLock { $0 } == 1)
    }

    // MARK: - Analytics fires once (issue #1)

    /// `reportStopViewed` must fire exactly once per VM lifetime, even when refresh() is
    /// invoked many times by the auto-extend chain or by the user.
    @Test @MainActor
    func `Analytics fires exactly once across refreshes`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics)

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        // First refresh triggers the auto-extend chain (empty results), which itself
        // re-enters refresh() multiple times.
        await viewModel.refresh()

        // Two additional explicit refreshes. With the cap reached, no more auto-extend.
        await viewModel.refresh()
        await viewModel.refresh()

        #expect(analytics.stopViewedCount == 1)
        #expect(analytics.lastReportedStopID == testStopID)
    }

    // MARK: - Analytics distance bucket (#1466)

    private let stopLocation = CLLocation(latitude: TestData.seattleCoordinate.latitude, longitude: TestData.seattleCoordinate.longitude)

    private func userLocation(_ coordinate: CLLocationCoordinate2D = TestData.seattleCoordinate, accuracy: CLLocationAccuracy) -> CLLocation {
        CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: Date())
    }

    @Test @MainActor
    func `No location reports the unknown distance bucket`() {
        #expect(StopViewModel.analyticsDistanceBucket(userLocation: nil, stopLocation: stopLocation) == "User Distance: UNKNOWN")
    }

    /// A negative `horizontalAccuracy` means the fix is invalid, so even a fix
    /// sitting on the stop must not count as near it.
    @Test @MainActor
    func `Fix without valid accuracy reports the unknown distance bucket`() {
        let location = userLocation(accuracy: -1)
        #expect(StopViewModel.analyticsDistanceBucket(userLocation: location, stopLocation: stopLocation) == "User Distance: UNKNOWN")
    }

    /// Only a negative accuracy is invalid on CLLocation, so 0 is a valid fix.
    /// Android differs here and sends 0 to UNKNOWN.
    @Test @MainActor
    func `Fix with zero accuracy is bucketed by distance`() {
        let location = userLocation(accuracy: 0)
        #expect(StopViewModel.analyticsDistanceBucket(userLocation: location, stopLocation: stopLocation) == "User Distance: 00000-00050m")
    }

    @Test @MainActor
    func `Fix at the accuracy threshold reports the unknown distance bucket`() {
        let location = userLocation(accuracy: 50)
        #expect(StopViewModel.analyticsDistanceBucket(userLocation: location, stopLocation: stopLocation) == "User Distance: UNKNOWN")
    }

    @Test @MainActor
    func `Fix just under the accuracy threshold is bucketed by distance`() {
        let location = userLocation(accuracy: 49.9)
        #expect(StopViewModel.analyticsDistanceBucket(userLocation: location, stopLocation: stopLocation) == "User Distance: 00000-00050m")
    }

    /// `03200-INFINITY` now means only a measured distance past 3200 m.
    @Test @MainActor
    func `Accurate far fix reports the farthest distance bucket`() {
        let location = userLocation(TestData.tampaCoordinate, accuracy: 10)
        #expect(StopViewModel.analyticsDistanceBucket(userLocation: location, stopLocation: stopLocation) == "User Distance: 03200-INFINITY")
    }

    /// The stop view itself carries the bucket computed from the app's current fix.
    /// The mock location service reports a 10 m fix about 2.8 km from the fixture's
    /// stop at (47.6, -122.3), so it is measured, not unknown.
    @Test @MainActor
    func `Stop view reports a measured distance bucket`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        #expect(analytics.lastReportedStopDistance == "User Distance: 01600-03200m")
    }

    /// `LocationManagerMock` is never authorized, so the app has no fix at all.
    @Test @MainActor
    func `Stop view reports unknown distance when location is missing`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics, locationManager: LocationManagerMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        #expect(analytics.stopViewedCount == 1)
        #expect(analytics.lastReportedStopDistance == "User Distance: UNKNOWN")
    }

    @Test @MainActor
    func `Stop view reports unknown distance for an inaccurate location`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let locationManager = MockAuthorizedLocationManager(
            updateLocation: userLocation(accuracy: 50),
            updateHeading: TestData.mockHeading
        )
        let app = createApplication(dataLoader: dataLoader, analytics: analytics, locationManager: locationManager)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        #expect(analytics.stopViewedCount == 1)
        #expect(analytics.lastReportedStopDistance == "User Distance: UNKNOWN")
    }

    // MARK: - Recents recorded once (issue #1)

    /// `addRecentStop` is one-shot per VM lifetime — multiple successful refreshes must not
    /// re-touch the recents list.
    @Test @MainActor
    func `Recent stop recorded exactly once`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()
        await viewModel.refresh()
        await viewModel.refresh()

        #expect(app.userDataStore.recentStops.count == 1)
        #expect(app.userDataStore.recentStops.first?.id == testStopID)
    }

    // MARK: - Surveys fetched once

    /// `refreshSurveys()` runs as part of the one-shot initial-fetch block, not on every
    /// auto-refresh — so the `/surveys.json` endpoint must be hit exactly once across
    /// multiple refreshes. The fetch runs in `surveyRefreshTask`; awaiting it gives an
    /// exact count rather than a polled one.
    @Test @MainActor
    func `Surveys refreshed exactly once across refreshes`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let counter = SurveyHitCounter()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics, surveyHitCounter: counter)

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        await viewModel.refresh()
        await viewModel.refresh()
        await viewModel.refresh()

        // Awaiting the fetch is what makes `== 1` exact: it rules out both "never
        // fetched" and "fetched per refresh" in a single assertion. Polling could
        // only catch the former, and would latch onto a transient 1 on the way to 3.
        await viewModel.surveyRefreshTask?.value
        #expect(counter.hits == 1)
    }

    // MARK: - Filter invariant on initial load (issue #2)

    /// If the persisted preferences for this stop hide every route the stop serves,
    /// the first successful fetch must flip `isListFiltered` to `false` so the user
    /// doesn't land on an empty list.
    @Test @MainActor
    func `Disable filter runs on initial load when all routes hidden`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics)

        let region = try #require(app.currentRegion)

        // The fixture's stop serves a single route, "1_R1". Pre-hide it.
        let stub = try makeStop(id: testStopID)
        var prefs = StopPreferences()
        prefs.hiddenRoutes = ["1_R1"]
        app.stopPreferencesDataStore.set(stopPreferences: prefs, stop: stub, region: region)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        #expect(viewModel.isListFiltered)  // default ON

        await viewModel.refresh()

        #expect(!viewModel.isListFiltered)
    }

    // MARK: - Departure Type filter

    /// The view model must seed its published filter from the effective value —
    /// which honors the white-label default — since the SwiftUI stop page reads
    /// only the view model, never `UserDefaults`.
    @Test @MainActor
    func `Arrival departure filter seeds from the configured default`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            defaultArrivalDepartureFilter: .scheduledOnly
        )

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        #expect(viewModel.arrivalDepartureFilter == .scheduledOnly)
    }

    /// Updating through the view model persists app-wide, so the stop page and
    /// Settings both observe the change.
    @Test @MainActor
    func `Updating the arrival departure filter persists it`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        #expect(viewModel.arrivalDepartureFilter == .all)

        viewModel.updateArrivalDepartureFilter(.estimatedOnly)

        #expect(viewModel.arrivalDepartureFilter == .estimatedOnly)
        #expect(app.effectiveArrivalDepartureFilter == .estimatedOnly)
    }

    /// Settings writes the same defaults key without going through this view
    /// model. An already-open stop page must pick that up so its Departure Type
    /// menu and filtered list don't stay on the value from `init` (#1273).
    @Test @MainActor
    func `Arrival departure filter syncs from an external Settings change`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        #expect(viewModel.arrivalDepartureFilter == .all)

        // Settings' write path — not `updateArrivalDepartureFilter`.
        app.setArrivalDepartureFilter(.estimatedOnly)

        // `UserDefaults.didChangeNotification` fan-out is `receive(on: main)`,
        // so give the runloop a few hops to deliver.
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.arrivalDepartureFilter == .estimatedOnly)
    }

    // MARK: - stop re-emit guard

    /// `stop` must not notify observers across refreshes when the underlying value is unchanged.
    /// Re-emission would rebuild `StopPageViewController`'s bar items and user activity
    /// for no reason on every 30 s refresh cycle.
    @Test @MainActor
    func `Stop does not re emit when unchanged across refreshes`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = viewModel.stop
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        await viewModel.refresh()
        await viewModel.refresh()

        #expect(changes.withLock { $0 } == 0)
    }

    // MARK: - shouldRefresh threshold

    /// `shouldRefresh` returns `true` when no successful fetch has happened yet, and `false`
    /// immediately after a successful refresh.
    @Test @MainActor
    func `Should refresh nil last updated is true recent last updated is false`() async {
        let dataLoader = MockDataLoader(testName: name)
        let analytics = AnalyticsMock()
        let app = createApplication(dataLoader: dataLoader, analytics: analytics)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        #expect(viewModel.lastUpdated == nil)
        #expect(viewModel.shouldRefresh)

        await viewModel.refresh()

        #expect(viewModel.lastUpdated != nil)
        #expect(!viewModel.shouldRefresh)  // <30 s elapsed → below threshold
    }

    // MARK: - Inline Hero Survey

    /// On a fresh VM (before any fetch), `currentSurvey` is `nil`.
    @Test @MainActor
    func `Current survey is nil before fetch`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        #expect(viewModel.currentSurvey == nil)
    }

    /// `submitHeroAnswer` with no current survey is a no-op (no error emission, no
    /// presentFullSurvey emission).
    @Test @MainActor
    func `Submit hero answer is no op when no current survey`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        var errors: [Error] = []
        var presented: [StopViewModel.FullSurveyPresentation] = []
        let errStream = viewModel.surveySubmissionErrors()
        let presStream = viewModel.fullSurveyPresentations()
        let errSub = Task { for await error in errStream { errors.append(error) } }
        let presSub = Task { for await payload in presStream { presented.append(payload) } }
        defer { errSub.cancel(); presSub.cancel() }

        await viewModel.submitHeroAnswer("yes", stopLocation: nil)
        for _ in 0..<2 { await Task.yield() }

        #expect(errors.isEmpty)
        #expect(presented.isEmpty)
    }

    /// `dismissCurrentSurvey()` with no current survey is a no-op and does not set
    /// the reminder date.
    @Test @MainActor
    func `Dismiss current survey is no op when no current survey`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        #expect(app.userDataStore.nextSurveyReminderDate == nil)

        viewModel.dismissCurrentSurvey()

        #expect(app.userDataStore.nextSurveyReminderDate == nil)
    }

    /// `launchExternalSurvey()` with no explicit target and no `currentSurvey`
    /// must be a no-op: neither callback fires, and no survey is touched.
    @Test @MainActor
    func `Launch external survey no current survey and no target is no op`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        #expect(viewModel.currentSurvey == nil)

        var successCount = 0
        var failureCount = 0
        viewModel.launchExternalSurvey(
            onSuccess: { successCount += 1 },
            onFailure: { failureCount += 1 }
        )

        #expect(successCount == 0)
        #expect(failureCount == 0)
    }

    /// When an explicit target is passed but the URL cannot be built, the
    /// launcher's failure path runs: `onFailure` fires, `onSuccess` does not,
    /// and the survey stays uncompleted.
    @Test @MainActor
    func `Launch external survey explicit target with no URL calls failure`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        // External-survey question with no `url:` → builder returns nil → launcher fails.
        let external = SurveyQuestion(
            id: 1,
            position: 1,
            required: true,
            content: QuestionContent(labelText: "q1", type: .externalSurvey)
        )
        let survey = Survey(
            id: 99,
            name: "External",
            createdAt: Date(),
            updatedAt: Date(),
            showOnMap: false,
            showOnStops: true,
            startDate: nil,
            endDate: nil,
            visibleStopsList: nil,
            visibleRoutesList: nil,
            allowsMultipleResponses: false,
            alwaysVisible: false,
            study: Study(id: 1, name: "Study", description: "desc"),
            questions: [external]
        )

        var successCount = 0
        var failureCount = 0
        viewModel.launchExternalSurvey(
            survey,
            onSuccess: { successCount += 1 },
            onFailure: { failureCount += 1 }
        )

        #expect(failureCount == 1)
        #expect(successCount == 0)
        #expect(!app.userDataStore.isSurveyCompleted(surveyId: survey.id, userIdentifier: app.userDataStore.surveyUserIdentifier))
    }

    // MARK: - Inline Hero Success Paths

    /// Builds an application with a non-empty surveys.json stub. The stubbed survey
    /// is always-visible, hero question at position 1, optional follow-ups, and matches
    /// any stop/route (no `visibleStopsList`/`visibleRoutesList`).
    private func createApplicationWithHeroSurvey(
        dataLoader: MockDataLoader,
        analytics: AnalyticsMock,
        includeRemainingQuestion: Bool,
        stubSubmitResponse: Bool = true
    ) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        stubArrivalsAndDepartures(dataLoader: dataLoader)
        stubHeroSurvey(dataLoader: dataLoader, includeRemainingQuestion: includeRemainingQuestion)
        if stubSubmitResponse {
            stubSurveySubmitResponse(dataLoader: dataLoader)
        }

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
            analytics: analytics,
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )

        return Application(config: config)
    }

    private func stubHeroSurvey(dataLoader: MockDataLoader, includeRemainingQuestion: Bool) {
        let hero = SurveyQuestion(
            id: 1, position: 1, required: true,
            content: QuestionContent(labelText: "Hero?", type: .text)
        )
        var questions = [hero]
        if includeRemainingQuestion {
            questions.append(SurveyQuestion(
                id: 2, position: 2, required: false,
                content: QuestionContent(labelText: "Follow?", type: .text)
            ))
        }
        let survey = Survey(
            id: 7, name: "Inline Hero",
            createdAt: Date(), updatedAt: Date(),
            showOnMap: false, showOnStops: true,
            startDate: nil, endDate: nil,
            visibleStopsList: nil, visibleRoutesList: nil,
            allowsMultipleResponses: false, alwaysVisible: true,
            study: Study(id: 1, name: "Study", description: "desc"),
            questions: questions
        )
        let studyResponse = StudyResponse(
            surveys: [survey],
            region: SurveyRegion(id: 1, name: "Test")
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try! encoder.encode(studyResponse)
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/surveys.json") ?? false
        }
    }

    private func stubSurveySubmitResponse(dataLoader: MockDataLoader) {
        let data = try! Data(contentsOf: Bundle(for: StopViewModelTests.self)
            .url(forResource: "survey_submission_response", withExtension: "json")!)
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/api/v1/survey_responses") ?? false
        }
    }

    /// After a refresh, `currentSurvey` becomes non-nil when the survey list is
    /// populated, eligibility is open, and a matching survey exists.
    @Test @MainActor
    func `Current survey populated after refresh when eligible`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplicationWithHeroSurvey(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            includeRemainingQuestion: false
        )
        app.userDataStore.alwaysShowSurveysOnStops = true

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        // Prime the survey list directly so the post-refresh recompute resolves
        // a non-nil current survey deterministically (the refreshSurveys Task
        // fires-and-forgets; awaiting it here keeps the test free of timing flakes).
        await app.surveyService.fetchSurveys()
        await viewModel.refresh()

        #expect(viewModel.currentSurvey?.id == 7)
    }

    /// A review prompt already shown this session suppresses the inline survey
    /// card too, even though `surveyOrchestrator.isEligible()` alone would
    /// still say yes — the coordinator's session-scoped `canShowInlineCards()`
    /// gate must apply to both inline surfaces, not just donations.
    @Test @MainActor
    func `Current survey suppressed after review prompt shown this session`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplicationWithHeroSurvey(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            includeRemainingQuestion: false
        )
        app.userDataStore.alwaysShowSurveysOnStops = true
        app.promptCoordinator.noteShown(.review)

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        await app.surveyService.fetchSurveys()
        await viewModel.refresh()

        #expect(viewModel.currentSurvey == nil)
    }

    /// Hero-only success: submit clears `currentSurvey`, marks the survey
    /// completed, and emits no error / no presentFullSurvey.
    @Test @MainActor
    func `Submit hero answer completed outcome clears card`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplicationWithHeroSurvey(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            includeRemainingQuestion: false
        )
        app.userDataStore.alwaysShowSurveysOnStops = true

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await app.surveyService.fetchSurveys()
        await viewModel.refresh()
        #expect(viewModel.currentSurvey != nil)

        var errors: [Error] = []
        var presented: [StopViewModel.FullSurveyPresentation] = []
        let errStream = viewModel.surveySubmissionErrors()
        let presStream = viewModel.fullSurveyPresentations()
        let errSub = Task { for await error in errStream { errors.append(error) } }
        let presSub = Task { for await payload in presStream { presented.append(payload) } }
        defer { errSub.cancel(); presSub.cancel() }

        let coord = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)
        await viewModel.submitHeroAnswer("yes", stopLocation: coord)
        for _ in 0..<2 { await Task.yield() }

        #expect(viewModel.currentSurvey == nil)
        #expect(errors.isEmpty)
        #expect(presented.isEmpty)
        let userID = app.userDataStore.surveyUserIdentifier
        #expect(app.userDataStore.isSurveyCompleted(surveyId: 7, userIdentifier: userID))
    }

    /// Needs-remaining outcome: card clears AND `presentFullSurvey` emits with the
    /// hero response id (from the canned fixture) and stop location forwarded.
    @Test @MainActor
    func `Submit hero answer needs remaining outcome clears card and emits present`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplicationWithHeroSurvey(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            includeRemainingQuestion: true
        )
        app.userDataStore.alwaysShowSurveysOnStops = true

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await app.surveyService.fetchSurveys()
        await viewModel.refresh()
        #expect(viewModel.currentSurvey != nil)

        var errors: [Error] = []
        var presented: [StopViewModel.FullSurveyPresentation] = []
        let errStream = viewModel.surveySubmissionErrors()
        let presStream = viewModel.fullSurveyPresentations()
        let errSub = Task { for await error in errStream { errors.append(error) } }
        let presSub = Task { for await payload in presStream { presented.append(payload) } }
        defer { errSub.cancel(); presSub.cancel() }

        let coord = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)
        await viewModel.submitHeroAnswer("yes", stopLocation: coord)
        await poll(until: { !presented.isEmpty })

        #expect(viewModel.currentSurvey == nil)
        #expect(errors.isEmpty)
        #expect(presented.count == 1)
        #expect(presented.first?.survey.id == 7)
        #expect(presented.first?.heroResponseID == "808d3a515daa39f4c15a")
        #expect(presented.first?.stopLocation?.latitude == coord.latitude)
        #expect(presented.first?.stopLocation?.longitude == coord.longitude)
        // Hero-only success path runs mark-completed; needs-remaining does not.
        let userID = app.userDataStore.surveyUserIdentifier
        #expect(!app.userDataStore.isSurveyCompleted(surveyId: 7, userIdentifier: userID))
    }

    /// Submission failure path: `currentSurvey` is preserved and the error
    /// publisher emits exactly once.
    @Test @MainActor
    func `Submit hero answer error path emits error and keeps card`() async {
        let dataLoader = MockDataLoader(testName: name)
        // Stub the surveys list, but NOT the submit endpoint — submission throws.
        let app = createApplicationWithHeroSurvey(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            includeRemainingQuestion: false,
            stubSubmitResponse: false
        )
        app.userDataStore.alwaysShowSurveysOnStops = true
        // Make the submit endpoint *fail* explicitly: stub it to a 500 by returning
        // an error response. MockDataLoader fatal-errors on a totally unmocked URL,
        // so we have to mock it with an error.
        // Match POST specifically so this can't silently swallow a future
        // PUT-based stub registered in the same test setup.
        let errorResponse = MockDataResponse(
            data: nil,
            urlResponse: HTTPURLResponse(url: URL(string: "https://onebusaway.co/api/v1/survey_responses/")!, statusCode: 500, httpVersion: "2", headerFields: nil)!,
            error: URLError(.badServerResponse)
        ) { req in
            req.httpMethod == "POST" && (req.url?.path.contains("/api/v1/survey_responses") ?? false)
        }
        dataLoader.mock(response: errorResponse)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await app.surveyService.fetchSurveys()
        await viewModel.refresh()
        #expect(viewModel.currentSurvey != nil)

        var errors: [Error] = []
        let errStream = viewModel.surveySubmissionErrors()
        let errSub = Task { for await error in errStream { errors.append(error) } }
        defer { errSub.cancel() }

        await viewModel.submitHeroAnswer("yes", stopLocation: nil)
        await poll(until: { !errors.isEmpty })

        #expect(errors.count == 1)
        #expect(viewModel.currentSurvey != nil)
    }

    /// Re-entrancy guard: a second concurrent `submitHeroAnswer` is dropped while
    /// the first is in flight, so the survey is only marked completed once and
    /// `presentFullSurvey` does not double-fire on the needs-remaining path.
    @Test @MainActor
    func `Submit hero answer re entrancy guard blocks concurrent submit`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplicationWithHeroSurvey(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            includeRemainingQuestion: true
        )
        app.userDataStore.alwaysShowSurveysOnStops = true

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await app.surveyService.fetchSurveys()
        await viewModel.refresh()
        #expect(viewModel.currentSurvey != nil)

        var presented: [StopViewModel.FullSurveyPresentation] = []
        let presStream = viewModel.fullSurveyPresentations()
        let presSub = Task { for await payload in presStream { presented.append(payload) } }
        defer { presSub.cancel() }

        // Kick off two concurrent submits.
        async let a: Void = viewModel.submitHeroAnswer("yes", stopLocation: nil)
        async let b: Void = viewModel.submitHeroAnswer("yes", stopLocation: nil)
        _ = await (a, b)
        for _ in 0..<2 { await Task.yield() }

        // First submit clears `currentSurvey`; second submit's guard (nil currentSurvey
        // OR heroSubmitInFlight) prevents a duplicate emission.
        #expect(presented.count == 1)
    }

    // MARK: - Router transfer routing (#1277)

    /// A transfer opens the stop page and keeps the effective context
    /// (highlight UX).
    @Test @MainActor
    func `Make stop controller transfer context uses the stop page`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let stop = try #require(try Fixtures.loadSomeStops().first)

        let transfer = TransferContext(
            arrivalTime: Date(),
            fromRouteShortName: "1",
            fromTripHeadsign: "Downtown",
            fromTripID: "trip_transfer"
        )
        let transferController = app.viewRouter.makeStopController(stop: stop, transferContext: transfer)
        #expect(transferController is StopPageViewController)
        #expect((transferController as? StopPageViewController)?.transferContext == transfer)

        let plainController = app.viewRouter.makeStopController(stop: stop, transferContext: nil)
        #expect(plainController is StopPageViewController)
    }

    /// The trip highlight toggle drops the effective transfer context. Routing
    /// must use that same helper so a raw non-nil context with the toggle off
    /// lands as an ordinary stop (no highlight).
    @Test @MainActor
    func `Make stop controller ignores transfer context when the trip highlight is off`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        app.userDataStore.highlightTransferTrip = false

        let stop = try #require(try Fixtures.loadSomeStops().first)
        let transfer = TransferContext(
            arrivalTime: Date(),
            fromRouteShortName: "1",
            fromTripHeadsign: "Downtown",
            fromTripID: "trip_transfer"
        )
        let controller = app.viewRouter.makeStopController(stop: stop, transferContext: transfer)

        #expect(controller is StopPageViewController)
        #expect((controller as? StopPageViewController)?.transferContext == nil)
    }

    // MARK: - Alarm Lead Time

    /// `alarmLeadTimeMinutes` derives the displayed lead time from the alarm's
    /// `tripDate`/`alarmDate` spread, not from any stored minutes field.
    @Test @MainActor
    func `Alarm lead time minutes derives from dates`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        let alarm = try Fixtures.loadAlarm()
        alarm.set(tripDate: Date(timeIntervalSinceNow: 600), alarmOffset: 8)

        #expect(viewModel.alarmLeadTimeMinutes(alarm) == 8)
    }

    /// With no `tripDate`/`alarmDate` to measure, the lead time falls back to the
    /// default rather than surfacing a bogus value.
    @Test @MainActor
    func `Alarm lead time minutes falls back to default on nil dates`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        // A freshly decoded alarm has nil `tripDate`/`alarmDate` until `set(...)`.
        let alarm = try Fixtures.loadAlarm()
        #expect(alarm.tripDate == nil)
        #expect(alarm.alarmDate == nil)

        #expect(viewModel.alarmLeadTimeMinutes(alarm) == AlarmLeadTime.defaultMinutes)
    }

    // MARK: - Alarm Creation

    @Test(arguments: [true, false]) @MainActor
    func `Departure alarms are offered only for boardable visits`(departureEnabled: Bool) throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name), analytics: AnalyticsMock())
        app.pushService = PushService(serviceProvider: MockPushServiceProvider(), delegate: app)
        try #require(app.obacoService != nil)
        let reference = Int(Date(timeIntervalSinceNow: 20 * 60).timeIntervalSinceReferenceDate)
        let departure = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: reference,
            scheduledDeparture: reference,
            departureEnabled: departureEnabled
        )
        let stop = StopViewModel(application: app, stopID: testStopID)
        let trip = TripPageActionPresenter(application: app, presentingController: { nil })

        #expect(stop.canCreateAlarm(for: departure) == departureEnabled)
        #expect(trip.canCreateAlarm(for: departure) == departureEnabled)
    }

    /// The rider tapped "Don't Allow" on the first-time prompt that `pushID()`
    /// raised. That's the Settings dead end, not a failed alarm, so the page shows
    /// the Settings guidance and no alarm error.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Denying the notification prompt while setting an alarm shows the Settings guidance`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let alarmPosts = SendableBox(0)
        dataLoader.mock(data: Data()) { [alarmPosts] request in
            guard request.httpMethod == "POST", request.url?.path.hasSuffix("/alarms") ?? false else { return false }
            alarmPosts.value += 1
            return true
        }
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let provider = MockPushServiceProvider()
        provider.pushIDError = PushErrors.authorizationDenied
        app.pushService = PushService(serviceProvider: provider, delegate: app)
        try #require(app.obacoService != nil)

        let reference = Int(Date(timeIntervalSinceNow: 20 * 60).timeIntervalSinceReferenceDate)
        let departure = try Fixtures.arrivalDeparture(predicted: false, scheduledArrival: reference, scheduledDeparture: reference, stopSequence: 1, tripID: "trip_alarm_denied")
        let viewModel = StopViewModel(application: app, stopID: testStopID)
        // The first-time prompt hasn't been answered yet, so `pushID()` raises it.
        viewModel.notificationAuthorizationStatus = { .notDetermined }
        try #require(viewModel.canCreateAlarm(for: departure))

        await viewModel.setAlarm(for: departure, leadTimeMinutes: 5)

        // The prompt was reached, so this is the `pushID()` catch and not the
        // already-denied check before it.
        #expect(provider.errorAwarePushIDRequests == 1)
        #expect(viewModel.alarmPermissionDenied)
        #expect(viewModel.alarmError == nil)
        #expect(viewModel.alarm(for: departure) == nil)
        #expect(alarmPosts.value == 0)
    }

    // MARK: - Alarm Cancellation

    /// Cancelling with no Obaco service must not report success: the server alarm is
    /// still armed and will still fire, so dropping the local copy would leave the
    /// rider with a buzzing alarm they can no longer see or cancel.
    @Test @MainActor
    func `Cancel alarm without obaco service keeps alarm and surfaces error`() async throws {
        removeStoredRegionsFile()

        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json",
            bundledRegionsFixture: "regions-puget-sound-no-sidecar.json"
        )

        // Precondition: no sidecar URL means no Obaco service to delete against.
        #expect(app.obacoService == nil)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        let departure = try #require(viewModel.stopArrivals?.arrivalsAndDepartures.first)
        let region = try #require(app.currentRegion)

        let alarm = try Fixtures.loadAlarm()
        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: region.regionIdentifier)
        // A trip in the future, so `deleteExpiredAlarms()` doesn't prune it out from under us.
        alarm.set(tripDate: Date(timeIntervalSinceNow: 900), alarmOffset: 5)
        app.userDataStore.add(alarm: alarm)

        // The index is rebuilt from the persisted store on each successful fetch.
        await viewModel.refresh()
        #expect(viewModel.alarm(for: departure) != nil)

        #expect(await viewModel.cancelAlarm(for: departure) == false)

        #expect(viewModel.alarmError != nil)
        #expect(viewModel.alarm(for: departure) != nil)
        #expect(!app.userDataStore.alarms.isEmpty)
    }

    /// The trip page removed the alarm while this stop page stayed underneath:
    /// its bell goes at once, not at the next refresh.
    @Test @MainActor
    func `An alarm removed on another screen drops the bell without a refresh`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json"
        )
        dataLoader.mock(data: Data()) { $0.url?.path.contains("/alarms/") ?? false }
        try #require(app.obacoService != nil)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()
        let departure = try #require(viewModel.stopArrivals?.arrivalsAndDepartures.first)
        let region = try #require(app.currentRegion)
        let alarm = try Fixtures.loadAlarm()
        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: region.regionIdentifier)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 900), alarmOffset: 5)
        app.userDataStore.add(alarm: alarm)
        await viewModel.refresh()
        #expect(viewModel.alarm(for: departure) != nil)

        try await AlarmRemover(application: app).remove(alarm)

        #expect(viewModel.alarm(for: departure) == nil)
        #expect(app.userDataStore.alarms.isEmpty)
    }

    /// The stop page deletes through `AlarmRemover`, which tells the other screens.
    ///
    /// `app.notificationCenter` is `NotificationCenter.default`, shared with suites
    /// running at the same time, some posting the fixture alarm's removal. So this
    /// alarm has an id of its own, and only its posts count.
    @Test @MainActor
    func `Cancelling an alarm on the stop page tells the other screens`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json"
        )
        dataLoader.mock(data: Data()) { $0.url?.path.contains("/alarms/") ?? false }

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()
        let departure = try #require(viewModel.stopArrivals?.arrivalsAndDepartures.first)
        let region = try #require(app.currentRegion)
        let alarm = try Fixtures.loadAlarm(id: "stop-page-cancel-\(UUID().uuidString)")
        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: region.regionIdentifier)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 900), alarmOffset: 5)
        app.userDataStore.add(alarm: alarm)
        await viewModel.refresh()

        let posted = SendableBox<[URL]>([])
        let alarmURL = alarm.url
        let observer = app.notificationCenter.addObserver(forName: .alarmRemoved, object: nil, queue: nil) { note in
            if let url = note.userInfo?[AlarmRemover.alarmURLKey] as? URL, url == alarmURL { posted.value.append(url) }
        }
        defer { app.notificationCenter.removeObserver(observer) }

        // Another suite's removal, on the same shared center, while this test listens.
        let otherSuitesAlarmURL = try Fixtures.loadAlarm().url
        app.notificationCenter.post(name: .alarmRemoved, object: nil, userInfo: [AlarmRemover.alarmURLKey: otherSuitesAlarmURL])
        #expect(await viewModel.cancelAlarm(for: departure))

        #expect(posted.value == [alarm.url])
    }

    @Test @MainActor
    func `Alarm error event preserves error when a subsequent cancel succeeds`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json"
        )
        try #require(app.obacoService != nil)

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        let departures = try #require(viewModel.stopArrivals?.arrivalsAndDepartures)
        try #require(departures.count >= 2)
        let failingDeparture = departures[0]
        let succeedingDeparture = departures[1]
        let region = try #require(app.currentRegion)

        let failingID = "alarm-fail-\(UUID().uuidString)"
        let failingAlarm = try Fixtures.loadAlarm(id: failingID)
        failingAlarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: failingDeparture, regionID: region.regionIdentifier)
        failingAlarm.set(tripDate: Date(timeIntervalSinceNow: 900), alarmOffset: 5)

        let succeedingID = "alarm-ok-\(UUID().uuidString)"
        let succeedingAlarm = try Fixtures.loadAlarm(id: succeedingID)
        succeedingAlarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: succeedingDeparture, regionID: region.regionIdentifier)
        succeedingAlarm.set(tripDate: Date(timeIntervalSinceNow: 900), alarmOffset: 5)

        app.userDataStore.add(alarm: failingAlarm)
        app.userDataStore.add(alarm: succeedingAlarm)
        await viewModel.refresh()

        dataLoader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.badServerResponse)
        ) { $0.url?.path.contains(failingID) ?? false })
        dataLoader.mock(data: Data()) { $0.url?.path.contains(succeedingID) ?? false }

        let errors = viewModel.alarmErrors()
        var iterator = errors.makeAsyncIterator()

        #expect(await viewModel.cancelAlarm(for: failingDeparture) == false)
        #expect(viewModel.alarmError != nil)

        #expect(await viewModel.cancelAlarm(for: succeedingDeparture) == true)
        #expect(viewModel.alarmError == nil)

        let deliveredError = await iterator.next()
        #expect(deliveredError != nil)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Setting an alarm while a cancel is in flight does not create a replacement alarm`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let alarmPosts = SendableBox(0)
        let alarmID = "alarm-cancel-race-\(UUID().uuidString)"
        let alarmJSON = Data("{\"url\":\"https://alerts.example.com/regions/1/alarms/replacement-alarm\"}".utf8)
        dataLoader.mock(data: alarmJSON) { [alarmPosts] request in
            guard request.httpMethod == "POST", request.url?.path.hasSuffix("/alarms") ?? false else { return false }
            alarmPosts.value += 1
            return true
        }
        dataLoader.mock(data: Data()) { request in
            request.httpMethod == "DELETE" && (request.url?.path.contains(alarmID) ?? false)
        }

        let gate = GatedDataLoader(dataLoader) { request in
            request.httpMethod == "DELETE" && (request.url?.path.contains(alarmID) ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock(), transport: gate)
        app.pushService = PushService(serviceProvider: MockPushServiceProvider(), delegate: app)
        let region = try #require(app.currentRegion)

        let reference = Int(Date(timeIntervalSinceNow: 20 * 60).timeIntervalSinceReferenceDate)
        let departure = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: reference,
            scheduledDeparture: reference,
            stopSequence: 1,
            tripID: "trip_cancel_double_tap"
        )
        let alarm = try Fixtures.loadAlarm(id: alarmID)
        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: region.regionIdentifier)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 20 * 60), alarmOffset: 5)

        let coordinator = StopAlarmsCoordinator(environment: app, stopID: testStopID, departuresProvider: { [departure] })
        coordinator.notificationAuthorizationStatus = { .authorized }
        coordinator.registerAlarm(alarm, for: departure)
        try #require(coordinator.canCreateAlarm(for: departure))

        let cancelTask = Task { await coordinator.cancelAlarm(for: departure) }
        await gate.waitForRequest()
        #expect(coordinator.isCancelInFlight(for: departure))

        // Overlapping setAlarm while DELETE is in flight must not POST a replacement alarm.
        await coordinator.setAlarm(for: departure, leadTimeMinutes: 5)
        #expect(alarmPosts.value == 0)

        gate.releaseRequest()
        #expect(await cancelTask.value == true)
        #expect(!coordinator.isCancelInFlight(for: departure))
        #expect(coordinator.alarm(for: departure) == nil)
        #expect(app.userDataStore.alarms.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Rebuilding alarm index during an in-flight cancel does not resurrect the alarm`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let deleteCount = SendableBox(0)
        let alarmID = "alarm-rebuild-race-\(UUID().uuidString)"
        dataLoader.mock(data: Data()) { [deleteCount] request in
            guard request.httpMethod == "DELETE", request.url?.path.contains(alarmID) ?? false else { return false }
            deleteCount.value += 1
            return true
        }

        let gate = GatedDataLoader(dataLoader) { request in
            request.httpMethod == "DELETE" && (request.url?.path.contains(alarmID) ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock(), transport: gate)
        let region = try #require(app.currentRegion)

        let reference = Int(Date(timeIntervalSinceNow: 20 * 60).timeIntervalSinceReferenceDate)
        let departure = try Fixtures.arrivalDeparture(
            predicted: false,
            scheduledArrival: reference,
            scheduledDeparture: reference,
            stopSequence: 1,
            tripID: "trip_cancel_rebuild"
        )
        let alarm = try Fixtures.loadAlarm(id: alarmID)
        alarm.deepLink = ArrivalDepartureDeepLink(arrivalDeparture: departure, regionID: region.regionIdentifier)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 20 * 60), alarmOffset: 5)

        let coordinator = StopAlarmsCoordinator(environment: app, stopID: testStopID, departuresProvider: { [departure] })
        coordinator.registerAlarm(alarm, for: departure)

        let cancelTask = Task { await coordinator.cancelAlarm(for: departure) }
        await gate.waitForRequest()

        // Arrivals refresh mid-delete must not put the pending-delete alarm back in the index.
        coordinator.rebuildAlarmIndex()
        #expect(coordinator.alarm(for: departure) == nil)
        #expect(await coordinator.cancelAlarm(for: departure) == false)

        gate.releaseRequest()
        #expect(await cancelTask.value == true)
        #expect(deleteCount.value == 1)
        #expect(coordinator.alarm(for: departure) == nil)
    }

    // MARK: - Transient Toast

    /// The toast's own contract: the text goes up on demand, and a second signal
    /// arriving inside the first one's window leaves it up rather than inheriting
    /// that window's imminent dismissal.
    ///
    /// The race the `Task.checkCancellation()` in `signalToast(_:)` closes is not
    /// reachable from here. It needs `cancel()` to land after the sleep has
    /// already resumed but before its continuation runs — a window the scheduler
    /// owns, with no seam to force it from a test. Same limitation
    /// `ProximityAlertTests` documents for the 24-hour expiry boundary.
    @Test @MainActor
    func `Signalling a toast raises it and a second signal keeps it up`() {
        let (viewModel, _) = buildViewModel(arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json")

        #expect(viewModel.transientToast == nil)

        viewModel.signalToast("Tracking on Lock Screen")
        #expect(viewModel.transientToast == "Tracking on Lock Screen")

        // The duplicate-Track path signals again; the rider must still see a toast.
        viewModel.signalToast("Tracking on Lock Screen")
        #expect(viewModel.transientToast == "Tracking on Lock Screen")
    }

    /// The generalisation's own contract: the toast carries a message, so a
    /// second occasion inside the first one's window shows *its* words rather
    /// than leaving the earlier confirmation on screen.
    @Test @MainActor
    func `A second toast replaces the first one's text`() {
        let (viewModel, _) = buildViewModel(arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json")

        viewModel.signalToast("Tracking on Lock Screen")
        viewModel.signalToast("Nearby alert cancelled")

        #expect(viewModel.transientToast == "Nearby alert cancelled")
    }

    /// Two seconds is shorter than VoiceOver takes to speak the announcement,
    /// so assistive tech gets a longer window; everyone else keeps the glance.
    @Test
    func `Toast dwells longer while assistive tech is running`() {
        #expect(StopViewModel.toastDwell(isAssistiveTechRunning: false) == .seconds(2))
        #expect(StopViewModel.toastDwell(isAssistiveTechRunning: true) > .seconds(2))
    }

    // MARK: - Proximity Alert

    @Test @MainActor
    func `A stop with no proximity alert exposes none`() {
        let (viewModel, _) = buildViewModel(arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json")
        #expect(viewModel.proximityAlert == nil)
    }

    /// An alert set before this page opened has to be visible from the first
    /// draw, or the menu offers to set a second one on the same stop.
    @Test @MainActor
    func `An alert set before the page opened is picked up at construction`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let alert = ProximityAlert(stop: try makeStop(id: testStopID))
        app.userDataStore.add(proximityAlert: alert)

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        #expect(viewModel.proximityAlert?.id == alert.id)
    }

    /// The store is app-wide and anything can mutate it — including a geofence
    /// firing in the background and cancelling its own one-shot alert — so the
    /// page tracks the notification rather than only its own writes.
    @Test @MainActor
    func `An alert added while the page is open appears and then clears`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let viewModel = StopViewModel(application: app, stopID: testStopID)
        #expect(viewModel.proximityAlert == nil)

        let alert = ProximityAlert(stop: try makeStop(id: testStopID))
        app.userDataStore.add(proximityAlert: alert)

        // `.proximityAlertsDidChange` fans out through `receive(on: main)`, so
        // give the runloop a few hops to deliver — same as the filter test above.
        for _ in 0..<5 { await Task.yield() }
        #expect(viewModel.proximityAlert?.id == alert.id)

        app.userDataStore.delete(proximityAlert: alert)

        for _ in 0..<5 { await Task.yield() }
        #expect(viewModel.proximityAlert == nil)
    }

    /// Another stop's alert must not light up this page's menu item.
    @Test @MainActor
    func `An alert on a different stop is ignored`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        app.userDataStore.add(proximityAlert: ProximityAlert(stop: try makeStop(id: "1_SOMEWHERE_ELSE")))

        for _ in 0..<5 { await Task.yield() }
        #expect(viewModel.proximityAlert == nil)
    }

    /// An alert set for a trip that ended a day ago must never reach the menu,
    /// which is what lets the item fall back to "Alert Me" without this class
    /// running a timer of its own.
    ///
    /// Two mechanisms produce that outcome and this pins the outcome rather than
    /// which one ran: `activeAlert(for:)` filters expired alerts, and the
    /// manager's reconciliation — which the store's change notification triggers
    /// — reaps them outright.
    @Test @MainActor
    func `An expired alert never reaches the page`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())
        let expired = ProximityAlert(
            stop: try makeStop(id: testStopID),
            createdAt: Date(timeIntervalSinceNow: -(ProximityAlert.expirationInterval + 60))
        )
        app.userDataStore.add(proximityAlert: expired)

        let viewModel = StopViewModel(application: app, stopID: testStopID)

        #expect(viewModel.proximityAlert == nil)
    }

    // MARK: - Review prompt success recording

    @Test @MainActor
    func `Successful fetch with predicted arrival records one success`() async {
        let (viewModel, application) = buildViewModel(arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json")
        await viewModel.refresh()
        #expect(application.reviewPromptPolicy.successCount == 1)
    }

    @Test @MainActor
    func `Repeated refreshes record only one success`() async {
        let (viewModel, application) = buildViewModel(arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json")
        await viewModel.refresh()
        await viewModel.refresh()
        await viewModel.refresh()
        #expect(application.reviewPromptPolicy.successCount == 1)
    }

    @Test @MainActor
    func `Scheduled only arrivals record no success`() async {
        let (viewModel, application) = buildViewModel(arrivalsFixture: "arrivals_and_departures_for_stop_1_10020_no_realtime.json")
        await viewModel.refresh()
        #expect(application.reviewPromptPolicy.successCount == 0)
    }

    /// Hide every route the fixture's predicted arrivals belong to, so the rider
    /// never saw a real-time row.
    @Test @MainActor
    func `Predicted arrival on hidden route records no success`() async {
        let (viewModel, application) = buildViewModel(arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json")
        hideAllRoutes(in: viewModel)
        await viewModel.refresh()
        #expect(application.reviewPromptPolicy.successCount == 0)
    }

    @Test @MainActor
    func `Failed fetch records no success and flags error`() async {
        let (viewModel, application) = buildViewModelWithFailingArrivals(statusCode: 500)
        await viewModel.refresh()
        #expect(application.reviewPromptPolicy.successCount == 0)
        #expect(application.promptCoordinator.sawErrorThisSession)
    }

    /// A broken bookmark is not a failure the rider watched happen: the page says so
    /// and offers a way out.
    @Test @MainActor
    func `Request not found with bookmark context does not flag error`() async throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Broken", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let (viewModel, application) = buildViewModelWithFailingArrivals(statusCode: 404, bookmarkContext: bookmark)
        await viewModel.refresh()
        #expect(!application.promptCoordinator.sawErrorThisSession)
    }

    /// Without a bookmark behind it — a deep link, a search result, a map pin — the same
    /// 404 strands the rider on a page with no arrivals and no error, which counts.
    @Test @MainActor
    func `Request not found without bookmark context flags error`() async {
        let (viewModel, application) = buildViewModelWithFailingArrivals(statusCode: 404)
        await viewModel.refresh()
        #expect(application.promptCoordinator.sawErrorThisSession)
    }

    // MARK: - Missing Stop Shapes (#1336)

    /// The #1336 fix. A `null` body means the same thing to the server as a 404, so the
    /// Stop screen must offer the deletion rather than a generic error with no way out.
    @Test @MainActor
    func `JSON null with bookmark context flags broken bookmark`() async throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Broken", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let (viewModel, application) = buildViewModelWithNullArrivals(bookmarkContext: bookmark)
        await viewModel.refresh()

        #expect(viewModel.isBrokenBookmark)
        #expect(viewModel.stopIsMissing)
        #expect(viewModel.operationError == nil)
        #expect(!application.promptCoordinator.sawErrorThisSession)
    }

    /// With no bookmark to repair, a `null` body behaves like the 404 above: no
    /// broken-bookmark UI and no error card, but `stopIsMissing` still has to be set
    /// so the page reaches a terminal state instead of the loading row, and the
    /// stranding still counts against the review prompt.
    ///
    /// Named for what it asserts: `operationError` stays nil here, so "flags error"
    /// would describe the opposite of the check.
    @Test @MainActor
    func `JSON null without bookmark context marks the stop missing without an error`() async {
        let (viewModel, application) = buildViewModelWithNullArrivals()
        await viewModel.refresh()

        #expect(!viewModel.isBrokenBookmark)
        #expect(viewModel.stopIsMissing)
        #expect(viewModel.operationError == nil)
        #expect(application.promptCoordinator.sawErrorThisSession)
    }

    /// The blocking case from review: without this the page has nil arrivals, no
    /// error, no broken bookmark and `isLoading == false`, which `StopPageContent`
    /// reads as a fetch still in flight — a spinner that never resolves.
    @Test @MainActor
    func `JSON null without bookmark context does not leave the page loading`() async {
        let (viewModel, _) = buildViewModelWithNullArrivals()
        await viewModel.refresh()

        let content = StopPageContent(viewModel: viewModel)
        #expect(!content.showsLoadingState)
        #expect(content.stopIsMissing)
    }

    /// A weekday-only stop opened on a weekend: Java servers before 2.7.2 answer
    /// arrivals with `null` even though the stop exists (OneBusAway/maglev#2102).
    /// Here the stop lookup succeeds, so the page shows the stop with no departures.
    /// It must not offer to delete a bookmark that is fine.
    @Test @MainActor
    func `JSON null arrivals for a stop that exists shows no departures, not a broken bookmark`() async throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Weekday stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock(), arrivalsData: Data("null".utf8))
        let stopResponse = #"{"code":200,"currentTime":1794798357449,"text":"OK","version":2,"data":{"entry":{"id":"\#(testStopID)","code":"TEST","name":"Test Stop","lat":47.6,"lon":-122.3,"locationType":0,"routeIds":[],"direction":"S"},"references":{"agencies":[],"routes":[],"situations":[],"stopTimes":[],"stops":[],"trips":[]}}}"#
        Fixtures.stubStop(dataLoader: dataLoader, data: Data(stopResponse.utf8))
        let viewModel = StopViewModel(application: app, stopID: testStopID, bookmarkContext: bookmark)

        await viewModel.refresh()

        #expect(!viewModel.isBrokenBookmark)
        #expect(!viewModel.stopIsMissing)
        #expect(viewModel.operationError == nil)
        #expect(viewModel.stop?.id == testStopID)
        let arrivals = try #require(viewModel.stopArrivals)
        #expect(arrivals.arrivalsAndDepartures.isEmpty)
    }

    /// A stop that vanishes between refreshes must drop what the previous fetch left
    /// behind — otherwise the page keeps counting down to a bus that isn't coming.
    @Test @MainActor
    func `Stop going missing after a successful refresh clears stale departures`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json"
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        await viewModel.refresh()
        #expect(viewModel.stopArrivals != nil)
        #expect(viewModel.lastUpdated != nil)

        // replaceMappedResponses swaps the *entire* table, so re-register the mocks
        // the Application's background tasks still rely on.
        dataLoader.replaceMappedResponses { staging in
            stubRegions(dataLoader: staging)
            stubAgenciesWithCoverage(dataLoader: staging, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: staging)
            stubSurveys(dataLoader: staging)
            staging.mock(data: Data("null".utf8)) {
                $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
            }
            Fixtures.stubMissingStop(dataLoader: staging)
        }

        await viewModel.refresh()

        #expect(viewModel.stopIsMissing)
        #expect(viewModel.stopArrivals == nil)
        #expect(viewModel.lastUpdated == nil)
        #expect(viewModel.statusText.isEmpty)
    }

    /// Deliberate behaviour change. An empty HTTP 200 is also thrown as
    /// `requestNotFound`, but a live stop answers with a full body — so a blank one is a
    /// transient blip. It used to prompt the rider to delete a bookmark that works.
    /// It is now a retryable error, and the copy must not claim a 404 the server never
    /// sent: `ErrorClassifier` reclassifies it as `.invalidResponseData`.
    @Test @MainActor
    func `Empty 200 with bookmark context shows an error instead of a broken bookmark`() async throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Blank", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        let (viewModel, application) = buildViewModelWithFailingArrivals(statusCode: 200, bookmarkContext: bookmark)
        await viewModel.refresh()

        #expect(!viewModel.isBrokenBookmark)
        #expect(viewModel.operationError != nil)
        #expect(application.promptCoordinator.sawErrorThisSession)

        let message = try #require(viewModel.operationErrorMessage)
        #expect(!message.contains("404"))
    }

    /// Deliberate behaviour change. An empty 200 with no bookmark behind it used to
    /// render a bare header and nothing else — no arrivals, no error, nothing to do.
    @Test @MainActor
    func `Empty 200 without bookmark context shows an error`() async throws {
        let (viewModel, application) = buildViewModelWithFailingArrivals(statusCode: 200)
        await viewModel.refresh()

        #expect(viewModel.operationError != nil)
        #expect(application.promptCoordinator.sawErrorThisSession)

        let message = try #require(viewModel.operationErrorMessage)
        #expect(!message.contains("404"))
    }

    // MARK: - Transient Failure & Arrival Preservation

    /// A transient fetch failure after arrivals have already loaded must preserve the
    /// last-good arrivals so the rider is not faced with a blank list, while exposing
    /// the recoverable error and retaining the previous update timestamp.
    @Test @MainActor
    func `Transient failure preserves last good arrivals and exposes recoverable error`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json"
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        await viewModel.refresh()

        let initialArrivals = try #require(viewModel.stopArrivals)
        #expect(!initialArrivals.arrivalsAndDepartures.isEmpty)
        #expect(viewModel.operationError == nil)
        let lastUpdatedBefore = try #require(viewModel.lastUpdated)

        // Simulate a transient 500 error on the next refresh
        dataLoader.replaceMappedResponses { staging in
            stubRegions(dataLoader: staging)
            stubAgenciesWithCoverage(dataLoader: staging, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: staging)
            stubSurveys(dataLoader: staging)
            staging.mock(data: Data(), statusCode: 500) {
                $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
            }
        }

        await viewModel.refresh()

        // Departures and lastUpdated are preserved
        let currentArrivals = try #require(viewModel.stopArrivals)
        #expect(currentArrivals.arrivalsAndDepartures.count == initialArrivals.arrivalsAndDepartures.count)
        #expect(viewModel.lastUpdated == lastUpdatedBefore)

        // Error is exposed and failure is noted
        #expect(viewModel.operationError != nil)
        #expect(viewModel.operationErrorMessage != nil)
        #expect(app.promptCoordinator.sawErrorThisSession)

        // Page content does not produce a blank list
        let content = StopPageContent(viewModel: viewModel)
        #expect(!content.listIsEmpty)
        #expect(content.hasLoadedArrivals)
    }

    /// Request cancellation does not expose an error to the user or clear existing arrivals.
    @Test @MainActor
    func `Cancellation preserves arrivals and does not expose error`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json"
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        await viewModel.refresh()
        let initialArrivals = try #require(viewModel.stopArrivals)
        #expect(viewModel.operationError == nil)

        dataLoader.replaceMappedResponses { staging in
            stubRegions(dataLoader: staging)
            stubAgenciesWithCoverage(dataLoader: staging, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: staging)
            stubSurveys(dataLoader: staging)
            let errorResponse = MockDataResponse(
                data: nil,
                urlResponse: nil,
                error: URLError(.cancelled),
                matcher: { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
            )
            staging.mock(response: errorResponse)
        }

        await viewModel.refresh()

        // Cancellation must not set operationError or clear arrivals
        #expect(viewModel.operationError == nil)
        #expect(viewModel.stopArrivals?.arrivalsAndDepartures.count == initialArrivals.arrivalsAndDepartures.count)
        #expect(!app.promptCoordinator.sawErrorThisSession)
    }

    /// When the initial load fails with a transient error, no prior arrivals exist,
    /// so the error is exposed and the empty state is presented with retry capability.
    @Test @MainActor
    func `Empty first load failure exposes recoverable error without departures`() async throws {
        let (viewModel, application) = buildViewModelWithFailingArrivals(statusCode: 500)
        await viewModel.refresh()

        #expect(viewModel.stopArrivals == nil)
        #expect(viewModel.operationError != nil)
        #expect(viewModel.operationErrorMessage != nil)
        #expect(application.promptCoordinator.sawErrorThisSession)

        let content = StopPageContent(viewModel: viewModel)
        #expect(content.listIsEmpty)
        #expect(!content.hasLoadedArrivals)
        #expect(!content.showsLoadingState)
    }

    // MARK: - Stop Page: Walk/Bike Time

    /// `headerWalkTime` and `headerBikeTime` must stay fixed at their respective speeds
    /// regardless of Bike Mode, while the mode-aware `walkTime` is the one that switches —
    /// the contract the header chips and the chronological split each depend on.
    @Test @MainActor
    func `Header walk and bike time stay fixed across Bike Mode while the mode-aware value switches`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        app.userDataStore.bikeModeEnabled = false
        let headerWalkBefore = try #require(viewModel.headerWalkTime)
        let headerBikeBefore = try #require(viewModel.headerBikeTime)

        // Cycling speed is faster than walking speed, so the bike estimate must be shorter.
        #expect(headerBikeBefore.walkMinutes < headerWalkBefore.walkMinutes)
        // Bike Mode off: the mode-aware value tracks the walking speed.
        #expect(viewModel.walkTime == headerWalkBefore)

        app.userDataStore.bikeModeEnabled = true

        // The header chips must not move when Bike Mode toggles...
        #expect(viewModel.headerWalkTime == headerWalkBefore)
        #expect(viewModel.headerBikeTime == headerBikeBefore)
        // ...but the mode-aware value now tracks the cycling speed instead.
        #expect(viewModel.walkTime == headerBikeBefore)
    }

    /// A Bike Mode toggle made in Settings — not through this view model — must
    /// still refresh the stop page immediately, or the header chips and the
    /// chronological divider would show stale minutes until the next periodic
    /// poll. Mirrors `Arrival departure filter syncs from an external Settings
    /// change` above: `syncBikeStateFromDefaults` shares that test's notification
    /// task (#1273) rather than a second one.
    @Test @MainActor
    func `Bike Mode toggle from an external Settings change invalidates travel time observers`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        for _ in 0..<5 { await Task.yield() }

        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = viewModel.walkTime
            _ = viewModel.isBikeModeEnabled
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        // Settings' write path.
        app.userDataStore.bikeModeEnabled = true

        // Give the async UserDefaults notification task a few turns to deliver.
        for _ in 0..<5 { await Task.yield() }

        #expect(changes.withLock { $0 } == 1)
    }

    /// The no-op guard on the same path: re-persisting an unchanged bike setting
    /// must not invalidate observers — pins `syncBikeStateFromDefaults`'s
    /// `current != lastBikeState` check so a rider isn't paying a re-render on
    /// every unrelated Settings write.
    @Test @MainActor
    func `Unrelated Settings write does not emit a bike state refresh`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock())

        let viewModel = StopViewModel(application: app, stopID: testStopID)
        await viewModel.refresh()

        for _ in 0..<5 { await Task.yield() }

        let changes = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = viewModel.walkTime
            _ = viewModel.isBikeModeEnabled
        } onChange: {
            changes.withLock { $0 += 1 }
        }

        // Re-writing the already-current value: nothing bike-related actually changed.
        app.userDataStore.bikeModeEnabled = app.userDataStore.bikeModeEnabled

        for _ in 0..<5 { await Task.yield() }

        #expect(changes.withLock { $0 } == 0)
    }

    // MARK: - Estimated vehicle positions

    @Test @MainActor
    func `A refresh records the arrivals' server clock`() async {
        let (viewModel, _) = buildViewModel(arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json")

        await viewModel.refresh()

        // `currentTime` in arrivals_and_departures_for_stop_1_10020.json.
        let serverTime = viewModel.arrivalsServerClock?.serverTime.timeIntervalSince1970
        expectClose(serverTime, 1343583481.632, within: 0.001)
    }

    @Test @MainActor
    func `With estimation on, arrivals bypass the HTTP cache`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, analytics: AnalyticsMock(), arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json")
        app.userDefaults.set(true, forKey: FeatureFlags.estimatesVehiclePositionsKey)
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        await viewModel.refresh()

        let arrivals = dataLoader.recordedRequests.filter { $0.url?.path.contains("arrivals-and-departures-for-stop") ?? false }
        #expect(!arrivals.isEmpty)
        #expect(arrivals.allSatisfy { $0.cachePolicy == .reloadIgnoringLocalCacheData })
    }

    // MARK: - Refresh Synchronization

    private func recordedArrivalsRequests(in dataLoader: MockDataLoader) -> [URLRequest] {
        dataLoader.recordedRequests.filter { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
    }

    /// Simultaneous auto-refresh timer tick and rider pull-to-refresh must coalesce
    /// onto a single flighted network request and emit one completion announcement.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Simultaneous auto refresh and pull to refresh issue one request and one announcement`() async {
        let dataLoader = MockDataLoader(testName: name)
        let gate = GatedDataLoader(
            dataLoader,
            gating: { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false },
            holdsAfterResponse: true
        )
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json",
            transport: gate
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)
        var announcements: [String] = []

        let autoRefreshTask = Task { await viewModel.handleAutoRefreshTimerTick() }
        let pullToRefreshTask = Task {
            await StopPageView.refreshAndAnnounce(viewModel: viewModel) { announcements.append($0) }
        }

        await gate.waitForRequest()
        #expect(viewModel.isLoading)
        #expect(recordedArrivalsRequests(in: dataLoader).count == 1)
        #expect(announcements.isEmpty)

        gate.releaseRequest()
        await autoRefreshTask.value
        await pullToRefreshTask.value

        #expect(recordedArrivalsRequests(in: dataLoader).count == 1)
        #expect(announcements == [StopPageView.refreshedAnnouncement])
        #expect(viewModel.lastUpdated != nil)
        #expect(!viewModel.isLoading)
    }

    /// Starting pull-to-refresh while an auto-refresh is already in flight must await
    /// the in-flight request instead of dropping early or firing a duplicate request,
    /// and still announce once when the request completes.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Pull to refresh while auto refresh is in flight awaits single request and announces once`() async {
        let dataLoader = MockDataLoader(testName: name)
        let gate = GatedDataLoader(
            dataLoader,
            gating: { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false },
            holdsAfterResponse: true
        )
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json",
            transport: gate
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)
        var announcements: [String] = []

        let autoRefreshTask = Task { await viewModel.handleAutoRefreshTimerTick() }
        await gate.waitForRequest()

        let pullToRefreshTask = Task {
            await StopPageView.refreshAndAnnounce(viewModel: viewModel) { announcements.append($0) }
        }
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.isLoading)
        #expect(recordedArrivalsRequests(in: dataLoader).count == 1)
        #expect(announcements.isEmpty)

        gate.releaseRequest()
        await autoRefreshTask.value
        await pullToRefreshTask.value

        #expect(recordedArrivalsRequests(in: dataLoader).count == 1)
        #expect(announcements == [StopPageView.refreshedAnnouncement])
        #expect(viewModel.lastUpdated != nil)
        #expect(!viewModel.isLoading)
    }

    /// Overlapping rider refreshes and an auto-refresh tick while a pull-to-refresh is
    /// already in flight must share the single request and post only one announcement.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Overlapping rider refreshes and auto refresh announce at most once`() async {
        let dataLoader = MockDataLoader(testName: name)
        let gate = GatedDataLoader(
            dataLoader,
            gating: { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false },
            holdsAfterResponse: true
        )
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json",
            transport: gate
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)
        var announcements: [String] = []

        let firstPull = Task {
            await StopPageView.refreshAndAnnounce(viewModel: viewModel) { announcements.append($0) }
        }
        await gate.waitForRequest()

        let autoTick = Task { await viewModel.handleAutoRefreshTimerTick() }
        let secondPull = Task {
            await StopPageView.refreshAndAnnounce(viewModel: viewModel) { announcements.append($0) }
        }
        for _ in 0..<5 { await Task.yield() }

        #expect(recordedArrivalsRequests(in: dataLoader).count == 1)
        #expect(announcements.isEmpty)

        gate.releaseRequest()
        await firstPull.value
        await autoTick.value
        await secondPull.value

        #expect(recordedArrivalsRequests(in: dataLoader).count == 1)
        #expect(announcements == [StopPageView.refreshedAnnouncement])
        #expect(!viewModel.isLoading)
    }

    /// A failed coalesced refresh must not post a "Departures updated" announcement.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Failed coalesced pull to refresh posts no announcement`() async {
        let dataLoader = MockDataLoader(testName: name)
        let gate = GatedDataLoader(
            dataLoader,
            gating: { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false },
            holdsAfterResponse: true
        )
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFailureStatusCode: 500,
            transport: gate,
            retryPolicy: .disabled
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)
        var announcements: [String] = []

        let autoRefreshTask = Task { await viewModel.handleAutoRefreshTimerTick() }
        let pullToRefreshTask = Task {
            await StopPageView.refreshAndAnnounce(viewModel: viewModel) { announcements.append($0) }
        }

        await gate.waitForRequest()
        gate.releaseRequest()
        await autoRefreshTask.value
        await pullToRefreshTask.value

        #expect(recordedArrivalsRequests(in: dataLoader).count == 1)
        #expect(announcements.isEmpty)
        #expect(viewModel.operationError != nil)
        #expect(!viewModel.isLoading)
    }

    /// Back-to-back rider-initiated refreshes must each speak completion confirmation
    /// so VoiceOver users always know a manual refresh succeeded.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Consecutive rider refreshes announce completion every time`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFixture: "arrivals_and_departures_for_stop_1_10020.json"
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)
        var announcements: [String] = []

        await StopPageView.refreshAndAnnounce(viewModel: viewModel) { announcements.append($0) }
        await StopPageView.refreshAndAnnounce(viewModel: viewModel) { announcements.append($0) }

        #expect(recordedArrivalsRequests(in: dataLoader).count == 2)
        #expect(announcements == [StopPageView.refreshedAnnouncement, StopPageView.refreshedAnnouncement])
    }

    /// A stale response from a superseded refresh unwinding after a newer refresh has
    /// already succeeded must not overwrite arrivals, error state, or `isLoading`.
    /// `deactivate()` also cancels the stale task; superseding it without cancelling
    /// leaves only the refresh generation to stop it.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) @MainActor
    func `Stale refresh cannot overwrite newer refresh response`(cancelsStaleTask: Bool) async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gateEnabled = SendableBox(true)
        let gate = GatedDataLoader(
            dataLoader,
            gating: { request in
                gateEnabled.value && (request.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false)
            },
            holdsAfterResponse: true
        )
        let app = createApplication(
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            arrivalsFailureStatusCode: 500,
            transport: gate,
            retryPolicy: .disabled
        )
        let viewModel = StopViewModel(application: app, stopID: testStopID)

        let staleRefresh = Task { await viewModel.refresh() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        if cancelsStaleTask {
            viewModel.deactivate()
        } else {
            viewModel.supersedeInFlightRefreshForTesting()
        }
        #expect(!viewModel.isLoading)

        dataLoader.replaceMappedResponses { staging in
            stubRegions(dataLoader: staging)
            stubAgenciesWithCoverage(dataLoader: staging, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: staging)
            stubSurveys(dataLoader: staging)
            stubArrivalsAndDepartures(dataLoader: staging, fixture: "arrivals_and_departures_for_stop_1_10020.json")
        }
        gateEnabled.value = false

        await viewModel.refresh()
        #expect(viewModel.stopArrivals != nil)
        #expect(viewModel.operationError == nil)

        gate.releaseRequest()
        await staleRefresh.value

        let arrivals = try #require(viewModel.stopArrivals)
        #expect(!arrivals.arrivalsAndDepartures.isEmpty)
        #expect(viewModel.operationError == nil)
        #expect(!viewModel.isLoading)
    }
}

