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

    @Test func `Presenting map item controller dismisses an active semiModalPanel`() throws {
        let (controller, window) = makeHostedMapController()
        defer { window.isHidden = true }

        controller.showSemiModalPanel(childController: UIViewController())
        let initialPanel = try #require(controller.semiModalPanel)

        controller.displayMapItemController(makeMapItem())

        #expect(controller.semiModalPanel == nil)
        #expect(initialPanel.state == .hidden)
        #expect(controller.semiModalMapItemController != nil)
        #expect(controller.isShowingRiderActivityPanel)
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

    @Test func `Showing trip planner dismisses lingering semiModalPanel without moving planner to tip`() async throws {
        let region = try await ensureCurrentRegionLoaded()
        try #require(region.supportsOTP)
        try #require(application.userDataStore.isTripPlanningEnabled(for: region))

        let (controller, window) = makeHostedMapController()
        defer {
            controller.dismissTripPlannerController()
            window.isHidden = true
        }

        controller.showSemiModalPanel(childController: UIViewController())
        let initialPanel = try #require(controller.semiModalPanel)

        controller.showTripPlanner(destination: makeMapItem())

        let plannerPanel = try #require(controller.semiModalTripPlannerController)
        #expect(controller.semiModalPanel == nil)
        #expect(controller.semiModalMapItemController == nil)
        #expect(initialPanel.state == .hidden)
        #expect(plannerPanel.state != .tip)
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
        #expect(plannerPanel.state != .tip)
        #expect(plannerPanel.state != .hidden)
    }
}
