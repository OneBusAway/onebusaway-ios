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
    func `Sort menu checkmarks stay in sync after toggling sort order`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let controller = BookmarksViewController(application: app)
        controller.loadViewIfNeeded()

        let initial = try sortMenuActions(for: controller)
        #expect(initial.group.state == .on)
        #expect(initial.distance.state == .off)

        controller.viewModel.updateSortType(byGroup: false)

        await poll(until: { (try? self.sortMenuActions(for: controller).distance.state) == .on }, "Sort menu did not switch to distance")
        let afterDistance = try sortMenuActions(for: controller)
        #expect(afterDistance.group.state == .off)
        #expect(afterDistance.distance.state == .on)

        controller.viewModel.updateSortType(byGroup: true)

        await poll(until: { (try? self.sortMenuActions(for: controller).group.state) == .on }, "Sort menu did not switch back to group")
        let afterGroup = try sortMenuActions(for: controller)
        #expect(afterGroup.group.state == .on)
        #expect(afterGroup.distance.state == .off)
    }

    @Test @MainActor
    func `Sort menu reflects initial distance preference and updates on toggle`() async throws {
        userDefaults.set(false, forKey: sortByGroupKey)

        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let controller = BookmarksViewController(application: app)
        controller.loadViewIfNeeded()

        let initial = try sortMenuActions(for: controller)
        #expect(initial.group.state == .off)
        #expect(initial.distance.state == .on)

        controller.viewModel.updateSortType(byGroup: true)

        await poll(until: { (try? self.sortMenuActions(for: controller).group.state) == .on }, "Sort menu did not switch to group")
        let afterGroup = try sortMenuActions(for: controller)
        #expect(afterGroup.group.state == .on)
        #expect(afterGroup.distance.state == .off)
    }

    @Test @MainActor
    func `Completed refresh batch reloads widget timelines without reloading on load`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDep = try #require(stopArrivals.arrivalsAndDepartures.first)
        let bookmark = try #require(Bookmark(
            name: "Route 49",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrivalDep
        ))
        app.userDataStore.add(bookmark, to: nil)
        dataLoader.mock(
            data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        ) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        // Drain reloads triggered by application/bookmark setup before spying on the controller.
        await drainMainActor()

        let originalReloadKind = BookmarkWidgetRefresher.defaultReloadKind
        var reloadedKinds: [String] = []
        BookmarkWidgetRefresher.defaultReloadKind = { reloadedKinds.append($0) }
        defer { BookmarkWidgetRefresher.defaultReloadKind = originalReloadKind }

        let controller = BookmarksViewController(application: app)
        controller.loadViewIfNeeded()
        await drainMainActor()
        #expect(reloadedKinds.isEmpty)

        await controller.viewModel.refreshAndWait()
        await poll(until: { reloadedKinds == WidgetKinds.timelineKinds }, "Widget timelines did not reload after batch completed")
    }

    @Test @MainActor
    func `Back-to-back refresh batches still reload widget timelines when a new batch starts immediately`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        await drainMainActor()

        let originalReloadKind = BookmarkWidgetRefresher.defaultReloadKind
        var reloadedKinds: [String] = []
        BookmarkWidgetRefresher.defaultReloadKind = { reloadedKinds.append($0) }
        defer { BookmarkWidgetRefresher.defaultReloadKind = originalReloadKind }

        let controller = BookmarksViewController(application: app)
        controller.loadViewIfNeeded()
        await drainMainActor()
        #expect(reloadedKinds.isEmpty)

        // Simulate Batch A ending and Batch B starting on the same main-actor turn
        // before the observer task resumes.
        let loader = BookmarkDataLoader(application: app, delegate: controller.viewModel)
        controller.viewModel.dataLoader(loader, isLoadingChanged: false)
        controller.viewModel.dataLoader(loader, isLoadingChanged: true)

        await poll(until: { reloadedKinds == WidgetKinds.timelineKinds }, "Widget reload was skipped when a new batch started immediately")
    }
}
