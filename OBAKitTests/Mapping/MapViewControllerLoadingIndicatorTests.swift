//
//  MapViewControllerLoadingIndicatorTests.swift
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

@MainActor
@Suite(.serialized)
final class MapViewControllerLoadingIndicatorTests: OBATestCase {

    @Test func `Starting another load invalidates a pending loading-indicator timer`() async throws {
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()

        let originalTimer = Timer(timeInterval: 60, repeats: false) { _ in }
        controller.loadingIndicatorTimer = originalTimer

        controller.mapRegionManagerDataLoadingStarted(controller.mapRegionManager)
        #expect(!originalTimer.isValid)

        controller.mapRegionManagerDataLoadingFinished(controller.mapRegionManager)
        #expect(controller.loadingIndicatorTimer == nil)
    }
}
