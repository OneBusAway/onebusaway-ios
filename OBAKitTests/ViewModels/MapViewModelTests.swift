//
//  MapViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import Combine
import CoreLocation
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `MapViewModel`: weather loading (success + error), map-type toggle
/// persistence + publishing, and the location-authorization delegate callback.
@Suite(.serialized)
final class MapViewModelTests: OBATestCase {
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

    /// Builds an `Application` locked to Puget Sound so the region (and thus the obaco
    /// sidecar base URL the weather call resolves against) is deterministic.
    /// Pass `bundledRegionsFixture: "regions-puget-sound-no-sidecar.json"` to swap the
    /// bundled regions file for one whose Puget Sound entry has no `sidecarBaseURL` —
    /// keeps `application.obacoService` nil and `features.obaco == .off`.
    /// Pass `startLocationUpdates: false` to leave `locationService.currentLocation`
    /// nil, modelling a launch before the user has granted location permission.
    private func createApplication(
        dataLoader: MockDataLoader,
        bundledRegionsFixture: String? = nil,
        accuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy,
        startLocationUpdates: Bool = true
    ) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        locManager.overrideAccuracyAuthorization = accuracyAuthorization
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        if startLocationUpdates {
            locationService.startUpdates()
        }

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsFixture.map { Fixtures.path(to: $0) } ?? bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )

        return Application(config: config)
    }

    /// Stubs the obaco weather endpoint with the real fixture payload.
    private func stubWeatherSuccess(dataLoader: MockDataLoader) {
        let data = Fixtures.loadData(file: "pugetsound-weather.json")
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
    }

    /// Stubs the obaco weather endpoint to throw, exercising the `loadWeather()` catch branch.
    private func stubWeatherError(dataLoader: MockDataLoader) {
        let response = MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.badServerResponse)
        ) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        dataLoader.mock(response: response)
    }

    // MARK: - Weather

    /// A successful weather fetch publishes a non-nil display.
    @Test @MainActor
    func `Load weather success publishes display`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        stubWeatherSuccess(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        #expect(viewModel.weatherDisplay == nil)

        await viewModel.loadWeather()

        #expect(viewModel.weatherDisplay != nil)
        #expect(viewModel.weatherDisplay?.header.regionName == "Puget Sound")
    }

    /// Changing the temperature unit reformats the cached forecast, so the
    /// card updates immediately without another weather request.
    @Test @MainActor
    func `Temperature unit change rebuilds the display from the cached forecast`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        stubWeatherSuccess(dataLoader: dataLoader)
        app.userDefaults.set(TemperatureUnitPreference.fahrenheit.rawValue, forKey: TemperatureUnitPreference.defaultsKey)

        let viewModel = MapViewModel(application: app)
        await viewModel.loadWeather()
        #expect(viewModel.weatherDisplay?.header.currentTemp.contains("°F") == true)

        // Change the stored value, then wait for the notification sink to
        // rebuild the display. Calling `syncTemperatureUnitPreference()`
        // directly would let a broken sink go unnoticed.
        app.userDefaults.set(TemperatureUnitPreference.celsius.rawValue, forKey: TemperatureUnitPreference.defaultsKey)

        var updatedDisplay: WeatherDisplay?
        for _ in 0..<40 {
            if let display = viewModel.weatherDisplay, display.header.currentTemp.contains("°C") {
                updatedDisplay = display
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }

        let display = try #require(updatedDisplay)
        #expect(display.buttonAccessibilityValue.contains("°C"))
        #expect(display.buttonTitle.contains("°"))
        #expect(display.buttonTitle.contains("C") == false)
    }

    /// A transient weather fetch failure must NOT clear `weatherDisplay` —
    /// the floating button would otherwise vanish on every network blip even
    /// when a perfectly good last-known forecast exists. First loads
    /// successfully, then errors, then asserts the last forecast survives.
    @Test @MainActor
    func `Load weather error keeps last forecast`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        stubWeatherSuccess(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        await viewModel.loadWeather()
        let firstDisplay = viewModel.weatherDisplay
        #expect(firstDisplay != nil)

        // Swap the weather mock for an error. The swap must be atomic: the
        // Application's background tasks (regions refresh, agency alerts) may have
        // requests in flight, and a clear-then-re-mock sequence leaves a window where
        // an unmatched request takes down the suite via MockDataLoader's fatalError.
        dataLoader.replaceMappedResponses { staging in
            stubRegions(dataLoader: staging)
            stubAgenciesWithCoverage(dataLoader: staging, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: staging)
            stubWeatherError(dataLoader: staging)
        }

        await viewModel.loadWeather()

        // Same instance — error path didn't overwrite or clear.
        #expect(viewModel.weatherDisplay == firstDisplay)
    }

    @Test @MainActor
    func `Failed weather refresh in another region clears the previous forecast`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        stubWeatherSuccess(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        await viewModel.loadWeather()
        #expect(viewModel.weatherDisplay?.header.regionName == "Puget Sound")

        let tampa = try #require(app.regionsService.find(id: 0))
        dataLoader.replaceMappedResponses { staging in
            stubRegions(dataLoader: staging)
            stubAgenciesWithCoverage(dataLoader: staging, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            stubAgenciesWithCoverage(dataLoader: staging, baseURL: tampa.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: staging)
            stubWeatherError(dataLoader: staging)
        }
        app.regionsService.automaticallySelectRegion = false
        app.regionsService.currentRegion = tampa
        try #require(app.obacoService?.regionID == tampa.id)

        await viewModel.loadWeather()

        #expect(viewModel.weatherDisplay == nil)
    }

    /// When `application.obacoService` is nil (region retired the sidecar, or it
    /// never finished spinning up), the floating button hides
    /// (`isWeatherFeatureAvailable == false`) and the guard branch of
    /// `loadWeather()` leaves `weatherDisplay` nil. This is the configuration-shaped
    /// inversion of `test_loadWeather_errorKeepsLastForecast` — out-of-region SHOULD
    /// drop the button, transient failures SHOULD NOT.
    @Test @MainActor
    func `Load weather clears display when obaco unavailable`() async {
        // `RegionsService` prefers disk-stored regions over the bundled file,
        // and prior runs in the same simulator can leave a stored copy with a
        // sidecar URL. Wipe the shared on-disk default-regions file so the
        // no-sidecar bundled fixture is what feeds `currentRegion`.
        let appSupport = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
        if let appSupport {
            try? FileManager.default.removeItem(
                at: appSupport.appendingPathComponent("Regions/default-regions.json")
            )
        }

        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(
            dataLoader: dataLoader,
            bundledRegionsFixture: "regions-puget-sound-no-sidecar.json"
        )

        // Precondition: the bundled fixture has no `sidecarBaseURL`, so the
        // synchronous Obaco refresh during `Application` init leaves
        // `obacoService` nil and the feature gate stays closed.
        #expect(app.obacoService == nil)
        #expect(app.features.obaco != .running)

        let viewModel = MapViewModel(application: app)
        #expect(viewModel.isWeatherFeatureAvailable == false)
        #expect(viewModel.weatherDisplay == nil)

        await viewModel.loadWeather()

        // Guard path took the early return; weatherDisplay stays nil.
        #expect(viewModel.weatherDisplay == nil)
    }

    // MARK: - Map Type

    /// The Map sheet's basemap tiles call `setMapType` directly; the old
    /// two-way toggle is gone from both surfaces.
    @Test @MainActor
    func `Setting the map type persists it through the region manager`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        viewModel.setMapType(.satellite)

        #expect(viewModel.mapType == .satellite)
        #expect(app.mapRegionManager.userSelectedMapType == MapBaseType.satellite.mkMapType)
    }

    /// The `guard newType != mapType` in `setMapType(_:)` exists to suppress a
    /// redundant `$mapType` emission — every UIKit sink on it rebuilds the map
    /// type button and rewrites `mapView.mapType`. Asserting the value is
    /// unchanged would pass with or without the guard, so this observes the
    /// publisher instead.
    @Test @MainActor
    func `Setting the same map type publishes nothing`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        #expect(viewModel.mapType == .standard)

        var emissions: [MapBaseType] = []
        // `dropFirst()` skips the CurrentValueSubject-style replay of the
        // value already held, leaving only genuine changes.
        let cancellable = viewModel.$mapType.dropFirst().sink { emissions.append($0) }
        defer { cancellable.cancel() }

        viewModel.setMapType(.standard)
        #expect(emissions.isEmpty)

        // A real change still publishes, so the guard is not swallowing everything.
        viewModel.setMapType(.satellite)
        #expect(emissions == [.satellite])
    }

    /// An external mutation of `MapRegionManager.userSelectedMapType`
    /// propagates back into `MapViewModel.mapType`. Covers the case where the
    /// UIKit path (or a future consumer) changes the persisted value while
    /// the SwiftUI root is mounted.
    @Test @MainActor
    func `Map type syncs from external map region manager change`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        #expect(viewModel.mapType == .standard)

        // External mutation — bypasses `setMapType(_:)` entirely, simulating
        // the UIKit path or an out-of-VM defaults edit.
        app.mapRegionManager.userSelectedMapType = .hybrid

        // `UserDefaults.didChangeNotification` fan-out is `receive(on: main)`,
        // so give the runloop a few hops to deliver.
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.mapType == .hybrid)
    }

    // MARK: - Location Authorization

    /// The `LocationServiceDelegate` callback updates the published `locationAuthStatus`.
    @Test @MainActor
    func `Location auth status updates via delegate callback`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        #expect(viewModel.locationAuthStatus == .authorizedWhenInUse)  // from the mock manager

        viewModel.locationService(app.locationService, authorizationStatusChanged: .denied)

        // The callback hops to the main actor via `Task { @MainActor in ... }`.
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.locationAuthStatus == .denied)
    }

    // MARK: - Survey Prompt

    /// Stubs the survey list endpoint with a schema-valid empty `StudyResponse`
    /// so `fetchSurveys()` succeeds via "no matching survey" rather than decode
    /// failure — the "doesNotEmit" assertions otherwise pass for the wrong
    /// reason.
    private func stubEmptySurveys(dataLoader: MockDataLoader) {
        let studyResponse = StudyResponse(
            surveys: [],
            region: SurveyRegion(id: 1, name: "Test")
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // swiftlint:disable:next force_try
        let data = try! encoder.encode(studyResponse)
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/surveys.json") ?? false
        }
    }

    /// Stubs the survey list endpoint with a single always-visible map survey
    /// (id 7100) so `findSurveyForMap()` resolves non-nil.
    private func stubMapSurvey(dataLoader: MockDataLoader) {
        let hero = SurveyQuestion(
            id: 1, position: 1, required: false,
            content: QuestionContent(labelText: "q", type: .text)
        )
        let survey = Survey(
            id: 7100, name: "Map Test",
            createdAt: Date(), updatedAt: Date(),
            showOnMap: true, showOnStops: false,
            startDate: nil, endDate: nil,
            visibleStopsList: nil, visibleRoutesList: nil,
            allowsMultipleResponses: false, alwaysVisible: true,
            study: Study(id: 1, name: "S", description: nil),
            questions: [hero]
        )
        let studyResponse = StudyResponse(
            surveys: [survey],
            region: SurveyRegion(id: 1, name: "Test")
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // swiftlint:disable:next force_try
        let data = try! encoder.encode(studyResponse)
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/surveys.json") ?? false
        }
    }

    /// When the gate is closed, `checkForSurveyPrompt` neither fetches nor emits.
    @Test @MainActor
    func `Check for survey prompt does nothing when ineligible`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubEmptySurveys(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        userDefaults.set(false, forKey: "UserDataStore.isSurveyEnabled")

        let viewModel = MapViewModel(application: app)
        var received: [Survey] = []
        let cancellable = viewModel.surveyToPresent.sink { received.append($0) }
        defer { cancellable.cancel() }

        await viewModel.checkForSurveyPrompt()

        #expect(received.isEmpty)
    }

    /// When eligible but no survey matches the map, `surveyToPresent` does not emit
    /// and the reminder is not advanced.
    @Test @MainActor
    func `Check for survey prompt does not emit when no map survey`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubEmptySurveys(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        userDefaults.set(true, forKey: "UserDataStore.isSurveyEnabled")
        userDefaults.set(true, forKey: "UserDataStore.alwaysShowSurveysOnStops")

        let viewModel = MapViewModel(application: app)
        var received: [Survey] = []
        let cancellable = viewModel.surveyToPresent.sink { received.append($0) }
        defer { cancellable.cancel() }

        await viewModel.checkForSurveyPrompt()

        #expect(received.isEmpty)
        #expect(app.userDataStore.nextSurveyReminderDate == nil)
    }

    /// `didPresentSurveyPrompt(_:presented:)` with `presented == true` advances the
    /// reminder. Verifies the intent contract directly rather than going through the
    /// `findSurveyForMap` integration path (orchestrator-level happy paths cover
    /// the find + submit sequence).
    @Test @MainActor
    func `Did present survey prompt advances reminder on presented`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubEmptySurveys(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        let hero = SurveyQuestion(id: 1, position: 1, required: false, content: QuestionContent(labelText: "q", type: .text))
        let survey = Survey(
            id: 7100, name: "Test", createdAt: Date(), updatedAt: Date(),
            showOnMap: true, showOnStops: false,
            startDate: nil, endDate: nil,
            visibleStopsList: nil, visibleRoutesList: nil,
            allowsMultipleResponses: false, alwaysVisible: true,
            study: Study(id: 1, name: "S", description: nil),
            questions: [hero]
        )

        #expect(app.userDataStore.nextSurveyReminderDate == nil)
        viewModel.didPresentSurveyPrompt(survey, presented: true)
        #expect(app.userDataStore.nextSurveyReminderDate != nil)
    }

    /// After `presented == false`, the session flag rolls back so a second
    /// `checkForSurveyPrompt()` can re-emit on `surveyToPresent`. Without the
    /// rollback the prompt would be lost for the rest of the session.
    @Test @MainActor
    func `Check for survey prompt re emits after presented false rollback`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubMapSurvey(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        userDefaults.set(true, forKey: "UserDataStore.isSurveyEnabled")
        userDefaults.set(true, forKey: "UserDataStore.alwaysShowSurveysOnStops")

        let viewModel = MapViewModel(application: app)
        var received: [Survey] = []
        let cancellable = viewModel.surveyToPresent.sink { received.append($0) }
        defer { cancellable.cancel() }

        await viewModel.checkForSurveyPrompt()
        #expect(received.count == 1)

        // Simulate the presenter dropping the survey.
        viewModel.didPresentSurveyPrompt(received[0], presented: false)
        // Reminder must NOT have advanced on the rollback path.
        #expect(app.userDataStore.nextSurveyReminderDate == nil)

        await viewModel.checkForSurveyPrompt()
        #expect(received.count == 2)
    }

    /// `didPresentSurveyPrompt(_:presented:)` with `presented == false` does not
    /// advance the reminder — that path is the rollback for "presenter went away
    /// between emission and present."
    @Test @MainActor
    func `Did present survey prompt does not advance reminder when not presented`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubEmptySurveys(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        let hero = SurveyQuestion(id: 1, position: 1, required: false, content: QuestionContent(labelText: "q", type: .text))
        let survey = Survey(
            id: 7100, name: "Test", createdAt: Date(), updatedAt: Date(),
            showOnMap: true, showOnStops: false,
            startDate: nil, endDate: nil,
            visibleStopsList: nil, visibleRoutesList: nil,
            allowsMultipleResponses: false, alwaysVisible: true,
            study: Study(id: 1, name: "S", description: nil),
            questions: [hero]
        )

        #expect(app.userDataStore.nextSurveyReminderDate == nil)
        viewModel.didPresentSurveyPrompt(survey, presented: false)
        #expect(app.userDataStore.nextSurveyReminderDate == nil)
    }

    /// Stubs the survey list endpoint to error so `fetchSurveys()` records
    /// `surveyService.lastError` instead of clearing it.
    private func stubSurveysError(dataLoader: MockDataLoader) {
        let response = MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.badServerResponse)
        ) { request in
            request.url?.path.contains("/surveys.json") ?? false
        }
        dataLoader.mock(response: response)
    }

    /// Concurrent `checkForSurveyPrompt()` calls must emit exactly once. The VM flips
    /// `hasShownSurveyThisSession = true` synchronously before `send` (after the awaited
    /// refresh) so a second call racing through the post-await re-check sees the flag set
    /// and bails. This is the direct analogue of the StopViewModel re-entrancy test.
    @Test @MainActor
    func `Check for survey prompt concurrent calls emit once`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubMapSurvey(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        userDefaults.set(true, forKey: "UserDataStore.isSurveyEnabled")
        userDefaults.set(true, forKey: "UserDataStore.alwaysShowSurveysOnStops")

        let viewModel = MapViewModel(application: app)
        var received: [Survey] = []
        let cancellable = viewModel.surveyToPresent.sink { received.append($0) }
        defer { cancellable.cancel() }

        async let a: Void = viewModel.checkForSurveyPrompt()
        async let b: Void = viewModel.checkForSurveyPrompt()
        _ = await (a, b)

        #expect(received.count == 1)
    }

    /// When the refresh fails, `surveyToPresent` must not emit even if the
    /// cached survey list would otherwise resolve `findSurveyForMap()`.
    /// Prevents prompting off a stale cached survey after a transient network
    /// failure.
    @Test @MainActor
    func `Check for survey prompt does not emit when refresh failed`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubSurveysError(dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        userDefaults.set(true, forKey: "UserDataStore.isSurveyEnabled")
        userDefaults.set(true, forKey: "UserDataStore.alwaysShowSurveysOnStops")

        let viewModel = MapViewModel(application: app)
        var received: [Survey] = []
        let cancellable = viewModel.surveyToPresent.sink { received.append($0) }
        defer { cancellable.cancel() }

        await viewModel.checkForSurveyPrompt()

        // No emission, no reminder advance. Pairs with the orchestrator-level
        // `test_lastError_reflectsUnderlyingService_afterFetchFailure` which
        // verifies that the orchestrator's `lastError` accessor (the gate's
        // input) actually surfaces on a failed refresh.
        #expect(received.isEmpty)
        #expect(app.userDataStore.nextSurveyReminderDate == nil)
    }

    // MARK: - Zoom Helpers

    /// The zoom-in-for-stops span is a fixed constant shared with `MapStatusPill`
    /// / `MapViewController.didTapZoomInForStops` so both surfaces zoom to the
    /// same target when the user taps "Zoom in for stops."
    @Test @MainActor
    func `Zoom in for stops span is shared constant`() {
        #expect(MapViewModel.zoomInForStopsSpan == 0.01)
    }

    /// Full-accuracy authorization returns a tight zoom (17); reduced-accuracy
    /// backs off to a coarser zoom (11) so the ~1km fuzz cell fits in view.
    /// Mirrors the branch in `MapViewController.centerMapOnUserLocation`.
    @Test @MainActor
    func `Zoom level for current location full accuracy returns 17`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        #expect(app.locationService.accuracyAuthorization == .fullAccuracy)
        #expect(viewModel.zoomLevelForCurrentLocation() == 17)
    }

    /// Reduced accuracy backs off to 11 so the ~1km fuzz cell fits comfortably
    /// on screen. Companion to `_fullAccuracyReturns17` — both branches must
    /// stay covered or a future refactor could silently change one.
    @Test @MainActor
    func `Zoom level for current location reduced accuracy returns 11`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, accuracyAuthorization: .reducedAccuracy)
        let viewModel = MapViewModel(application: app)

        #expect(app.locationService.accuracyAuthorization == .reducedAccuracy)
        #expect(viewModel.zoomLevelForCurrentLocation() == 11)
    }

    // MARK: - Initial Location Recenter

    /// The first `locationChanged` delegate callback latches
    /// `didReceiveInitialLocation` — the one-shot signal `MapPanelRootView`
    /// uses to recenter the map on the user after permission is granted
    /// post-launch. Mirrors the UIKit path's
    /// `programmaticallyUpdateVisibleMapRegion`, which runs off the same
    /// delegate callback and is gated by `initialMapChangeMade`.
    @Test func `Did receive initial location latches on the first location change`() async {
        let dataLoader = MockDataLoader(testName: name)
        // No fix yet: this is the grant-permission-after-launch path, where the
        // latch has to wait for the delegate callback.
        let app = createApplication(dataLoader: dataLoader, startLocationUpdates: false)
        let viewModel = MapViewModel(application: app)

        #expect(viewModel.didReceiveInitialLocation == false)

        viewModel.locationService(app.locationService, locationChanged: TestData.mockSeattleLocation)
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.didReceiveInitialLocation == true)
    }

    /// A returning user already has a location fix by the time the map is built,
    /// so no `locationChanged` callback will ever arrive to latch the flag. It
    /// must therefore seed from the location the service is already holding —
    /// otherwise the recenter never runs and the map opens parked on the whole
    /// region, showing "Zoom in for stops" instead of the user's stops.
    @Test func `Did receive initial location seeds from an existing fix at init`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        #expect(app.locationService.currentLocation != nil)

        let viewModel = MapViewModel(application: app)

        #expect(viewModel.didReceiveInitialLocation == true)
    }

    /// The latch fires exactly once: a second `locationChanged` after the flag
    /// is set publishes no further change, so the view's `.onChange` recenter
    /// stays a one-time event and doesn't yank the camera back on every
    /// subsequent GPS update.
    @Test func `Did receive initial location publishes only once`() async {
        let dataLoader = MockDataLoader(testName: name)
        // Start without a fix so the latch begins `false` and the single
        // `false` → `true` transition is observable.
        let app = createApplication(dataLoader: dataLoader, startLocationUpdates: false)
        let viewModel = MapViewModel(application: app)

        var observed: [Bool] = []
        let cancellable = viewModel.$didReceiveInitialLocation.sink { observed.append($0) }
        defer { cancellable.cancel() }

        viewModel.locationService(app.locationService, locationChanged: TestData.mockSeattleLocation)
        viewModel.locationService(app.locationService, locationChanged: TestData.mockSeattleLocation)
        for _ in 0..<5 { await Task.yield() }

        // Initial `false` plus a single `true` transition — the second callback
        // is a no-op because the flag is already latched.
        #expect(observed == [false, true])
    }

    // MARK: - TopPillState

    /// Zoom warning wins over permission state so tapping the pill still routes
    /// to the zoom-in action even if the user is also on reduced accuracy.
    /// Mirrors `MapStatusView.configure(for:zoomInStatus:)` where `zoomInStatus`
    /// overwrites the base state.
    @Test @MainActor
    func `Top pill state zoom warning wins over permission`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        viewModel.updateZoomWarning(true)
        #expect(viewModel.topPillState == .zoomInForStops)
    }

    /// "Zoom in to see bikes and scooters" follows the same rules as the stops
    /// pill: it wins over permission state, and yields to "Zoom in for stops",
    /// which already tells the rider to zoom in.
    @Test @MainActor
    func `Top pill state rental zoom hint ranks below the stops warning`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        viewModel.updateZoomWarnings(stops: false, rentals: true)
        #expect(viewModel.topPillState == .zoomInForRentals)

        viewModel.updateZoomWarnings(stops: true, rentals: true)
        #expect(viewModel.topPillState == .zoomInForStops)
    }

    /// `updateZoomWarning` must not publish when the value is unchanged.
    /// `@Published` fires `objectWillChange` even for identical assignments, and
    /// this method runs on every camera settle; because the SwiftUI `Map`
    /// re-emits `.onMapCameraChange(.onEnd)` on every view update, a same-value
    /// publish here closes an infinite invalidation loop that hangs the map.
    @Test func `Update zoom warning with the same value does not publish`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        var publishCount = 0
        let cancellable = viewModel.objectWillChange.sink { _ in publishCount += 1 }
        defer { cancellable.cancel() }

        viewModel.updateZoomWarning(true)
        #expect(publishCount == 1)

        // Same value again: no publish — this is what breaks the camera-settle
        // → publish → body re-eval → camera-settle feedback cycle.
        viewModel.updateZoomWarning(true)
        #expect(publishCount == 1)

        viewModel.updateZoomWarning(false)
        #expect(publishCount == 2)
        viewModel.updateZoomWarning(false)
        #expect(publishCount == 2)
    }

    /// With no zoom warning and full permission, the pill is hidden.
    @Test @MainActor
    func `Top pill state hidden when authorized and zoomed`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        viewModel.updateZoomWarning(false)
        #expect(viewModel.topPillState == .hidden)
    }

    /// A `.denied` auth status maps to `.locationServicesOff` when no zoom warning is active.
    @Test @MainActor
    func `Top pill state denied maps to location services off`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        viewModel.locationService(app.locationService, authorizationStatusChanged: .denied)
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.topPillState == .locationServicesOff)
    }

    /// A `.restricted` auth status maps to `.locationServicesUnavailable`, a
    /// visible-but-non-actionable pill. A restricted (MDM/parental) user can't
    /// lift the restriction in Settings, so folding it into `.locationServicesOff`
    /// — which offers a "Turn On in Settings" prompt — would be a dead end.
    @Test @MainActor
    func `Top pill state restricted maps to location services unavailable`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        viewModel.locationService(app.locationService, authorizationStatusChanged: .restricted)
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.topPillState == .locationServicesUnavailable)
    }

    /// A `.notDetermined` auth status maps to `.notDetermined` when no zoom warning is active.
    @Test @MainActor
    func `Top pill state not determined maps to pill`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = MapViewModel(application: app)

        viewModel.locationService(app.locationService, authorizationStatusChanged: .notDetermined)
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.topPillState == .notDetermined)
    }

    /// `.authorizedWhenInUse` + `.reducedAccuracy` surfaces the imprecise-location
    /// pill so the user can raise accuracy without leaving the map. Mirrors the
    /// branch in `MapStatusView.state(for:)`.
    @Test @MainActor
    func `Top pill state authorized reduced accuracy maps to imprecise location`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, accuracyAuthorization: .reducedAccuracy)
        let viewModel = MapViewModel(application: app)

        viewModel.locationService(app.locationService, authorizationStatusChanged: .authorizedWhenInUse)
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.topPillState == .impreciseLocation)
    }

    /// Granting full accuracy while the coarse status stays `.authorizedWhenInUse`
    /// (the "Allow Once" path) clears the imprecise-location pill. Guards the
    /// regression where `topPillState` read accuracy live from `locationService`
    /// and never re-evaluated on an accuracy-only change, leaving the pill stuck.
    @Test @MainActor
    func `Top pill state accuracy elevation clears imprecise pill`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, accuracyAuthorization: .reducedAccuracy)
        let viewModel = MapViewModel(application: app)

        viewModel.locationService(app.locationService, authorizationStatusChanged: .authorizedWhenInUse)
        for _ in 0..<5 { await Task.yield() }
        #expect(viewModel.topPillState == .impreciseLocation)

        // Accuracy elevates to full without the coarse status changing.
        viewModel.locationService(app.locationService, accuracyAuthorizationChanged: .fullAccuracy)
        for _ in 0..<5 { await Task.yield() }
        #expect(viewModel.topPillState == .hidden)
    }

    @Test @MainActor
    func `Stale weather fetch does not resurrect weatherDisplay after switching to region without Obaco`() async throws {
        let dataLoader = WeatherGatedMockDataLoader(testName: name, gating: "/weather.json", gateInitially: true)
        defer { dataLoader.gate.release() }

        let app = createApplication(dataLoader: dataLoader)
        try #require(app.obacoService != nil)
        stubWeatherSuccess(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        let staleTask = Task { await viewModel.loadWeather() }
        await dataLoader.gate.waitUntilEntered()

        let noSidecarRegion = try Fixtures.makeEmptyBoundsRegion(
            id: 999,
            baseURL: Fixtures.pugetSoundRegion.OBABaseURL.absoluteString
        )
        try await app.regionsService.add(customRegion: noSidecarRegion)
        app.regionsService.currentRegion = noSidecarRegion
        try #require(app.obacoService == nil)

        await viewModel.loadWeather()
        #expect(viewModel.weatherDisplay == nil)

        dataLoader.gate.release()
        await staleTask.value

        #expect(viewModel.weatherDisplay == nil)
    }

    @Test @MainActor
    func `Superseded weather fetch does not overwrite newer forecast in same region`() async throws {
        let dataLoader = WeatherGatedMockDataLoader(testName: name, gating: "/weather.json", gateInitially: true)
        defer { dataLoader.gate.release() }

        let app = createApplication(dataLoader: dataLoader)
        let fixtureData = Fixtures.loadData(file: "pugetsound-weather.json")
        let staleJSON = String(decoding: fixtureData, as: UTF8.self)
            .replacingOccurrences(of: "\"Puget Sound\"", with: "\"Stale Region\"")
        dataLoader.mock(data: Data(staleJSON.utf8)) { request in
            request.url?.path.contains("/weather.json") ?? false
        }

        let viewModel = MapViewModel(application: app)
        let staleTask = Task { await viewModel.loadWeather() }
        await dataLoader.gate.waitUntilEntered()

        dataLoader.setGatingEnabled(false)
        dataLoader.replaceMappedResponses { staging in
            self.stubRegions(dataLoader: staging)
            self.stubAgenciesWithCoverage(dataLoader: staging, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: staging)
            self.stubWeatherSuccess(dataLoader: staging)
        }

        await viewModel.loadWeather()
        #expect(viewModel.weatherDisplay?.header.regionName == "Puget Sound")

        dataLoader.gate.release()
        await staleTask.value

        #expect(viewModel.weatherDisplay?.header.regionName == "Puget Sound")
    }

    @Test @MainActor
    func `Cancelled loadWeather task leaves prior forecast intact`() async throws {
        let dataLoader = WeatherGatedMockDataLoader(testName: name, gating: "/weather.json", gateInitially: false)
        defer { dataLoader.gate.release() }

        let app = createApplication(dataLoader: dataLoader)
        stubWeatherSuccess(dataLoader: dataLoader)

        let viewModel = MapViewModel(application: app)
        await viewModel.loadWeather()
        #expect(viewModel.weatherDisplay?.header.regionName == "Puget Sound")

        let fixtureData = Fixtures.loadData(file: "pugetsound-weather.json")
        let staleJSON = String(decoding: fixtureData, as: UTF8.self)
            .replacingOccurrences(of: "\"Puget Sound\"", with: "\"Cancelled Region\"")
        dataLoader.replaceMappedResponses { staging in
            self.stubRegions(dataLoader: staging)
            self.stubAgenciesWithCoverage(dataLoader: staging, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            Fixtures.stubAllAgencyAlerts(dataLoader: staging)
            staging.mock(data: Data(staleJSON.utf8)) { request in
                request.url?.path.contains("/weather.json") ?? false
            }
        }
        dataLoader.setGatingEnabled(true)

        let cancelledTask = Task { await viewModel.loadWeather() }
        await dataLoader.gate.waitUntilEntered()

        cancelledTask.cancel()
        dataLoader.gate.release()
        await cancelledTask.value

        #expect(viewModel.weatherDisplay?.header.regionName == "Puget Sound")
    }

}

private nonisolated final class WeatherRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if released { return true }
                releaseWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if entered { return true }
                enteredWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func release() {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }
    }
}

private nonisolated final class WeatherGatedMockDataLoader: MockDataLoader, @unchecked Sendable {
    let gate = WeatherRequestGate()
    private let lock = NSLock()
    private let gatedPathSubstring: String
    private var gatingEnabled: Bool

    init(testName: String, gating pathSubstring: String, gateInitially: Bool) {
        self.gatedPathSubstring = pathSubstring
        self.gatingEnabled = gateInitially
        super.init(testName: testName)
    }

    func setGatingEnabled(_ enabled: Bool) {
        lock.withLock { gatingEnabled = enabled }
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let result = try await super.data(for: request)
        let shouldGate = lock.withLock { gatingEnabled }
        if shouldGate, request.url?.path.contains(gatedPathSubstring) == true {
            await gate.enterAndWait()
        }
        return result
    }
}
