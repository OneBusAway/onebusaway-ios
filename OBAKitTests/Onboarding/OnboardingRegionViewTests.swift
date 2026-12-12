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

    @Test func `OnboardingRegionView renders with regions and grows at accessibility Dynamic Type`() {
        let dataLoader = MockDataLoader(testName: name)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let app = buildApplication(queue: queue, dataLoader: dataLoader)

        let view = OnboardingRegionView(
            progress: (index: 0, total: 3),
            regionProvider: app.regionsService,
            advance: {}
        )

        let largeHost = UIHostingController(rootView: view.environment(\.dynamicTypeSize, .large))
        let largeFitted = largeHost.sizeThatFits(in: CGSize(width: 390, height: 1200))

        let a11yHost = UIHostingController(rootView: view.environment(\.dynamicTypeSize, .accessibility3))
        let a11yFitted = a11yHost.sizeThatFits(in: CGSize(width: 390, height: 1200))

        #expect(a11yFitted.height > largeFitted.height)
    }
}
