//
//  MapViewControllerSemiModalTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import FloatingPanel
import Foundation
import MapKit
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Tests semi-modal panel lifecycle coordination on `MapViewController`:
/// dismissing `semiModalPanel` clears tracking state, semi-modal sheets replace
/// one another instead of stacking, and launching the trip planner leaves no
/// stale `semiModalPanel` or `semiModalMapItemController` behind.
@MainActor
@Suite(.serialized)
final class MapViewControllerSemiModalTests: OBATestCase {

    private var queue: OperationQueue!
    private var application: Application!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        dataLoader.mock(data: Fixtures.loadData(file: "pugetsound-weather.json")) { request in
            request.url?.path.hasSuffix("/weather.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.hasSuffix("/stops-for-location.json") ?? false
        }
        application = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func makeHostedMapController() -> (controller: MapViewController, window: UIWindow) {
        let controller = MapViewController(application: application)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        return (controller, window)
    }

    private func makeMapItem() -> MKMapItem {
        let placemark = MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321))
        let mapItem = MKMapItem(placemark: placemark)
        mapItem.name = "Pike Place Market"
        return mapItem
    }

    private func ensureCurrentRegionLoaded() async throws -> Region {
        for _ in 0..<40 {
            if let region = application.regionsService.currentRegion {
                return region
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return try #require(application.regionsService.currentRegion)
    }

    private func showRouteSearch(on controller: MapViewController) async throws -> FloatingPanelController {
        let result = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        let request = SearchRequest(query: "44", type: .route)
        controller.mapRegionManager.searchResponse = SearchResponse(request: request, results: [result], boundingRegion: nil, error: nil)

        // The search callback presents the route panel in a main-actor task.
        for _ in 0..<40 {
            if let panel = controller.semiModalPanel,
               let routeController = panel.contentViewController as? RouteStopsViewController,
               routeController.stopsForRoute === result {
                return panel
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        let panel = try #require(controller.semiModalPanel)
        let routeController = try #require(panel.contentViewController as? RouteStopsViewController)
        try #require(routeController.stopsForRoute === result)
        return panel
    }

    @Test func `Dismissing semiModalPanel clears panel reference and rider activity state`() throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        let childController = UIViewController()
        controller.showSemiModalPanel(childController: childController)

        let panel = try #require(controller.semiModalPanel)
        #expect(controller.isShowingRiderActivityPanel)
        #expect(controller.hasSemiModalPanelPresented)

        controller.dismissModalController(childController)

        #expect(controller.semiModalPanel == nil)
        #expect(panel.state == .hidden)
        #expect(!controller.isShowingRiderActivityPanel)
        #expect(!controller.hasSemiModalPanelPresented)
    }

    /// The UIKit list was `Scrollable`, so a flick at the half detent expanded the
    /// panel. The SwiftUI list is followed the same way.
    @Test func `The route panel follows its list's scrolling`() async throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        let panel = try await showRouteSearch(on: controller)
        let routeController = try #require(panel.contentViewController as? RouteStopsViewController)

        await poll(until: { panel.trackingScrollView != nil }, "The panel never tracked the route list")
        let list = routeController.hostingController.view.nearestDescendantScrollView()
        #expect(list is UICollectionView)
        #expect(panel.trackingScrollView === list)
    }

    @Test func `Closing the route panel clears the search after the active result changes`() async throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        let panel = try await showRouteSearch(on: controller)
        let routeController = try #require(panel.contentViewController as? RouteStopsViewController)
        let mapItem = makeMapItem()
        let request = SearchRequest(query: "Pike Place Market", type: .address)
        let response = SearchResponse(request: request, results: [mapItem], boundingRegion: nil, error: nil)
        controller.mapRegionManager.searchResponse = response

        controller.dismissModalController(routeController)

        #expect(controller.semiModalPanel == nil)
        #expect(controller.mapRegionManager.searchResponse == nil)
    }

    @Test func `Presenting a map item dismisses the route panel and clears its search`() async throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        let initialPanel = try await showRouteSearch(on: controller)
        try #require(controller.mapRegionManager.searchResponse != nil)

        controller.displayMapItemController(makeMapItem())

        #expect(controller.semiModalPanel == nil)
        #expect(controller.mapRegionManager.searchResponse == nil)
        #expect(initialPanel.state == .hidden)
        #expect(controller.semiModalMapItemController != nil)
        #expect(controller.isShowingRiderActivityPanel)
    }

    @Test func `Replacing the route panel preserves the new place search`() async throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        let initialPanel = try await showRouteSearch(on: controller)
        let routeController = try #require(initialPanel.contentViewController as? RouteStopsViewController)
        let routeStops = routeController.stopsForRoute
        let routePolylines = routeStops.polylines
        let routeStopAnnotations = routeStops.stops ?? []

        let mapItem = makeMapItem()
        let request = SearchRequest(query: "Pike Place Market", type: .address)
        let response = SearchResponse(request: request, results: [mapItem], boundingRegion: nil, error: nil)
        controller.mapRegionManager.searchResponse = response

        // Exercise panel replacement before the manager clears the place search on the next run loop.
        controller.displayMapItemController(mapItem)

        let mapView = controller.mapRegionManager.mapView
        let coordinate = mapItem.placemark.coordinate
        #expect(controller.semiModalPanel == nil)
        #expect(controller.mapRegionManager.searchResponse === response)
        #expect(mapView.annotations.contains {
            $0 is MKPlacemark && $0.coordinate.latitude == coordinate.latitude && $0.coordinate.longitude == coordinate.longitude
        })
        #expect(!mapView.overlays.contains(where: { overlay in routePolylines.contains { $0 === overlay } }))
        #expect(!mapView.annotations.contains(where: { annotation in routeStopAnnotations.contains { $0 === annotation } }))
    }

    @Test func `Replacing the route panel preserves a newer route search`() async throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        let firstPanel = try await showRouteSearch(on: controller)
        let secondPanel = try await showRouteSearch(on: controller)
        let routeController = try #require(secondPanel.contentViewController as? RouteStopsViewController)
        let activeRoute = controller.mapRegionManager.searchResponse?.results.first as? StopsForRoute

        #expect(firstPanel.state == .hidden)
        #expect(activeRoute === routeController.stopsForRoute)
    }

    @Test func `Presenting semiModalPanel dismisses an active map item controller`() throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        controller.displayMapItemController(makeMapItem())
        let initialItemPanel = try #require(controller.semiModalMapItemController)

        controller.showSemiModalPanel(childController: UIViewController())

        #expect(controller.semiModalMapItemController == nil)
        #expect(initialItemPanel.state == .hidden)
        #expect(controller.semiModalPanel != nil)
        #expect(controller.isShowingRiderActivityPanel)
    }

    @Test func `Showing the trip planner dismisses the route panel and clears its search`() async throws {
        let region = try await ensureCurrentRegionLoaded()
        try #require(region.supportsOTP)
        try #require(application.userDataStore.isTripPlanningEnabled(for: region))

        let (controller, window) = makeHostedMapController()
        defer {
            controller.dismissTripPlannerController()
            window.isHidden = true
        }

        let initialPanel = try await showRouteSearch(on: controller)

        controller.showTripPlanner(destination: makeMapItem())

        let plannerPanel = try #require(controller.semiModalTripPlannerController)
        #expect(controller.semiModalPanel == nil)
        #expect(controller.semiModalMapItemController == nil)
        #expect(controller.mapRegionManager.searchResponse == nil)
        #expect(initialPanel.state == .hidden)
        #expect(plannerPanel.state != .hidden)
    }

    @Test func `Planning trip from map item replaces panel with trip planner`() async throws {
        let region = try await ensureCurrentRegionLoaded()
        try #require(region.supportsOTP)
        try #require(application.userDataStore.isTripPlanningEnabled(for: region))

        let (controller, window) = makeHostedMapController()
        defer {
            controller.dismissTripPlannerController()
            window.isHidden = true
        }

        controller.displayMapItemController(makeMapItem())
        let itemPanel = try #require(controller.semiModalMapItemController)
        let itemVC = try #require(itemPanel.contentViewController as? MapItemViewController)
        itemVC.loadViewIfNeeded()

        let viewModel = try #require(itemVC.viewModel)
        viewModel.planTrip()

        let plannerPanel = try #require(controller.semiModalTripPlannerController)
        #expect(controller.semiModalMapItemController == nil)
        #expect(controller.semiModalPanel == nil)
        #expect(itemPanel.state == .hidden)
        #expect(plannerPanel.state != .hidden)
    }

    // MARK: - VoiceOver over covered panels (#2329)

    /// A covered panel stays in the hierarchy, where VoiceOver and Speak Screen read
    /// it in place of the panel on screen. #2548 fixed this for the stop sheet only.
    @Test func `Semi-modal panels hide the search panel from VoiceOver until dismissed`() throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }
        #expect(!controller.floatingPanel.view.accessibilityElementsHidden)

        controller.displayMapItemController(makeMapItem())
        #expect(controller.floatingPanel.view.accessibilityElementsHidden, "place details")

        controller.dismissExistingMapItemController(animated: false)
        #expect(!controller.floatingPanel.view.accessibilityElementsHidden)

        controller.showSemiModalPanel(childController: UIViewController())
        #expect(controller.floatingPanel.view.accessibilityElementsHidden, "route stops")

        controller.dismissExistingSemiModalPanel(animated: false)
        #expect(!controller.floatingPanel.view.accessibilityElementsHidden)
    }

    /// Route stops opens over search results without collapsing them, so the top of
    /// the list stays drawn above it and must stay reachable.
    @Test func `A semi-modal panel over an expanded search panel leaves it to VoiceOver until it collapses`() throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        controller.floatingPanel.move(to: .full, animated: false)
        controller.showSemiModalPanel(childController: UIViewController())
        #expect(!controller.floatingPanel.view.accessibilityElementsHidden)

        controller.floatingPanel.move(to: .tip, animated: false)
        #expect(controller.floatingPanel.view.accessibilityElementsHidden)
    }

    @Test func `The trip planner hides the search panel from VoiceOver until dismissed`() async throws {
        let region = try await ensureCurrentRegionLoaded()
        try #require(region.supportsOTP)
        try #require(application.userDataStore.isTripPlanningEnabled(for: region))

        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        controller.showTripPlanner(destination: makeMapItem())
        #expect(controller.floatingPanel.view.accessibilityElementsHidden)

        controller.dismissTripPlannerController()
        #expect(!controller.floatingPanel.view.accessibilityElementsHidden)
    }
}
