//
//  BookmarksListViewTests.swift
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
final class BookmarksListViewTests: OBATestCase {

    // MARK: - Helpers

    private func createApplication() -> Application {
        let dataLoader = MockDataLoader(testName: name)
        // `start()` fetches a saved stop's departures.
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return buildApplication(queue: queue, dataLoader: dataLoader)
    }

    private func makeNavigationHandler(
        onSelect: @escaping (Bookmark) -> Void = { _ in },
        onEdit: @escaping (Bookmark) -> Void = { _ in },
        onDelete: @escaping (Bookmark) -> Void = { _ in },
        onTrack: @escaping (Bookmark) -> Void = { _ in },
        onTogglePin: @escaping (Bookmark) -> Void = { _ in },
        liveActivitiesEnabled: @escaping () -> Bool = { true },
        onRefresh: @escaping () async -> Void = {}
    ) -> BookmarksNavigationHandler {
        BookmarksNavigationHandler(
            selectBookmark: onSelect,
            editBookmark: onEdit,
            deleteBookmark: onDelete,
            trackBookmark: onTrack,
            togglePin: onTogglePin,
            liveActivitiesEnabled: liveActivitiesEnabled,
            refresh: onRefresh,
            makeStopPreview: { _ in AnyView(EmptyView()) }
        )
    }

    // MARK: - Empty & Populated Hosted Rendering

    @Test func `BookmarksListView renders empty state when sections are empty`() {
        let app = createApplication()
        let viewModel = BookmarksViewModel(application: app)
        viewModel.start()
        let view = BookmarksRootView(
            viewModel: viewModel,
            userDefaults: userDefaults,
            navigation: makeNavigationHandler(),
            formatters: app.formatters
        )

        #expect(viewModel.sections.isEmpty)
        #expect(!viewModel.emptyState.title.isEmpty)
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
    }

    @Test(arguments: [
        BookmarksListView.Presentation.tab,
        BookmarksListView.Presentation.sheet,
    ])
    func `BookmarksListView renders populated sections across tab and sheet presentations`(
        presentation: BookmarksListView.Presentation
    ) throws {
        let app = createApplication()
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Commute Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)
        app.userDataStore.add(bookmark, to: nil)

        let viewModel = BookmarksViewModel(application: app)
        viewModel.start()
        #expect(viewModel.sections.count == 1)
        #expect(viewModel.sections.first?.rows.count == 1)

        let view = BookmarksListView(
            viewModel: viewModel,
            navigation: makeNavigationHandler(),
            presentation: presentation
        )
        .defaultAppStorage(userDefaults)
        .environment(\.obaFormatters, app.formatters)

        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
    }

    // MARK: - Saved Routes

    /// Hosts the list and hands `body` a function that counts its rows, one number
    /// per section. Empty when the empty state shows instead. Read from the
    /// collection view: SwiftUI's accessibility elements only exist while the
    /// simulator's accessibility runtime is on.
    private func withHostedList(
        _ viewModel: BookmarksViewModel,
        _ presentation: BookmarksListView.Presentation,
        _ body: (_ rows: @escaping () -> [Int]) async throws -> Void
    ) async throws {
        let view = BookmarksListView(viewModel: viewModel, navigation: makeNavigationHandler(), presentation: presentation)
            .defaultAppStorage(userDefaults)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await body {
            host.view.layoutIfNeeded()
            guard let list = host.view.nearestDescendantScrollView() as? UICollectionView else { return [] }
            return (0..<list.numberOfSections).map { list.numberOfItems(inSection: $0) }
        }
    }

    private func saveRoutes(_ ids: [RouteID], in app: Application) throws {
        for id in ids {
            app.userDataStore.add(savedRoute: try SavedRoutesStoreTests.makeSavedRoute(id))
        }
    }

    /// A rider with saved routes and no bookmarks must not be told there are none.
    @Test(arguments: [BookmarksListView.Presentation.tab, .sheet])
    func `Saved routes alone replace the empty state, and deleting the last brings it back`(
        presentation: BookmarksListView.Presentation
    ) async throws {
        let app = createApplication()
        let viewModel = BookmarksViewModel(application: app)
        viewModel.start()

        try await withHostedList(viewModel, presentation) { rows in
            #expect(rows() == [])

            try saveRoutes(["1_1", "1_2", "1_3"], in: app)
            await poll(until: { rows() == [3] }, "The saved routes never appeared")

            for savedRoute in app.savedRoutes.routes {
                app.savedRoutes.delete(savedRoute)
            }
            await poll(until: { rows() == [] }, "The empty state never came back")
        }
    }

    @Test(arguments: [BookmarksListView.Presentation.tab, .sheet])
    func `Saved routes follow the bookmarks, and their section collapses`(
        presentation: BookmarksListView.Presentation
    ) async throws {
        let app = createApplication()
        let stop = try #require(try Fixtures.loadSomeStops().first)
        app.userDataStore.add(Bookmark(name: "Commute Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop), to: nil)
        try saveRoutes(["1_1", "1_2"], in: app)
        let viewModel = BookmarksViewModel(application: app)
        viewModel.start()

        try await withHostedList(viewModel, presentation) { rows in
            await poll(until: { rows() == [1, 2] }, "The bookmark and the two routes never appeared")

            viewModel.toggleSectionCollapsed(BookmarksViewModel.savedRoutesSectionID)

            await poll(until: { rows() == [1, 0] }, "The Routes section never collapsed")
        }
        #expect(BookmarksViewModel(application: app).isCollapsed(sectionID: BookmarksViewModel.savedRoutesSectionID))
    }

    // MARK: - Observation Redraw Tracking

    /// `BookmarksListView` reads `sections` and `collapsedSectionIDs`, not `isLoading`
    /// or `sortByGroup`. A refresh whose `sections` don't change must not trigger a
    /// redraw, while collapsing a section or mutating bookmarks still must.
    @Test func `Unchanged refresh does not redraw the list while collapse and bookmark edits do`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        // Terminal 404 settles the bookmark with `hasLoadedArrivalData = true` and
        // empty departures, so a repeat refresh cycles `isLoading` and emits
        // `arrivalUpdates()` while leaving `sections` equal.
        dataLoader.mock(data: Data(), statusCode: 404) {
            $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false
        }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let app = buildApplication(queue: queue, dataLoader: dataLoader)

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

        let viewModel = BookmarksViewModel(application: app)
        await viewModel.refreshAndWait()
        try #require(viewModel.sections.first?.rows.count == 1)

        let view = BookmarksListView(viewModel: viewModel, navigation: makeNavigationHandler())
        let redraws = ObservedChangeCounter { _ = view.body }

        // A repeat refresh cycles `isLoading` and sends `arrivalUpdates()`, but
        // `sections` is equal so the list must not redraw.
        await viewModel.refreshAndWait()
        #expect(redraws.count == 0)

        viewModel.toggleSectionCollapsed("unknown_group")
        #expect(redraws.count == 1)

        BookmarkActions(application: app).togglePin(for: bookmark)
        #expect(redraws.count == 2)
    }

    /// A live arrival payload whose vehicle coordinates did not change must compare
    /// equal across decodes so `BookmarksViewModel.rebuildSections()` skips redrawing.
    @Test func `Repeat refresh with unchanged live arrivals does not redraw the list`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        dataLoader.mock(
            data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        ) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let app = buildApplication(queue: queue, dataLoader: dataLoader)

        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDep = try #require(stopArrivals.arrivalsAndDepartures.first)
        try #require(arrivalDep.tripStatus?.position != nil)
        let bookmark = try #require(Bookmark(
            name: "Route 49",
            regionIdentifier: pugetSoundRegionIdentifier,
            arrivalDeparture: arrivalDep
        ))
        app.userDataStore.add(bookmark, to: nil)

        let viewModel = BookmarksViewModel(application: app)
        await viewModel.refreshAndWait()
        try #require(viewModel.sections.first?.rows.first?.arrivalDepartures.isEmpty == false)

        let view = BookmarksListView(viewModel: viewModel, navigation: makeNavigationHandler())
        let redraws = ObservedChangeCounter { _ = view.body }

        await viewModel.refreshAndWait()
        #expect(redraws.count == 0)
    }

    // MARK: - Navigation Handler Wiring

    @Test func `BookmarksNavigationHandler forwards bookmark actions and refresh`() async throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Test Stop", regionIdentifier: pugetSoundRegionIdentifier, stop: stop)

        var selected: Bookmark?
        var edited: Bookmark?
        var deleted: Bookmark?
        var tracked: Bookmark?
        var toggledPin: Bookmark?
        var refreshed = false

        let handler = makeNavigationHandler(
            onSelect: { selected = $0 },
            onEdit: { edited = $0 },
            onDelete: { deleted = $0 },
            onTrack: { tracked = $0 },
            onTogglePin: { toggledPin = $0 },
            liveActivitiesEnabled: { false },
            onRefresh: { refreshed = true }
        )

        handler.selectBookmark(bookmark)
        handler.editBookmark(bookmark)
        handler.deleteBookmark(bookmark)
        handler.trackBookmark(bookmark)
        handler.togglePin(bookmark)
        await handler.refresh()

        #expect(selected?.id == bookmark.id)
        #expect(edited?.id == bookmark.id)
        #expect(deleted?.id == bookmark.id)
        #expect(tracked?.id == bookmark.id)
        #expect(toggledPin?.id == bookmark.id)
        #expect(!handler.liveActivitiesEnabled())
        #expect(refreshed)
    }
}
