//
//  RecentStopsViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class RecentStopsViewControllerTests: OBATestCase {

    var queue: OperationQueue!
    var dataLoader: MockDataLoader!
    var app: Application!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1

        dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        app = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func makeValidAlarm(id: String = "alarm_1") throws -> Alarm {
        let alarm = try Fixtures.loadAlarm(id: id)
        alarm.set(tripDate: Date(timeIntervalSinceNow: 300), alarmOffset: 2)
        alarm.deepLink = ArrivalDepartureDeepLink(
            title: "Alarm Title",
            regionID: 1,
            stopID: "1_75403",
            tripID: "trip_1",
            serviceDate: Date(timeIntervalSinceReferenceDate: 0),
            stopSequence: 1,
            vehicleID: nil
        )
        return alarm
    }

    private func seedRecentStop() throws -> Stop {
        let stops = try Fixtures.loadSomeStops()
        let stop = try #require(stops.first)
        stop.regionIdentifier = Fixtures.pugetSoundRegion.regionIdentifier
        app.userDataStore.addRecentStop(stop, region: Fixtures.pugetSoundRegion)
        return stop
    }

    // MARK: - Controller Initialization & Lifecycle

    @Test func testInitializationAndDefaultProperties() throws {
        let controller = RecentStopsViewController(application: app)

        let expectedTitle = OBAKit.OBALoc("recent_stops_controller.title", value: "Recent", comment: "The title of the Recent Stops controller.")
        #expect(controller.title == expectedTitle)
        #expect(controller.tabBarItem.image == Icons.recentTabIcon)
        #expect(controller.tabBarItem.selectedImage == Icons.recentSelectedTabIcon)

        controller.loadViewIfNeeded()

        let expectedDeleteAllTitle = OBAKit.OBALoc("recent_stops.delete_all", value: "Delete All", comment: "A button that deletes all of the recent stops in the app.")
        #expect(controller.navigationItem.rightBarButtonItem?.title == expectedDeleteAllTitle)
        #expect(controller.navigationItem.rightBarButtonItem?.action == #selector(RecentStopsViewController.deleteAll))
        #expect(controller.view.backgroundColor == ThemeColors.shared.systemBackground)

        let hostingController = try #require(controller.hostingController)
        #expect(controller.children.contains(hostingController))
        #expect(hostingController.view.superview === controller.view)
    }

    @Test func testDeleteAllButtonEnabledStateReflectsRecentStops() async throws {
        let controller = RecentStopsViewController(application: app)
        controller.loadViewIfNeeded()
        #expect(controller.navigationItem.rightBarButtonItem?.isEnabled == false)

        // Alarms alone do not enable Delete All (Delete All only clears recent stops).
        let alarm = try makeValidAlarm()
        app.userDataStore.add(alarm: alarm)
        controller.viewWillAppear(false)
        #expect(controller.navigationItem.rightBarButtonItem?.isEnabled == false)

        // Adding a recent stop enables Delete All.
        _ = try seedRecentStop()
        controller.viewWillAppear(false)
        #expect(controller.navigationItem.rightBarButtonItem?.isEnabled == true)

        // Deleting all recent stops disables Delete All again.
        controller.viewModel.deleteAllRecentStops()
        await poll(until: { controller.navigationItem.rightBarButtonItem?.isEnabled == false }, "Delete All stayed enabled with no stops")

        // The button keeps following the list, whatever changes it.
        let stop = try seedRecentStop()
        controller.viewModel.loadData()
        await poll(until: { controller.navigationItem.rightBarButtonItem?.isEnabled == true }, "Delete All stayed disabled with a stop")
        controller.viewModel.delete(recentStop: stop)
        await poll(until: { controller.navigationItem.rightBarButtonItem?.isEnabled == false }, "Delete All stayed enabled after the last stop went")
    }

    @Test func testDeleteAllPresentsConfirmationAlert() throws {
        _ = try seedRecentStop()
        let controller = RecentStopsViewController(application: app)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()

        controller.viewWillAppear(false)
        controller.deleteAll()

        let alert = try #require(controller.presentedViewController as? UIAlertController)
        let expectedTitle = OBAKit.OBALoc(
            "recent_stops.confirmation_alert.title",
            value: "Are you sure you want to delete all of your recent stops?",
            comment: "Title for a confirmation alert displayed before the user deletes all of their recent stops."
        )
        #expect(alert.title == expectedTitle)
        #expect(alert.actions.count == 2)
        #expect(alert.actions.contains(where: { $0.style == .destructive && $0.title == Strings.delete }))
        #expect(alert.actions.contains(where: { $0.style == .cancel }))
    }

    // MARK: - Empty State & Explore Map

    @Test func testExploreMapNavigationSwitchesToMapTab() throws {
        let root = ClassicApplicationRootController(application: app)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root

        let controller = root.recentStopsController
        controller.loadViewIfNeeded()

        root.selectedIndex = ClassicApplicationRootController.Page.recentStops.rawValue
        #expect(root.selectedIndex != ClassicApplicationRootController.Page.map.rawValue)

        let listView = try #require(controller.hostingController?.rootView)
        #expect(listView.isShowingEmptyState)

        listView.navigation.exploreMap()
        #expect(root.selectedIndex == ClassicApplicationRootController.Page.map.rawValue)
    }

    // MARK: - Section & Row State

    @Test func testListViewSectionsWhenEmpty() throws {
        let controller = RecentStopsViewController(application: app)
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)

        let listView = try #require(controller.hostingController?.rootView)
        #expect(listView.isShowingEmptyState)
        #expect(listView.alarmRows.isEmpty)
        #expect(controller.viewModel.recentStops.isEmpty)
        #expect(listView.stopsSectionTitle == nil)
    }

    @Test func testListViewSectionsWithStopsOnly() throws {
        let stop = try seedRecentStop()

        let controller = RecentStopsViewController(application: app)
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)

        let listView = try #require(controller.hostingController?.rootView)
        #expect(!listView.isShowingEmptyState)
        #expect(listView.alarmRows.isEmpty)
        #expect(controller.viewModel.recentStops.map(\.id) == [stop.id])
        // When there are no alarms, the stops section title is nil.
        #expect(listView.stopsSectionTitle == nil)
    }

    @Test func testListViewSectionsWithAlarmsAndStops() throws {
        let alarm = try makeValidAlarm()
        app.userDataStore.add(alarm: alarm)
        let stop = try seedRecentStop()

        let controller = RecentStopsViewController(application: app)
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)

        let listView = try #require(controller.hostingController?.rootView)
        #expect(!listView.isShowingEmptyState)
        #expect(listView.alarmRows.count == 1)
        #expect(listView.alarmRows.first?.id == alarm.url)
        #expect(controller.viewModel.recentStops.map(\.id) == [stop.id])
        // Stops section title changes to Strings.recentStops when alarms exist.
        #expect(listView.stopsSectionTitle == Strings.recentStops)
    }

    @Test func testListViewOmitsAlarmsWithoutDeepLink() throws {
        let alarm = try Fixtures.loadAlarm()
        alarm.set(tripDate: Date(timeIntervalSinceNow: 300), alarmOffset: 2)
        alarm.deepLink = nil
        app.userDataStore.add(alarm: alarm)

        let controller = RecentStopsViewController(application: app)
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)

        let listView = try #require(controller.hostingController?.rootView)
        #expect(listView.alarmRows.isEmpty)
        #expect(listView.isShowingEmptyState)
    }

    // MARK: - Actions & Navigation

    @Test func testSelectStopNavigatesToStopController() throws {
        let stop = try seedRecentStop()
        let controller = RecentStopsViewController(application: app)
        let nav = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)

        #expect(nav.viewControllers.count == 1)
        let listView = try #require(controller.hostingController?.rootView)
        listView.navigation.selectStop(stop)

        #expect(nav.viewControllers.count == 2)
        let topVC = nav.topViewController
        let pushedStopID = (topVC as? StopPageViewController)?.viewModel.stopID
        #expect(pushedStopID == stop.id)
    }

    @Test func testDeleteAlarmActionRemovesAlarm() async throws {
        dataLoader.mock(data: Data()) { req in
            req.url?.path.contains("/alarms/") ?? false
        }

        let alarm = try makeValidAlarm()
        app.userDataStore.add(alarm: alarm)

        let controller = RecentStopsViewController(application: app)
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)

        let listView = try #require(controller.hostingController?.rootView)
        let alarmRow = try #require(listView.alarmRows.first)

        // The server delete goes first, so the row goes once it answers.
        await controller.onDeleteAlarm(alarmRow).value

        #expect(controller.viewModel.alarms.isEmpty)
        #expect(!app.userDataStore.alarms.map(\.url).contains(alarm.url))
    }

    @Test func testShowDeepLinkNavigatesToTrip() async throws {
        let arrivalData = Fixtures.loadData(file: "arrival-and-departure-for-stop-1_11420.json")
        dataLoader.mock(data: arrivalData) { request in
            request.url?.path.contains("/api/where/arrival-and-departure-for-stop/") ?? false
        }

        let controller = RecentStopsViewController(application: app)
        let nav = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()

        let deepLink = ArrivalDepartureDeepLink(
            title: "Route 10",
            regionID: Fixtures.pugetSoundRegion.regionIdentifier,
            stopID: "1_11420",
            tripID: "1_12345",
            serviceDate: Date(timeIntervalSince1970: 1558076400),
            stopSequence: 5,
            vehicleID: nil
        )

        await controller.showDeepLink(deepLink: deepLink)

        #expect(nav.viewControllers.count == 2)
    }

    @Test func testShowDeepLinkDropsMismatchedRegionWithoutRequest() async throws {
        let countingLoader = CountingArrivalMockDataLoader(testName: name)
        countingLoader.mock(data: Fixtures.loadData(file: "arrival-and-departure-for-stop-1_11420.json")) { request in
            request.url?.path.contains("/api/where/arrival-and-departure-for-stop/") ?? false
        }
        Fixtures.stubAllAgencyAlerts(dataLoader: countingLoader)
        let localApp = buildApplication(queue: queue, dataLoader: countingLoader)
        let analytics = try #require(localApp.analytics as? AnalyticsMock)

        let controller = RecentStopsViewController(application: localApp)
        let nav = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()

        let mismatchedDeepLink = ArrivalDepartureDeepLink(
            title: "Route 10",
            regionID: Fixtures.pugetSoundRegion.regionIdentifier + 999,
            stopID: "1_11420",
            tripID: "1_12345",
            serviceDate: Date(timeIntervalSince1970: 1558076400),
            stopSequence: 5,
            vehicleID: nil
        )

        await controller.showDeepLink(deepLink: mismatchedDeepLink)

        #expect(countingLoader.arrivalRequestCount == 0)
        #expect(nav.viewControllers.count == 1)
        #expect(analytics.reportedErrors.count == 1)
        let reportedError = try #require(analytics.reportedErrors.first as? UnstructuredError)
        let expectedMessage = OBAKit.OBALoc(
            "recent_stops.alarm_in_other_region",
            value: "This alarm is in a different region than the one you're using, so it can't be opened.",
            comment: "Shown when the rider taps a recent alarm that belongs to a transit region other than the currently selected one."
        )
        #expect(reportedError.errorDescription == expectedMessage)
        let bundleResolved = OBAKit.OBALoc(
            "recent_stops.alarm_in_other_region",
            value: "__MISSING_LOCALIZATION__",
            comment: "Verifies the localization key exists in OBAKit Localizable.strings."
        )
        #expect(bundleResolved == expectedMessage)
    }

    @Test func testShowDeepLinkCancelsCleanlyWithoutReportingError() async throws {
        let gatedLoader = GatedArrivalMockDataLoader(testName: name)
        defer { gatedLoader.gate.release() }
        gatedLoader.mock(data: Fixtures.loadData(file: "arrival-and-departure-for-stop-1_11420.json")) { request in
            request.url?.path.contains("/api/where/arrival-and-departure-for-stop/") ?? false
        }
        Fixtures.stubAllAgencyAlerts(dataLoader: gatedLoader)
        let localApp = buildApplication(queue: queue, dataLoader: gatedLoader)
        let analytics = try #require(localApp.analytics as? AnalyticsMock)

        let controller = RecentStopsViewController(application: localApp)
        let nav = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()

        let deepLink = ArrivalDepartureDeepLink(
            title: "Route 10",
            regionID: Fixtures.pugetSoundRegion.regionIdentifier,
            stopID: "1_11420",
            tripID: "1_12345",
            serviceDate: Date(timeIntervalSince1970: 1558076400),
            stopSequence: 5,
            vehicleID: nil
        )

        let task = Task {
            await controller.showDeepLink(deepLink: deepLink)
        }
        await gatedLoader.gate.waitUntilEntered()

        task.cancel()
        gatedLoader.gate.release()
        await task.value

        #expect(nav.viewControllers.count == 1)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test func testShowDeepLinkDiscardsResponseWhenActiveRegionChangesInFlight() async throws {
        let gatedLoader = GatedArrivalMockDataLoader(testName: name)
        defer { gatedLoader.gate.release() }
        gatedLoader.mock(data: Fixtures.loadData(file: "arrival-and-departure-for-stop-1_11420.json")) { request in
            request.url?.path.contains("/api/where/arrival-and-departure-for-stop/") ?? false
        }
        stubAgenciesWithCoverage(dataLoader: gatedLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: gatedLoader)
        let localApp = buildApplication(queue: queue, dataLoader: gatedLoader)

        let controller = RecentStopsViewController(application: localApp)
        let nav = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()

        let deepLink = ArrivalDepartureDeepLink(
            title: "Route 10",
            regionID: Fixtures.pugetSoundRegion.regionIdentifier,
            stopID: "1_11420",
            tripID: "1_12345",
            serviceDate: Date(timeIntervalSince1970: 1558076400),
            stopSequence: 5,
            vehicleID: nil
        )

        let task = Task {
            await controller.showDeepLink(deepLink: deepLink)
        }
        await gatedLoader.gate.waitUntilEntered()

        localApp.regionsService.currentRegion = Fixtures.tampaRegion
        try #require(localApp.currentRegion?.regionIdentifier == Fixtures.tampaRegion.regionIdentifier)
        gatedLoader.gate.release()
        await task.value

        #expect(nav.viewControllers.count == 1)
    }

    @Test func testOnSelectAlarmCancelsPreviousLookupWhenSuperseded() async throws {
        let gatedLoader = GatedArrivalMockDataLoader(testName: name, gateOnlyFirstRequest: true)
        defer { gatedLoader.gate.release() }
        gatedLoader.mock(data: Fixtures.loadData(file: "arrival-and-departure-for-stop-1_11420.json")) { request in
            request.url?.path.contains("/api/where/arrival-and-departure-for-stop/") ?? false
        }
        Fixtures.stubAllAgencyAlerts(dataLoader: gatedLoader)
        let localApp = buildApplication(queue: queue, dataLoader: gatedLoader)
        let analytics = try #require(localApp.analytics as? AnalyticsMock)

        let controller = RecentStopsViewController(application: localApp)
        let nav = UINavigationController(rootViewController: controller)
        controller.loadViewIfNeeded()

        let firstAlarm = try makeValidAlarm(id: "alarm_1")
        let secondAlarm = try makeValidAlarm(id: "alarm_2")
        let firstVM = try #require(RecentStopsViewController.AlarmViewModel(withAlarm: firstAlarm))
        let secondVM = try #require(RecentStopsViewController.AlarmViewModel(withAlarm: secondAlarm))

        controller.onSelectAlarm(firstVM)
        await gatedLoader.gate.waitUntilEntered()
        let firstTask = try #require(controller.alarmNavigationTask)

        controller.onSelectAlarm(secondVM)
        #expect(firstTask.isCancelled)

        let secondTask = try #require(controller.alarmNavigationTask)
        await secondTask.value
        #expect(nav.viewControllers.count == 2)

        gatedLoader.gate.release()
        await firstTask.value

        #expect(nav.viewControllers.count == 2)
        #expect(analytics.reportedErrors.isEmpty)
    }
}

private nonisolated final class RecentAlarmGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            return waiters
        }
        for waiter in toResume {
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
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            return waiters
        }
        for waiter in toResume {
            waiter.resume()
        }
    }
}

private nonisolated final class CountingArrivalMockDataLoader: MockDataLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var arrivalRequestCount: Int {
        lock.withLock { count }
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        if request.url?.path.contains("/api/where/arrival-and-departure-for-stop/") == true {
            lock.withLock { count += 1 }
        }
        return try await super.data(for: request)
    }
}

private nonisolated final class GatedArrivalMockDataLoader: MockDataLoader, @unchecked Sendable {
    let gate = RecentAlarmGate()
    private let gateOnlyFirstRequest: Bool
    private let lock = NSLock()
    private var requestCount = 0

    init(testName: String, gateOnlyFirstRequest: Bool = false) {
        self.gateOnlyFirstRequest = gateOnlyFirstRequest
        super.init(testName: testName)
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let result = try await super.data(for: request)
        if request.url?.path.contains("/api/where/arrival-and-departure-for-stop/") == true {
            let shouldGate = lock.withLock {
                requestCount += 1
                return !gateOnlyFirstRequest || requestCount == 1
            }
            if shouldGate {
                await gate.enterAndWait()
            }
        }
        return result
    }
}
