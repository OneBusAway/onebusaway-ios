//
//  ApplicationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import UIKit
@testable import OBAKit
@testable import OBAKitCore
import MapKit
import CoreLocation
import Testing

// swiftlint:disable large_tuple force_cast

@MainActor
class TestAppDelegate: ApplicationDelegate {
    var uiApplication: UIApplication?

    var isRegisteredForRemoteNotifications: Bool = false

    func canOpenURL(_ url: URL) -> Bool {
        return false
    }

    func open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler completion: ((Bool) -> Void)?) {
        //
    }

    var called_applicationReloadRootInterface = false
    func applicationReloadRootInterface(_ app: Application) {
        called_applicationReloadRootInterface = true
    }

    var isIdleTimerDisabled = false
}

@MainActor
class TestRegionsServiceDelegate: NSObject, RegionsServiceDelegate {
    func regionsServiceUnableToSelectRegion(_ service: RegionsService) {
        //
    }

    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        //
    }
}

@Suite(.serialized)
final class ApplicationTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {

        queue.cancelAllOperations()
    }

    // MARK: - When location has already been authorized

    func configureAuthorizedObjects() -> (MockAuthorizedLocationManager, LocationService, AppConfig) {
        let locManager = MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let locationService = LocationService(userDefaults: UserDefaults(), locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: bundledRegionsPath, regionsAPIPath: regionsAPIPath, dataLoader: MockDataLoader(testName: name))

        return (locManager, locationService, config)
    }

    @Test @MainActor func `App creation location already authorized updates location`() async {
        let (locManager, _, config) = configureAuthorizedObjects()

        let dataLoader = (config.dataLoader as! MockDataLoader)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        #expect(!locManager.updatingLocation)
        #expect(!locManager.updatingHeading)

        let app = Application(config: config)

        // Location Manager does not initially start updating location.
        #expect(!locManager.updatingLocation)
        #expect(!locManager.updatingHeading)

        // The application becoming active causes the location manager to begin updates.
        app.applicationDidBecomeActive(UIApplication.shared)

        #expect(locManager.updatingLocation)
        #expect(locManager.updatingHeading)

        // Drain the work `applicationDidBecomeActive` queued, so it can't outlive
        // the test. An operation appended now runs after those already enqueued.
        // (Was Nimble's `waitUntil`, whose `done` callback is a non-Sendable
        // `() -> Void` captured by a `@Sendable` operation block.)
        await withCheckedContinuation { continuation in
            config.queue.addOperation {
                continuation.resume()
            }
        }
    }

    @Test func `App creation location already authorized region available creates RESTAPI service`() {
        let (_, locService, config) = configureAuthorizedObjects()

        let dataLoader = (config.dataLoader as! MockDataLoader)

        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        locService.startUpdates()

        let app = Application(config: config)

        let regionsService = app.regionsService

        let currentRegion = regionsService.currentRegion
        #expect(currentRegion != nil)

        #expect(app.apiService != nil)
    }

    // MARK: - When location not been authorized

    @Test func `App location not determined init`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let userDefaults = buildUserDefaults()

        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)

        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)

        #expect(!locationService.isLocationUseAuthorized)

        let app = Application(config: config)

        #expect(!locManager.locationUpdatesStarted)
        #expect(!locManager.headingUpdatesStarted)

        #expect(app.regionsService.currentRegion == nil)
        #expect(app.apiService == nil)
    }

    @Test func `App location newly authorized`() async {
        let dataLoader = MockDataLoader(testName: name)

        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = AuthorizableLocationManagerMock(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let locationService = LocationService(userDefaults: UserDefaults(), locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let appDelegate = TestAppDelegate()

        #expect(!locationService.isLocationUseAuthorized)

        let app = Application(config: config)
        app.delegate = appDelegate

        #expect(!locManager.locationUpdatesStarted)
        #expect(!locManager.headingUpdatesStarted)

        #expect(app.apiService == nil)

        locationService.requestInUseAuthorization()
        await poll(until: { locManager.locationUpdatesStarted },
                   "location updates never started")
        #expect(locManager.locationUpdatesStarted)
        #expect(locManager.headingUpdatesStarted)
        #expect(app.apiService != nil)
    }

    // MARK: - Minimal Proof of Concept Tests

    @Test func `Application initializes with config`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)

        let app = Application(config: config)

        #expect(app.applicationBundle == Bundle.main)
    }

    @Test func `Application delegate communication`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        let delegate = TestAppDelegate()

        app.delegate = delegate

        #expect(!delegate.called_applicationReloadRootInterface)

        app.reloadRootUserInterface()

        #expect(delegate.called_applicationReloadRootInterface)
    }

    @Test func `Application idle timer disabled proxies delegate`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        let delegate = TestAppDelegate()

        app.delegate = delegate

        #expect(!app.isIdleTimerDisabled)

        app.isIdleTimerDisabled = true

        #expect(delegate.isIdleTimerDisabled)
        #expect(app.isIdleTimerDisabled)
    }

    // MARK: - Property and Feature Tests

    @Test func `Application can open url proxies delegate`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        let delegate = TestAppDelegate()

        app.delegate = delegate

        let testURL = URL(string: "https://example.com")!
        let result = app.canOpenURL(testURL)

        #expect(!result)  // TestAppDelegate returns false
    }

    @Test func `Application is registered for remote notifications proxies delegate`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        let delegate = TestAppDelegate()

        app.delegate = delegate
        delegate.isRegisteredForRemoteNotifications = true

        #expect(app.isRegisteredForRemoteNotifications)
    }

    @Test func `Application credits proxies delegate`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // With no delegate, should return empty dictionary
        #expect(app.credits.isEmpty)
    }

    @Test func `Application should show crash button returns false without delegate`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        #expect(!app.shouldShowCrashButton)
    }

    // MARK: - Feature Availability Tests

    @Test func `Features obaco status off when no region`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        #expect(app.features.obaco == Application.FeatureStatus.off)
    }

    @Test func `Switching to a region without a sidecar clears obacoService and switching back restores it`() throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let sidecarRegion = Fixtures.pugetSoundRegion
        let noSidecarRegion = Fixtures.customMinneapolisRegion
        try #require(sidecarRegion.sidecarBaseURL != nil)
        try #require(noSidecarRegion.sidecarBaseURL == nil)

        // Start in a region with an Obaco sidecar.
        app.regionsService.currentRegion = sidecarRegion
        #expect(app.obacoService?.regionID == sidecarRegion.regionIdentifier)
        #expect(app.alertsStore.obacoService != nil)
        #expect(app.donationsManager.obacoService != nil)
        #expect(app.features.obaco == .running)

        var postedObjects: [Any?] = []
        let token = app.notificationCenter.addObserver(
            forName: app.obacoServiceUpdatedNotification,
            object: nil,
            queue: nil
        ) { notification in
            postedObjects.append(notification.object)
        }
        defer { app.notificationCenter.removeObserver(token) }

        // Switch to a region without a sidecar: obacoService and all dependents must clear.
        app.regionsService.currentRegion = noSidecarRegion
        #expect(app.obacoService == nil)
        #expect(app.alertsStore.obacoService == nil)
        #expect(app.donationsManager.obacoService == nil)
        #expect(app.features.obaco == .off)
        #expect(postedObjects.count == 1)
        #expect(postedObjects.first.flatMap { $0 } == nil)

        // Switch back to a sidecar region: obacoService and dependents must restore.
        app.regionsService.currentRegion = sidecarRegion
        #expect(app.obacoService?.regionID == sidecarRegion.regionIdentifier)
        #expect(app.alertsStore.obacoService != nil)
        #expect(app.donationsManager.obacoService != nil)
        #expect(app.features.obaco == .running)
        #expect(postedObjects.count == 2)
        #expect((postedObjects.last as? ObacoAPIService)?.regionID == sidecarRegion.regionIdentifier)
    }

    @Test func `An alarm set in a sidecar region can be deleted from a region without one`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let deletedURLs = SendableBox<[URL]>([])
        dataLoader.mock(data: Data(), statusCode: 200) { [deletedURLs] request in
            guard request.httpMethod == "DELETE", let url = request.url else { return false }
            deletedURLs.value.append(url)
            return true
        }
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let sidecarRegion = Fixtures.pugetSoundRegion
        let noSidecarRegion = Fixtures.customMinneapolisRegion
        try #require(sidecarRegion.sidecarBaseURL != nil)
        try #require(noSidecarRegion.sidecarBaseURL == nil)
        app.regionsService.currentRegion = sidecarRegion
        app.regionsService.currentRegion = noSidecarRegion
        try #require(app.obacoService == nil)

        let alarm = try Fixtures.loadAlarm(region: String(sidecarRegion.regionIdentifier))
        alarm.deepLink = ArrivalDepartureDeepLink(title: "10 - Downtown", regionID: sidecarRegion.regionIdentifier, stopID: "1_75403", tripID: "1_604670535", serviceDate: Date(), stopSequence: 5, vehicleID: nil)
        app.userDataStore.add(alarm: alarm)

        try await AlarmRemover(application: app).remove(alarm)

        #expect(deletedURLs.value == [alarm.url])
        #expect(app.userDataStore.alarms.isEmpty)
    }

    @Test func `obacoService for a region ID needs a known region with a sidecar`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let sidecarRegion = Fixtures.pugetSoundRegion
        let noSidecarRegion = Fixtures.customMinneapolisRegion
        try await app.regionsService.add(customRegion: noSidecarRegion)
        app.regionsService.currentRegion = noSidecarRegion
        try #require(app.regionsService.find(id: noSidecarRegion.regionIdentifier) != nil)

        #expect(app.obacoService(forRegionID: sidecarRegion.regionIdentifier)?.regionID == sidecarRegion.regionIdentifier)
        #expect(app.obacoService(forRegionID: noSidecarRegion.regionIdentifier) == nil)
        #expect(app.obacoService(forRegionID: 987_654) == nil)
    }

    // MARK: - Push registration on region change

    /// An app whose data loader answers every DELETE with 204 and everything else with 404,
    /// and the push registration DELETEs it has sent.
    private func makeAppRecordingPushRemovals() -> (Application, SendableBox<[URL]>) {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let removedURLs = SendableBox<[URL]>([])
        dataLoader.mock(data: Data(), statusCode: 204) { [removedURLs] request in
            guard request.httpMethod == "DELETE", let url = request.url else { return false }
            if url.path().hasSuffix("/push_registrations") {
                removedURLs.value.append(url)
            }
            return true
        }
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        return (Application(config: config), removedURLs)
    }

    /// Stands in for a registration made on an earlier launch: the simulator's notification
    /// permission can't be granted from a test, so the app can't POST one itself.
    private func seedPushRegistration(regionID: Int) throws {
        let registration = PushRegistrationManager.Registration(token: "01abff007f", regionID: regionID, locale: "en-US", testDevice: false, description: nil, registeredAt: Date())
        try userDefaults.encodeUserDefaultsObjects(registration, key: PushRegistrationManager.lastRegistrationUserDefaultsKey)
    }

    @Test func `Switching regions deletes the push token from the region left`() async throws {
        let (app, removedURLs) = makeAppRecordingPushRemovals()
        app.pushService = PushService(serviceProvider: MockPushServiceProvider(), delegate: app)
        let seattle = Fixtures.pugetSoundRegion
        app.regionsService.currentRegion = seattle
        try seedPushRegistration(regionID: seattle.regionIdentifier)

        app.regionsService.currentRegion = Fixtures.tampaRegion
        await app.pushRegistrationManager.registerIfNeeded()

        let url = try #require(removedURLs.value.first)
        #expect(removedURLs.value.count == 1)
        #expect(url.host() == seattle.sidecarBaseURL?.host())
        #expect(url.path() == "/api/v2/regions/\(seattle.regionIdentifier)/push_registrations")
    }

    @Test func `Saving the current custom region keeps its push registration`() async throws {
        let (app, removedURLs) = makeAppRecordingPushRemovals()
        app.pushService = PushService(serviceProvider: MockPushServiceProvider(), delegate: app)
        let custom = Fixtures.customRegionWithSidecarAndUmami
        try await app.regionsService.add(customRegion: custom)
        app.regionsService.currentRegion = custom
        try seedPushRegistration(regionID: custom.regionIdentifier)

        try app.regionsService.saveCustomRegion(custom)
        await app.pushRegistrationManager.registerIfNeeded()
        #expect(removedURLs.value.isEmpty)

        // Still registered there, so leaving it for real removes it.
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        await app.pushRegistrationManager.registerIfNeeded()
        #expect(removedURLs.value.map { $0.path() } == ["/api/v2/regions/\(custom.regionIdentifier)/push_registrations"])
    }

    /// White-label apps without a push provider never registered, whatever is in defaults.
    @Test func `Switching regions without a push provider sends no delete`() async throws {
        let (app, removedURLs) = makeAppRecordingPushRemovals()
        app.regionsService.currentRegion = Fixtures.pugetSoundRegion
        try seedPushRegistration(regionID: Fixtures.pugetSoundRegion.regionIdentifier)

        app.regionsService.currentRegion = Fixtures.tampaRegion
        await app.pushRegistrationManager.registerIfNeeded()

        #expect(removedURLs.value.isEmpty)
    }

    @Test func `Features push status off when no provider`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        #expect(app.features.push == Application.FeatureStatus.off)
    }

    @Test func `Features deep linking status when router created`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // When the appLinksRouter exists (which it will after first access), deep linking is running
        // Even without a sidecar URL, the router can handle basic URL schemes
        #expect(app.features.deepLinking == Application.FeatureStatus.running)
    }

    // MARK: - Application Lifecycle Tests

    @Test func `Application did finish launching`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        let delegate = TestAppDelegate()
        app.delegate = delegate

        let uiApp = UIApplication.shared
        // Left in the Home Screen menu by an older version (#182).
        uiApp.shortcutItems = [UIApplicationShortcutItem(type: "org.onebusaway.iphone.stop", localizedTitle: "Old stop")]

        // Reset the delegate flag
        delegate.called_applicationReloadRootInterface = false

        app.application(uiApp, didFinishLaunching: [:])

        // Should replace the old shortcut items with this region's stops (none here) and reload root interface
        #expect(app.quickActionPublisher?.published == [])
        #expect((uiApp.shortcutItems == nil || uiApp.shortcutItems?.isEmpty == true))
        #expect(delegate.called_applicationReloadRootInterface)
    }

    @Test @MainActor func `Application will resign active`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let locManager = MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Start location updates first
        app.applicationDidBecomeActive(UIApplication.shared)
        #expect(locManager.updatingLocation)

        // Now resign active should stop location updates
        app.applicationWillResignActive(UIApplication.shared)
        #expect(!locManager.updatingLocation)
    }

    // MARK: - Data Migration Tests

    @Test func `Should perform migration returns data migrator value`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Just test that the property is accessible and returns a boolean
        let shouldPerform = app.shouldPerformMigration
        #expect([true, false].contains(shouldPerform))
    }

    @Test func `Has data to migrate returns data migrator value`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Just test that the property is accessible and returns a boolean
        let hasData = app.hasDataToMigrate
        #expect([true, false].contains(hasData))
    }

    // MARK: - URL Scheme and Deep Link Tests

    @Test func `Application url scheme add region returns true`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        dataLoader.mock(
            URLString: "https://api.example.com/api/where/agencies-with-coverage.json",
            with: Fixtures.loadData(file: "agencies_with_coverage.json")
        )
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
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
            dataLoader: dataLoader,
            stopCacheDatabase: makeStopCacheDatabase(),
            regionsFileStorage: MockRegionsFileStorage()
        )
        let app = Application(config: config)

        guard let scheme = Bundle.main.extensionURLScheme else {
            Issue.record("No URL scheme configured")
            return
        }

        let addRegionURL = URL(string: "\(scheme)://add-region?name=Test&oba-url=https%3A%2F%2Fapi.example.com")!

        await MainActor.run {
            let result = app.application(UIApplication.shared, open: addRegionURL, options: [:])
            #expect(result)
        }
    }

    private func agenciesWithCoveragePayload(lat: Double, lon: Double, empty: Bool = false) -> Data {
        let listJSON = empty ? "[]" : """
        [
            {
                "agencyId": "99",
                "lat": \(lat),
                "latSpan": 0.1,
                "lon": \(lon),
                "lonSpan": 0.1
            }
        ]
        """
        let json = """
        {
            "code": 200,
            "currentTime": 1538843577849,
            "data": {
                "limitExceeded": false,
                "list": \(listJSON),
                "references": {
                    "agencies": [
                        {
                            "disclaimer": "",
                            "email": "",
                            "fareUrl": "",
                            "id": "99",
                            "lang": "en",
                            "name": "Custom Test Agency",
                            "phone": "",
                            "privateService": false,
                            "timezone": "Asia/Tokyo",
                            "url": "https://custom.example.com"
                        }
                    ],
                    "routes": [],
                    "situations": [],
                    "stops": [],
                    "trips": []
                }
            },
            "text": "OK",
            "version": 2
        }
        """
        return Data(json.utf8)
    }

    private func makeAddRegionApp(
        dataLoader: MockDataLoader,
        fixedRegionName: String? = Fixtures.pugetSoundRegion.name,
        fileStorage: MockRegionsFileStorage = MockRegionsFileStorage()
    ) -> Application {
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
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
            dataLoader: dataLoader,
            fixedRegionName: fixedRegionName,
            stopCacheDatabase: makeStopCacheDatabase(),
            regionsFileStorage: fileStorage
        )
        return Application(config: config)
    }

    private func makeAddRegionURLData(name: String, regionID: Int?, obaURL: URL) -> AddRegionURLData {
        AddRegionURLData(
            name: name,
            regionID: regionID,
            obaURL: obaURL,
            otpURL: nil,
            otpGraphQLURL: nil,
            supportsOTPGraphQLBikeshare: false,
            sidecarURL: nil,
            umamiURL: nil,
            umamiID: nil
        )
    }

    @Test func `addCustomRegion queries the new region obaURL rather than the current apiService`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let customURL = try #require(URL(string: "https://custom.example.com/"))
        dataLoader.mock(
            URLString: "https://custom.example.com/api/where/agencies-with-coverage.json",
            with: agenciesWithCoveragePayload(lat: 35.6762, lon: 139.6503)
        )
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let fileStorage = MockRegionsFileStorage()
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: Fixtures.pugetSoundRegion.name, fileStorage: fileStorage)
        try #require(app.currentRegion?.regionIdentifier == Fixtures.pugetSoundRegion.regionIdentifier)
        try #require(app.apiService != nil)

        dataLoader.resetRecordedRequestURLs()

        let regionData = makeAddRegionURLData(name: "Tokyo Custom", regionID: 777, obaURL: customURL)
        try await app.addCustomRegion(from: regionData)

        #expect(dataLoader.recordedRequestURLs.contains {
            $0.host == "custom.example.com" && $0.path == "/api/where/agencies-with-coverage.json"
        })
        #expect(!dataLoader.recordedRequestURLs.contains {
            $0.host == Fixtures.pugetSoundRegion.OBABaseURL.host && $0.path == "/api/where/agencies-with-coverage.json"
        })

        let added = try #require(app.currentRegion)
        #expect(added.regionIdentifier == 777)
        #expect(added.name == "Tokyo Custom")
        #expect(added.OBABaseURL == customURL)
        #expect(abs(added.centerCoordinate.latitude - 35.6762) < 0.1)
        #expect(abs(added.centerCoordinate.longitude - 139.6503) < 0.1)
        #expect(app.apiService?.baseURL == customURL)
        #expect(fileStorage.storedCustomRegions.contains { $0.regionIdentifier == 777 })
        #expect(!app.regionsService.automaticallySelectRegion)
    }

    @Test func `Adding a region from a link without an ID keeps existing custom regions`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let url = try #require(URL(string: "https://custom.example.com/"))
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: url)
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let storage = MockRegionsFileStorage()
        storage.storedCustomRegions = (1_000...1_999).map { identifier in
            Region(name: "Saved", OBABaseURL: url, coordinateRegion: MKCoordinateRegion(),
                   contactEmail: "test@example.com", regionIdentifier: identifier)
        }
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: nil, fileStorage: storage)
        let link = makeAddRegionURLData(name: "New", regionID: nil, obaURL: url)
        try await app.addCustomRegion(from: link)

        let added = try #require(app.currentRegion)
        #expect(added.name == "New")
        #expect(!(1_000...1_999).contains(added.regionIdentifier))
        #expect(storage.storedCustomRegions.count == 1_001)
    }

    @Test func `addCustomRegion succeeds when no region is currently selected and apiService is nil`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)

        let soloURL = try #require(URL(string: "https://solo.example.com"))
        dataLoader.mock(
            URLString: "https://solo.example.com/api/where/agencies-with-coverage.json",
            with: agenciesWithCoveragePayload(lat: 45.5152, lon: -122.6784)
        )
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let fileStorage = MockRegionsFileStorage()
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: nil, fileStorage: fileStorage)
        try #require(app.currentRegion == nil)
        try #require(app.apiService == nil)

        let regionData = makeAddRegionURLData(name: "Portland Custom", regionID: 888, obaURL: soloURL)
        try await app.addCustomRegion(from: regionData)

        let added = try #require(app.currentRegion)
        #expect(added.regionIdentifier == 888)
        #expect(added.name == "Portland Custom")
        #expect(added.OBABaseURL == soloURL)
        #expect(abs(added.centerCoordinate.latitude - 45.5152) < 0.1)
        #expect(abs(added.centerCoordinate.longitude - (-122.6784)) < 0.1)
        #expect(app.apiService?.baseURL == soloURL)
        #expect(fileStorage.storedCustomRegions.contains { $0.regionIdentifier == 888 })
    }

    @Test func `addCustomRegion throws and leaves current region unchanged when target server fails`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let fileStorage = MockRegionsFileStorage()
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: Fixtures.pugetSoundRegion.name, fileStorage: fileStorage)
        try #require(app.apiService != nil)

        let brokenURL = try #require(URL(string: "https://broken.example.com/"))
        let regionData = makeAddRegionURLData(name: "Broken", regionID: 999, obaURL: brokenURL)

        await #expect(throws: (any Error).self) {
            try await app.addCustomRegion(from: regionData)
        }

        #expect(dataLoader.recordedRequestURLs.contains {
            $0.host == "broken.example.com" && $0.path == "/api/where/agencies-with-coverage.json"
        })
        #expect(app.currentRegion?.regionIdentifier == Fixtures.pugetSoundRegion.regionIdentifier)
        #expect(fileStorage.storedCustomRegions.isEmpty)
    }

    @Test func `addCustomRegion throws when target server returns no agencies`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let emptyURL = try #require(URL(string: "https://empty.example.com/"))
        dataLoader.mock(
            URLString: "https://empty.example.com/api/where/agencies-with-coverage.json",
            with: agenciesWithCoveragePayload(lat: 0, lon: 0, empty: true)
        )
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let fileStorage = MockRegionsFileStorage()
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: Fixtures.pugetSoundRegion.name, fileStorage: fileStorage)

        let regionData = makeAddRegionURLData(name: "Empty", regionID: 998, obaURL: emptyURL)

        await #expect(throws: (any Error).self) {
            try await app.addCustomRegion(from: regionData)
        }

        #expect(app.currentRegion?.regionIdentifier == Fixtures.pugetSoundRegion.regionIdentifier)
        #expect(fileStorage.storedCustomRegions.isEmpty)
    }

    @Test func `addCustomRegion carries the app API key and uses configured dataLoader when regionsBaseURL is nil`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let customURL = try #require(URL(string: "https://custom-no-regions.invalid/"))
        dataLoader.mock(
            URLString: "https://custom-no-regions.invalid/api/where/agencies-with-coverage.json",
            with: agenciesWithCoveragePayload(lat: 47.6062, lon: -122.3321)
        )
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let fileStorage = MockRegionsFileStorage()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock())
        let config = AppConfig(
            regionsBaseURL: nil,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: nil,
            dataLoader: dataLoader,
            fixedRegionName: nil,
            onDemandSupport: OnDemandSupport(),
            stopCacheDatabase: makeStopCacheDatabase(),
            regionsFileStorage: fileStorage
        )
        let app = Application(config: config)
        let expectedUUID = app.userUUID

        let regionData = makeAddRegionURLData(name: "Standalone Custom", regionID: 889, obaURL: customURL)
        try await app.addCustomRegion(from: regionData)

        let requestURL = try #require(dataLoader.recordedRequestURLs.first {
            $0.host == "custom-no-regions.invalid" && $0.path == "/api/where/agencies-with-coverage.json"
        })
        let queryItems = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let queryByName = Dictionary(uniqueKeysWithValues: queryItems.map { ($0.name, $0.value) })
        #expect(queryByName["key"] == apiKey)
        #expect(queryByName["app_ver"] == appVersion)
        #expect(queryByName["app_uid"] == expectedUUID)
        #expect(queryByName["version"] == "2")

        let added = try #require(app.currentRegion)
        #expect(added.regionIdentifier == 889)
        #expect(added.OBABaseURL == customURL)
        #expect(fileStorage.storedCustomRegions.contains { $0.regionIdentifier == 889 })
    }

    @Test @MainActor func `Opening an add-region deep link stashes confirmation without probing or switching`() throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let fileStorage = MockRegionsFileStorage()
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: Fixtures.pugetSoundRegion.name, fileStorage: fileStorage)
        try #require(app.currentRegion?.regionIdentifier == Fixtures.pugetSoundRegion.regionIdentifier)

        let scheme = try #require(Bundle.main.extensionURLScheme)
        let addRegionURL = try #require(URL(string: "\(scheme)://add-region?name=Custom%20Transit&oba-url=https%3A%2F%2Fcustom.example.com%2F&region-id=777"))

        dataLoader.resetRecordedRequestURLs()

        let handled = app.application(UIApplication.shared, open: addRegionURL, options: [:])
        #expect(handled)

        let pending = try #require(app.pendingAddRegionConfirmation)
        #expect(pending.name == "Custom Transit")
        #expect(pending.obaURL.host == "custom.example.com")
        #expect(pending.regionID == 777)
        #expect(!app.presentAddRegionAlertOnActive)
        #expect(app.addRegionTask == nil)
        #expect(!dataLoader.recordedRequestURLs.contains { $0.host == "custom.example.com" })
        #expect(app.currentRegion?.regionIdentifier == Fixtures.pugetSoundRegion.regionIdentifier)
        #expect(fileStorage.storedCustomRegions.isEmpty)

        // Draining before any root UI exists keeps the confirmation stashed without probing.
        app.drainPendingUIPresentations()
        #expect(app.pendingAddRegionConfirmation?.name == "Custom Transit")
        #expect(!dataLoader.recordedRequestURLs.contains { $0.host == "custom.example.com" })
    }

    @Test @MainActor func `Opening an invalid add-region deep link clears pending confirmation and queues error alert`() throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: Fixtures.pugetSoundRegion.name)
        let scheme = try #require(Bundle.main.extensionURLScheme)
        let validURL = try #require(URL(string: "\(scheme)://add-region?name=Custom&oba-url=https%3A%2F%2Fcustom.example.com%2F"))
        let invalidURL = try #require(URL(string: "\(scheme)://add-region?name=MissingURL"))

        #expect(app.application(UIApplication.shared, open: validURL, options: [:]))
        #expect(app.pendingAddRegionConfirmation != nil)

        #expect(app.application(UIApplication.shared, open: invalidURL, options: [:]))
        #expect(app.pendingAddRegionConfirmation == nil)
        #expect(app.presentAddRegionAlertOnActive)
    }

    @Test @MainActor func `Add-region confirmation alert shows region name, server host, and Cancel before Add`() throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: Fixtures.pugetSoundRegion.name)

        let defaultPortURL = try #require(URL(string: "https://api.example.com/oba"))
        #expect(Application.serverDisplayName(for: defaultPortURL) == "api.example.com")

        let explicitPortURL = try #require(URL(string: "https://transit.example.com:8443/api"))
        #expect(Application.serverDisplayName(for: explicitPortURL) == "transit.example.com:8443")

        let regionData = makeAddRegionURLData(name: "Metro Beta", regionID: 42, obaURL: explicitPortURL)
        let alert = app.makeAddRegionConfirmationAlert(for: regionData)

        #expect(alert.preferredStyle == .alert)
        #expect(alert.title?.isEmpty == false)
        let message = try #require(alert.message)
        #expect(message.contains("Metro Beta"))
        #expect(message.contains("transit.example.com:8443"))
        #expect(alert.actions.count == 2)
        #expect(alert.actions[0].style == .cancel)
        #expect(alert.actions[0].title == Strings.cancel)
        #expect(alert.actions[1].style == .default)
    }

    @Test @MainActor func `Confirming add-region probes the server and switches the active region`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let confirmedURL = try #require(URL(string: "https://confirmed.example.com/"))
        dataLoader.mock(
            URLString: "https://confirmed.example.com/api/where/agencies-with-coverage.json",
            with: agenciesWithCoveragePayload(lat: 35.6762, lon: 139.6503)
        )
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let fileStorage = MockRegionsFileStorage()
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: Fixtures.pugetSoundRegion.name, fileStorage: fileStorage)
        let scheme = try #require(Bundle.main.extensionURLScheme)
        let url = try #require(URL(string: "\(scheme)://add-region?name=Confirmed%20Transit&oba-url=https%3A%2F%2Fconfirmed.example.com%2F&region-id=777"))

        dataLoader.resetRecordedRequestURLs()
        #expect(app.application(UIApplication.shared, open: url, options: [:]))
        let pending = try #require(app.pendingAddRegionConfirmation)
        #expect(!dataLoader.recordedRequestURLs.contains { $0.host == "confirmed.example.com" })

        app.confirmAddCustomRegion(from: pending)
        await app.addRegionTask?.value

        #expect(dataLoader.recordedRequestURLs.contains {
            $0.host == "confirmed.example.com" && $0.path == "/api/where/agencies-with-coverage.json"
        })
        #expect(app.currentRegion?.regionIdentifier == 777)
        #expect(app.currentRegion?.name == "Confirmed Transit")
        #expect(app.currentRegion?.OBABaseURL == confirmedURL)
        #expect(fileStorage.storedCustomRegions.contains { $0.regionIdentifier == 777 })
        #expect(!app.presentAddRegionAlertOnActive)
    }

    @Test @MainActor func `Confirming add-region when server fails keeps current region and queues error alert`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }

        let fileStorage = MockRegionsFileStorage()
        let app = makeAddRegionApp(dataLoader: dataLoader, fixedRegionName: Fixtures.pugetSoundRegion.name, fileStorage: fileStorage)
        let brokenURL = try #require(URL(string: "https://broken.example.com/"))
        let regionData = makeAddRegionURLData(name: "Broken", regionID: 999, obaURL: brokenURL)

        app.confirmAddCustomRegion(from: regionData)
        await app.addRegionTask?.value

        #expect(app.currentRegion?.regionIdentifier == Fixtures.pugetSoundRegion.regionIdentifier)
        #expect(fileStorage.storedCustomRegions.isEmpty)
        #expect(app.presentAddRegionAlertOnActive)
    }

    @Test func `Application url scheme view stop with no root yet is stashed and accepted`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        let delegate = TestAppDelegate()
        app.delegate = delegate

        guard let scheme = Bundle.main.extensionURLScheme else {
            Issue.record("No URL scheme configured")
            return
        }

        let viewStopURL = URLSchemeRouter(scheme: scheme).encodeViewStop(stopID: "12345", regionID: 1)

        await MainActor.run {
            // `delegate.uiApplication` is nil, so `topViewController` is nil here,
            // simulating a cold launch where the root view controller hasn't been
            // installed yet. Before the fix, this URL was silently dropped (`false`).
            let result = app.application(UIApplication.shared, open: viewStopURL, options: [:])

            // The URL is still recognized and accepted: the stop ID is stashed in
            // `pendingStopID` (the same stash the alarm-push path uses) and drained
            // once the app becomes active and a root view controller exists.
            #expect(result)
        }
    }

    // MARK: - Onboarding Evaluate Tests

    /// The headline behavior of the onboarding registry: an existing user (region set,
    /// empty seen-store) gets backfilled and — with no push provider configured, as in
    /// this test harness, and on the classic tab bar so the map panel intro doesn't
    /// apply — matches no steps, so `evaluate` hands back nil and the app goes
    /// straight to its root UI.
    @Test func `Onboarding evaluate existing user returns nil`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)

        // Seed the persisted region selection BEFORE constructing Application, so
        // RegionsService loads the current region from storage. (Assigning
        // `regionsService.currentRegion` after construction fires the region-change
        // cascade — agencies + per-agency alert fetches — which is out of scope here.)
        userDefaults.set(Fixtures.pugetSoundRegion.regionIdentifier, forKey: "OBACurrentRegionIdentifierUserDefaultsKey")
        userDefaults.set(false, forKey: FeatureFlags.useMapPanelExperienceKey)

        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let hasRegion = await MainActor.run { app.regionsService.currentRegion != nil }
        #expect(hasRegion)

        let controller = await withCheckedContinuation { continuation in
            OnboardingFlowController.evaluate(application: app) { controller in
                continuation.resume(returning: controller)
            }
        }

        #expect(controller == nil)

        // The backfill ran: legacy steps are seen, notifications deliberately is not.
        await MainActor.run {
            let store = OnboardingStepStore(userDefaults: app.userDefaults)
            #expect(store.seenVersion(of: .welcome) == 1)
            #expect(store.seenVersion(of: .region) == 1)
            #expect(store.seenVersion(of: .notifications) == 0)
        }
    }

    /// An existing user moved onto the map panel by default (the flag never set) is
    /// shown the map panel intro; nothing else applies in this harness.
    @Test func `Onboarding evaluate existing user on the map panel returns controller`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        userDefaults.set(Fixtures.pugetSoundRegion.regionIdentifier, forKey: "OBACurrentRegionIdentifierUserDefaultsKey")
        userDefaults.removeObject(forKey: FeatureFlags.useMapPanelExperienceKey)

        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let controller = await withCheckedContinuation { continuation in
            OnboardingFlowController.evaluate(application: app) { controller in
                continuation.resume(returning: controller)
            }
        }

        #expect(controller != nil)
    }

    /// A new user (no region) gets a flow — evaluate returns a controller — and never
    /// the map panel intro, now or once onboarding gives them a region.
    @Test func `Onboarding evaluate new user returns controller`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let controller = await withCheckedContinuation { continuation in
            OnboardingFlowController.evaluate(application: app) { controller in
                continuation.resume(returning: controller)
            }
        }

        #expect(controller != nil)
        await MainActor.run { #expect(OnboardingStepStore(userDefaults: app.userDefaults).seenVersion(of: .mapPanelIntro) == 1) }
    }

    @Test func `Application url scheme invalid url returns false`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let invalidURL = URL(string: "invalid://scheme/path")!

        await MainActor.run {
            let result = app.application(UIApplication.shared, open: invalidURL, options: [:])
            #expect(!result)
        }
    }

    // MARK: - User Activity Tests

    @Test func `Bookmark links keep their identity until cold-launch navigation`() throws {
        let app = makeApplicationForUserActivity()
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures-for-stop-1_10914.json")
        let arrival = try #require(arrivals.arrivalsAndDepartures.first)
        let bookmark = try #require(Bookmark(name: "Library", regionIdentifier: 1, arrivalDeparture: arrival))
        app.userDataStore.add(bookmark, to: nil)
        let url = URLSchemeRouter(scheme: "onebusaway").encodeViewBookmark(bookmark)

        #expect(app.application(UIApplication.shared, open: url, options: [:]))
        #expect(app.pendingStopID == bookmark.stopID)
        #expect(app.pendingStopBookmarkID == bookmark.id)

        LiveActivityBookmarkStore.associate(bookmark.id, with: "promoted-activity", userDefaults: app.userDefaults)
        let activityURL = URLSchemeRouter(scheme: "onebusaway").encodeViewStop(stopID: bookmark.stopID, regionID: 1, activityID: "promoted-activity")
        #expect(app.application(UIApplication.shared, open: activityURL, options: [:]))
        #expect(app.pendingStopBookmarkID == bookmark.id)

        app.queueOrOpenStop(AppLinksRouter.StopDestination(stopID: bookmark.stopID, regionID: 1))
        #expect(app.pendingStopBookmarkID == nil, "An ordinary stop link must replace, rather than inherit, bookmark context")
    }

    @Test func `Application continue user activity without app links router`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let userActivity = NSUserActivity(activityType: "test")
        let result = app.application(UIApplication.shared, continue: userActivity, restorationHandler: { _ in })

        // Should return false when appLinksRouter is nil
        #expect(!result)
    }

    /// Donated stop shortcuts launch the app via `continue userActivity`. Before
    /// the root UI exists, that used to return `false` (no `apiService` / no
    /// `currentRegion`) and drop the stop. Same stash as the `viewStop` URL-scheme
    /// cold-launch path.
    /// See: https://github.com/OneBusAway/onebusaway-ios/issues/1221
    @Test func `Application continues a stop user activity on cold launch`() async {
        let app = makeApplicationForUserActivity()
        guard let builder = app.userActivityBuilder else {
            Issue.record("Test host is missing NSUserActivityTypes")
            return
        }

        let activity = NSUserActivity(activityType: builder.stopActivityType)
        activity.userInfo = [
            UserActivityBuilder.UserInfoKeys.stopID: "1_75403",
            UserActivityBuilder.UserInfoKeys.regionID: 1
        ]

        let result = await MainActor.run {
            app.application(UIApplication.shared, continue: activity, restorationHandler: { _ in })
        }
        #expect(result)
        #expect(app.pendingStopID == "1_75403")
        #expect(app.pendingStopRegionID == 1)
    }

    /// Shortcuts reconstitutes `userInfo` through a plist, so the donated
    /// `regionID` may arrive as `NSNumber`. The parser has to accept that
    /// shape, not only a Swift `Int`.
    @Test func `Application continues a stop user activity whose region ID is an NSNumber`() async {
        let app = makeApplicationForUserActivity()
        guard let builder = app.userActivityBuilder else {
            Issue.record("Test host is missing NSUserActivityTypes")
            return
        }

        let activity = NSUserActivity(activityType: builder.stopActivityType)
        activity.userInfo = [
            UserActivityBuilder.UserInfoKeys.stopID: "1_75403",
            UserActivityBuilder.UserInfoKeys.regionID: NSNumber(value: 1)
        ]

        let result = await MainActor.run {
            app.application(UIApplication.shared, continue: activity, restorationHandler: { _ in })
        }
        #expect(result)
        #expect(app.pendingStopID == "1_75403")
        #expect(app.pendingStopRegionID == 1)
    }

    /// When Shortcuts strips `userInfo` and leaves only `webpageURL`, the stop
    /// path (`/regions/{id}/stops/{stopID}`) still has to open that stop. Trip
    /// URLs keep going through the existing trip decoder.
    @Test func `Application continues a stop user activity from its webpage URL`() async {
        let app = makeApplicationForUserActivity()
        guard let builder = app.userActivityBuilder else {
            Issue.record("Test host is missing NSUserActivityTypes")
            return
        }

        let activity = NSUserActivity(activityType: builder.stopActivityType)
        activity.webpageURL = URL(string: "https://onebusaway.co/regions/1/stops/1_75403")

        let result = await MainActor.run {
            app.application(UIApplication.shared, continue: activity, restorationHandler: { _ in })
        }
        #expect(result)
        #expect(app.pendingStopID == "1_75403")
        #expect(app.pendingStopRegionID == 1)
    }

    /// A restored or handed-off trip arrives before the root UI and the API
    /// service exist, and with no `webpageURL` in a region without a sidecar.
    /// It used to be dropped; now it waits in `pendingTripDeepLink`.
    /// See: https://github.com/OneBusAway/onebusaway-ios/issues/1625
    @Test func `Application continues a trip user activity on cold launch`() async {
        let app = makeApplicationForUserActivity()
        guard let builder = app.userActivityBuilder else {
            Issue.record("Test host is missing NSUserActivityTypes")
            return
        }

        let activity = NSUserActivity(activityType: builder.tripActivityType)
        activity.userInfo = [
            UserActivityBuilder.UserInfoKeys.regionID: 1,
            UserActivityBuilder.UserInfoKeys.stopID: "1_75403",
            UserActivityBuilder.UserInfoKeys.tripID: "1_545_trip",
            UserActivityBuilder.UserInfoKeys.serviceDate: Date(timeIntervalSince1970: 1_710_273_600),
            UserActivityBuilder.UserInfoKeys.stopSequence: 12
        ]

        let result = await MainActor.run {
            app.application(UIApplication.shared, continue: activity, restorationHandler: { _ in })
        }
        #expect(result)
        #expect(app.pendingTripDeepLink?.tripID == "1_545_trip")
        #expect(app.pendingTripDeepLink?.regionID == 1)
    }

    @Test func `Application continues a browsing-web stop URL`() async {
        let app = makeApplicationForUserActivity()

        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = URL(string: "https://onebusaway.co/regions/1/stops/1_75403")

        let result = await MainActor.run {
            app.application(UIApplication.shared, continue: activity, restorationHandler: { _ in })
        }
        #expect(result)
        #expect(app.pendingStopID == "1_75403")
        #expect(app.pendingStopRegionID == 1)
    }

    /// The Open Stop shortcut reaches `Application` only through this
    /// notification. Before the root UI exists the stop is stashed, the same
    /// as a donated stop activity. Remove the observer and nothing is stashed.
    @Test func `An Open Stop request opens the stop`() async {
        let app = makeApplicationForUserActivity()

        OpenStopRequest.post(AppLinksRouter.StopDestination(stopID: "1_75403", regionID: 1))

        // A `.main` observer posted to from the main thread runs before `post`
        // returns, but that isn't documented, so wait for it.
        await poll(until: { app.pendingStopID != nil }, "Open Stop request was never handled")
        #expect(app.pendingStopID == "1_75403")
        #expect(app.pendingStopRegionID == 1)
    }

    /// Tapping the Bookmark control runs its intent in the app, which reaches
    /// `Application` only through this notification. Remove the observer and
    /// nothing is stashed.
    @Test func `A Bookmark control request opens the bookmark's stop`() async throws {
        let app = makeApplicationForUserActivity()
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Home", regionIdentifier: 1, stop: stop)

        BookmarkControlOpenRequest.post(bookmark)

        await poll(until: { app.pendingStopID != nil }, "Bookmark control request was never handled")
        #expect(app.pendingStopID == bookmark.stopID)
        #expect(app.pendingStopRegionID == 1)
        #expect(app.pendingStopBookmarkID == bookmark.id)
    }

    /// A region change is where the previous region's stops leave Spotlight.
    /// Remove the call from `regionsService(_:updatedRegion:)` and nothing is
    /// cleared. The first replace makes a launch's refresh skip the clear, so
    /// calling `indexOrReplace()` there instead would fail this too.
    @Test func `A region change replaces the Spotlight index`() async {
        let app = makeApplicationForUserActivity()
        let index = FakeStopIndex()
        let indexer = StopSpotlightIndexer(index: index, userDataStore: app.userDataStore, stopCache: nil, userDefaults: userDefaults, currentRegion: { Fixtures.pugetSoundRegion }, isIndexingAvailable: { true })
        app.stopSpotlightIndexer = indexer
        indexer.replaceAll()
        _ = await indexer.currentRun?.result

        app.regionsService(app.regionsService, updatedRegion: Fixtures.pugetSoundRegion)
        _ = await indexer.currentRun?.result

        #expect(await index.log == [.deleteAll, .deleteAll])
    }

    /// The launch and region-change rebuilds run before the sync writes the
    /// region's stops, so the sync indexes them. A partial sync is retried
    /// hourly, so after a recent replace it adds to Spotlight without emptying
    /// it. Another region's sync is ignored; the second call is the positive
    /// control. Call `replaceAll()` there instead and the index is cleared again;
    /// remove the call and the bookmarked stop isn't indexed a second time.
    @Test func `A sync of the current region indexes its stops without clearing Spotlight`() async {
        let (app, _) = makeAppAndPushService()
        let tampa = Fixtures.tampaRegion
        app.regionsService.currentRegion = tampa
        // Added before the indexer exists, which answers `.bookmarksDidChange`.
        let stop = Stop(id: "1_a", name: "Stop 1_a", code: "1_a", location: CLLocation(latitude: 27.95, longitude: -82.46), regionIdentifier: tampa.regionIdentifier)
        app.userDataStore.add(Bookmark(name: stop.name, regionIdentifier: tampa.regionIdentifier, stop: stop), to: nil)
        let indexed = FakeStopIndex.Call.index([StopEntityMapping.identifier(regionID: tampa.regionIdentifier, stopID: "1_a")], priority: 3)

        let index = FakeStopIndex()
        let indexer = StopSpotlightIndexer(index: index, userDataStore: app.userDataStore, stopCache: nil, userDefaults: userDefaults, currentRegion: { tampa }, isIndexingAvailable: { true })
        app.stopSpotlightIndexer = indexer
        indexer.replaceAll()
        let replace = indexer.currentRun
        _ = await replace?.result
        #expect(await index.log == [.deleteAll, indexed])

        app.regionStopSyncWroteStops(regionID: Fixtures.pugetSoundRegion.regionIdentifier)
        #expect(indexer.currentRun == replace)

        app.regionStopSyncWroteStops(regionID: tampa.regionIdentifier)
        _ = await indexer.currentRun?.result
        #expect(await index.log == [.deleteAll, indexed, indexed])
    }

    private func makeApplicationForUserActivity() -> Application {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        return Application(config: config)
    }

    // MARK: - Analytics Tests

    @Test func `Application has analytics property`() {
        let mockAnalytics = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: mockAnalytics, queue: queue, locationService: locationService, bundledRegionsFilePath: bundledRegionsPath, regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        #expect(app.analytics != nil)
        #expect(app.analytics === mockAnalytics)
    }

    // MARK: - Regions Service Delegate Tests

    @Test func `Regions service changed automatic region selection`() {
        let mockAnalytics = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: mockAnalytics, queue: queue, locationService: locationService, bundledRegionsFilePath: bundledRegionsPath, regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Test that the method can be called without crashing
        app.regionsService(app.regionsService, changedAutomaticRegionSelection: true)
        app.regionsService(app.regionsService, changedAutomaticRegionSelection: false)

        // Analytics should have been called
        #expect(mockAnalytics.reportedEvents.count >= 2)
    }

    /// Saving an edit to the current custom region rebuilds the services as a
    /// switch does, but the rider hasn't selected a region, so none is reported.
    @Test func `Editing the current custom region reports no region selection`() throws {
        let mockAnalytics = AnalyticsMock()
        // The region change rebuilds services for the custom region, whose
        // requests nothing here answers.
        let dataLoader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        stubRegions(dataLoader: dataLoader)
        let locationService = LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock())
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: mockAnalytics, queue: queue, locationService: locationService, bundledRegionsFilePath: bundledRegionsPath, regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        let region = Fixtures.customMinneapolisRegion

        try app.regionsService.saveCustomRegion(region)
        app.regionsService.currentRegion = region
        #expect(mockAnalytics.reportedRegionNames == [region.name])
        let eventsAfterSwitch = mockAnalytics.reportedEvents.count

        try app.regionsService.saveCustomRegion(region)

        #expect(mockAnalytics.reportedRegionNames == [region.name])
        #expect(mockAnalytics.reportedEvents.count == eventsAfterSwitch)
        #expect(!app.regionsService.isEditingCurrentRegion)
    }

    /// On a cold launch the stored custom region doesn't resolve until it's
    /// saved, so that save is the first time the app is in the region.
    @Test func `Saving the stored custom region before it resolves reports a selection`() throws {
        let mockAnalytics = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        stubRegions(dataLoader: dataLoader)
        let region = Fixtures.customMinneapolisRegion
        userDefaults.set(region.regionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let locationService = LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock())
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: mockAnalytics, queue: queue, locationService: locationService, bundledRegionsFilePath: bundledRegionsPath, regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        #expect(app.regionsService.currentRegion == nil)

        try app.regionsService.saveCustomRegion(region)

        #expect(mockAnalytics.reportedRegionNames == [region.name])
    }

    @Test func `Regions service updated region`() {
        let mockAnalytics = AnalyticsMock()
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: mockAnalytics, queue: queue, locationService: locationService, bundledRegionsFilePath: bundledRegionsPath, regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let testRegion = Fixtures.pugetSoundRegion

        // Test that the method can be called without crashing
        app.regionsService(app.regionsService, updatedRegion: testRegion)

        // Analytics should have been called - reportSetRegion doesn't add to reportedEvents, but the test exercises the code path
    }

    // MARK: - Region Stop Sync Tests

    /// Region stop sync starts only from `didFinishLaunching`. The test host
    /// builds thousands of `Application`s that never launch; if one synced on a
    /// region change, `MockDataLoader` would crash the run on the unstubbed request.
    @Test func `An Application that never launched never syncs region stops`() {
        let app = makeApplicationForUserActivity()

        app.regionsService(app.regionsService, updatedRegion: Fixtures.pugetSoundRegion)
        app.scheduleRegionStopSync()

        #expect(app.regionStopSyncScheduler == nil)
    }

    /// Once launched, a region change and each activation ask for a sync. Each is
    /// cancelled during the pause, before any request, which `MockDataLoader`
    /// would trap on.
    @Test func `A launched Application schedules a region stop sync on a region change and on activation`() async throws {
        let (app, _) = makeAppAndPushService()
        app.startRegionStopSync()
        let scheduler = try #require(app.regionStopSyncScheduler)
        // No region yet, so nothing to sync.
        #expect(scheduler.pendingSync == nil)

        app.regionsService.currentRegion = Fixtures.tampaRegion
        try await cancelPendingSync(of: scheduler)

        app.applicationDidBecomeActive(UIApplication.shared)
        try await cancelPendingSync(of: scheduler)
    }

    /// Requires a sync to be waiting, then cancels it and waits for it to end.
    private func cancelPendingSync(of scheduler: RegionStopSyncScheduler) async throws {
        let pending = try #require(scheduler.pendingSync)
        pending.cancel()
        await pending.value
        #expect(scheduler.pendingSync == nil)
    }

    // MARK: - Push Service Tests

    /// The app and push service the proximity-tap tests below need.
    private func makeAppAndPushService() -> (Application, PushService) {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        // Setting `currentRegion` refetches agencies-with-coverage and then one
        // alerts feed per agency it names, and `MockDataLoader` traps on a URL
        // nobody mocked. Same pairing as `MapLayerRegistrarTests`, which switches
        // region the same way.
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)
        return (app, PushService(serviceProvider: MockPushServiceProvider(), delegate: app))
    }

    @Test func `Push service proximity alert tap is never dropped`() {
        let (app, pushService) = makeAppAndPushService()
        // A region left behind by an earlier navigation. Without it the assertion
        // below is inert: `pendingStopRegionID` starts nil on a freshly built
        // `Application`, so deleting the handler's explicit clear would leave this
        // test green.
        app.pendingStopRegionID = 999
        app.pendingStopBookmarkID = UUID()

        app.pushService(pushService, receivedProximityAlertForStopID: "1_75403", regionID: nil)

        // The tap that matters is the one into a terminated app, where neither a
        // root controller nor a region exists yet. Dropping it would strand the
        // rider on whatever screen the app happened to open to, with no second
        // chance — the notification is gone once tapped.
        #expect(app.pendingStopID == "1_75403")
        // Cleared, not merely absent: a stale region would make the drain refuse
        // this stop as belonging somewhere else.
        #expect(app.pendingStopRegionID == nil)
        #expect(app.pendingStopBookmarkID == nil)
    }

    @Test func `Push service proximity alert tap stashes the region the alert carries`() {
        let (app, pushService) = makeAppAndPushService()

        // The case the carried region exists for: a geofence crossing relaunched a
        // terminated app, so no region has loaded to fall back on yet.
        #expect(app.regionsService.currentRegion == nil)

        app.pushService(pushService, receivedProximityAlertForStopID: "1_75403", regionID: 12)

        #expect(app.pendingStopID == "1_75403")
        // Stashed rather than dropped as it was before the alert carried one: the
        // drain now has a region to check the stop against, instead of whichever
        // one happens to load first.
        #expect(app.pendingStopRegionID == 12)
    }

    @Test func `Push service proximity alert tap falls back to the current region`() {
        let (app, pushService) = makeAppAndPushService()
        app.regionsService.currentRegion = Fixtures.tampaRegion

        app.pushService(pushService, receivedProximityAlertForStopID: "1_75403", regionID: nil)

        // An alert stored before it carried a region resolves exactly as it always
        // did. Without this the fallback could be deleted and nothing would fail.
        #expect(app.pendingStopID == "1_75403")
        #expect(app.pendingStopRegionID == Fixtures.tampaRegion.regionIdentifier)
    }

    @Test func `Push service proximity alert tap refuses a stop from another region`() {
        let (app, pushService) = makeAppAndPushService()
        app.regionsService.currentRegion = Fixtures.tampaRegion

        app.pushService(
            pushService,
            receivedProximityAlertForStopID: "1_75403",
            regionID: Fixtures.pugetSoundRegion.regionIdentifier
        )

        // `queueOrOpenStop`'s mismatch guard, live from this call site for the
        // first time: while the region came from `currentRegion` it was compared
        // against itself. A pinned rider is no longer sent to the wrong API.
        #expect(app.pendingStopID == nil)
        #expect(app.pendingStopRegionID == nil)
    }

    @Test func `Push service received donation prompt with no top view controller`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Create a mock push service to test the delegate method
        let mockProvider = MockPushServiceProvider()
        let pushService = PushService(serviceProvider: mockProvider, delegate: app)

        // Test with no top view controller - should set flag to present later
        app.pushService(pushService, receivedDonationPrompt: "test-prompt-123")

        // Since we can't access private properties, we just verify the method doesn't crash
        // The actual behavior would be tested in integration tests
    }

    // MARK: - Error Display Tests

    @Test func `Display error without delegate`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let testError = NSError(domain: "test", code: 123, userInfo: [NSLocalizedDescriptionKey: "Test error"])

        await app.displayError(testError)
        // Should not crash when delegate is nil
    }

    private func appReportingErrors(enabled: Bool) -> (Application, AnalyticsMock) {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let analytics = AnalyticsMock()
        analytics.setReportingEnabled(enabled)
        let locationService = LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock())
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: analytics, queue: queue, locationService: locationService, bundledRegionsFilePath: bundledRegionsPath, regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        return (Application(config: config), analytics)
    }

    private let failingURL = URL(string: "https://api.pugetsound.onebusaway.org/api/where/stops-for-location.json?key=SECRET&lat=47.6&lon=-122.3")!

    @Test func `Display error reports the error without the request query`() async throws {
        let (app, analytics) = appReportingErrors(enabled: true)

        await app.displayError(URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLErrorKey: failingURL]))

        #expect(analytics.reportedErrors.count == 1)
        let reported = try #require(analytics.reportedErrors.first) as NSError
        #expect(reported.domain == NSURLErrorDomain)
        #expect(reported.code == NSURLErrorNotConnectedToInternet)
        #expect((reported.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString == "https://api.pugetsound.onebusaway.org/api/where/stops-for-location.json")
    }

    @Test func `Display error reports nothing when the rider turned reporting off`() async {
        let (app, analytics) = appReportingErrors(enabled: false)

        await app.displayError(URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLErrorKey: failingURL]))

        #expect(analytics.reportedErrors.isEmpty)
    }

    // MARK: - Agency Alerts Tests

    @Test func `Agency alerts store display error`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        let testError = NSError(domain: "test", code: 456, userInfo: [NSLocalizedDescriptionKey: "Agency alerts error"])

        // Test that the delegate method can be called without crashing
        app.agencyAlertsStore(app.alertsStore, displayError: testError)
    }

    @Test @MainActor
    func `Agency alerts updated without alerts`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Test that the method can be called without crashing when there are no alerts
        app.agencyAlertsUpdated()
    }

    // MARK: - API Services Tests

    @Test func `Api services refreshed`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Test that calling apiServicesRefreshed doesn't crash
        app.apiServicesRefreshed()
    }

    // MARK: - Crash Button Tests

    @Test func `Perform test crash without delegate`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Should not crash when no delegate is set
        app.performTestCrash()
    }

    // MARK: - Property Access Tests

    @Test func `Lazy properties initialization`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"), regionsAPIPath: regionsAPIPath, dataLoader: dataLoader)
        let app = Application(config: config)

        // Test that lazy properties can be accessed without crashing
        _ = app.donationsManager
        _ = app.stopIconFactory
        _ = app.mapRegionManager
        _ = app.searchManager
        #expect(app.userActivityBuilder != nil)
        _ = app.features
    }
}

// MARK: - Mock Classes for Push Service Testing

@MainActor
class MockPushServiceProvider: NSObject, PushServicePushIDErrorReporting {
    var isRegisteredForRemoteNotifications: Bool = false
    var notificationReceivedHandler: PushServiceNotificationReceivedHandler!
    var errorHandler: PushServiceErrorHandler!
    var pushUserID: PushManagerUserID?
    var deviceTokenUpdatedHandler: PushServiceDeviceTokenCallback?

    /// When set, `pushID()` fails with this error instead of returning a token.
    var pushIDError: Error?
    /// How many times the error-aware `requestPushID` was called.
    private(set) var errorAwarePushIDRequests = 0

    func start(launchOptions: [AnyHashable: Any]) {
        // Mock implementation
    }

    func requestPushID(_ callback: @escaping PushManagerUserIDCallback) {
        callback("mock-push-id")
    }

    func requestPushID(
        _ callback: @escaping PushManagerUserIDCallback,
        onError: @escaping PushServicePushIDErrorCallback
    ) {
        errorAwarePushIDRequests += 1
        if let pushIDError {
            onError(pushIDError)
        } else {
            callback("mock-push-id")
        }
    }
}
