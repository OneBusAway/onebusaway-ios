//
//  MapViewControllerFeedbackPromptTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// The map arms the feedback prompt when a stop sheet closes, and disarms it
/// whenever something else takes the sheet's place before it fires.
@MainActor
@Suite(.serialized)
final class MapViewControllerFeedbackPromptTests: OBATestCase {

    private var queue: OperationQueue!
    private var application: Application!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        // The stop page loads its arrivals. These tests are about the map's
        // bookkeeping around it, so an unanswered request may simply fail.
        dataLoader.onUnmatchedRequest = MockDataLoader.throwOnUnmatchedRequest
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        application = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func makeHostedMapController() -> (controller: MapViewController, window: UIWindow) {
        let controller = MapViewController(application: application)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        return (controller, window)
    }

    private func tearDown(_ controller: MapViewController, _ window: UIWindow) {
        controller.dismissStopSheetForReplacement()
        window.isHidden = true
        window.rootViewController = nil
    }

    private func makeStops() throws -> (Stop, Stop) {
        let stops = try Fixtures.loadSomeStops()
        try #require(stops.count >= 2)
        return (stops[0], stops[1])
    }

    // MARK: - Scheduling

    @Test func `Closing a stop sheet arms the feedback prompt`() throws {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }
        let (stop, _) = try makeStops()

        controller.show(stop: stop)
        #expect(controller.feedbackPromptWorkItem == nil)

        controller.stopSheet.dismiss(animated: false)

        #expect(controller.feedbackPromptWorkItem != nil)
    }

    /// Opening a second stop closes the first sheet, which runs its handler and
    /// arms the prompt. The map cancels after presenting, or the rider would be
    /// asked for feedback over the new stop.
    @Test func `Opening another stop over the sheet leaves the prompt unarmed`() throws {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }
        let (first, second) = try makeStops()

        controller.show(stop: first)
        controller.show(stop: second)

        #expect(controller.feedbackPromptWorkItem == nil)
        #expect(controller.stopSheet.isPresenting)
    }

    @Test func `Replacing the stop sheet leaves the prompt unarmed`() throws {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }
        let (stop, _) = try makeStops()

        controller.show(stop: stop)
        controller.dismissStopSheetForReplacement()

        #expect(controller.feedbackPromptWorkItem == nil)
    }

    @Test func `Leaving the map cancels an armed prompt`() throws {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }
        let (stop, _) = try makeStops()

        controller.show(stop: stop)
        controller.stopSheet.dismiss(animated: false)
        let workItem = try #require(controller.feedbackPromptWorkItem)

        controller.viewWillDisappear(false)

        #expect(workItem.isCancelled)
        #expect(controller.feedbackPromptWorkItem == nil)
    }

    // MARK: - Stopping point

    private func isStoppingPoint(_ controller: MapViewController, applicationIsActive: Bool = true) -> Bool {
        controller.locationPromptPresenter.mapIsAtANaturalStoppingPoint(
            stopSheetIsPresenting: controller.stopSheet.isPresenting,
            semiModalPanel: controller.semiModalPanel,
            semiModalMapItemController: controller.semiModalMapItemController,
            applicationIsActive: applicationIsActive
        )
    }

    @Test func `The map is no stopping point when the application is inactive`() {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }

        #expect(isStoppingPoint(controller))
        #expect(isStoppingPoint(controller, applicationIsActive: false) == false)
    }

    @Test func `The map on screen with nothing over it is a stopping point`() {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }

        #expect(isStoppingPoint(controller))
    }

    @Test func `The map is no stopping point while a stop sheet is up`() throws {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }
        let (stop, _) = try makeStops()
        #expect(isStoppingPoint(controller))

        controller.show(stop: stop)

        #expect(isStoppingPoint(controller) == false)
    }

    @Test func `The map is no stopping point when it is off screen`() {
        let (controller, window) = makeHostedMapController()
        #expect(isStoppingPoint(controller))

        window.rootViewController = nil

        #expect(isStoppingPoint(controller) == false)
        window.isHidden = true
    }
}
