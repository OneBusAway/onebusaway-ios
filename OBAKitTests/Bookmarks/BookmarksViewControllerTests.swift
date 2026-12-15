//
//  BookmarksViewControllerTests.swift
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

/// Tests for `BookmarksViewController` itself; the list logic it shows is
/// covered by `BookmarksViewModelTests`.
@Suite(.serialized)
final class BookmarksViewControllerTests: OBATestCase {

    private let sortByGroupKey = "OBABookmarksController_SortBookmarksByGroup"

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func createApplication(dataLoader: MockDataLoader) -> Application {
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        return buildApplication(queue: queue, dataLoader: dataLoader)
    }

    // MARK: - Sort Menu (#2170)

    private func sortMenuActions(for controller: BookmarksViewController) throws -> (group: UIAction, distance: UIAction) {
        let menu = try #require(controller.navigationItem.rightBarButtonItem?.menu)
        let actions = menu.children.compactMap { $0 as? UIAction }
        try #require(actions.count == 2)
        return (group: actions[0], distance: actions[1])
    }

    @Test @MainActor
    func `Sort menu checkmarks stay in sync after toggling sort order`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let controller = BookmarksViewController(application: app)
        controller.loadViewIfNeeded()

        let initial = try sortMenuActions(for: controller)
        #expect(initial.group.state == .on)
        #expect(initial.distance.state == .off)

        controller.viewModel.updateSortType(byGroup: false)

        let afterDistance = try sortMenuActions(for: controller)
        #expect(afterDistance.group.state == .off)
        #expect(afterDistance.distance.state == .on)

        controller.viewModel.updateSortType(byGroup: true)

        let afterGroup = try sortMenuActions(for: controller)
        #expect(afterGroup.group.state == .on)
        #expect(afterGroup.distance.state == .off)
    }

    @Test @MainActor
    func `Sort menu reflects initial distance preference and updates on toggle`() throws {
        userDefaults.set(false, forKey: sortByGroupKey)

        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let controller = BookmarksViewController(application: app)
        controller.loadViewIfNeeded()

        let initial = try sortMenuActions(for: controller)
        #expect(initial.group.state == .off)
        #expect(initial.distance.state == .on)

        controller.viewModel.updateSortType(byGroup: true)

        let afterGroup = try sortMenuActions(for: controller)
        #expect(afterGroup.group.state == .on)
        #expect(afterGroup.distance.state == .off)
    }
}
