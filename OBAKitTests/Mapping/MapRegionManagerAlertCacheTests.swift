//
//  MapRegionManagerAlertCacheTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Verifies that `MapRegionManager.hasAlert(for:)` reuses a single
/// `recentHighSeverityAlerts` snapshot across pins evaluated in the same
/// main-runloop pass, invalidates immediately when the store mutates, and
/// clears once the main queue drains (#1952).
@MainActor
@Suite(.serialized)
final class MapRegionManagerAlertCacheTests: OBATestCase {

    private var application: Application!
    private var manager: MapRegionManager!

    override init() async throws {
        try await super.init()
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        application = buildApplication(queue: queue, dataLoader: dataLoader)
        application.alertsStore.suppressLiveAlertFetchesForTesting()
        manager = MapRegionManager(application: application)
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

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    @Test func `Reuses recentHighSeverityAlerts across stop pins in the same pass`() throws {
        let stops = try Fixtures.loadSomeStops()
        try #require(stops.count >= 3)
        let alert = try makeActiveHighSeverityAlert(id: "alert-cache-reuse")
        application.alertsStore.insertAlerts([alert])

        let evaluationCount = Mutex(0)
        application.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = {
            evaluationCount.withLock { $0 += 1 }
        }
        defer { application.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = nil }

        #expect(manager.hasAlert(for: stops[0]))
        #expect(manager.hasAlert(for: stops[1]))
        #expect(manager.hasAlert(for: stops[2]))
        #expect(evaluationCount.withLock { $0 } == 1)
    }

    @Test func `Invalidates cached alerts immediately when alertsStore mutates`() throws {
        let stops = try Fixtures.loadSomeStops()
        try #require(stops.count >= 2)

        let evaluationCount = Mutex(0)
        application.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = {
            evaluationCount.withLock { $0 += 1 }
        }
        defer { application.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = nil }

        #expect(!manager.hasAlert(for: stops[0]))
        #expect(!manager.hasAlert(for: stops[1]))
        #expect(evaluationCount.withLock { $0 } == 1)

        let alert = try makeActiveHighSeverityAlert(id: "alert-cache-invalidation")
        application.alertsStore.insertAlerts([alert])

        #expect(manager.hasAlert(for: stops[0]))
        #expect(manager.hasAlert(for: stops[1]))
        #expect(evaluationCount.withLock { $0 } == 2)
    }

    @Test func `Clears cached alerts after the main queue drains`() async throws {
        let stops = try Fixtures.loadSomeStops()
        try #require(stops.count >= 2)
        let alert = try makeActiveHighSeverityAlert(id: "alert-cache-drain")
        application.alertsStore.insertAlerts([alert])

        let evaluationCount = Mutex(0)
        application.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = {
            evaluationCount.withLock { $0 += 1 }
        }
        defer { application.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = nil }

        #expect(manager.hasAlert(for: stops[0]))
        #expect(manager.hasAlert(for: stops[1]))
        #expect(evaluationCount.withLock { $0 } == 1)

        await drainMainQueue()

        #expect(manager.hasAlert(for: stops[0]))
        #expect(manager.hasAlert(for: stops[1]))
        #expect(evaluationCount.withLock { $0 } == 2)
    }

    @Test func `Marking an alert read does not invalidate the per-pass cache`() throws {
        let stops = try Fixtures.loadSomeStops()
        try #require(stops.count >= 2)
        let alert = try makeActiveHighSeverityAlert(id: "alert-cache-mark-read")
        application.alertsStore.insertAlerts([alert])
        let revisionBeforeRead = application.alertsStore.alertsRevision

        let evaluationCount = Mutex(0)
        application.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = {
            evaluationCount.withLock { $0 += 1 }
        }
        defer { application.alertsStore.onRecentHighSeverityAlertsEvaluatedForTesting = nil }

        #expect(manager.hasAlert(for: stops[0]))
        application.alertsStore.markAlertRead(alert)
        #expect(application.alertsStore.alertsRevision == revisionBeforeRead)
        #expect(manager.hasAlert(for: stops[1]))
        #expect(evaluationCount.withLock { $0 } == 1)
    }
}
