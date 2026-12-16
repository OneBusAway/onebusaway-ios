//
//  MapViewControllerLaunchRouteTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// The configured launch route loads after the map appears, so the rider can
/// leave the map before it arrives.
@MainActor
@Suite(.serialized)
final class MapViewControllerLaunchRouteTests: OBATestCase {

    private var application: Application!

    override init() async throws {
        try await super.init()
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        application = buildApplication(queue: queue, dataLoader: dataLoader)
        application.launchRouteGate = LaunchRouteGate(configValue: "1_100")
    }

    /// A rider who switched tabs while the route loaded had it drawn on the map
    /// behind them.
    @Test func `Leaving the map while the launch route loads keeps it from being drawn`() throws {
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()
        try #require(application.launchRouteGate.claim(regionIdentifier: 1, hasPendingNavigation: false) == "1_100")

        controller.viewWillDisappear(false)

        #expect(application.launchRouteGate.mayDisplay(polylineCount: 1, isMapShowingOtherContent: false, regionIdentifier: 1) == false)
    }

    /// Before a region exists the route isn't loading, and the claim waits for
    /// one. Leaving the map in the meantime must not cancel it.
    @Test func `Leaving the map before the launch route is claimed lets it show later`() {
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()

        controller.viewWillDisappear(false)

        #expect(application.launchRouteGate.claim(regionIdentifier: 1, hasPendingNavigation: false) == "1_100")
    }
}
