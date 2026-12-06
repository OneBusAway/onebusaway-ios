//
//  BookmarksViewControllerSortMenuTests.swift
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

/// The Sort menu's checkmark has to follow the sort order the user just picked.
@MainActor
@Suite(.serialized)
final class BookmarksViewControllerSortMenuTests: OBATestCase {
    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func makeController() -> BookmarksViewController {
        let app = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let controller = BookmarksViewController(application: app)
        controller.loadViewIfNeeded()
        return controller
    }

    /// The checked item's title, and how many items are checked.
    private func checkedItems(in controller: BookmarksViewController) -> [String] {
        let actions = controller.navigationItem.rightBarButtonItem?.menu?.children.compactMap { $0 as? UIAction } ?? []
        return actions.filter { $0.state == .on }.map(\.title)
    }

    @Test
    func `Sort menu checks the item for the current sort order`() {
        let controller = makeController()
        #expect(checkedItems(in: controller) == ["Sort by Group"])

        controller.viewModel.updateSortType(byGroup: false)
        #expect(checkedItems(in: controller) == ["Sort by Distance"])

        controller.viewModel.updateSortType(byGroup: true)
        #expect(checkedItems(in: controller) == ["Sort by Group"])
    }
}
