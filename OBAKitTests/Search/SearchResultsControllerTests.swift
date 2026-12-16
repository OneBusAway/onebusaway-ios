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

/// The UIKit search results list: which rows it builds, and where each one goes
/// when tapped. `SearchViewModelTests` covers the view model underneath it.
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

    private func rows(_ controller: SearchResultsController) -> [AnyOBAListViewItem] {
        controller.items(for: OBAListView()).flatMap(\.contents)
    }

    private func string(_ text: OBAListRowConfiguration.LabelText?) -> String? {
        if case .string(let value) = text { return value }
        return nil
    }

    /// The row's title and subtitle, whichever row style it uses.
    private func texts(_ row: AnyOBAListViewItem) -> (title: String?, subtitle: String?) {
        if let row = row.as(OBAListRowView.SubtitleViewModel.self) {
            return (string(row.title), string(row.subtitle))
        }
        if let row = row.as(OBAListRowView.DefaultViewModel.self) {
            return (string(row.title), nil)
        }
        return (nil, nil)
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

    // MARK: - Rows

    @Test func `Each result becomes one row with its name, and its agency where it has one`() throws {
        let application = application(MockDataLoader(testName: name))
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let results: [Any] = [place(named: "Pike Place Market"), try Fixtures.createRoute(id: "1_44"), stop, try vehicle(id: "1_4351")]

        let rows = rows(controller(results: results, application: application, delegate: nil))

        #expect(rows.count == 4)
        #expect(texts(rows[0]) == ("Pike Place Market", nil))
        #expect(texts(rows[1]) == ("1", "Test Agency"))
        #expect(texts(rows[2]) == (stop.name, nil))
        #expect(texts(rows[3]) == ("1_4351", "King County Metro"))
    }

    @Test func `A vehicle with no ID gets no row`() throws {
        let application = application(MockDataLoader(testName: name))
        let results: [Any] = [try vehicle(id: nil), try vehicle(id: "1_4351")]

        let rows = rows(controller(results: results, application: application, delegate: nil))

        #expect(rows.count == 1)
        #expect(texts(rows[0]).title == "1_4351")
    }

    /// A vehicle row fetches the vehicle when tapped, so it can't work without a server.
    @Test func `Vehicles get no row when there is no transit data service`() throws {
        let application = try applicationWithoutAPIService()
        let results: [Any] = [try vehicle(id: "1_4351"), place(named: "Pike Place Market")]

        let rows = rows(controller(results: results, application: application, delegate: nil))

        #expect(rows.count == 1)
        #expect(texts(rows[0]).title == "Pike Place Market")
    }

    // MARK: - Taps

    @Test func `Tapping a stop shows just that stop on the map and closes the list`() throws {
        let application = application(MockDataLoader(testName: name))
        let stops = try Fixtures.loadSomeStops()
        let delegate = RecordingModalDelegate()
        let controller = controller(results: [stops[0], stops[1]], application: application, delegate: delegate)

        let row = rows(controller)[1]
        row.onSelectAction?(row)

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

        let row = rows(controller)[1]
        row.onSelectAction?(row)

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

        let row = rows(controller)[1]
        row.onSelectAction?(row)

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
            row.onSelectAction?(row)
        }

        let shown = try #require(application.mapRegionManager.searchResponse)
        #expect(shown.results.count == 1)
        #expect((shown.results.first as? VehicleStatus)?.vehicleID == "1_4351")
        #expect(delegate.dismissed == [controller])
    }

    // MARK: - Empty State

    @Test func `Empty search results show formatted empty view for the query`() throws {
        let application = application(MockDataLoader(testName: name))
        let controller = controller(query: "44", results: [], application: application, delegate: nil)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()

        #expect(controller.items(for: OBAListView()).isEmpty)

        guard case .standard(let viewModel) = controller.emptyData(for: OBAListView()) else {
            Issue.record("Expected standard empty data view model")
            return
        }

        #expect(viewModel.title == "No results found for '44'")
        #expect(viewModel.body == nil)
        #expect(viewModel.image != nil)

        let collectionView = try #require(controller.scrollView as? UICollectionView)
        let emptyView = try #require(collectionView.backgroundView as? EmptyDataSetView)
        #expect(emptyView.titleLabel.text == "No results found for '44'")
    }

    @Test func `Empty search results with blank query fall back to generic no results title`() throws {
        let application = application(MockDataLoader(testName: name))
        let controller = controller(query: "   ", results: [], application: application, delegate: nil)

        guard case .standard(let viewModel) = controller.emptyData(for: OBAListView()) else {
            Issue.record("Expected standard empty data view model")
            return
        }

        #expect(viewModel.title == "No results found")
    }

    @Test func `Results that cannot be shown get their own empty message`() throws {
        let application = try applicationWithoutAPIService()
        let controller = controller(results: [try vehicle(id: "1_4351")], application: application, delegate: nil)

        #expect(rows(controller).isEmpty)
        guard case .standard(let viewModel) = controller.emptyData(for: OBAListView()) else {
            Issue.record("Expected a standard empty view")
            return
        }

        #expect(viewModel.title == "Results can't be shown")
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

        // First tap fails: controller remains open and marks the failed row for inline retry.
        let initialRow = try #require(rows(controller).first)
        initialRow.onSelectAction?(initialRow)
        await controller.activeVehicleTask?.value

        #expect(requestCount.withLock { $0 } == 1)
        #expect(delegate.dismissed.isEmpty)
        #expect(application.mapRegionManager.searchResponse == nil)

        let failedRow = try #require(rows(controller).first)
        let failedSubtitle = try #require(texts(failedRow).subtitle)
        #expect(texts(failedRow).title == "1_4351")
        #expect(failedSubtitle.contains("Vehicle lookup failed"))
        #expect(failedSubtitle.contains("Tap to retry"))
        #expect(failedRow.as(OBAListRowView.SubtitleViewModel.self)?.image != nil)

        // Swap the mock to succeed on retry and tap the failed row.
        innerLoader.removeMappedResponses()
        Fixtures.stubAllAgencyAlerts(dataLoader: innerLoader)
        innerLoader.mock(data: Fixtures.loadData(file: "api_where_vehicle_1_4351.json")) { request in
            guard request.url?.path.hasSuffix(vehiclePath) == true else { return false }
            requestCount.withLock { $0 += 1 }
            return true
        }

        failedRow.onSelectAction?(failedRow)
        await gatedLoader.waitForRequest()

        #expect(delegate.dismissed.isEmpty)
        let loadingRow = try #require(rows(controller).first)
        #expect(texts(loadingRow).subtitle == Strings.loading)

        gatedLoader.releaseRequest()
        await controller.activeVehicleTask?.value

        #expect(requestCount.withLock { $0 } == 2)

        let shown = try #require(application.mapRegionManager.searchResponse)
        #expect(shown.results.count == 1)
        #expect((shown.results.first as? VehicleStatus)?.vehicleID == "1_4351")
        #expect(delegate.dismissed == [controller])
    }

    @Test(.timeLimit(.minutes(1)))
    func `Failing one vehicle only marks that row for retry`() async throws {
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

        let firstRow = try #require(rows(controller).first)
        firstRow.onSelectAction?(firstRow)
        await controller.activeVehicleTask?.value

        let updatedRows = rows(controller)
        #expect(updatedRows.count == 2)
        #expect(texts(updatedRows[0]).subtitle?.contains("Tap to retry") == true)
        #expect(updatedRows[0].as(OBAListRowView.SubtitleViewModel.self)?.image != nil)
        #expect(texts(updatedRows[1]) == ("40_1001", "King County Metro"))
        #expect(updatedRows[1].as(OBAListRowView.SubtitleViewModel.self)?.image == nil)
    }

    /// The failure shows on the row. A second error toast for the same failure would
    /// say it twice, which the SwiftUI search sheet doesn't do.
    @Test(.timeLimit(.minutes(1)))
    func `A failed vehicle lookup shows only the inline retry row`() async throws {
        let loader = MockDataLoader(testName: name)
        let failureError = NSError(domain: "SearchResultsControllerTests", code: 500, userInfo: [NSLocalizedDescriptionKey: "Network error"])
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: failureError) { request in
            request.url?.path.hasSuffix("/api/where/vehicle/1_4351.json") ?? false
        })
        let application = application(loader)
        let controller = controller(results: [try vehicle(id: "1_4351")], application: application, delegate: nil)

        let row = try #require(rows(controller).first)
        row.onSelectAction?(row)
        await controller.activeVehicleTask?.value
        // `displayError` was reached through a `Task`, so give it the chance to run.
        try await Task.sleep(for: .milliseconds(200))

        let analytics = try #require(application.analytics as? AnalyticsMock)
        #expect(analytics.reportedErrors.isEmpty)
        #expect(texts(try #require(rows(controller).first)).subtitle?.contains("Tap to retry") == true)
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

        let row = try #require(rows(controller).first)
        let initialSubtitle = texts(row).subtitle
        row.onSelectAction?(row)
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
        #expect(texts(try #require(rows(controller).first)).subtitle == initialSubtitle)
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

        let vehicleRow = try #require(rows(controller).first)
        let initialVehicleSubtitle = texts(vehicleRow).subtitle
        vehicleRow.onSelectAction?(vehicleRow)
        await loader.gate.waitUntilEntered()

        let task = try #require(controller.activeVehicleTask)
        let routeRow = try #require(rows(controller).last)
        routeRow.onSelectAction?(routeRow)

        #expect(task.isCancelled)
        #expect(controller.activeVehicleTask == nil)
        #expect((application.mapRegionManager.searchResponse?.results.first as? Route)?.id == "40_100236")
        #expect(delegate.dismissed == [controller])

        loader.gate.release()
        await task.value
        try await Task.sleep(for: .milliseconds(50))

        let finalResult = try #require(application.mapRegionManager.searchResponse?.results.first)
        #expect(!(finalResult is VehicleStatus))
        #expect(texts(try #require(rows(controller).first)).subtitle == initialVehicleSubtitle)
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
