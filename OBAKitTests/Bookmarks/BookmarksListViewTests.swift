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

// swiftlint:disable force_try

@Suite(.serialized)
@MainActor
final class BookmarksListViewTests: OBATestCase {

    // MARK: - Helpers

    private func createApplication() -> Application {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            queue: queue,
            dataLoader: dataLoader,
            analytics: AnalyticsMock(),
            locationService: locationService
        )
        return Application(config: config)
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
        let view = BookmarksRootView(
            viewModel: viewModel,
            userDefaults: userDefaults,
            navigation: makeNavigationHandler(),
            formatters: app.formatters
        )

        #expect(viewModel.sections.isEmpty)
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
        #expect(host.view.bounds.size == CGSize(width: 390, height: 844))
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
        app.userDataStore.add(bookmark: bookmark)

        let viewModel = BookmarksViewModel(application: app)
        viewModel.start()
        #expect(!viewModel.sections.isEmpty)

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
        #expect(host.view.bounds.size == CGSize(width: 390, height: 844))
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
