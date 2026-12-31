//
//  RecentStopsListViewTests.swift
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
final class RecentStopsListViewTests: OBATestCase {

    // MARK: - Helpers

    private func createApplication() -> Application {
        let dataLoader = MockDataLoader(testName: name)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return buildApplication(queue: queue, dataLoader: dataLoader)
    }

    private func makeNavigationHandler(
        onSelectStop: @escaping (Stop) -> Void = { _ in },
        onSelectAlarm: @escaping (RecentStopsViewController.AlarmViewModel) -> Void = { _ in },
        onDeleteAlarm: @escaping (RecentStopsViewController.AlarmViewModel) -> Void = { _ in },
        onExploreMap: @escaping () -> Void = {}
    ) -> RecentStopsNavigationHandler {
        RecentStopsNavigationHandler(
            selectStop: onSelectStop,
            selectAlarm: onSelectAlarm,
            deleteAlarm: onDeleteAlarm,
            exploreMap: onExploreMap,
            makeStopPreview: { _ in AnyView(EmptyView()) }
        )
    }

    // MARK: - Empty State & Section Title

    @Test func `isShowingEmptyState is true when both alarms and recentStops are empty`() {
        let app = createApplication()
        let viewModel = RecentStopsViewModel(application: app)
        let view = RecentStopsListView(viewModel: viewModel, navigation: makeNavigationHandler())

        #expect(view.isShowingEmptyState)
        #expect(view.alarmRows.isEmpty)
        #expect(view.stopsSectionTitle == nil)
    }

    @Test func `isShowingEmptyState is false and stopsSectionTitle is nil when only recentStops exist`() throws {
        let app = createApplication()
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let region = try #require(app.regionsService.currentRegion)
        stop.regionIdentifier = region.regionIdentifier
        app.userDataStore.addRecentStop(stop, region: region)

        let viewModel = RecentStopsViewModel(application: app)
        viewModel.loadData()

        let view = RecentStopsListView(viewModel: viewModel, navigation: makeNavigationHandler())
        #expect(!view.isShowingEmptyState)
        #expect(view.alarmRows.isEmpty)
        #expect(view.stopsSectionTitle == nil)
        #expect(viewModel.recentStops.count == 1)
    }

    @Test func `stopsSectionTitle returns recentStops when alarms are present`() throws {
        let app = createApplication()
        let alarm = try Fixtures.loadAlarm()
        alarm.tripDate = Date().addingTimeInterval(600)
        alarm.deepLink = ArrivalDepartureDeepLink(
            title: "Test",
            regionID: pugetSoundRegionIdentifier,
            stopID: "1_10914",
            tripID: "trip_1",
            serviceDate: Date(),
            stopSequence: 1,
            vehicleID: nil
        )
        app.userDataStore.add(alarm: alarm)

        let viewModel = RecentStopsViewModel(application: app)
        viewModel.loadData()

        let view = RecentStopsListView(viewModel: viewModel, navigation: makeNavigationHandler())
        #expect(!view.isShowingEmptyState)
        #expect(view.alarmRows.count == 1)
        #expect(view.stopsSectionTitle == Strings.recentStops)
    }

    // MARK: - Alarm Row Callbacks & Hosted Rendering

    @Test func `alarmRows list each alarm with a deep link under its title`() throws {
        let app = createApplication()
        let alarm = try Fixtures.loadAlarm()
        alarm.tripDate = Date().addingTimeInterval(600)
        alarm.deepLink = ArrivalDepartureDeepLink(
            title: "Test",
            regionID: pugetSoundRegionIdentifier,
            stopID: "1_10914",
            tripID: "trip_2",
            serviceDate: Date(),
            stopSequence: 1,
            vehicleID: nil
        )
        app.userDataStore.add(alarm: alarm)

        let viewModel = RecentStopsViewModel(application: app)
        viewModel.loadData()

        let view = RecentStopsListView(viewModel: viewModel, navigation: makeNavigationHandler())
        let rows = view.alarmRows

        #expect(rows.map(\.id) == [alarm.url])
        #expect(rows.first?.title == "Test")
    }

    @Test func `hosted RecentStopsListView transitions from empty to populated state`() throws {
        let app = createApplication()
        let viewModel = RecentStopsViewModel(application: app)
        let view = RecentStopsListView(viewModel: viewModel, navigation: makeNavigationHandler())

        #expect(view.isShowingEmptyState)
        let emptyHost = UIHostingController(rootView: view)
        emptyHost.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        emptyHost.view.layoutIfNeeded()

        let stop = try #require(try Fixtures.loadSomeStops().first)
        let region = try #require(app.regionsService.currentRegion)
        stop.regionIdentifier = region.regionIdentifier
        app.userDataStore.addRecentStop(stop, region: region)
        viewModel.loadData()

        #expect(!view.isShowingEmptyState)
        #expect(viewModel.recentStops.count == 1)
        let populatedHost = UIHostingController(rootView: view)
        populatedHost.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        populatedHost.view.layoutIfNeeded()
    }

    /// The dialog and the alert show from bindings the body makes, so it has to
    /// be drawn again when what they read changes.
    @Test func `Unbookmarking a stop redraws the list to ask first`() throws {
        let app = createApplication()
        let region = try #require(app.regionsService.currentRegion)
        let stop = try #require(try Fixtures.loadSomeStops().first)
        stop.regionIdentifier = region.regionIdentifier
        app.userDataStore.addRecentStop(stop, region: region)
        app.userDataStore.add(Bookmark(name: "Home", regionIdentifier: region.regionIdentifier, stop: stop), to: nil)
        let viewModel = RecentStopsViewModel(application: app)
        viewModel.loadData()
        let view = RecentStopsListView(viewModel: viewModel, navigation: makeNavigationHandler())
        let redraws = ObservedChangeCounter { _ = view.body }

        #expect(viewModel.toggleBookmark(for: stop) == .requiresConfirmation)
        #expect(redraws.count == 1)
        viewModel.cancelBookmarkDeletion()
        #expect(redraws.count == 2)

        app.userDataStore.add(Bookmark(name: "Work", regionIdentifier: region.regionIdentifier, stop: stop), to: nil)
        #expect(viewModel.toggleBookmark(for: stop) == .multipleBookmarksRequireManagement)
        #expect(redraws.count == 3)
    }

    /// The bell and chevron need 3:1 on the list; the swipe action's white label
    /// needs 4.5:1 on its tint. `brand` is 2.8:1 for both.
    @Test func `The alarm glyphs and the bookmark swipe action pass contrast in light and dark`() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let list = UIColor.systemBackground.resolvedColor(with: traits)
            let accent = UIColor(RecentStopsListView.alarmAccent).resolvedColor(with: traits)
            let tint = UIColor(RecentStopsListView.bookmarkSwipeTint).resolvedColor(with: traits)

            #expect(accent.wcagContrastRatio(against: list) >= 3, "\(style.rawValue)")
            #expect(UIColor.white.wcagContrastRatio(against: tint) >= 4.5, "\(style.rawValue)")
        }
    }
}
