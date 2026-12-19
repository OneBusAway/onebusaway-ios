//
//  MapViewControllerVisibleMapTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Route mode swaps a second map view in front of the main one, and the toolbar
/// keeps driving whichever is on screen. These tests pin down which map
/// `visibleMapView` names on each side of that swap.
@MainActor
@Suite(.serialized)
final class MapViewControllerVisibleMapTests: OBATestCase {

    private var application: Application!

    override init() async throws {
        try await super.init()
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        // The map probes for on-demand services when it settles.
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        // Moving the map makes it fetch the stops there, some time after.
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/stops-for-location") ?? false
        }
        application = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    /// Guards the trap this fix was written around: `tripPlannerMapView` is lazy
    /// and starts out `isHidden == false`, so a check against `isHidden` would
    /// name it here — and recenter would drive the invisible map behind the one
    /// the rider is looking at. Deliberately never touches `tripPlannerMapView`,
    /// so a regression that builds the map to answer the question fails too.
    @Test func `Names the main map before any trip is planned`() {
        let controller = MapViewController(application: application)

        #expect(controller.isShowingTripPlannerMap == false)
        #expect(controller.visibleMapView === application.mapRegionManager.mapView)
    }

    @Test func `Names the trip planner map in route mode`() {
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()

        controller.showTripPlannerMapView()

        #expect(controller.isShowingTripPlannerMap)
        #expect(controller.visibleMapView === controller.tripPlannerMapView)
    }

    @Test func `Names the main map again once route mode ends`() {
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()

        controller.showTripPlannerMapView()
        controller.hideTripPlannerMapView()

        #expect(controller.isShowingTripPlannerMap == false)
        #expect(controller.visibleMapView === application.mapRegionManager.mapView)
    }

    /// Closing the planner without starting a trip runs the same teardown.
    @Test func `Closing the planner without a trip leaves the rider's map where it was`() {
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()
        let mainMap = application.mapRegionManager.mapView
        mainMap.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        controller.tripPlannerMapView.frame = mainMap.frame
        mainMap.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3), latitudinalMeters: 1000, longitudinalMeters: 1000)
        controller.tripPlannerMapView.region = MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 40.7, longitude: -74.0), latitudinalMeters: 1000, longitudinalMeters: 1000)

        controller.hideTripPlannerMapView()

        #expect(abs(mainMap.region.center.latitude - 47.6) < 0.1)
    }

    /// The picker writes to the main map, which is hidden in route mode. Before
    /// #1451 the trip planner map only received `mapType` once, on the way in,
    /// so a change made mid-trip landed on a map the rider could not see.
    @Test func `A map type picked in route mode reaches the trip planner map`() {
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()
        controller.showTripPlannerMapView()

        // Premise: the pick has to be a change, or `setMapType` returns early and
        // the test proves nothing.
        #expect(controller.tripPlannerMapView.mapType != .satellite)

        controller.viewModel.setMapType(.satellite)

        #expect(controller.tripPlannerMapView.mapType == .satellite)
        #expect(application.mapRegionManager.mapView.mapType == .satellite)
    }

    /// The other half of #1451: `hideTripPlannerMapView()` used to copy the trip
    /// map's `mapType` back onto the main map, overwriting whatever the rider had
    /// picked during the trip. Ending the trip must not undo the choice.
    @Test func `Ending route mode keeps the map type picked during it`() {
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()
        controller.showTripPlannerMapView()
        controller.viewModel.setMapType(.satellite)

        controller.hideTripPlannerMapView()

        #expect(application.mapRegionManager.mapView.mapType == .satellite)
    }
}
