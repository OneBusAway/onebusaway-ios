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
import Synchronization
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

    private func makeActiveHighSeverityAlert(id: String) throws -> AgencyAlert {
        var period = TransitRealtime_TimeRange()
        period.start = UInt64(Date().addingTimeInterval(-60).timeIntervalSince1970)
        period.end = UInt64(Date().addingTimeInterval(3600).timeIntervalSince1970)

        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = ""

        var translation = TransitRealtime_TranslatedString.Translation()
        translation.language = "en"
        translation.text = "Service Disruption"

        var header = TransitRealtime_TranslatedString()
        header.translation = [translation]

        var alert = TransitRealtime_Alert()
        alert.severityLevel = .warning
        alert.activePeriod = [period]
        alert.informedEntity = [entitySelector]
        alert.headerText = header

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = id
        feedEntity.alert = alert

        return try AgencyAlert(feedEntity: feedEntity, agency: nil)
    }

    @Test func `MapAnnotationAdapter invalidates high-severity alerts cache on MainActor without retaining self`() async throws {
        let stops = try Fixtures.loadSomeStops()
        try #require(stops.count >= 2)

        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        app.alertsStore.suppressLiveAlertFetchesForTesting()
        app.alertsStore.insertAlerts([try makeActiveHighSeverityAlert(id: "async-alert-invalidation")])

        let evaluationCount = Mutex(0)
        app.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = {
            evaluationCount.withLock { $0 += 1 }
        }
        defer { app.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = nil }

        let mapManager = MapRegionManager(application: app)
        var adapter: MapAnnotationAdapter? = MapAnnotationAdapter(application: app, mapView: mapManager.mapView)
        weak var weakAdapter = adapter

        // Two checks in the same MainActor turn share the cached snapshot.
        #expect(adapter?.hasAlert(for: stops[0]) == true)
        #expect(adapter?.hasAlert(for: stops[1]) == true)
        #expect(evaluationCount.withLock { $0 } == 1)

        // After the scheduled MainActor invalidation task runs, the next check re-evaluates.
        await drainMainActor()
        #expect(adapter?.hasAlert(for: stops[0]) == true)
        #expect(evaluationCount.withLock { $0 } == 2)

        // Dropping the adapter while a fresh invalidation task is pending must not retain it.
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
        // Remains set synchronously during the current MainActor turn.
        #expect(coordinator.searchResponse === response)

        await drainMainActor()
        #expect(coordinator.searchResponse == nil)
    }

    @Test func `MapSelectionCoordinator cancels pending clear when a newer searchResponse replaces it`() async {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let mapManager = MapRegionManager(application: app)
        let coordinator = MapSelectionCoordinator(application: app, mapView: mapManager.mapView)

        let itemA = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        let responseA = SearchResponse(
            request: SearchRequest(query: "First", type: .address),
            results: [itemA],
            boundingRegion: nil,
            error: nil
        )
        let responseB = SearchResponse(
            request: SearchRequest(query: "Second", type: .address),
            results: [],
            boundingRegion: nil,
            error: nil
        )

        coordinator.searchResponse = responseA
        // Replacing immediately must cancel responseA's deferred clear task.
        coordinator.searchResponse = responseB
        await drainMainActor()
        #expect(coordinator.searchResponse === responseB)
    }
}
