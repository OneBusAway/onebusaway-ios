//
//  SearchResultsControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import os
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// The classic layout's search results list: that it hosts the shared SwiftUI
/// list, and where each row goes when tapped. `SearchResultRowTests` covers the
/// rows themselves and `SearchViewModelTests` the view model underneath.
@MainActor
@Suite(.serialized)
final class SearchResultsControllerTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private final class RecordingModalDelegate: NSObject, ModalDelegate {
        var dismissed: [UIViewController] = []
        var onDismiss: (() -> Void)?

        func dismissModalController(_ controller: UIViewController) {
            dismissed.append(controller)
            onDismiss?()
        }
    }

    // MARK: - Helpers

    private func application(_ loader: MockDataLoader) -> Application {
        Fixtures.stubAllAgencyAlerts(dataLoader: loader)
        return buildApplication(queue: queue, dataLoader: loader)
    }

    /// No location authorization and no fixed region, so `apiService` is nil.
    private func applicationWithoutAPIService() throws -> Application {
        let loader = MockDataLoader(testName: name)
        stubRegions(dataLoader: loader)
        Fixtures.stubAllAgencyAlerts(dataLoader: loader)
        let locationService = LocationService(userDefaults: userDefaults, locationManager: LocationManagerMock())
        let config = makeAppConfig(regionsBaseURL: regionsURL, apiKey: apiKey, appVersion: appVersion, userDefaults: userDefaults, analytics: AnalyticsMock(), queue: queue, locationService: locationService, bundledRegionsFilePath: bundledRegionsPath, regionsAPIPath: regionsAPIPath, dataLoader: loader, onDemandSupport: OnDemandSupport())
        let application = Application(config: config)
        try #require(application.apiService == nil)
        return application
    }

    private func controller(query: String = "44", results: [Any], application: Application, delegate: ModalDelegate?) -> SearchResultsController {
        let response = SearchResponse(request: SearchRequest(query: query, type: .route), results: results, boundingRegion: nil, error: nil)
        let controller = SearchResultsController(searchResponse: response, application: application, delegate: delegate)
        controller.loadViewIfNeeded()
        return controller
    }

    /// The rows the hosted list draws, with the controller's tap handling.
    private func rows(_ controller: SearchResultsController) -> [SearchListRow] {
        controller.hostingController.rootView.rows
    }

    private func errorRow(_ controller: SearchResultsController) -> SearchListRow? {
        controller.hostingController.rootView.errorRow
    }

    private func isLoading(_ row: SearchListRow) -> Bool {
        if case .loading = row.kind { return true }
        return false
    }

    /// The controller hears about a fetched vehicle on a later main-actor turn, so
    /// a check that the list stayed open waits for that turn first.
    private func settle() async {
        await Task.yield()
    }

    private func place(named name: String) -> MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6097, longitude: -122.3422)))
        item.name = name
        return item
    }

    private func vehicle(id: String?) throws -> AgencyVehicle {
        var dictionary: [String: Any] = ["id": "1", "name": "King County Metro"]
        dictionary["vehicle_id"] = id
        return try Fixtures.dictionaryToModel(type: AgencyVehicle.self, dictionary: dictionary)
    }

    private func stubStopsForRoute(_ loader: MockDataLoader) {
        loader.mock(data: Fixtures.loadData(file: "stops_for_route_1_44.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/") ?? false
        }
    }

    // MARK: - Hosting

    @Test func `The list is the shared SwiftUI list, under a Search Results title and a Close button`() throws {
        let application = application(MockDataLoader(testName: name))
        let controller = controller(results: [place(named: "Pike Place Market"), place(named: "Seattle Art Museum")], application: application, delegate: nil)

        #expect(controller.children.contains(controller.hostingController))
        #expect(controller.hostingController.view.superview === controller.view)
        #expect(controller.title == "Search Results")
        #expect(controller.navigationItem.leftBarButtonItem != nil)
    }

    @Test func `Each result becomes one row`() throws {
        let application = application(MockDataLoader(testName: name))
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let stopName = stop.name
        let results: [Any] = [place(named: "Pike Place Market"), try Fixtures.createRoute(id: "1_44"), stop, try vehicle(id: "1_4351")]

        let titles = rows(controller(results: results, application: application, delegate: nil)).map(\.title)

        #expect(titles == ["Pike Place Market", "1", stopName, "1_4351"])
    }

    @Test func `A vehicle with no ID gets no row`() throws {
        let application = application(MockDataLoader(testName: name))
        let results: [Any] = [try vehicle(id: nil), try vehicle(id: "1_4351")]

        let titles = rows(controller(results: results, application: application, delegate: nil)).map(\.title)

        #expect(titles == ["1_4351"])
    }

    /// The UIKit list left the vehicle out instead. The shared row stays, and says
    /// why on the list when tapped.
    @Test(.timeLimit(.minutes(1)))
    func `Without a transit data service, tapping a vehicle explains why and keeps the list open`() async throws {
        let application = try applicationWithoutAPIService()
        let delegate = RecordingModalDelegate()
        let controller = controller(results: [try vehicle(id: "1_4351"), place(named: "Pike Place Market")], application: application, delegate: delegate)

        let row = try #require(rows(controller).first)
        row.action?()
        await controller.activeVehicleTask?.value
        await settle()

        let failedRow = try #require(rows(controller).first)
        #expect(failedRow.subtitle?.contains("No transit data service") == true)
        #expect(failedRow.subtitle?.contains("Tap to retry") == true)
        #expect(errorRow(controller) == nil)
        #expect(delegate.dismissed.isEmpty)
        #expect(application.mapRegionManager.searchResponse == nil)
    }

    /// The controller watches its view model from a task, which has to stop when
    /// the controller goes away instead of keeping the view model alive.
    @Test func `Closing the list for good stops watching for a fetched vehicle`() async throws {
        let application = try applicationWithoutAPIService()
        weak var weakController: SearchResultsController?
        var observation: Task<Void, Never>?

        try autoreleasepool {
            let controller = controller(results: [try vehicle(id: "1_4351")], application: application, delegate: nil)
            observation = try #require(controller.vehicleResponseObservation)
            weakController = controller
        }
        // SwiftUI can hold the hosted list until the run loop turns.
        try await Task.sleep(for: .milliseconds(50))

        #expect(weakController == nil)
        #expect(observation?.isCancelled == true)
    }

    // MARK: - Taps

    @Test func `Tapping a stop shows just that stop on the map and closes the list`() throws {
        let application = application(MockDataLoader(testName: name))
        let stops = try Fixtures.loadSomeStops()
        let delegate = RecordingModalDelegate()
        let controller = controller(results: [stops[0], stops[1]], application: application, delegate: delegate)

        rows(controller)[1].action?()

        let shown = try #require(application.mapRegionManager.searchResponse)
        #expect(shown.results.count == 1)
        #expect((shown.results.first as? Stop) === stops[1])
        #expect(delegate.dismissed == [controller])
    }

    @Test func `Tapping a route shows just that route on the map and closes the list`() throws {
        let loader = MockDataLoader(testName: name)
        // The map loads the route's stops once it has the route.
        stubStopsForRoute(loader)
        let application = application(loader)
        let first = try Fixtures.createRoute(id: "1_44")
        let second = try Fixtures.createRoute(id: "40_100236")
        let delegate = RecordingModalDelegate()
        let controller = controller(results: [first, second], application: application, delegate: delegate)

        rows(controller)[1].action?()

        let shown = try #require(application.mapRegionManager.searchResponse)
        #expect(shown.results.count == 1)
        #expect((shown.results.first as? Route)?.id == "40_100236")
        #expect(delegate.dismissed == [controller])
    }

    @Test func `Tapping a place shows just that place on the map and closes the list`() throws {
        let application = application(MockDataLoader(testName: name))
        let museum = place(named: "Seattle Art Museum")
        let delegate = RecordingModalDelegate()
        let controller = controller(results: [place(named: "Pike Place Market"), museum], application: application, delegate: delegate)

        rows(controller)[1].action?()

        // Read before the next run loop pass: the map clears a place result then,
        // so panning goes back to loading stops.
        let shown = try #require(application.mapRegionManager.searchResponse)
        #expect(shown.results.count == 1)
        #expect((shown.results.first as? MKMapItem) === museum)
        #expect(delegate.dismissed == [controller])
    }

    @Test(.timeLimit(.minutes(1)))
    func `Tapping a vehicle fetches it, shows it on the map and closes the list`() async throws {
        let loader = MockDataLoader(testName: name)
        loader.mock(data: Fixtures.loadData(file: "api_where_vehicle_1_4351.json")) { request in
            request.url?.path.hasSuffix("/api/where/vehicle/1_4351.json") ?? false
        }
        let application = application(loader)
        let delegate = RecordingModalDelegate()
        let controller = controller(results: [try vehicle(id: "1_4351")], application: application, delegate: delegate)
        let row = try #require(rows(controller).first)

        // The fetch runs in its own task; the list closes once the vehicle is on the map.
        await withCheckedContinuation { continuation in
            delegate.onDismiss = { continuation.resume() }
            row.action?()
        }

        let shown = try #require(application.mapRegionManager.searchResponse)
        #expect(shown.results.count == 1)
        #expect((shown.results.first as? VehicleStatus)?.vehicleID == "1_4351")
        #expect(delegate.dismissed == [controller])
    }

    // MARK: - Inline Vehicle Retry

    @Test(.timeLimit(.minutes(1)))
    func `Tapping retry on a failed vehicle row restarts lookup without dismissing the controller`() async throws {
        let vehiclePath = "/api/where/vehicle/1_4351.json"
        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        let innerLoader = MockDataLoader(testName: name)
        let failureError = NSError(domain: "SearchResultsControllerTests", code: 500, userInfo: [NSLocalizedDescriptionKey: "Vehicle lookup failed"])
        innerLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: failureError) { request in
            guard request.url?.path.hasSuffix(vehiclePath) == true else { return false }
            requestCount.withLock { $0 += 1 }
            return true
        })

        // Gate only the retry (second) request so we can assert lookup restarts in-flight without dismissing.
        let gatedLoader = GatedDataLoader(innerLoader) { request in
            guard request.url?.path.hasSuffix(vehiclePath) == true else { return false }
            return requestCount.withLock { $0 } >= 1
        }
        Fixtures.stubAllAgencyAlerts(dataLoader: innerLoader)
        let application = buildApplication(queue: queue, dataLoader: innerLoader, transport: gatedLoader)
        let delegate = RecordingModalDelegate()
        let controller = controller(results: [try vehicle(id: "1_4351")], application: application, delegate: delegate)

        // First tap fails: the controller remains open with the retry on that row.
        try #require(rows(controller).first).action?()
        await controller.activeVehicleTask?.value
        await settle()

        #expect(requestCount.withLock { $0 } == 1)
        #expect(delegate.dismissed.isEmpty)
        #expect(application.mapRegionManager.searchResponse == nil)

        let failedRow = try #require(rows(controller).first)
        #expect(failedRow.title == "1_4351")
        #expect(failedRow.subtitle?.contains("Vehicle lookup failed") == true)
        #expect(failedRow.subtitle?.contains("Tap to retry") == true)
        #expect(rows(controller).map(\.title) == ["1_4351"])
        #expect(errorRow(controller) == nil)

        // Swap the mock to succeed on retry and tap the failed row.
        innerLoader.removeMappedResponses()
        Fixtures.stubAllAgencyAlerts(dataLoader: innerLoader)
        innerLoader.mock(data: Fixtures.loadData(file: "api_where_vehicle_1_4351.json")) { request in
            guard request.url?.path.hasSuffix(vehiclePath) == true else { return false }
            requestCount.withLock { $0 += 1 }
            return true
        }

        failedRow.action?()
        await gatedLoader.waitForRequest()

        #expect(delegate.dismissed.isEmpty)
        #expect(isLoading(try #require(rows(controller).first)))

        gatedLoader.releaseRequest()
        await controller.activeVehicleTask?.value
        // The list observes the answer, so it hears of it after the lookup ends.
        await poll(until: { !delegate.dismissed.isEmpty }, "The list never closed")

        #expect(requestCount.withLock { $0 } == 2)

        let shown = try #require(application.mapRegionManager.searchResponse)
        #expect(shown.results.count == 1)
        #expect((shown.results.first as? VehicleStatus)?.vehicleID == "1_4351")
        #expect(delegate.dismissed == [controller])
    }

    @Test(.timeLimit(.minutes(1)))
    func `Failing one vehicle keeps every row in place and shows retry on that row`() async throws {
        let loader = MockDataLoader(testName: name)
        let failureError = NSError(domain: "SearchResultsControllerTests", code: 500, userInfo: [NSLocalizedDescriptionKey: "Network error"])
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: failureError) { request in
            request.url?.path.hasSuffix("/api/where/vehicle/1_4351.json") ?? false
        })
        let application = application(loader)
        let delegate = RecordingModalDelegate()
        let controller = controller(
            results: [try vehicle(id: "1_4351"), try vehicle(id: "40_1001")],
            application: application,
            delegate: delegate
        )

        try #require(rows(controller).first).action?()
        await controller.activeVehicleTask?.value

        let updatedRows = rows(controller)
        #expect(updatedRows.map(\.title) == ["1_4351", "40_1001"])
        #expect(updatedRows[0].subtitle?.contains("Network error") == true)
        #expect(updatedRows[0].subtitle?.contains("Tap to retry") == true)
        #expect(updatedRows[1].subtitle == "King County Metro")
        #expect(errorRow(controller) == nil)
    }

    /// The failure shows on the row. A second error row below the list for the
    /// same failure would say it twice, and a toast would say it a third time.
    @Test(.timeLimit(.minutes(1)))
    func `A failed vehicle lookup shows only on its row`() async throws {
        let loader = MockDataLoader(testName: name)
        let failureError = NSError(domain: "SearchResultsControllerTests", code: 500, userInfo: [NSLocalizedDescriptionKey: "Network error"])
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: failureError) { request in
            request.url?.path.hasSuffix("/api/where/vehicle/1_4351.json") ?? false
        })
        let application = application(loader)
        let controller = controller(results: [try vehicle(id: "1_4351")], application: application, delegate: nil)

        try #require(rows(controller).first).action?()
        await controller.activeVehicleTask?.value
        // `displayError` was reached through a `Task`, so give it the chance to run.
        try await Task.sleep(for: .milliseconds(200))

        let analytics = try #require(application.analytics as? AnalyticsMock)
        #expect(analytics.reportedErrors.isEmpty)
        #expect(errorRow(controller) == nil)
        let failedRow = try #require(rows(controller).first)
        #expect(failedRow.subtitle?.contains("Network error") == true)
        #expect(failedRow.subtitle?.contains("Tap to retry") == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func `Closing controller cancels in-flight vehicle lookup before response lands`() async throws {
        let loader = GatedVehicleMockDataLoader(testName: name)
        defer { loader.gate.release() }
        loader.mock(data: Fixtures.loadData(file: "api_where_vehicle_1_4351.json")) { request in
            request.url?.path.hasSuffix("/api/where/vehicle/1_4351.json") ?? false
        }
        let application = application(loader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let delegate = RecordingModalDelegate()
        let controller = controller(results: [try vehicle(id: "1_4351")], application: application, delegate: delegate)

        try #require(rows(controller).first).action?()
        await loader.gate.waitUntilEntered()

        let task = try #require(controller.activeVehicleTask)
        controller.close()

        #expect(task.isCancelled)
        #expect(controller.activeVehicleTask == nil)
        #expect(delegate.dismissed == [controller])

        loader.gate.release()
        await task.value
        try await Task.sleep(for: .milliseconds(50))

        #expect(application.mapRegionManager.searchResponse == nil)
        #expect(!isLoading(try #require(rows(controller).first)))
        #expect(errorRow(controller) == nil)
        #expect(analytics.reportedErrors.isEmpty)
        #expect(delegate.dismissed == [controller])
    }

    @Test(.timeLimit(.minutes(1)))
    func `Tapping another search result cancels in-flight vehicle lookup and preserves selection`() async throws {
        let loader = GatedVehicleMockDataLoader(testName: name)
        defer { loader.gate.release() }
        loader.mock(data: Fixtures.loadData(file: "api_where_vehicle_1_4351.json")) { request in
            request.url?.path.hasSuffix("/api/where/vehicle/1_4351.json") ?? false
        }
        stubStopsForRoute(loader)
        let application = application(loader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let delegate = RecordingModalDelegate()
        let route = try Fixtures.createRoute(id: "40_100236")
        let controller = controller(results: [try vehicle(id: "1_4351"), route], application: application, delegate: delegate)

        try #require(rows(controller).first).action?()
        await loader.gate.waitUntilEntered()

        let task = try #require(controller.activeVehicleTask)
        try #require(rows(controller).last).action?()

        #expect(task.isCancelled)
        #expect(controller.activeVehicleTask == nil)
        #expect((application.mapRegionManager.searchResponse?.results.first as? Route)?.id == "40_100236")
        #expect(delegate.dismissed == [controller])

        loader.gate.release()
        await task.value
        try await Task.sleep(for: .milliseconds(50))

        let finalResult = try #require(application.mapRegionManager.searchResponse?.results.first)
        #expect(!(finalResult is VehicleStatus))
        #expect(!isLoading(try #require(rows(controller).first)))
        #expect(analytics.reportedErrors.isEmpty)
        #expect(delegate.dismissed == [controller])
    }
}

private nonisolated final class VehicleLookupGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            return waiters
        }
        for waiter in toResume {
            waiter.resume()
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if released { return true }
                releaseWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func waitUntilEntered() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let shouldResume = lock.withLock { () -> Bool in
                if entered { return true }
                enteredWaiters.append(continuation)
                return false
            }
            if shouldResume {
                continuation.resume()
            }
        }
    }

    func release() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            return waiters
        }
        for waiter in toResume {
            waiter.resume()
        }
    }
}

private nonisolated final class GatedVehicleMockDataLoader: MockDataLoader, @unchecked Sendable {
    let gate = VehicleLookupGate()

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let result = try await super.data(for: request)
        if request.url?.path.contains("/api/where/vehicle/") == true {
            await gate.enterAndWait()
        }
        return result
    }
}
