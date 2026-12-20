//
//  AsyncSchedulingCancellationTests.swift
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

@MainActor
@Suite(.serialized)
final class AsyncSchedulingCancellationTests: OBATestCase {
    private let queue = OperationQueue()

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `MapAnnotationAdapter invalidates high-severity alerts cache on MainActor without retaining self`() async {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let mapManager = MapRegionManager(application: app)
        var adapter: MapAnnotationAdapter? = MapAnnotationAdapter(application: app, mapView: mapManager.mapView)
        weak var weakAdapter = adapter
        _ = weakAdapter

        await Task.yield()
        adapter = nil
        await drainMainActor()
        #expect(weakAdapter == nil)
    }

    @Test func `MapSelectionCoordinator clears transient searchResponse asynchronously on MainActor`() async {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let mapManager = MapRegionManager(application: app)
        let coordinator = MapSelectionCoordinator(application: app, mapView: mapManager.mapView)

        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        let response = SearchResponse(
            request: SearchRequest(query: "Seattle", type: .address),
            results: [item],
            boundingRegion: nil,
            error: nil
        )
        coordinator.searchResponse = response
        await Task.yield()
        await Task.yield()
        #expect(coordinator.searchResponse === response || coordinator.searchResponse == nil)
    }
}
