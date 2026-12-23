//
//  StopTripPlannerActionTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import UIKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Gates the stop-page "Directions to/from Here" affordances on OTP availability
/// and the per-region trip-planning preference.
@MainActor
@Suite(.serialized)
final class StopTripPlannerActionTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `isAvailable is true when OTP is running and trip planning is enabled`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let maybeRegion = await waitForRegion(application)
        let region = try #require(maybeRegion)

        #expect(region.supportsOTP)
        #expect(application.features.tripPlanning == .running)
        #expect(application.userDataStore.isTripPlanningEnabled(for: region))
        #expect(StopTripPlannerAction.isAvailable(application: application))
        // Tests construct `Application` without a classic tab root, so the
        // stop-page rows stay hidden — same as experimental map-panel mode.
        #expect(!StopTripPlannerAction.canPresent(application: application))
    }

    @Test func `isAvailable is false when trip planning is disabled for the region`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let maybeRegion = await waitForRegion(application)
        let region = try #require(maybeRegion)

        application.userDataStore.setTripPlanningEnabled(false, for: region)

        #expect(application.features.tripPlanning == .running)
        #expect(!StopTripPlannerAction.isAvailable(application: application))
        #expect(!StopTripPlannerAction.canPresent(application: application))
    }

    @Test func `isAvailable is false when the region has no OTP`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        // Seed a non-OTP region before Application init so RegionsService loads it.
        userDefaults.set(2, forKey: "OBACurrentRegionIdentifierUserDefaultsKey") // MTA New York — no OTP
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: URL(string: "https://bustime.mta.info/")!)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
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
            dataLoader: dataLoader
        )
        let application = Application(config: config)
        let maybeRegion = await waitForRegion(application)
        let region = try #require(maybeRegion)

        #expect(!region.supportsOTP)
        #expect(application.features.tripPlanning == .off)
        #expect(!StopTripPlannerAction.isAvailable(application: application))
        #expect(!StopTripPlannerAction.canPresent(application: application))
    }

    /// A map-pin stop is a FloatingPanel on the map, not a nav push. `popToRoot`
    /// leaves that sheet up and keeps the tab bar hidden (#883).
    @Test func `present dismisses the map-pin stop sheet before the trip planner`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForLocation(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        // The map fetches the weather when it appears. It can land after this test
        // has returned, and unstubbed it takes the whole test run down with it.
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let region = try #require(await waitForRegion(application))
        #expect(region.supportsOTP)

        let root = ClassicApplicationRootController(application: application)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root
        window.makeKeyAndVisible()
        root.view.layoutIfNeeded()

        let map = root.mapController
        #expect(StopTripPlannerAction.canPresent(application: application))

        map.stopSheet.present(UIViewController(), from: map, onDismiss: {})
        #expect(map.stopSheet.isPresenting)
        for _ in 0..<20 {
            if root.isTabBarHidden { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(root.isTabBarHidden)

        let stop = try #require(Fixtures.loadSomeStops().first)
        StopTripPlannerAction.present(.directionsToStop, stop: stop, application: application)

        #expect(!map.stopSheet.isPresenting)
        #expect(!root.isTabBarHidden)

        window.isHidden = true
    }

    /// Plan Trip opens the planner through the router. The classic layout has
    /// no planner route of its own, so the router hands it to `present`.
    @Test func `navigate to the trip planner on the classic map opens the planner with the request's destination`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForLocation(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        _ = try #require(await waitForRegion(application))

        let root = ClassicApplicationRootController(application: application)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        root.view.layoutIfNeeded()
        root.navigate(to: .more)

        let map = root.mapController
        let destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.609421, longitude: -122.34219)))
        destination.name = "Pike Place Market"

        let handled = application.viewRouter.navigate(to: .tripPlanner(TripPlannerRequest(destination: destination)), from: root, popToRootFirst: true)

        let selectedPage = root.selectedIndex
        let plannerOpen = map.tripPlannerHostingController != nil
        #expect(handled)
        #expect(selectedPage == ClassicApplicationRootController.Page.map.rawValue)
        #expect(plannerOpen)
    }

    /// The classic planner is a panel on the Map tab, so a modal over the tabs,
    /// such as Settings, covers it and the rider sees nothing happen. Plan Trip
    /// closes the modal first, as stop and trip links do. Skip that and the
    /// planner opens under Settings.
    @Test func `navigate to the trip planner on the classic map closes a modal over the tabs first`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForLocation(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        _ = try #require(await waitForRegion(application))
        // `topViewController` reads the key window through the delegate.
        let delegate = TestAppDelegate()
        delegate.uiApplication = UIApplication.shared
        application.delegate = delegate

        let root = ClassicApplicationRootController(application: application)
        let window = UIWindow(windowScene: try testWindowScene())
        let previousKeyWindow = UIApplication.shared.keyWindowFromScene
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            // The router looks for a classic root in every window of the scene,
            // hidden or not, so a later test would find this one.
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        root.view.layoutIfNeeded()
        root.navigate(to: .more)

        let settings = UINavigationController(rootViewController: UIViewController())
        root.present(settings, animated: false)
        await poll(until: { settings.viewIfLoaded?.window != nil }, "Settings never appeared")
        let top = try #require(application.topViewController)
        #expect(top.navigationController === settings)

        let map = root.mapController
        let destination = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.609421, longitude: -122.34219)))
        let handled = application.viewRouter.navigate(to: .tripPlanner(TripPlannerRequest(destination: destination)), from: top, popToRootFirst: true)

        #expect(handled)
        await poll(until: { root.presentedViewController == nil }, "Settings was left over the planner")
        await poll(until: { map.tripPlannerHostingController != nil }, "The planner never opened")
        let selectedPage = root.selectedIndex
        #expect(selectedPage == ClassicApplicationRootController.Page.map.rawValue)
        withExtendedLifetime(delegate) {}
    }

    /// The planner waits for the modal over the tabs to close, and the rider
    /// can move on meanwhile. Then the older planner must not open. Skip the
    /// check made once the modal has closed, and it does.
    @Test(.timeLimit(.minutes(1)), arguments: ViewRouterTests.ModalCloseInterruption.allCases)
    func `A planner waiting on a modal to close opens only if the rider hasn't moved on`(_ interruption: ViewRouterTests.ModalCloseInterruption) async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForLocation(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        ViewRouterTests.ModalCloseInterruption.answerTampa(on: dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        _ = try #require(await waitForRegion(application))
        // `topViewController` reads the key window through the delegate.
        let delegate = TestAppDelegate()
        delegate.uiApplication = UIApplication.shared
        application.delegate = delegate

        let root = ClassicApplicationRootController(application: application)
        let window = UIWindow(windowScene: try testWindowScene())
        let previousKeyWindow = UIApplication.shared.keyWindowFromScene
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            // The router looks for a classic root in every window of the scene,
            // hidden or not, so a later test would find this one.
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        root.view.layoutIfNeeded()
        root.navigate(to: .more)

        let settings = UINavigationController(rootViewController: UIViewController())
        root.present(settings, animated: false)
        await poll(until: { settings.viewIfLoaded?.window != nil }, "Settings never appeared")

        let map = root.mapController
        application.queueOrPlanTrip(.place(regionID: 1, name: "Pike Place", coordinate: .init(latitude: 47.609421, longitude: -122.34219)), isUIReady: true)
        await application.tripPlannerOpening?.value
        // The request has resolved and waits for Settings to close.
        let isWaiting = root.presentedViewController === settings && map.tripPlannerHostingController == nil
        try #require(isWaiting, "The planner isn't waiting on the modal, so there is no window to move on in")

        switch interruption {
        case .nothing:
            break
        case .newerRequestRefused:
            application.queueOrPlanTrip(.place(regionID: 999, name: "Elsewhere", coordinate: .init(latitude: 40.0, longitude: -74.0)), isUIReady: true)
        case .regionSwitched:
            application.regionsService.currentRegion = Fixtures.tampaRegion
        }

        await poll(until: { root.presentedViewController == nil }, "Settings never closed")
        if interruption == .nothing {
            await poll(until: { map.tripPlannerHostingController != nil }, "The planner never opened")
        } else {
            // The planner would open from the dismissal's completion, just after.
            try await Task.sleep(for: .milliseconds(300))
        }
        // Checked apart: a planner dropped only after the switch to the Map tab
        // would still have moved the rider.
        let selectedPage = root.selectedIndex
        let plannerOpen = map.tripPlannerHostingController != nil
        if interruption == .nothing {
            #expect(selectedPage == ClassicApplicationRootController.Page.map.rawValue)
            #expect(plannerOpen)
        } else {
            #expect(selectedPage == ClassicApplicationRootController.Page.more.rawValue, "The rider was moved off the More tab")
            #expect(!plannerOpen, "The older planner opened")
        }
        withExtendedLifetime(delegate) {}
    }

    /// Which request reaches the app first while a modal over the tabs closes.
    enum RequestOrder: CaseIterable, Sendable {
        case routeThenPlanner
        case plannerThenRoute
    }

    /// Open Route and Plan Trip can both wait on the same modal to close. The
    /// newest request wins, whichever kind it is: the older one must not open
    /// once the modal has closed.
    @Test(.timeLimit(.minutes(1)), arguments: RequestOrder.allCases)
    func `Of a route and a planner waiting on a modal to close, only the newest opens`(_ order: RequestOrder) async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForLocation(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.contains("/weather.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_route_1_44.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/") ?? false
        }
        Fixtures.stubTripsForRoute(dataLoader: dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        _ = try #require(await waitForRegion(application))
        // `topViewController` reads the key window through the delegate.
        let delegate = TestAppDelegate()
        delegate.uiApplication = UIApplication.shared
        application.delegate = delegate

        let root = ClassicApplicationRootController(application: application)
        let window = UIWindow(windowScene: try testWindowScene())
        let previousKeyWindow = UIApplication.shared.keyWindowFromScene
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            // The router looks for a classic root in every window of the scene,
            // hidden or not, so a later test would find this one.
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        root.view.layoutIfNeeded()
        root.navigate(to: .more)

        let settings = UINavigationController(rootViewController: UIViewController())
        root.present(settings, animated: false)
        await poll(until: { settings.viewIfLoaded?.window != nil }, "Settings never appeared")

        let map = root.mapController
        let route = RouteDestination(regionID: 1, routeID: "1_44")
        let trip = TripDestination.place(regionID: 1, name: "Pike Place", coordinate: .init(latitude: 47.609421, longitude: -122.34219))
        switch order {
        case .routeThenPlanner:
            application.queueOrOpenRoute(route, isUIReady: true)
            await application.routeOpening?.value
            application.queueOrPlanTrip(trip, isUIReady: true)
            await application.tripPlannerOpening?.value
        case .plannerThenRoute:
            application.queueOrPlanTrip(trip, isUIReady: true)
            await application.tripPlannerOpening?.value
            application.queueOrOpenRoute(route, isUIReady: true)
            await application.routeOpening?.value
        }

        await poll(until: { root.presentedViewController == nil }, "Settings never closed")
        switch order {
        case .routeThenPlanner:
            await poll(until: { map.tripPlannerHostingController != nil }, "The planner never opened")
        case .plannerThenRoute:
            await poll(until: { application.mapRegionManager.searchResponse != nil }, "The route never opened")
        }
        // The older request would open from the dismissal's completion too.
        try await Task.sleep(for: .milliseconds(300))

        let selectedPage = root.selectedIndex
        let plannerOpen = map.tripPlannerHostingController != nil
        // The map swaps the route for its stops once they load.
        let shownRouteIDs = application.mapRegionManager.searchResponse?.results.compactMap {
            ($0 as? Route)?.id ?? ($0 as? StopsForRoute)?.route?.id
        }
        #expect(selectedPage == ClassicApplicationRootController.Page.map.rawValue)
        #expect(plannerOpen == (order == .routeThenPlanner), "Only the newest request opens")
        #expect(shownRouteIDs == (order == .plannerThenRoute ? ["1_44"] : nil), "Only the newest request opens")
        withExtendedLifetime(delegate) {}
    }

    /// `present` now takes the request these build, so they must not change.
    @Test func `Directions to and from a stop build the same requests as before`() throws {
        let stop = try #require(Fixtures.loadSomeStops().first)

        let toStop = StopTripPlannerAction.directionsToStop.request(stop: stop, mode: .walk)
        let fromStop = StopTripPlannerAction.directionsFromStop.request(stop: stop, mode: nil)

        #expect(toStop.origin == nil)
        #expect(toStop.destination?.name == stop.title)
        #expect(toStop.destination?.placemark.coordinate.latitude == stop.coordinate.latitude)
        #expect(toStop.transportMode == .walk)
        #expect(fromStop.origin?.name == stop.title)
        #expect(fromStop.destination == nil)
        #expect(fromStop.transportMode == nil)
    }

    private func stubStopsForLocation(dataLoader: MockDataLoader) {
        dataLoader.mock(
            url: URL(string: "https://api.pugetsound.onebusaway.org/api/where/stops-for-location.json")!,
            with: Fixtures.loadData(file: "stops_for_location_seattle.json")
        )
    }

    /// `buildApplication` selects the region with `fixedRegionName`, and the no-OTP
    /// test seeds `OBACurrentRegionIdentifierUserDefaultsKey` instead; either way,
    /// poll briefly in case regions load finishes after construction.
    private func waitForRegion(_ application: Application) async -> Region? {
        for _ in 0..<40 {
            if let region = application.regionsService.currentRegion {
                return region
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return application.regionsService.currentRegion
    }
}
