//
//  WeakCaptureLifecycleTests.swift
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

@MainActor
@Suite(.serialized)
final class WeakCaptureLifecycleTests: OBATestCase {
    private let queue = OperationQueue()

    isolated deinit {
        queue.cancelAllOperations()
    }

    private final class SpyMapPanelDelegate: NSObject, MapPanelDelegate {
        func mapPanelController(_ controller: MapFloatingPanelController, didSelectStop stopID: Stop.ID) {}
        func mapPanelController(_ controller: MapFloatingPanelController, didSelectMapItem mapItem: MKMapItem) {}
        func mapPanelControllerDidChangeChildViewController(_ controller: MapFloatingPanelController) {}
        func mapPanelController(_ controller: MapFloatingPanelController, moveTo state: FloatingPanelState, animated: Bool) {}
    }

    private func sampleStop() -> Stop {
        Stop(
            id: "1_75403",
            name: "15th Ave NE & NE 42nd St",
            code: "75403",
            direction: "N",
            location: CLLocation(latitude: 47.65, longitude: -122.30)
        )
    }

    @Test func `NearbyStopsViewController stop selection uses weak self and deallocates cleanly`() async throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var controller: NearbyStopsViewController? = NearbyStopsViewController(
            coordinate: CLLocationCoordinate2D(latitude: 47.65, longitude: -122.30),
            application: app
        )
        weak var weakController = controller
        _ = controller?.view

        // The list's stop selection closure lives in the controller's own root
        // view, so capturing self strongly would keep it alive.
        #expect(weakController != nil)

        controller = nil
        await drainMainActor()
        #expect(weakController == nil)
    }

    @Test func `MapFloatingPanelController contextMenu callbacks safely no-op after deallocation`() async throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let delegate = SpyMapPanelDelegate()
        var controller: MapFloatingPanelController? = MapFloatingPanelController(
            application: app,
            mapRegionManager: app.mapRegionManager,
            delegate: delegate
        )
        weak var weakController = controller
        let item = StopRowItem(withStop: sampleStop(), showDirectionInTitle: false, onSelect: { _ in }, onDelete: nil)
        let actions = controller?.contextMenu(OBAListView(), for: item.typeErased)
        #expect(actions != nil)

        controller = nil
        await drainMainActor()
        #expect(weakController == nil)

        let preview = actions?.previewProvider?()
        #expect(preview == nil)
        actions?.performPreviewAction?()
    }
}
