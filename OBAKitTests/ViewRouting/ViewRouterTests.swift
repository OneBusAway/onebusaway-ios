//
//  ViewRouterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import SafariServices
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
private final class ViewRouterURLDelegate: NSObject, ApplicationDelegate {
    var uiApplication: UIApplication?
    var isIdleTimerDisabled: Bool = false
    var isRegisteredForRemoteNotifications: Bool = false
    var openedURLs: [URL] = []

    func applicationReloadRootInterface(_ app: Application) {}

    func canOpenURL(_ url: URL) -> Bool { true }

    func open(_ url: URL, options: [UIApplication.OpenExternalURLOptionsKey: Any], completionHandler completion: ((Bool) -> Void)?) {
        openedURLs.append(url)
        completion?(true)
    }
}

private struct AlertWithoutLink: TransitAlertViewModel {
    func title(forLocale locale: Locale) -> String? { "Elevator outage" }
    func body(forLocale locale: Locale) -> String? { "Use the inclined walking paths." }
    func url(forLocale locale: Locale) -> URL? { nil }
}

@Suite(.serialized)
@MainActor
final class ViewRouterTests: OBATestCase {

    @Test func `Navigate to StopID pushes a stop controller`() throws {
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)

        application.viewRouter.navigateTo(stopID: "1_123", from: root)

        let pushed = try #require(navigation.viewControllers.last)
        #expect(pushed !== root, "Expected a new view controller to be pushed")

        #expect(pushed is StopPageViewController, "Expected the stop page to be pushed")
    }

    /// A rider who turned off the old "Use new stop page" Experimental toggle
    /// still has this key stored as `false`. Every way the router opens a stop
    /// has to ignore it.
    @Test func `A stored opt-out of the new stop page still opens the stop page`() throws {
        let retiredNewStopPageKey = "OBAUseNewStopPage"
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        userDefaults.set(false, forKey: retiredNewStopPageKey)
        #expect(application.userDefaults.object(forKey: retiredNewStopPageKey) as? Bool == false)

        let stop = try #require(try Fixtures.loadSomeStops().first)

        let byIDRoot = UIViewController()
        let byIDNavigation = UINavigationController(rootViewController: byIDRoot)
        application.viewRouter.navigateTo(stopID: stop.id, from: byIDRoot)
        #expect(byIDNavigation.viewControllers.last is StopPageViewController)

        let byStopRoot = UIViewController()
        let byStopNavigation = UINavigationController(rootViewController: byStopRoot)
        application.viewRouter.navigateTo(stop: stop, from: byStopRoot)
        #expect(byStopNavigation.viewControllers.last is StopPageViewController)

        #expect(application.viewRouter.makeStopController(stop: stop, showToolbarOnBottom: true) is StopPageViewController)
        #expect(application.viewRouter.makeStopController(stopID: stop.id, showToolbarOnBottom: true) is StopPageViewController)
    }

    @Test func `Navigate to StopID hands the transfer context to the stop screen`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        #expect(application.userDataStore.highlightTransferTrip)

        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        let context = TransferContext(
            arrivalTime: Date(timeIntervalSince1970: 1_700_000_000),
            fromRouteShortName: "49",
            fromTripHeadsign: "Downtown Seattle Broadway",
            fromTripID: "1_40984902"
        )

        application.viewRouter.navigateTo(stopID: "1_123", from: root, transferContext: context)

        let pushed = try #require(navigation.viewControllers.last as? StopPageViewController)
        #expect(pushed.transferContext == context)
    }

    @Test func `Navigate to StopID drops the transfer context when the trip highlight is off`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        application.userDataStore.highlightTransferTrip = false

        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        let context = TransferContext(
            arrivalTime: Date(timeIntervalSince1970: 1_700_000_000),
            fromRouteShortName: "49",
            fromTripHeadsign: "Downtown Seattle Broadway"
        )

        application.viewRouter.navigateTo(stopID: "1_123", from: root, transferContext: context)

        let pushed = try #require(navigation.viewControllers.last as? StopPageViewController)
        #expect(pushed.transferContext == nil)
    }

    /// A shared trip link: boarding at 1_75414 (row 5 of trip 1_18196913), the
    /// sharer stepping off at 1_25900 (row 20). The destination has to reach the
    /// stops the rider sees, in the list and on the map, not just be stored.
    @Test func `Navigate to arrivalDeparture pushes the trip map host, and a shared destination reaches its stop list and map`() async throws {
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        let trip = Fixtures.loadData(file: "trip_details_1_18196913.json")
        dataLoader.mock(data: trip) { $0.url?.path.contains("/api/where/trip-details") ?? false }
        dataLoader.mock(data: trip) { $0.url?.path.contains("/api/where/arrival-and-departure-for-stop") ?? false }
        let emptyShape = Data(#"{"data":{"entry":{"length":0,"points":"","levels":""}},"code":200,"version":2,"text":"OK","currentTime":1700000000000}"#.utf8)
        dataLoader.mock(data: emptyShape) { $0.url?.path.contains("/api/where/shape") ?? false }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)

        // Loaded with its references, which the page reads as soon as its view
        // loads. Its own trip differs, but the stop list is built from the trip
        // details the stub answers with, where 1_75414 is row 5.
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_75414.json"
        )
        let boarding = try #require(stopArrivals.arrivalsAndDepartures.first)
        #expect(boarding.stopID == "1_75414")
        application.viewRouter.navigateTo(arrivalDeparture: boarding, from: root, destinationStopID: "1_25900")

        let host = try #require(navigation.viewControllers.last as? TripMapHostViewController)
        host.loadViewIfNeeded()
        host.tripPage.viewModel.loadData()
        await host.tripPage.viewModel.loadDataTask?.value

        let list = host.tripPage.viewModel.stopList
        #expect(list.rows.count == 53)
        #expect(list.rows.firstIndex { $0.isUserStop } == 20)
        #expect(list.rows[20].stopID == "1_25900")
        #expect(list.rows.firstIndex { $0.isBoardingStop } == 5)

        // The map focus follows the load on a later turn.
        await poll(until: { host.tripPage.mapFocus.content?.stops.count == list.rows.count })
        let mapStops = try #require(host.tripPage.mapFocus.content?.stops)
        #expect(mapStops.firstIndex { $0.isUserStop } == 20)
        #expect(mapStops.firstIndex { $0.isBoardingStop } == 5)
    }

    // MARK: - Popover anchoring

    /// On iPadOS 18 the More sheet is a compact-width form sheet, so callers pass
    /// `isPopover: false`, yet UIKit still shows an action sheet as a popover and
    /// raises if it has no anchor. The passed source has to be applied regardless.
    /// (An action-sheet alert has no popover controller on the iPhone simulator
    /// the tests run on, so these stand in with controllers UIKit already treats
    /// as popovers.)
    @Test func `present anchors a popover to the passed source even when isPopover is false`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let presenter = UIViewController()

        // The presenter is off-window, so the presentation itself is abandoned and
        // UIKit drops its popover controller; hold the one the router configures.
        let barButtonSheet = UIViewController()
        barButtonSheet.modalPresentationStyle = .popover
        let barButtonPopover = try #require(barButtonSheet.popoverPresentationController)
        let item = UIBarButtonItem(title: "Contact", style: .plain, target: nil, action: nil)
        application.viewRouter.present(barButtonSheet, from: presenter, isPopover: false, popoverBarButtonItem: item)
        #expect(barButtonPopover.barButtonItem === item)

        let viewSheet = UIViewController()
        viewSheet.modalPresentationStyle = .popover
        let viewPopover = try #require(viewSheet.popoverPresentationController)
        let frame = CGRect(x: 10, y: 20, width: 0, height: 0)
        application.viewRouter.present(viewSheet, from: presenter, isPopover: false, popoverSourceView: presenter.view, popoverSourceFrame: frame)
        #expect(viewPopover.sourceView === presenter.view)
        #expect(viewPopover.sourceRect == frame)
    }

    // MARK: - Alerts

    /// Stop and trip pages, the classic map panel and the classic alerts list all
    /// open an alert here.
    @Test func `Navigate to an alert presents the alert page with a Close button`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let host = UIViewController()
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = host
        window.isHidden = false
        defer {
            host.dismiss(animated: false)
            window.isHidden = true
        }

        application.viewRouter.navigateTo(alert: AlertWithoutLink(), from: host)

        let page = try #require(host.presentedViewController as? UIHostingController<TransitAlertDetailView>)
        #expect(page.rootView.modelForTesting.content.title == "Elevator outage")
        #expect(page.rootView.onClose != nil)
    }

    // MARK: - Trip entry points

    /// Searching the map for a vehicle number opens that vehicle's trip.
    @Test func `A vehicle search result pushes the trip map host`() async throws {
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let data = Fixtures.loadData(file: "api_where_vehicle_1_4351.json")
        let vehicle = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<VehicleStatus>.self, from: data).entry
        let map = MapViewController(application: application)
        let navigation = UINavigationController(rootViewController: map)

        let response = SearchResponse(
            request: SearchRequest(query: "4351", type: .vehicleID),
            results: [vehicle],
            boundingRegion: nil,
            error: nil
        )
        map.mapRegionManager(application.mapRegionManager, showSearchResult: response)
        await poll(until: { navigation.viewControllers.count == 2 }, "the search result never opened")

        let host = try #require(navigation.viewControllers.last as? TripMapHostViewController)
        #expect(host.tripPage.viewModel.tripConvertible.tripID == "1_47649081")
        #expect(host.tripPage.viewModel.tripConvertible.vehicleStatus === vehicle)
    }

    // MARK: - MapPanel Deep-Link & Sheet Routing

    /// Verifies that constructing a `MapPanelRootController` registers it with
    /// `ViewRouter` and resolves dynamically from context or as fallback.
    @Test func `MapPanelRootController registers and resolves in ViewRouter`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let panel = MapPanelRootController(application: application)

        #expect(application.viewRouter.mapPanelRootController === panel)
        #expect(application.viewRouter.mapPanelRootController(from: panel) === panel)
    }

    /// Verifies `rootNavigateTo(page:)` maps tab destinations to their
    /// corresponding sheet routes in map-panel mode.
    @Test func `rootNavigateTo maps pages correctly in map panel mode`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let panel = MapPanelRootController(application: application)

        application.viewRouter.rootNavigateTo(page: .recentStops, from: panel)
        #expect(panel.coordinator.stackedRoutes.last == .recentStopsAll)

        application.viewRouter.rootNavigateTo(page: .bookmarks, from: panel)
        #expect(panel.coordinator.stackedRoutes.last == .bookmarksAll)

        application.viewRouter.rootNavigateTo(page: .more, from: panel)
        #expect(panel.coordinator.stackedRoutes.last == .more)

        application.viewRouter.rootNavigateTo(page: .map, from: panel)
        #expect(panel.coordinator.currentRoute == .home)
        #expect(panel.coordinator.stackedRoutes.isEmpty)
    }

    /// Verifies `navigate(to:)` routes directly to the floating sheet coordinator
    /// when the modern map panel is the active root controller.
    @Test func `navigate to AppSheetRoute navigates sheet coordinator in map panel mode`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let panel = MapPanelRootController(application: application)

        let handled = application.viewRouter.navigate(to: .stopDetails(stopID: "1_75403"), from: panel)
        #expect(handled)
        #expect(panel.coordinator.stackedRoutes.last == .stopDetails(stopID: "1_75403"))

        application.viewRouter.navigate(to: .home, from: panel, popToRootFirst: true)
        #expect(panel.coordinator.currentRoute == .home)
        #expect(panel.coordinator.stackedRoutes.isEmpty)
    }

    /// Verifies external navigation (`pushStopFromOutside`) pushes a stop sheet
    /// into the map panel without dropping when map-panel mode is active.
    @Test func `pushStopFromOutside routes into map panel coordinator when map panel is active`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let panel = MapPanelRootController(application: application)

        application.pushStopFromOutside("1_9999")
        #expect(panel.coordinator.stackedRoutes.last == .stopDetails(stopID: "1_9999"))
    }

    /// Verifies `navigateTo(stopID:from:)` with a controller lacking a navigation controller
    /// routes into the map panel sheet coordinator without tripping assertions.
    @Test func `navigateTo stopID from bare controller in map panel mode routes into sheet coordinator`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let panel = MapPanelRootController(application: application)

        let child = UIViewController()
        panel.addChild(child)
        panel.view.addSubview(child.view)
        child.didMove(toParent: panel)

        application.viewRouter.navigateTo(stopID: "1_4321", from: child)
        #expect(panel.coordinator.stackedRoutes.last == .stopDetails(stopID: "1_4321"))
    }

    /// Verifies opening a custom scheme URL (`onebusaway://stop?id=...`)
    /// through `Application.application(_:open:options:)` routes into the sheet coordinator.
    @Test func `opening custom scheme stop URL routes to stop sheet in map panel mode`() throws {
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) {
            $0.url?.path.contains("/weather.json") ?? false
        }

        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let panel = MapPanelRootController(application: application)

        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = panel
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let delegate = TestAppDelegate()
        delegate.uiApplication = .shared
        application.delegate = delegate

        let customURL = try #require(URL(string: "onebusaway://stop?id=1_75403"))
        let handled = application.application(UIApplication.shared, open: customURL, options: [:])
        #expect(handled)
        #expect(panel.coordinator.stackedRoutes.last == .stopDetails(stopID: "1_75403"))
    }

    /// Verifies `navigate(to: AppSheetRoute)` translates sheet routes into tab switches
    /// when classic mode (`ClassicApplicationRootController`) is active.
    @Test func `navigate to AppSheetRoute translates to classic tabs when classic mode is active`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let classicRoot = ClassicApplicationRootController(application: application)

        #expect(application.viewRouter.rootController === classicRoot)

        let handledRecent = application.viewRouter.navigate(to: .recentStopsAll)
        #expect(handledRecent)
        #expect(classicRoot.selectedIndex == ClassicApplicationRootController.Page.recentStops.rawValue)

        let handledBookmarks = application.viewRouter.navigate(to: .bookmarksAll)
        #expect(handledBookmarks)
        #expect(classicRoot.selectedIndex == ClassicApplicationRootController.Page.bookmarks.rawValue)

        let handledMore = application.viewRouter.navigate(to: .more)
        #expect(handledMore)
        #expect(classicRoot.selectedIndex == ClassicApplicationRootController.Page.more.rawValue)

        let handledHome = application.viewRouter.navigate(to: .home)
        #expect(handledHome)
        #expect(classicRoot.selectedIndex == ClassicApplicationRootController.Page.map.rawValue)
    }

    // MARK: - Open the trip planner from outside

    /// Plan Trip opens the planner from wherever the rider was. On the map
    /// panel the sheets open at the time close first, so the planner sits
    /// right over the map.
    @Test func `navigate to the trip planner on the map panel closes the open sheets and opens the planner`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let panel = MapPanelRootController(application: application)
        application.viewRouter.rootNavigateTo(page: .more, from: panel)
        let request = TripPlannerRequest(destination: MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.609421, longitude: -122.34219))))

        let handled = application.viewRouter.navigate(to: .tripPlanner(request), from: panel, popToRootFirst: true)

        let stack = panel.coordinator.stackedRoutes
        #expect(handled)
        #expect(stack == [.tripPlanner(request)])
    }

    // MARK: - Show a route on the map

    /// What the classic map loads once it is in a window.
    private func stubClassicMap(_ dataLoader: MockDataLoader) {
        dataLoader.mock(
            url: URL(string: "https://api.pugetsound.onebusaway.org/api/where/stops-for-location.json")!,
            with: Fixtures.loadData(file: "stops_for_location_seattle.json")
        )
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
    }

    private func stubStopsForRoute(_ dataLoader: MockDataLoader, data: Data = Fixtures.loadData(file: "stops_for_route_1_44.json")) {
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/api/where/stops-for-route/") ?? false
        }
        Fixtures.stubTripsForRoute(dataLoader: dataLoader)
    }

    /// An agency's route list lives in the More sheet. Picking a route closes that
    /// sheet and opens the route's, the way Routes on Map does.
    @Test func `showRouteOnMap on the map panel closes the open sheets and opens the route's sheet`() async throws {
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        stubStopsForRoute(dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let panel = MapPanelRootController(application: application)
        application.viewRouter.rootNavigateTo(page: .more, from: panel)
        let moreIsOpen = panel.coordinator.stackedRoutes == [.more]
        #expect(moreIsOpen)

        await application.viewRouter.showRouteOnMap(try Fixtures.createRoute(id: "1_44"), from: panel)

        let stack = panel.coordinator.stackedRoutes
        #expect(stack.count == 1)
        guard case .routeStops(let stopsForRoute) = stack.last else {
            Issue.record("Expected the route's sheet on top of the map")
            return
        }
        #expect(stopsForRoute.routeID == "1_44")
    }

    @Test func `showRouteOnMap on the map panel leaves the sheets alone when the route fails to load`() async throws {
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        stubStopsForRoute(dataLoader, data: Data("not json".utf8))
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let panel = MapPanelRootController(application: application)
        application.viewRouter.rootNavigateTo(page: .more, from: panel)

        await application.viewRouter.showRouteOnMap(try Fixtures.createRoute(id: "1_44"), from: panel)

        let moreIsStillOpen = panel.coordinator.stackedRoutes == [.more]
        #expect(moreIsStillOpen)
    }

    /// The agency route list cancels a pick the rider backs out of. The route's
    /// stops arriving after that change nothing, and a cancelled pick is no error.
    @Test func `showRouteOnMap on the map panel, cancelled while the route loads, changes nothing and reports no error`() async throws {
        let dataLoader = PathGatedMockDataLoader(testName: "ViewRouterTests", gating: "/api/where/stops-for-route/", gateInitially: true)
        stubStopsForRoute(dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let panel = MapPanelRootController(application: application)
        application.viewRouter.rootNavigateTo(page: .more, from: panel)
        let route = try Fixtures.createRoute(id: "1_44")
        let errorsBefore = analytics.reportedErrors.count

        let pick = Task { await application.viewRouter.showRouteOnMap(route, from: panel) }
        await dataLoader.gate.waitUntilEntered()
        pick.cancel()
        dataLoader.gate.release()
        await pick.value

        let moreIsStillOpen = panel.coordinator.stackedRoutes == [.more]
        #expect(moreIsStillOpen)
        #expect(analytics.reportedErrors.count == errorsBefore)
    }

    /// On the classic tabs the route list is in the More tab, so the route has to be
    /// shown on the Map tab, over anything pushed there.
    @Test func `showRouteOnMap on the classic tabs switches to the map, pops it to the map, and shows the route`() async throws {
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        stubStopsForRoute(dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let classicRoot = ClassicApplicationRootController(application: application)
        classicRoot.selectedIndex = ClassicApplicationRootController.Page.more.rawValue
        let mapNavigation = try #require(classicRoot.mapController.navigationController)
        mapNavigation.pushViewController(UIViewController(), animated: false)

        await application.viewRouter.showRouteOnMap(try Fixtures.createRoute(id: "1_44"), from: classicRoot.moreController)

        #expect(classicRoot.selectedIndex == ClassicApplicationRootController.Page.map.rawValue)
        #expect(mapNavigation.viewControllers.count == 1)
        #expect(mapNavigation.topViewController === classicRoot.mapController)
        let shownRouteIDs = application.mapRegionManager.searchResponse?.results.compactMap { ($0 as? Route)?.id }
        #expect(shownRouteIDs == ["1_44"])
    }

    /// The route's sheet is a panel on the Map tab, so a modal over the tabs,
    /// such as Settings, covers it and the rider sees nothing happen. Open Route
    /// closes the modal first, as stop and trip links do. Skip that and the
    /// route opens under Settings.
    @Test func `showRouteOnMap on the classic tabs closes a modal over the tabs first`() async throws {
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        stubStopsForRoute(dataLoader)
        stubClassicMap(dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        await poll(until: { application.regionsService.currentRegion != nil }, "The region never loaded")
        // `topViewController` reads the key window through the delegate.
        let delegate = ViewRouterURLDelegate()
        delegate.uiApplication = UIApplication.shared
        application.delegate = delegate

        let classicRoot = ClassicApplicationRootController(application: application)
        let window = UIWindow(windowScene: try testWindowScene())
        let previousKeyWindow = UIApplication.shared.keyWindowFromScene
        window.rootViewController = classicRoot
        window.makeKeyAndVisible()
        defer {
            // The router looks for a classic root in every window of the scene,
            // hidden or not, so a later test would find this one.
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        classicRoot.view.layoutIfNeeded()
        classicRoot.selectedIndex = ClassicApplicationRootController.Page.more.rawValue

        let settings = UINavigationController(rootViewController: UIViewController())
        classicRoot.present(settings, animated: false)
        await poll(until: { settings.viewIfLoaded?.window != nil }, "Settings never appeared")
        let top = try #require(application.topViewController)
        #expect(top.navigationController === settings)

        await application.viewRouter.showRouteOnMap(try Fixtures.createRoute(id: "1_44"), from: top)

        await poll(until: { classicRoot.presentedViewController == nil }, "Settings was left over the route")
        await poll(until: { application.mapRegionManager.searchResponse != nil }, "The route never opened")
        let selectedPage = classicRoot.selectedIndex
        let shownRouteIDs = application.mapRegionManager.searchResponse?.results.compactMap { ($0 as? Route)?.id }
        #expect(selectedPage == ClassicApplicationRootController.Page.map.rawValue)
        #expect(shownRouteIDs == ["1_44"])
        withExtendedLifetime(delegate) {}
    }

    /// What reaches the app while a modal over the tabs closes for an older request.
    enum ModalCloseInterruption: CaseIterable, Sendable {
        /// Nothing, so the page opens once the modal has closed.
        case nothing
        /// The rider asks for a page in another region, which is refused.
        case newerRequestRefused
        /// The rider switches regions.
        case regionSwitched

        /// A switch to Tampa loads its agencies and more, which `dataLoader`
        /// would otherwise fail the test on. Each gets an empty answer.
        static func answerTampa(on dataLoader: MockDataLoader) {
            let tampa = Fixtures.tampaRegion.OBABaseURL.host()
            dataLoader.mock(data: Data("{}".utf8)) { $0.url?.host() == tampa }
        }
    }

    /// The route waits for the modal over the tabs to close, and the rider can
    /// move on meanwhile. Then the older route must not open. Skip the check
    /// made once the modal has closed, and it does.
    @Test(.timeLimit(.minutes(1)), arguments: ModalCloseInterruption.allCases)
    func `A route waiting on a modal to close opens only if the rider hasn't moved on`(_ interruption: ModalCloseInterruption) async throws {
        let dataLoader = MockDataLoader(testName: "ViewRouterTests")
        stubStopsForRoute(dataLoader)
        stubClassicMap(dataLoader)
        ModalCloseInterruption.answerTampa(on: dataLoader)
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        await poll(until: { application.regionsService.currentRegion != nil }, "The region never loaded")
        // `topViewController` reads the key window through the delegate.
        let delegate = ViewRouterURLDelegate()
        delegate.uiApplication = UIApplication.shared
        application.delegate = delegate

        let classicRoot = ClassicApplicationRootController(application: application)
        let window = UIWindow(windowScene: try testWindowScene())
        let previousKeyWindow = UIApplication.shared.keyWindowFromScene
        window.rootViewController = classicRoot
        window.makeKeyAndVisible()
        defer {
            // The router looks for a classic root in every window of the scene,
            // hidden or not, so a later test would find this one.
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        classicRoot.view.layoutIfNeeded()
        classicRoot.selectedIndex = ClassicApplicationRootController.Page.more.rawValue

        let settings = UINavigationController(rootViewController: UIViewController())
        classicRoot.present(settings, animated: false)
        await poll(until: { settings.viewIfLoaded?.window != nil }, "Settings never appeared")

        application.queueOrOpenRoute(RouteDestination(regionID: 1, routeID: "1_44"), isUIReady: true)
        await application.routeOpening?.value
        // The route has loaded and waits for Settings to close.
        let isWaiting = classicRoot.presentedViewController === settings
            && classicRoot.selectedIndex == ClassicApplicationRootController.Page.more.rawValue
        try #require(isWaiting, "The route isn't waiting on the modal, so there is no window to move on in")

        switch interruption {
        case .nothing:
            break
        case .newerRequestRefused:
            application.queueOrOpenRoute(RouteDestination(regionID: 999, routeID: "999_44"), isUIReady: true)
        case .regionSwitched:
            application.regionsService.currentRegion = Fixtures.tampaRegion
        }

        await poll(until: { classicRoot.presentedViewController == nil }, "Settings never closed")
        if interruption == .nothing {
            await poll(until: { application.mapRegionManager.searchResponse != nil }, "The route never opened")
        } else {
            // The route would open from the dismissal's completion, just after.
            try await Task.sleep(for: .milliseconds(300))
        }
        // Checked apart: a route dropped only after the switch to the Map tab
        // would still have moved the rider.
        let selectedPage = classicRoot.selectedIndex
        let routeShown = application.mapRegionManager.searchResponse != nil
        if interruption == .nothing {
            #expect(selectedPage == ClassicApplicationRootController.Page.map.rawValue)
            #expect(routeShown)
        } else {
            #expect(selectedPage == ClassicApplicationRootController.Page.more.rawValue, "The rider was moved off the More tab")
            #expect(!routeShown, "The older route opened")
        }
        withExtendedLifetime(delegate) {}
    }

    /// Verifies `navigate(to: .stopDetails)` uses the supplied navigation controller context
    /// in classic mode to push the stop controller.
    @Test func `navigate to stopDetails pushes onto supplied navigation controller in classic mode`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let root = UIViewController()
        let nav = UINavigationController(rootViewController: root)

        let handled = application.viewRouter.navigate(to: .stopDetails(stopID: "1_4321"), from: root)
        #expect(handled)
        #expect(nav.viewControllers.count == 2)
    }

    /// In classic mode, a stop route's transfer context reaches the pushed stop screen.
    @Test func `navigate to stopDetails hands the transfer context to the stop screen in classic mode`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        #expect(application.userDataStore.highlightTransferTrip)

        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        let context = TransferContext(
            arrivalTime: Date(timeIntervalSince1970: 1_700_000_000),
            fromRouteShortName: "49",
            fromTripHeadsign: "Downtown Seattle Broadway",
            fromTripID: "1_40984902"
        )

        let handled = application.viewRouter.navigate(to: .stopDetails(stopID: "1_4321", transferContext: context), from: root)

        #expect(handled)
        let pushed = try #require(navigation.viewControllers.last as? StopPageViewController)
        #expect(pushed.transferContext == context)
    }

    /// In classic mode with nothing to push from, the route falls back to
    /// `pushStopFromOutside`, which has to carry the transfer context too.
    @Test func `navigate to stopDetails keeps the transfer context on the classic fallback path`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        #expect(application.userDataStore.highlightTransferTrip)

        let root = UIViewController()
        let navigation = UINavigationController(rootViewController: root)
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let delegate = TestAppDelegate()
        delegate.uiApplication = .shared
        application.delegate = delegate

        let context = TransferContext(
            arrivalTime: Date(timeIntervalSince1970: 1_700_000_000),
            fromRouteShortName: "49",
            fromTripHeadsign: "Downtown Seattle Broadway",
            fromTripID: "1_40984902"
        )

        let handled = application.viewRouter.navigate(to: .stopDetails(stopID: "1_4321", transferContext: context))

        #expect(handled)
        let pushed = try #require(navigation.viewControllers.last as? StopPageViewController)
        #expect(pushed.transferContext == context)
    }

    @Test func `openURL presents Safari only for HTTP(S), opens safe schemes, and drops blocked schemes`() throws {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: "ViewRouterTests"))
        let delegate = ViewRouterURLDelegate()
        application.delegate = delegate

        let host = UIViewController()
        let window = UIWindow(windowScene: try testWindowScene())
        window.rootViewController = host
        window.isHidden = false
        defer {
            host.dismiss(animated: false)
            window.isHidden = true
        }

        withExtendedLifetime(delegate) {
            let blockedURL = URL(string: "javascript:alert(1)")!
            application.viewRouter.openURL(blockedURL, from: host)
            application.openAgencyAlertURL(blockedURL)
            #expect(host.presentedViewController == nil)
            #expect(delegate.openedURLs.isEmpty)

            let telURL = URL(string: "tel:+12065550100")!
            application.viewRouter.openURL(telURL, from: host)
            application.openAgencyAlertURL(telURL)
            #expect(host.presentedViewController == nil)
            #expect(delegate.openedURLs == [telURL, telURL])

            let httpsURL = URL(string: "https://example.com/alerts/1")!
            application.viewRouter.openURL(httpsURL, from: host)
            #expect(host.presentedViewController is SFSafariViewController)
        }
    }
}
