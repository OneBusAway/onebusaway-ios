//
//  WeakCaptureLifecycleTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WeakCaptureLifecycleTests: OBATestCase {
    private let queue = OperationQueue()

    isolated deinit {
        queue.cancelAllOperations()
    }

    @Test func `NearbyStopsViewController stop selection uses weak self and deallocates cleanly`() async throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var controller: NearbyStopsViewController? = NearbyStopsViewController(
            coordinate: CLLocationCoordinate2D(latitude: 47.65, longitude: -122.30),
            application: app
        )
        weak var weakController = controller
        _ = controller?.view

        // The list's stop selection closure lives in the controller's own root
        // view, so capturing self strongly would keep it alive.
        #expect(weakController != nil)

        controller = nil
        await drainMainActor()
        #expect(weakController == nil)
    }

    @Test func `RecentStopsViewController and its model deallocate while Delete All follows the list`() async throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var controller: RecentStopsViewController? = RecentStopsViewController(application: app)
        weak var weakController = controller
        weak var weakViewModel = controller?.viewModel
        controller?.loadViewIfNeeded()
        #expect(weakViewModel != nil)

        controller = nil
        await drainMainActor()
        #expect(weakController == nil)
        #expect(weakViewModel == nil)
    }

    @Test func `BookmarksViewController and its model deallocate while observing sort order and arrivals`() async throws {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        var controller: BookmarksViewController? = BookmarksViewController(application: app)
        weak let weakController = controller
        weak let weakViewModel = controller?.viewModel
        controller?.loadViewIfNeeded()
        #expect(weakViewModel != nil)

        controller = nil
        await drainMainActor()
        #expect(weakController == nil)
        #expect(weakViewModel == nil)
    }
}
