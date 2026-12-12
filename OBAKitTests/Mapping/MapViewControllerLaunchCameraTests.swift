//
//  MapViewControllerLaunchCameraTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// The first location fix places the launch camera and, outside the selected
/// region, offers to change region. Later fixes are past launch.
@MainActor
@Suite(.serialized)
final class MapViewControllerLaunchCameraTests: OBATestCase {

    private var application: Application!

    override init() async throws {
        try await super.init()
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        application = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    /// Every fix used to go through the launch camera, so a rider who opened the
    /// map in the region and later left it was asked "Change Region?" mid-session.
    @Test func `A fix outside the region after launch does not offer a region change`() throws {
        let controller = MapViewController(application: application)
        try #require(application.regionsService.currentRegion != nil)

        controller.locationService(application.locationService, locationChanged: TestData.mockSeattleLocation)
        controller.locationService(application.locationService, locationChanged: TestData.mockTampaLocation)

        #expect(controller.promptUserOnRegionMismatch)
    }

    /// The map reappearing (a stop page popped, a tab switched back) runs the
    /// launch camera on the current location too, so it needs the same latch.
    @Test func `The map reappearing outside the region after launch does not offer a region change`() throws {
        let controller = MapViewController(application: application)
        try #require(application.regionsService.currentRegion != nil)

        controller.locationService(application.locationService, locationChanged: TestData.mockSeattleLocation)
        // Keep Puget Sound selected: with automatic selection on, the Tampa fix would
        // switch the region to Tampa Bay and leave no mismatch to prompt about.
        application.regionsService.automaticallySelectRegion = false
        application.locationService.locationManager(CLLocationManager(), didUpdateLocations: [TestData.mockTampaLocation])
        try #require(application.locationService.currentLocation?.coordinate.latitude == TestData.mockTampaLocation.coordinate.latitude)
        try #require(application.regionsService.currentRegion?.name == "Puget Sound")

        controller.viewWillAppear(false)

        #expect(controller.promptUserOnRegionMismatch)
    }

    @Test func `A first fix outside the region offers a region change`() throws {
        let controller = MapViewController(application: application)
        try #require(application.regionsService.currentRegion != nil)
        try #require(controller.promptUserOnRegionMismatch)

        controller.locationService(application.locationService, locationChanged: TestData.mockTampaLocation)

        #expect(controller.promptUserOnRegionMismatch == false)
    }
}
