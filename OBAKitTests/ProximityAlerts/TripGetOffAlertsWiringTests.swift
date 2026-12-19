//
//  TripGetOffAlertsWiringTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OTPKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Both places that build a trip planner give it the get-off alerts. One that
/// didn't would draw no bell, with nothing to say why.
@MainActor
@Suite(.serialized)
final class TripGetOffAlertsWiringTests: OBATestCase {

    private var application: Application!

    override init() async throws {
        try await super.init()
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
    }

    /// `TripPlanner` keeps its provider private; it only hands it to the views.
    private func provider(of planner: TripPlanner) -> Any? {
        Mirror(reflecting: planner).descendant("getOffAlertProvider")
    }

    @Test func `The map's trip planner gets the get-off alerts`() throws {
        let region = try #require(application.currentRegion)
        let planner = try #require(MapViewController(application: application).buildTripPlanner(region: region))

        #expect(provider(of: planner) is TripGetOffAlerts)
    }

    @Test func `The trip planner sheet gets the get-off alerts`() throws {
        let planner = try #require(TripPlannerSheetContent.buildTripPlanner(
            application: application,
            tripPlannerMapDisplayModel: TripPlannerMapDisplayModel()
        ))

        #expect(provider(of: planner) is TripGetOffAlerts)
    }
}
