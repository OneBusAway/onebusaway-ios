//
//  AddBookmarkViewControllerTests.swift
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

/// Locks down the `preloadedArrivals` short-circuit on `AddBookmarkViewController.loadData()`:
/// when the parent screen already has arrivals in hand, the controller must reuse them and
/// skip the `arrivals-and-departures-for-stop` REST call.
@Suite(.serialized)
final class AddBookmarkViewControllerTests: OBATestCase {
    var queue: OperationQueue!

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
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )
        return Application(config: config)
    }

    private func makeStop() throws -> Stop {
        try Fixtures.loadSomeStops().first!
    }

    private func makeArrivalDeparture() throws -> ArrivalDeparture {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        return try #require(stopArrivals.arrivalsAndDepartures.first)
    }

    /// Returns the count of recorded requests whose path identifies the
    /// `arrivals-and-departures-for-stop` REST endpoint.
    private func arrivalsRequestCount(_ dataLoader: MockDataLoader) -> Int {
        dataLoader.recordedRequestURLs
            .filter { $0.path.contains("arrivals-and-departures-for-stop") }
            .count
    }

    // MARK: - Preloaded short-circuit

    @Test @MainActor
    func `Load data with preloaded arrivals returns them without network fetch`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let preloaded = [try makeArrivalDeparture()]

        // Intentionally do NOT stub the arrivals endpoint. If the controller bypasses
        // the preloaded short-circuit and hits the network, MockDataLoader fatalErrors.
        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: preloaded, delegate: nil)

        dataLoader.resetRecordedRequestURLs()
        let result = try await vc.loadData()

        #expect(result.count == preloaded.count)
        #expect(result.first?.tripID == preloaded.first?.tripID)
        #expect(self.arrivalsRequestCount(dataLoader) == 0)
    }

    // MARK: - Fallback to API

    @Test @MainActor
    func `Load data without preloaded arrivals fetches from API`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()

        let arrivalsURL = "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/\(stop.id).json"
        dataLoader.mock(
            URLString: arrivalsURL,
            with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        )

        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: nil, delegate: nil)

        dataLoader.resetRecordedRequestURLs()
        let result = try await vc.loadData()

        #expect(!result.isEmpty)
        #expect(self.arrivalsRequestCount(dataLoader) == 1)
    }

    // MARK: - Trip bookmark section

    @Test @MainActor
    func `Trip bookmark rows skip missing or empty grouped arrivals without crashing`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let arrDep = try makeArrivalDeparture()
        let validKey = TripBookmarkKey(arrivalDeparture: arrDep)
        let missingKey = TripBookmarkKey(stopID: stop.id, routeShortName: "99", routeID: "1_99", tripHeadsign: "Missing")
        let emptyKey = TripBookmarkKey(stopID: stop.id, routeShortName: "88", routeID: "1_88", tripHeadsign: "Empty")

        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [arrDep], delegate: nil)
        let nav = UINavigationController(rootViewController: vc)

        let grouped: [TripBookmarkKey: [ArrivalDeparture]] = [
            emptyKey: [],
            validKey: [arrDep]
        ]
        let rows = vc.tripBookmarkRows(for: [missingKey, emptyKey, validKey], groupedElements: grouped)

        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.title == .string(validKey.routeAndHeadsign))
        row.onSelectAction?(row)

        #expect(nav.topViewController is EditBookmarkViewController)
    }

    @Test @MainActor
    func `Trip bookmark section builds selectable row from arrivals data`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let arrDep = try makeArrivalDeparture()

        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [arrDep], delegate: nil)
        let nav = UINavigationController(rootViewController: vc)
        vc.loadViewIfNeeded()

        for _ in 0..<40 where vc.data == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(vc.data != nil)

        let section = vc.tripBookmarkSection
        #expect(section.contents.count == 1)
        let row = try #require(section.contents.first?.as(OBAListRowView.DefaultViewModel.self))
        #expect(row.accessoryType == .disclosureIndicator)

        row.onSelectAction?(row)

        #expect(nav.topViewController is EditBookmarkViewController)
    }

    @Test @MainActor
    func `Trip bookmark section shows unavailable row when arrivals are nil or empty`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [], delegate: nil)

        func expectUnavailable(_ section: OBAListViewSection) throws {
            #expect(section.contents.count == 1)
            let row = try #require(section.contents.first?.as(OBAListRowView.DefaultViewModel.self))
            #expect(row.accessoryType == .none)
            #expect(row.onSelectAction == nil)
        }

        try expectUnavailable(vc.tripBookmarkSection)

        vc.loadViewIfNeeded()
        for _ in 0..<40 where vc.data == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(vc.data?.isEmpty == true)

        try expectUnavailable(vc.tripBookmarkSection)
    }

    @Test @MainActor
    func `Bookmark row selection closures capture self weakly`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let arrDep = try makeArrivalDeparture()
        let key = TripBookmarkKey(arrivalDeparture: arrDep)

        weak var weakVC: AddBookmarkViewController?
        let capturedRows: ([OBAListRowView.DefaultViewModel], OBAListRowView.DefaultViewModel?) = autoreleasepool {
            let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [arrDep], delegate: nil)
            weakVC = vc
            let tripRows = vc.tripBookmarkRows(for: [key], groupedElements: [key: [arrDep]])
            let stopRow = vc.wholeStopBookmarkSection.contents.first?.as(OBAListRowView.DefaultViewModel.self)
            return (tripRows, stopRow)
        }

        withExtendedLifetime(capturedRows) {
            #expect(!capturedRows.0.isEmpty)
            #expect(capturedRows.1 != nil)
            #expect(weakVC == nil)
        }
    }
}
