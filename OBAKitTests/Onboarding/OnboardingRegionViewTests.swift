//
//  OnboardingRegionViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
@MainActor
final class OnboardingRegionViewTests: OBATestCase {

    @Test func `OnboardingRegionView renders without crashing with RegionPickerCoordinator`() {
        let dataLoader = MockDataLoader(testName: name)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let app = buildApplication(queue: queue, dataLoader: dataLoader)
        let coordinator = RegionPickerCoordinator(regionsService: app.regionsService)

        let view = OnboardingRegionView(
            progress: (index: 0, total: 3),
            regionProvider: coordinator,
            advance: {}
        )

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
    }
}
