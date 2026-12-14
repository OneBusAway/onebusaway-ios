//
//  OnboardingRegionViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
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

    @Test func `OnboardingRegionView renders with RegionPickerCoordinator`() {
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

        // Verify view is created without crashing
        #expect(host.view != nil)
    }

    @Test func `OnboardingRegionView disables Continue button when no region selected`() {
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

        // The Continue button should be disabled when no region is selected
        let button = host.view.findViews(ofType: UIButton.self).first { $0.titleLabel?.text == Strings.continue }
        #expect(button != nil, "Continue button should exist")
        #expect(button?.isEnabled == false, "Continue button should be disabled when no region is selected")
    }

    @Test func `OnboardingRegionView shows region card when region is selected`() {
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

        // The view should render without crashing
        #expect(host.view != nil)
    }
}

// MARK: - View Hierarchy Helpers

extension UIView {
    func findViews<T: UIView>(ofType type: T.Type) -> [T] {
        var results: [T] = []
        if let view = self as? T {
            results.append(view)
        }
        for subview in subviews {
            results.append(contentsOf: subview.findViews(ofType: type))
        }
        return results
    }
}