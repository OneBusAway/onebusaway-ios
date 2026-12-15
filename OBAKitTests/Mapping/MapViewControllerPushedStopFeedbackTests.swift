//
//  MapViewControllerPushedStopFeedbackTests.swift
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

/// With VoiceOver on, a stop opens as a pushed page instead of a sheet. Coming
/// back from it arms the feedback prompt as closing the sheet does, so VoiceOver
/// riders are asked too.
@MainActor
@Suite(.serialized)
final class MapViewControllerPushedStopFeedbackTests: OBATestCase {

    private var queue: OperationQueue!
    private var application: Application!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        // Appearing starts the map's own loading, which these tests don't need.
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
        controller.viewWillDisappear(false)
        window.isHidden = true
        window.rootViewController = nil
    }

    @Test func `Coming back from a pushed stop page arms the feedback prompt`() {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }

        controller.prepareMapForPushedStopPage(deselecting: nil)
        controller.viewWillDisappear(false)
        controller.viewDidAppear(false)

        #expect(controller.feedbackPromptWorkItem != nil)
    }

    @Test func `The map appearing without a stop visit leaves the prompt unarmed`() {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }

        controller.viewWillDisappear(false)
        controller.viewDidAppear(false)

        #expect(controller.feedbackPromptWorkItem == nil)
    }

    @Test func `One pushed stop page arms the prompt once`() {
        let (controller, window) = makeHostedMapController()
        defer { tearDown(controller, window) }

        controller.prepareMapForPushedStopPage(deselecting: nil)
        controller.viewDidAppear(false)
        #expect(controller.feedbackPromptWorkItem != nil)

        controller.viewWillDisappear(false)
        controller.viewDidAppear(false)

        #expect(controller.feedbackPromptWorkItem == nil)
    }
}
