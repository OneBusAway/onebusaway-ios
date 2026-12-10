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

// swiftlint:disable force_try

@Suite(.serialized)
@MainActor
final class RecentStopsListViewTests: OBATestCase {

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
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            dataLoader: dataLoader
        )
        return Application(config: config)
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

    @Test func `alarmRows forward select and delete callbacks to navigation handler`() throws {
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

        var selectedID: URL?
        var deletedID: URL?
        let nav = makeNavigationHandler(
            onSelectAlarm: { selectedID = $0.id },
            onDeleteAlarm: { deletedID = $0.id }
        )

        let view = RecentStopsListView(viewModel: viewModel, navigation: nav)
        let row = try #require(view.alarmRows.first)
        row.onSelectAction?(row)
        row.onDeleteAction?(row)

        #expect(selectedID == row.id)
        #expect(deletedID == row.id)
    }

    @Test func `hosted RecentStopsListView renders empty and populated states`() throws {
        let app = createApplication()
        let viewModel = RecentStopsViewModel(application: app)
        let view = RecentStopsListView(viewModel: viewModel, navigation: makeNavigationHandler())

        let emptyHost = UIHostingController(rootView: view)
        emptyHost.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        emptyHost.view.layoutIfNeeded()
        #expect(emptyHost.view.bounds.size == CGSize(width: 390, height: 844))

        let stop = try #require(try Fixtures.loadSomeStops().first)
        let region = try #require(app.regionsService.currentRegion)
        stop.regionIdentifier = region.regionIdentifier
        app.userDataStore.addRecentStop(stop, region: region)
        viewModel.loadData()

        let populatedHost = UIHostingController(rootView: view)
        populatedHost.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        populatedHost.view.layoutIfNeeded()
        #expect(populatedHost.view.bounds.size == CGSize(width: 390, height: 844))
    }
}
