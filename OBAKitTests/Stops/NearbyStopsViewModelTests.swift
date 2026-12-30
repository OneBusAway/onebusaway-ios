//
//  NearbyStopsViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import CoreLocation
import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class NearbyStopsViewModelTests: OBATestCase {

    let coordinate = TestData.seattleCoordinate
    let stopsURLString = "https://www.example.com/api/where/stops-for-location.json"

    // MARK: - Helpers

    func makeDataLoader(stubStops: Bool = false) -> MockDataLoader {
        let loader = MockDataLoader(testName: name)
        if stubStops {
            loader.mock(URLString: stopsURLString, with: Fixtures.loadData(file: "stops_for_location_seattle.json"))
        }
        return loader
    }

    func makeErrorLoader() -> MockDataLoader {
        let loader = MockDataLoader(testName: name)
        let error = NSError(domain: "NearbyStopsViewModelTests", code: 500, userInfo: nil)
        let response = MockDataResponse(data: nil, urlResponse: nil, error: error) { _ in true }
        loader.mock(response: response)
        return loader
    }

    // MARK: - Initial State

    @Test @MainActor
    func `Init stops is empty`() {
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: nil)
        #expect(viewModel.stops.isEmpty)
    }

    @Test @MainActor
    func `Init is loading is false`() {
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: nil)
        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Init operation error is nil`() {
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: nil)
        #expect(viewModel.operationError == nil)
    }

    // MARK: - Guard: nil apiService

    @Test @MainActor
    func `Load stops nil api service stops remains empty`() async {
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: nil)
        await viewModel.loadStops()
        #expect(viewModel.stops.isEmpty)
    }

    @Test @MainActor
    func `Load stops nil api service is loading returns false`() async {
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: nil)
        await viewModel.loadStops()
        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Load stops nil api service sets operation error`() async {
        // Without an API service, the screen would otherwise sit empty with no signal.
        // Surface the misconfiguration through `operationError` so the existing error
        // sink can present it.
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: nil)
        await viewModel.loadStops()
        #expect(viewModel.operationError != nil)
    }

    @Test @MainActor
    func `Offline nearby stops use this region’s cache and can cross the antimeridian`() async throws {
        let loader = MockDataLoader(testName: name)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) { _ in true })
        let service = buildRESTService(dataLoader: loader)
        let regionID = try #require(service.regionIdentifier)
        let repository = StopCacheRepository(database: makeStopCacheDatabase(inMemory: true))
        let origin = CLLocationCoordinate2D(latitude: 47.61, longitude: 179.9997)
        func stop(_ id: StopID, latitude: Double, longitude: Double, region: Int) -> Stop {
            Stop(id: id, name: id, code: "", direction: nil, location: CLLocation(latitude: latitude, longitude: longitude), regionIdentifier: region)
        }

        repository.saveStops([
            stop("nearWest", latitude: 47.61, longitude: 179.999, region: regionID),
            stop("nearEast", latitude: 47.61, longitude: -179.999, region: regionID),
            stop("far", latitude: 47.62, longitude: 179.999, region: regionID)
        ], regionId: regionID)
        repository.saveStops([
            stop("wrongRegion", latitude: 47.61, longitude: 179.999, region: regionID + 1)
        ], regionId: regionID + 1)

        let viewModel = NearbyStopsViewModel(coordinate: origin, apiService: service, stopCache: repository)
        await viewModel.loadStops()

        #expect(Set(viewModel.stops.map(\.id)) == ["nearWest", "nearEast"])
        #expect(viewModel.showsSavedStops)
        #expect(viewModel.operationError == nil)
    }

    @Test @MainActor
    func `Nearby stops from an online request are saved for a later offline visit`() async throws {
        let repository = StopCacheRepository(database: makeStopCacheDatabase(inMemory: true))
        let service = buildRESTService(dataLoader: makeDataLoader(stubStops: true))
        let regionID = try #require(service.regionIdentifier)
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: service, stopCache: repository)
        await viewModel.loadStops()

        let loaded = try #require(viewModel.stops.first)
        #expect(!viewModel.showsSavedStops)
        #expect(repository.stops(stopIDs: [loaded.id], regionId: regionID).first?.id == loaded.id)
    }

    @Test @MainActor
    func `Nearby stops still report a server error with a populated cache`() async throws {
        let service = buildRESTService(dataLoader: makeErrorLoader())
        let regionID = try #require(service.regionIdentifier)
        let repository = StopCacheRepository(database: makeStopCacheDatabase(inMemory: true))
        repository.saveStops([
            Stop(id: "neighbor", name: "Neighbor", code: "425", direction: nil,
                 location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude), regionIdentifier: regionID)
        ], regionId: regionID)
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: service, stopCache: repository)
        await viewModel.loadStops()

        #expect(viewModel.operationError != nil)
        #expect(!viewModel.showsSavedStops)
    }

    // MARK: - Successful load

    @Test @MainActor
    func `Load stops success populates stops`() async {
        let service = buildRESTService(dataLoader: makeDataLoader(stubStops: true))
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: service)

        await viewModel.loadStops()

        #expect(!viewModel.stops.isEmpty)
        #expect(viewModel.operationError == nil)
    }

    @Test @MainActor
    func `Load stops success is loading is false after completion`() async {
        let service = buildRESTService(dataLoader: makeDataLoader(stubStops: true))
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: service)

        await viewModel.loadStops()

        #expect(!viewModel.isLoading)
    }

    /// The end state alone can't tell a load that showed its spinner from one that never set it.
    @Test @MainActor
    func `Load stops is loading while the request is in flight`() async {
        let service = buildRESTService(dataLoader: makeDataLoader(stubStops: true))
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: service)
        var values: [Bool] = []
        // `@Published` replays the current value first.
        let subscription = viewModel.$isLoading.sink { values.append($0) }
        defer { subscription.cancel() }

        await viewModel.loadStops()

        #expect(values == [false, true, false])
    }

    // MARK: - Failed load

    @Test @MainActor
    func `Load stops failure sets operation error`() async {
        let service = buildRESTService(dataLoader: makeErrorLoader())
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: service)

        await viewModel.loadStops()

        #expect(viewModel.operationError != nil)
    }

    @Test @MainActor
    func `Load stops failure stops remains empty`() async {
        let service = buildRESTService(dataLoader: makeErrorLoader())
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: service)

        await viewModel.loadStops()

        #expect(viewModel.stops.isEmpty)
    }

    @Test @MainActor
    func `Load stops failure is loading is false after completion`() async {
        let service = buildRESTService(dataLoader: makeErrorLoader())
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: service)

        await viewModel.loadStops()

        #expect(!viewModel.isLoading)
    }

    /// A stray `URLError.cancelled` from the request is not the task's own
    /// cancellation, so it has to surface with Retry rather than leave the screen
    /// silently empty.
    @Test @MainActor
    func `Load stops treats a stray cancelled request as a failure`() async {
        let loader = MockDataLoader(testName: name)
        let response = MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) { request in
            request.url?.path.hasSuffix("/api/where/stops-for-location.json") ?? false
        }
        loader.mock(response: response)
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: makeRESTService(dataLoader: loader))

        await viewModel.loadStops()

        #expect(viewModel.operationError != nil)
    }

    // MARK: - Error message

    @Test @MainActor
    func `Operation error message is nil without an error`() {
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: nil)
        #expect(viewModel.operationErrorMessage == nil)
    }

    /// The sheet shows `operationErrorMessage`, not the raw error, so it has to go
    /// through `ErrorClassifier` the way `StopViewModel.operationErrorMessage` does.
    @Test @MainActor
    func `Operation error message is classified`() async throws {
        let loader = MockDataLoader(testName: name)
        let offline = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet, userInfo: nil)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: offline) { _ in true })
        let viewModel = NearbyStopsViewModel(
            coordinate: coordinate,
            apiService: buildRESTService(dataLoader: loader),
            regionName: { "Puget Sound" },
            isCellularDataRestricted: { true }
        )

        await viewModel.loadStops()

        let message = try #require(viewModel.operationErrorMessage)
        #expect(message == APIError.cellularDataRestricted.localizedDescription)
    }

    // MARK: - Guard: prevents concurrent double-load

    /// The first load is held at the gate, so the second call is made while it is
    /// certainly in flight. Two `async let` calls only raced: when the first finished
    /// before the second started, both loaded and the count was 2.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `Load stops guard prevents double load`() async {
        let mockLoader = makeDataLoader(stubStops: true)
        let gate = GatedDataLoader(mockLoader, holdsAfterResponse: true)
        defer { gate.releaseRequest() }
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: makeRESTService(dataLoader: gate))

        let first = Task { await viewModel.loadStops() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        await viewModel.loadStops()
        let requestsWhileHeld = mockLoader.recordedRequests.count
        #expect(requestsWhileHeld == 1)

        gate.releaseRequest()
        await first.value

        #expect(!viewModel.stops.isEmpty)
        #expect(!viewModel.isLoading)
    }

    private func makeRESTService(dataLoader: any URLDataLoader) -> RESTAPIService {
        let config = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: pugetSoundRegionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        return RESTAPIService(config, dataLoader: dataLoader, onDemandSupport: OnDemandSupport(), retryPolicy: .disabled)
    }

    @Test @MainActor
    func `Cancelling loadStops discards fetched stops and suppresses error`() async {
        let gate = GatedDataLoader(makeDataLoader(stubStops: true), holdsAfterResponse: true)
        defer { gate.releaseRequest() }
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: makeRESTService(dataLoader: gate))

        let task = Task { await viewModel.loadStops() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        task.cancel()
        gate.releaseRequest()
        await task.value

        #expect(viewModel.stops.isEmpty)
        #expect(viewModel.operationError == nil)
        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Cancelling loadStops during failure suppresses operationError and resets isLoading`() async {
        let gate = GatedDataLoader(makeErrorLoader(), holdsAfterResponse: true)
        defer { gate.releaseRequest() }
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, apiService: makeRESTService(dataLoader: gate))

        let task = Task { await viewModel.loadStops() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        task.cancel()
        gate.releaseRequest()
        await task.value

        #expect(viewModel.stops.isEmpty)
        #expect(viewModel.operationError == nil)
        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `NearbyStopsViewController cancels loadTask on deinit without reporting error`() async throws {
        let mockLoader = makeDataLoader(stubStops: true)
        mockLoader.mock(
            URLString: "https://api.pugetsound.onebusaway.org/api/where/stops-for-location.json",
            with: Fixtures.loadData(file: "stops_for_location_seattle.json")
        )
        Fixtures.stubAllAgencyAlerts(dataLoader: mockLoader)
        let gate = GatedDataLoader(mockLoader, gating: { request in
            request.url?.path.contains("stops-for-location") ?? false
        }, holdsAfterResponse: true)
        defer { gate.releaseRequest() }

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        defer { queue.cancelAllOperations() }

        let application = buildApplication(queue: queue, dataLoader: mockLoader, transport: gate)
        let analytics = try #require(application.analytics as? AnalyticsMock)

        weak var weakController: NearbyStopsViewController?
        let capturedTask: Task<Void, Never>
        do {
            let controller = NearbyStopsViewController(coordinate: coordinate, application: application)
            weakController = controller
            autoreleasepool {
                controller.loadViewIfNeeded()
            }
            await gate.waitForRequest()
            capturedTask = try #require(controller.loadTask)
        }

        await poll(until: { weakController == nil }, "NearbyStopsViewController leaked while loadStops was in flight")
        #expect(capturedTask.isCancelled)

        gate.releaseRequest()
        await capturedTask.value

        #expect(analytics.reportedErrors.isEmpty)
    }

    // MARK: - Classic screen

    /// Rows per section of the `List` that `controller` hosts, read from the
    /// `UICollectionView` behind it. Empty until the list is on screen. The layout
    /// pass makes SwiftUI apply its pending changes now, rather than on a later
    /// frame that a busy CI runner can hold back for seconds.
    @MainActor
    private func listRows(in controller: UIViewController) -> [Int] {
        func descendants(of view: UIView) -> [UIView] {
            view.subviews + view.subviews.flatMap(descendants(of:))
        }
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        guard let collectionView = descendants(of: controller.view).lazy.compactMap({ $0 as? UICollectionView }).first else {
            return []
        }
        collectionView.layoutIfNeeded()
        return (0..<collectionView.numberOfSections).map { collectionView.numberOfItems(inSection: $0) }
    }

    @Test @MainActor
    func `NearbyStopsViewController search field narrows the list and clearing it restores every stop`() async throws {
        let mockLoader = makeDataLoader()
        mockLoader.mock(
            URLString: "https://api.pugetsound.onebusaway.org/api/where/stops-for-location.json",
            with: Fixtures.loadData(file: "stops_for_location_seattle.json")
        )
        Fixtures.stubAllAgencyAlerts(dataLoader: mockLoader)
        let queue = OperationQueue()
        defer { queue.cancelAllOperations() }
        let application = buildApplication(queue: queue, dataLoader: mockLoader)

        // The same stops, loaded on their own, say what each filter should leave.
        let reference = NearbyStopsViewModel(coordinate: coordinate, application: application)
        await reference.loadStops()
        let query = "Montlake"
        let everyStop = NearbyStopsIndexSection.sections(stops: reference.stops, filter: nil).map(\.stops.count)
        let matching = NearbyStopsIndexSection.sections(stops: reference.stops, filter: query).map(\.stops.count)
        try #require(matching.reduce(0, +) > 0 && matching.reduce(0, +) < everyStop.reduce(0, +))

        let controller = NearbyStopsViewController(coordinate: coordinate, application: application)
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        // Puts the page in the window, which the navigation controller does on layout.
        window.layoutIfNeeded()
        await controller.loadTask?.value
        await poll(until: { self.listRows(in: controller) == everyStop }, "The list never showed every nearby stop")

        let searchController = try #require(controller.navigationItem.searchController)
        searchController.searchBar.text = query
        controller.updateSearchResults(for: searchController)
        await poll(until: { self.listRows(in: controller) == matching }, "The search field didn't narrow the list")
        #expect(listRows(in: controller) == matching)

        searchController.searchBar.text = ""
        controller.updateSearchResults(for: searchController)
        await poll(until: { self.listRows(in: controller) == everyStop }, "Clearing the search field didn't restore the list")
        #expect(listRows(in: controller) == everyStop)
    }
}
