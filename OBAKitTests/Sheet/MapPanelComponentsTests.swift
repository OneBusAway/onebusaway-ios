//
//  MapPanelComponentsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import SwiftUI
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Unit tests covering the components extracted from `MapPanelRootView`:
/// selection routing, overlay placement state, sheet presentation helpers,
/// and camera driver defaults.
@MainActor
@Suite(.serialized)
final class MapPanelComponentsTests: OBATestCase {
    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func makeSelectionHandler(
        application: Application,
        coordinator: SheetCoordinator<AppSheetRoute>,
        tripPlannerDisplay: TripPlannerMapDisplayModel = TripPlannerMapDisplayModel(),
        searchDisplay: MapSearchDisplayModel = MapSearchDisplayModel()
    ) -> MapSelectionHandler {
        let shapeCache = ShapeCache { _ in "" }
        let stopFocusDisplay = StopFocusMapDisplayModel(
            shapeCache: shapeCache,
            formatters: application.formatters
        )
        return MapSelectionHandler(
            application: application,
            coordinator: coordinator,
            layersModel: MapPanelLayersModel(application: application),
            probeController: OnDemandProbeController.make(application: application),
            tripPlannerDisplay: tripPlannerDisplay,
            searchDisplay: searchDisplay,
            stopFocusDisplay: stopFocusDisplay
        )
    }

    // MARK: - MapSelectionHandler

    @Test func `Selecting a stop pushes stopDetails onto the sheet coordinator`() {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let handler = makeSelectionHandler(application: application, coordinator: coordinator)

        handler.handle(.stop("1_10020"))

        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: "1_10020")])
    }

    @Test func `Selecting a trip planner annotation forwards identifier without pushing a sheet`() {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let tripPlannerDisplay = TripPlannerMapDisplayModel()
        var forwardedIdentifier: String?
        tripPlannerDisplay.onAnnotationSelected { forwardedIdentifier = $0 }

        let handler = makeSelectionHandler(
            application: application,
            coordinator: coordinator,
            tripPlannerDisplay: tripPlannerDisplay
        )

        handler.handle(.tripPlannerAnnotation("leg_pin_42"))

        #expect(forwardedIdentifier == "leg_pin_42")
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    @Test func `Selecting a missing rental cluster is a no-op`() {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let handler = makeSelectionHandler(application: application, coordinator: coordinator)

        handler.handle(.rentalCluster("nonexistent_cluster"))

        #expect(coordinator.stackedRoutes.isEmpty)
    }

    @Test func `Dropping a pin pops existing sheets, displays the item, and pushes mapItem route`() {
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        coordinator.push(.stopDetails(stopID: "1_10020"))
        let searchDisplay = MapSearchDisplayModel()
        let handler = makeSelectionHandler(
            application: application,
            coordinator: coordinator,
            searchDisplay: searchDisplay
        )

        let coordinate = CLLocationCoordinate2D(latitude: 47.6101, longitude: -122.3421)
        handler.dropPin(at: coordinate)

        #expect(coordinator.stackedRoutes.count == 1)
        if case .mapItem(let item) = coordinator.stackedRoutes.first {
            #expect(item.placemark.coordinate.latitude == coordinate.latitude)
            #expect(item.placemark.coordinate.longitude == coordinate.longitude)
        } else {
            Issue.record("Expected .mapItem route at top of stack")
        }

        if case .mapItem = searchDisplay.display {} else {
            Issue.record("Expected searchDisplay to show .mapItem")
        }
    }

    // MARK: - MapOverlayControlsView state helpers

    @Test func `Trip suggestion lift applies only in compact width when card has positive height`() {
        #expect(
            MapOverlayControlsView.tripSuggestionLift(horizontalSizeClass: .compact, tripSuggestionHeight: 60)
                == 60 + ThemeMetrics.padding
        )
        #expect(
            MapOverlayControlsView.tripSuggestionLift(horizontalSizeClass: .regular, tripSuggestionHeight: 60)
                == 0
        )
        #expect(
            MapOverlayControlsView.tripSuggestionLift(horizontalSizeClass: .compact, tripSuggestionHeight: 0)
                == 0
        )
    }

    @Test func `Trip suggestion is active only in active foreground over empty home stack`() {
        #expect(MapOverlayControlsView.isTripSuggestionActive(
            scenePhase: .active,
            currentRoute: .home,
            stackedRoutes: []
        ))
        #expect(!MapOverlayControlsView.isTripSuggestionActive(
            scenePhase: .background,
            currentRoute: .home,
            stackedRoutes: []
        ))
        #expect(!MapOverlayControlsView.isTripSuggestionActive(
            scenePhase: .active,
            currentRoute: .more,
            stackedRoutes: []
        ))
        #expect(!MapOverlayControlsView.isTripSuggestionActive(
            scenePhase: .active,
            currentRoute: .home,
            stackedRoutes: [.stopDetails(stopID: "1_10020")]
        ))
    }

    @Test func `Controls dock offset lifts controls when dock floats above base sheet`() {
        #expect(
            MapOverlayControlsView.controlsDockOffset(dockOpacity: nil, dockHeight: 88)
                == 88 + OnDemandDockPlacement.gap
        )
        #expect(MapOverlayControlsView.controlsDockOffset(dockOpacity: nil, dockHeight: 0) == 0)
        #expect(MapOverlayControlsView.controlsDockOffset(dockOpacity: 1, dockHeight: 88) == 0)
    }

    // MARK: - MapSheetPresentationHost helpers

    @Test func `Toolbar opacity fades across the fade band up to halfScreenHeight`() {
        let halfScreen: CGFloat = 400
        #expect(MapSheetPresentationHost.toolbarOpacity(sheetHeight: 200, halfScreenHeight: halfScreen) == 1)
        #expect(MapSheetPresentationHost.toolbarOpacity(sheetHeight: 350, halfScreenHeight: halfScreen) == 1)
        #expect(MapSheetPresentationHost.toolbarOpacity(sheetHeight: 375, halfScreenHeight: halfScreen) == 0.5)
        #expect(MapSheetPresentationHost.toolbarOpacity(sheetHeight: 400, halfScreenHeight: halfScreen) == 0)
        #expect(MapSheetPresentationHost.toolbarOpacity(sheetHeight: 450, halfScreenHeight: halfScreen) == 0)
    }

    @Test func `Toolbar animation duration clamps between 0 and 0.3 seconds`() {
        #expect(MapSheetPresentationHost.toolbarAnimationDuration(oldHeight: 100, newHeight: 100) == 0)
        #expect(MapSheetPresentationHost.toolbarAnimationDuration(oldHeight: 100, newHeight: 120) == 0.2)
        #expect(MapSheetPresentationHost.toolbarAnimationDuration(oldHeight: 100, newHeight: 400) == 0.3)
    }

    @Test func `On-demand stack predicates detect picker presence`() {
        let planner = AppSheetRoute.tripPlanner(TripPlannerRequest(origin: nil, destination: nil))
        #expect(!MapSheetPresentationHost.isOnDemandPickerShown(in: [.home, planner]))
        #expect(!MapSheetPresentationHost.isOnDemandDetailShown(in: [.home, planner]))
        #expect(!MapPanelRootView.isOnDemandPickerShown(in: [.home]))
        #expect(!MapPanelRootView.isOnDemandDetailShown(in: [.home]))
    }

    // MARK: - MapPanelCameraDriver

    @Test func `Initial camera position frames region service rect when no user location is set`() {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let position = MapPanelCameraDriver.initialCameraPosition(application: application)
        #expect(!position.followsUserLocation)
    }

    // MARK: - MapPanelCameraCoordinator

    /// OTPKit frames the same leg or trip again after the rider has moved the map.
    /// Nothing but the request may be needed for the view to notice: in this host, a
    /// camera settle doesn't redraw it.
    @Test func `The trip planner can ask for the same place again and again`() async throws {
        let camera = try hostCameraCoordinator()
        let region = MKCoordinateRegion(center: TestData.mockSeattleLocation.coordinate, latitudinalMeters: 1000, longitudinalMeters: 1000)

        for request in 1...3 {
            let moves = camera.moves
            camera.factory.tripPlannerMapDisplayModel.setRegion(region, animated: true)
            await poll(until: { camera.redraw(); return camera.moves > moves }, "request \(request) never moved the map")
            #expect(camera.moves == moves + 1)
            #expect(camera.factory.tripPlannerMapDisplayModel.cameraRequest == nil)
        }
    }

    @Test func `A search can ask for the same place again and again`() async throws {
        let camera = try hostCameraCoordinator()

        for request in 1...3 {
            let moves = camera.moves
            camera.factory.searchDisplayModel.focus(coordinate: TestData.mockSeattleLocation.coordinate)
            await poll(until: { camera.redraw(); return camera.moves > moves }, "request \(request) never moved the map")
            #expect(camera.moves == moves + 1)
            #expect(camera.factory.searchDisplayModel.cameraTarget == nil)
        }
    }

    /// Hosts the coordinator alone, with the models a real panel gives it. The driver
    /// has no map size, so the launch recenter can't move the camera too.
    private func hostCameraCoordinator() throws -> HostedCameraCoordinator {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        // Starting the map loads things this test has no use for.
        dataLoader.mock(data: Data(), statusCode: 404) { _ in true }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let panel = MapPanelRootController(application: application)
        return try HostedCameraCoordinator(panel: panel, factory: #require(panel.factory), scene: testWindowScene())
    }
}

/// A window showing only `MapPanelCameraCoordinator`, counting the camera moves it makes.
@MainActor
private final class HostedCameraCoordinator {
    let factory: AppSheetViewFactory
    private(set) var moves = 0
    /// Kept because the panel's own view holds the factory.
    private let panel: MapPanelRootController
    private let window: UIWindow

    init(panel: MapPanelRootController, factory: AppSheetViewFactory, scene: UIWindowScene) {
        self.panel = panel
        self.factory = factory
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)

        let driver = MapPanelCameraDriver(
            application: factory.application,
            mapViewModel: factory.mapViewModel,
            viewportRecorder: MapViewportRecorder(application: factory.application),
            mapSize: .zero,
            visibleRegion: nil,
            pillHeight: 0,
            halfScreenHeight: 350,
            reduceMotion: true,
            cameraPosition: Binding(get: { .automatic }, set: { [weak self] in self?.record($0) })
        )
        window.rootViewController = UIHostingController(rootView: Color.clear.modifier(MapPanelCameraCoordinator(
            application: factory.application,
            factory: factory,
            coordinator: factory.coordinator,
            mapViewModel: factory.mapViewModel,
            searchDisplay: factory.searchDisplayModel,
            stopsObserver: factory.stopsObserver,
            tripPlannerDisplay: factory.tripPlannerMapDisplayModel,
            tripFocusDisplay: factory.tripFocusMapDisplayModel,
            stopFocusDisplay: factory.stopFocusMapDisplayModel,
            driver: driver
        )))
        window.isHidden = false
        redraw()
    }

    isolated deinit {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Both tests ask for a region; a region change in the background frames a rect.
    private func record(_ position: MapCameraPosition) {
        if position.region != nil { moves += 1 }
    }

    /// Runs the view's pending update, which a scene in the background may put off.
    func redraw() {
        window.rootViewController?.view.setNeedsLayout()
        window.layoutIfNeeded()
    }
}
