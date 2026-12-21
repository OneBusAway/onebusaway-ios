//
//  StopPageAccessibilityTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import ObjectiveC
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Hosted tests for `StopPageViewController` VoiceOver rotor custom actions and modal dismissal
/// announcements. Unlike `OBAKitUITests`, these directly assert `accessibilityCustomActions`
/// updates, selector return values/effects, and `.screenChanged` notifications under real
/// ancestor container hierarchies.
@MainActor
@Suite(.serialized)
final class StopPageAccessibilityTests: OBATestCase {

    private var queue: OperationQueue!
    private var window: UIWindow?

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
        window?.isHidden = true
        window = nil
    }

    private func makeStop() throws -> Stop {
        try #require(Fixtures.loadSomeStops().first)
    }

    private func makeApplication(useAlerts: (@Sendable () -> Bool)? = nil) -> Application {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let scheduleStopData = Fixtures.loadData(file: "schedule-for-stop_1_75403.json")
        dataLoader.mock(data: scheduleStopData) { request in
            (request.url?.path.contains("/schedule-for-stop/") ?? false) && (request.url?.path.hasSuffix(".json") ?? false)
        }

        let emptySurveys = Data(#"{"surveys":[],"region":{"id":1,"name":"Puget Sound"}}"#.utf8)
        dataLoader.mock(data: emptySurveys) { request in
            request.url?.path.contains("/surveys.json") ?? false
        }

        let defaultArrivals = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        let alertsArrivals = Fixtures.loadData(file: "arrivals_and_departures_for_stop_dart_4041_alerts.json")
        if let useAlerts {
            dataLoader.mock(data: alertsArrivals) { request in
                useAlerts() && (request.url?.path.contains("/api/where/arrivals-and-departures-for-stop/") ?? false)
            }
            dataLoader.mock(data: defaultArrivals) { request in
                !useAlerts() && (request.url?.path.contains("/api/where/arrivals-and-departures-for-stop/") ?? false)
            }
        } else {
            dataLoader.mock(data: defaultArrivals) { request in
                request.url?.path.contains("/api/where/arrivals-and-departures-for-stop/") ?? false
            }
        }

        return buildApplication(queue: queue, dataLoader: dataLoader)
    }

    private func mountInWindow(_ controller: UIViewController) {
        let testWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        testWindow.rootViewController = controller
        testWindow.isHidden = false
        window = testWindow
        controller.loadViewIfNeeded()
        testWindow.layoutIfNeeded()
    }

    private func waitUntil(timeoutMilliseconds: Int = 1000, condition: () -> Bool) async -> Bool {
        let attempts = max(1, timeoutMilliseconds / 25)
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @discardableResult
    private func invokeCustomAction(_ action: UIAccessibilityCustomAction) throws -> Bool {
        let target = try #require(action.target)
        let selector = try #require(action.selector)
        let method = try #require(class_getInstanceMethod(type(of: target), selector))
        let imp = unsafeBitCast(
            method_getImplementation(method),
            to: (@convention(c) (AnyObject, Selector) -> Bool).self
        )
        return imp(target, selector)
    }

    // MARK: - Identifiers & Rotor Actions

    @Test func `Stop page exposes root view and navigation bar accessibility identifiers`() throws {
        let app = makeApplication()
        let page = StopPageViewController(application: app, stop: try makeStop())
        page.loadViewIfNeeded()

        #expect(page.view.accessibilityIdentifier == "stop_page_view")
        let barIDs = (page.navigationItem.rightBarButtonItems ?? []).compactMap(\.accessibilityIdentifier)
        #expect(barIDs == [
            "stop_page_more_button",
            "stop_page_filter_button",
            "stop_page_schedules_button"
        ])
    }

    @Test func `Refreshing arrivals with unchanged alerts preserves navigation bar button and custom action instances`() async throws {
        nonisolated(unsafe) var useAlertsFixture = false
        let app = makeApplication { useAlertsFixture }

        let page = StopPageViewController(application: app, stop: try makeStop())
        mountInWindow(page)
        await page.viewModel.refresh()
        for _ in 0..<3 { await Task.yield() }

        let initialBarItems = try #require(page.navigationItem.rightBarButtonItems)
        let initialActions = try #require(page.view.accessibilityCustomActions)
        #expect(initialBarItems.count == 3)

        // Second refresh with unchanged alerts must not rebuild UIKit bar items or custom actions.
        await page.viewModel.refresh()
        for _ in 0..<3 { await Task.yield() }

        let afterUnchangedRefreshBarItems = try #require(page.navigationItem.rightBarButtonItems)
        let afterUnchangedRefreshActions = try #require(page.view.accessibilityCustomActions)
        #expect(afterUnchangedRefreshBarItems.count == initialBarItems.count)
        #expect(zip(initialBarItems, afterUnchangedRefreshBarItems).allSatisfy { $0 === $1 })
        #expect(afterUnchangedRefreshActions.count == initialActions.count)
        #expect(zip(initialActions, afterUnchangedRefreshActions).allSatisfy { $0 === $1 })

        // Flipping alert presence must rebuild the chrome so the Service Alerts action appears.
        useAlertsFixture = true
        await page.viewModel.refresh()
        let rebuilt = await waitUntil {
            (page.view.accessibilityCustomActions ?? []).contains { $0.name == Strings.serviceAlerts }
        }
        #expect(rebuilt)
    }

    @Test func `Custom actions include Service Alerts only when alerts are present`() async throws {
        nonisolated(unsafe) var useAlertsFixture = false
        let app = makeApplication { useAlertsFixture }

        let stop = try makeStop()
        let page = StopPageViewController(application: app, stop: stop)
        mountInWindow(page)

        await page.viewModel.refresh()
        for _ in 0..<5 { await Task.yield() }

        let namesWithoutAlerts = page.view.accessibilityCustomActions?.map(\.name) ?? []
        #expect(namesWithoutAlerts == [
            Strings.addBookmark,
            ProximityAlertMenuItem.title(isActive: false)
        ])

        useAlertsFixture = true
        await page.viewModel.refresh()
        let alertsLoaded = await waitUntil {
            !(page.viewModel.stopArrivals?.serviceAlerts ?? []).isEmpty &&
                (page.view.accessibilityCustomActions?.map(\.name).contains(Strings.serviceAlerts) ?? false)
        }
        #expect(alertsLoaded)

        let namesWithAlerts = page.view.accessibilityCustomActions?.map(\.name) ?? []
        #expect(namesWithAlerts == [
            Strings.addBookmark,
            Strings.serviceAlerts,
            ProximityAlertMenuItem.title(isActive: false)
        ])
    }

    @Test func `Proximity alert custom action name updates when proximityAlert changes`() async throws {
        let app = makeApplication()
        let stop = try makeStop()
        let page = StopPageViewController(application: app, stop: stop)
        mountInWindow(page)

        let inactiveTitle = ProximityAlertMenuItem.title(isActive: false)
        let activeTitle = ProximityAlertMenuItem.title(isActive: true)
        #expect(page.view.accessibilityCustomActions?.map(\.name).contains(inactiveTitle) == true)

        let alert = ProximityAlert(stop: stop)
        app.userDataStore.add(proximityAlert: alert)

        let flippedToActive = await waitUntil {
            page.view.accessibilityCustomActions?.map(\.name).contains(activeTitle) == true
        }
        #expect(flippedToActive)
        #expect(page.view.accessibilityCustomActions?.map(\.name).contains(inactiveTitle) == false)

        app.userDataStore.delete(proximityAlert: alert)

        let flippedBackToInactive = await waitUntil {
            page.view.accessibilityCustomActions?.map(\.name).contains(inactiveTitle) == true
        }
        #expect(flippedBackToInactive)
    }

    // MARK: - Action Execution

    @Test func `Add bookmark and proximity alert custom actions return false when stop is unloaded`() throws {
        let app = makeApplication()
        let page = StopPageViewController(application: app, stopID: "1_UNLOADED_STOP")
        page.loadViewIfNeeded()

        #expect(page.viewModel.stop == nil)
        let actions = try #require(page.view.accessibilityCustomActions)
        let bookmarkAction = try #require(actions.first { $0.name == Strings.addBookmark })
        let proximityAction = try #require(actions.first { $0.name == ProximityAlertMenuItem.title(isActive: false) })

        #expect(try invokeCustomAction(bookmarkAction) == false)
        #expect(try invokeCustomAction(proximityAction) == false)
        #expect(page.presentedViewController == nil)
    }

    @Test func `Activating bookmark custom action presents AddBookmarkViewController`() async throws {
        let app = makeApplication()
        let stop = try makeStop()
        let page = StopPageViewController(application: app, stop: stop)
        mountInWindow(page)

        let actions = try #require(page.view.accessibilityCustomActions)
        let bookmarkAction = try #require(actions.first { $0.name == Strings.addBookmark })

        #expect(try invokeCustomAction(bookmarkAction) == true)

        let presentedNav = await waitUntil {
            page.presentedViewController is UINavigationController
        }
        #expect(presentedNav)
        let nav = try #require(page.presentedViewController as? UINavigationController)
        #expect(nav.topViewController is AddBookmarkViewController)
    }

    @Test func `Activating service alerts custom action presents ServiceAlertListController`() async throws {
        let app = makeApplication { true }
        let stop = try makeStop()
        let page = StopPageViewController(application: app, stop: stop)
        mountInWindow(page)

        await page.viewModel.refresh()
        let hasAlertsAction = await waitUntil {
            page.view.accessibilityCustomActions?.contains { $0.name == Strings.serviceAlerts } ?? false
        }
        #expect(hasAlertsAction)

        let alertsAction = try #require(page.view.accessibilityCustomActions?.first { $0.name == Strings.serviceAlerts })
        #expect(try invokeCustomAction(alertsAction) == true)

        let presentedAlerts = await waitUntil {
            (page.presentedViewController as? UINavigationController)?.topViewController is ServiceAlertListController
        }
        #expect(presentedAlerts)
    }

    // MARK: - Modal & Sheet Dismissal Announcements

    @Test func `Dismissing schedule modal inside navigation controller announces return to stop`() async throws {
        let app = makeApplication()
        let stop = try makeStop()
        let page = StopPageViewController(application: app, stop: stop)
        var postedNotifications: [(UIAccessibility.Notification, Any?)] = []
        page.accessibilityPost = { notification, argument in
            postedNotifications.append((notification, argument))
        }

        let nav = UINavigationController(rootViewController: page)
        mountInWindow(nav)

        page.actionPresenter.showScheduleForStop(stopID: stop.id)

        let presentedSchedule = await waitUntil {
            (nav.presentedViewController ?? page.presentedViewController) is ScheduleForStopViewController
        }
        #expect(presentedSchedule)

        let scheduleVC = try #require(nav.presentedViewController ?? page.presentedViewController)
        await withCheckedContinuation { continuation in
            scheduleVC.dismiss(animated: false) {
                continuation.resume()
            }
        }

        let announced = await waitUntil {
            postedNotifications.contains { notification, argument in
                notification == .screenChanged && (argument as? String) == StopPageViewController.modalDismissedAnnouncement
            }
        }
        #expect(announced)
    }

    @Test func `Closing wrapped modal via Done button announces return to stop`() async throws {
        let app = makeApplication { true }
        let stop = try makeStop()
        let page = StopPageViewController(application: app, stop: stop)
        var postedNotifications: [(UIAccessibility.Notification, Any?)] = []
        page.accessibilityPost = { notification, argument in
            postedNotifications.append((notification, argument))
        }
        mountInWindow(page)

        await page.viewModel.refresh()
        let hasAlerts = await waitUntil {
            page.view.accessibilityCustomActions?.contains { $0.name == Strings.serviceAlerts } ?? false
        }
        #expect(hasAlerts)

        let alertsAction = try #require(page.view.accessibilityCustomActions?.first { $0.name == Strings.serviceAlerts })
        #expect(try invokeCustomAction(alertsAction) == true)

        let presentedNav = await waitUntil {
            (page.presentedViewController as? UINavigationController)?.topViewController is ServiceAlertListController
        }
        #expect(presentedNav)

        let modalNav = try #require(page.presentedViewController as? UINavigationController)
        let alertsVC = try #require(modalNav.topViewController as? ServiceAlertListController)
        let doneButton = try #require(alertsVC.navigationItem.leftBarButtonItem)
        let action = try #require(doneButton.primaryAction)
        action.performWithSender(nil, target: nil)

        let announced = await waitUntil {
            postedNotifications.contains { notification, argument in
                notification == .screenChanged && (argument as? String) == StopPageViewController.modalDismissedAnnouncement
            }
        }
        #expect(announced)
    }

    @Test func `Cancelling bookmark editor announces return to stop`() async throws {
        let app = makeApplication()
        let stop = try makeStop()
        let page = StopPageViewController(application: app, stop: stop)
        var postedNotifications: [(UIAccessibility.Notification, Any?)] = []
        page.accessibilityPost = { notification, argument in
            postedNotifications.append((notification, argument))
        }

        let nav = UINavigationController(rootViewController: page)
        mountInWindow(nav)

        let bookmarkAction = try #require(page.view.accessibilityCustomActions?.first { $0.name == Strings.addBookmark })
        #expect(try invokeCustomAction(bookmarkAction) == true)

        let presentedBookmarkNav = await waitUntil {
            ((nav.presentedViewController ?? page.presentedViewController) as? UINavigationController)?.topViewController is AddBookmarkViewController
        }
        #expect(presentedBookmarkNav)

        let bookmarkNav = try #require((nav.presentedViewController ?? page.presentedViewController) as? UINavigationController)
        let addBookmarkVC = try #require(bookmarkNav.topViewController as? AddBookmarkViewController)
        page.actionPresenter.bookmarkEditorCancelled(addBookmarkVC)

        let announced = await waitUntil {
            postedNotifications.contains { notification, argument in
                notification == .screenChanged && (argument as? String) == StopPageViewController.modalDismissedAnnouncement
            }
        }
        #expect(announced)
    }

    @Test func `Sheet escape closes stop sheet and posts screen-changed announcement`() throws {
        let app = makeApplication()
        let stop = try makeStop()
        let sheetPage = StopPageViewController(application: app, stop: stop, showToolbarOnBottom: true)
        var didClose = false
        var postedNotifications: [(UIAccessibility.Notification, Any?)] = []
        sheetPage.onClose = { didClose = true }
        sheetPage.accessibilityPost = { notification, argument in
            postedNotifications.append((notification, argument))
        }
        mountInWindow(sheetPage)

        #expect(sheetPage.accessibilityPerformEscape() == true)
        #expect(didClose)
        #expect(postedNotifications.contains { notification, argument in
            notification == .screenChanged && (argument as? String) == StopPageViewController.sheetDismissedAnnouncement
        })
    }
}
