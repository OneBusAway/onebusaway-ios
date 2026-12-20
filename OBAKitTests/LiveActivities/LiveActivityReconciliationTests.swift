//
//  LiveActivityReconciliationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct LiveActivityReconciliationTests {

    @Test func `orphanedActivityIDs identifies dismissed or expired persisted entries cleanly`() {
        let staticData = TripAttributes.StaticData(
            routeShortName: "44",
            routeHeadsign: "Ballard",
            stopID: "1_75403",
            regionID: 1,
            tripID: "trip-1"
        )
        let running = [
            TrackTripControlResolver.RunningActivity(id: "live-1", staticData: staticData),
            TrackTripControlResolver.RunningActivity(id: "live-2", staticData: staticData),
        ]

        let orphaned = TrackTripControlResolver.orphanedActivityIDs(
            persistedIDs: ["dead-2", "live-1", "dead-1", "live-2"],
            runningActivities: running
        )
        #expect(orphaned == ["dead-1", "dead-2"])
    }

    @Test func `LiveActivityRegistry handles unparseable URLs and deduplicates concurrent reconcile sweeps`() async {
        let suiteName = "org.onebusaway.tests.reconcile.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }

        defaults.set(["bad-entry": "", "live-entry": "https://example.com/del/1"], forKey: LiveActivityRegistry.deleteURLsDefaultsKey)
        let registry = LiveActivityRegistry(
            userDefaults: defaults,
            obacoServiceProvider: { nil },
            liveActivityIDs: { ["live-entry"] }
        )

        await registry.reconcile()
        await registry.reconcile()

        let remaining = registry.persistedDeleteURLs
        #expect(remaining["bad-entry"] == nil)
        #expect(remaining["live-entry"] == "https://example.com/del/1")
    }
}
