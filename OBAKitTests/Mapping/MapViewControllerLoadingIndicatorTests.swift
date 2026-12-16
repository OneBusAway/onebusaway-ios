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

    /// Started, Started, Finished, Finished (#2353): the first load's finish must not
    /// take the spinner down while the second is still loading.
    @Test func `The spinner stays up until the last overlapping load finishes`() throws {
        let controller = makeLoadedController()
        let manager = controller.mapRegionManager

        controller.mapRegionManagerDataLoadingStarted(manager)
        controller.mapRegionManagerDataLoadingStarted(manager)
        let timer = try #require(controller.loadingIndicatorTimer)
        timer.fire()
        #expect(controller.loadingIndicator.isAnimating)

        controller.mapRegionManagerDataLoadingFinished(manager)
        #expect(controller.loadingIndicator.isAnimating)
        #expect(controller.dataLoadsInFlight == 1)

        controller.mapRegionManagerDataLoadingFinished(manager)
        #expect(!controller.loadingIndicator.isAnimating)
        #expect(controller.dataLoadsInFlight == 0)
    }

    /// A finish whose start this controller never saw leaves the count at zero, so
    /// the next load still shows and hides the spinner.
    @Test func `A finish with no load in flight does not go below zero`() throws {
        let controller = makeLoadedController()
        let manager = controller.mapRegionManager

        controller.mapRegionManagerDataLoadingFinished(manager)
        #expect(controller.dataLoadsInFlight == 0)

        controller.mapRegionManagerDataLoadingStarted(manager)
        let timer = try #require(controller.loadingIndicatorTimer)
        timer.fire()
        #expect(controller.loadingIndicator.isAnimating)

        controller.mapRegionManagerDataLoadingFinished(manager)
        #expect(!controller.loadingIndicator.isAnimating)
    }

    private func makeLoadedController() -> MapViewController {
        let application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name))
        let controller = MapViewController(application: application)
        controller.loadViewIfNeeded()
        return controller
    }
}
