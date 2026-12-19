//
//  MapRegionManagerCoordinatorDeinitTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Verifies that `MapRegionManager` and its four extracted coordinators
/// (`MapCameraCoordinator`, `MapSelectionCoordinator`, `MapOverlayManager`,
/// and `MapAnnotationAdapter`) deallocate cleanly without retain cycles.
@MainActor
@Suite(.serialized)
final class MapRegionManagerCoordinatorDeinitTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `Manager and all coordinators deallocate cleanly without retain cycles`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let stop = try #require(Fixtures.loadSomeStops().first)

        weak var weakManager: MapRegionManager?
        weak var weakCamera: MapCameraCoordinator?
        weak var weakSelection: MapSelectionCoordinator?
        weak var weakOverlay: MapOverlayManager?
        weak var weakAnnotation: MapAnnotationAdapter?

        do {
            let manager = MapRegionManager(application: application)
            weakManager = manager
            weakCamera = manager.cameraCoordinator
            weakSelection = manager.selectionCoordinator
            weakOverlay = manager.overlayManager
            weakAnnotation = manager.annotationAdapter

            // Exercise cross-coordinator paths (layers, camera, selection, annotation provisioning, alerts).
            manager.registerMapLayer(StopsMapLayer(manager: manager))
            manager.mapViewShowsPointsOfInterest = false
            manager.stopSheetSelection = stop.id
            _ = manager.mapView(manager.mapView, viewFor: stop)
            manager.mapView(manager.mapView, regionDidChangeAnimated: false)
            manager.agencyAlertsUpdated()
            manager.stopSheetSelection = nil
        }

        await poll(
            until: {
                weakManager == nil
                    && weakCamera == nil
                    && weakSelection == nil
                    && weakOverlay == nil
                    && weakAnnotation == nil
            },
            "MapRegionManager or one of its coordinators leaked after leaving scope"
        )

        #expect(weakManager == nil)
        #expect(weakCamera == nil)
        #expect(weakSelection == nil)
        #expect(weakOverlay == nil)
        #expect(weakAnnotation == nil)
    }

    @Test func `Manager and coordinators deallocate while debounce timer and scheduled stops request are pending`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let region = MKCoordinateRegion(
            center: TestData.mockSeattleLocation.coordinate,
            latitudinalMeters: 5_000,
            longitudinalMeters: 5_000
        )

        weak var weakManager: MapRegionManager?
        weak var weakCamera: MapCameraCoordinator?
        weak var weakSelection: MapSelectionCoordinator?
        weak var weakOverlay: MapOverlayManager?
        weak var weakAnnotation: MapAnnotationAdapter?

        do {
            let manager = MapRegionManager(application: application)
            weakManager = manager
            weakCamera = manager.cameraCoordinator
            weakSelection = manager.selectionCoordinator
            weakOverlay = manager.overlayManager
            weakAnnotation = manager.annotationAdapter

            manager.mapView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            manager.mapView.visibleMapRect = MKMapRect(
                origin: MKMapPoint(TestData.mockSeattleLocation.coordinate),
                size: MKMapSize(width: 10_000, height: 10_000)
            )
            manager.mapView(manager.mapView, regionDidChangeAnimated: false)
            manager.scheduleStopsRequest(in: region)
        }

        await poll(
            until: {
                weakManager == nil
                    && weakCamera == nil
                    && weakSelection == nil
                    && weakOverlay == nil
                    && weakAnnotation == nil
            },
            "MapRegionManager or a coordinator was retained by a pending timer or stops request"
        )

        #expect(weakManager == nil)
        #expect(weakCamera == nil)
        #expect(weakSelection == nil)
        #expect(weakOverlay == nil)
        #expect(weakAnnotation == nil)
    }
}
