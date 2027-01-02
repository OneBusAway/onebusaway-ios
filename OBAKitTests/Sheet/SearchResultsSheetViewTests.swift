//
//  SearchResultsSheetViewTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Everything the disambiguation sheet decides: which rows it builds, which failure
/// it surfaces inline, and the order in which selecting a row resolves, unwinds, and
/// presents. Asserted against the extracted pieces rather than a view host, the same
/// way `RouteStopsSheetViewTests` does.
@Suite(.serialized)
final class SearchResultsSheetViewTests: OBATestCase {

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

    @MainActor
    private func makeApplication(dataLoader: MockDataLoader) -> Application {
        buildApplication(queue: queue, dataLoader: dataLoader)
    }

    @MainActor
    private func makeSelection(
        dataLoader: MockDataLoader,
        onPresentVehicleTrip: @escaping (VehicleStatus) -> Void = { _ in }
    ) -> (SearchResultsSelection, SheetCoordinator<AppSheetRoute>, MapSearchDisplayModel) {
        let application = makeApplication(dataLoader: dataLoader)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let displayModel = MapSearchDisplayModel()
        let router = SearchResultRouter(
            application: application,
            coordinator: coordinator,
            displayModel: displayModel,
            onPresentVehicleTrip: onPresentVehicleTrip
        )
        return (SearchResultsSelection(router: router), coordinator, displayModel)
    }

    /// A vehicle whose trip isn't in the references, as a vehicle search returns
    /// for one not on a trip: `TripConvertible(vehicleStatus:)` is nil for it.
    private func makeTriplessVehicle() throws -> VehicleStatus {
        try Fixtures.dictionaryToModel(type: VehicleStatus.self, dictionary: [
            "vehicleId": "1_9999",
            "lastUpdateTime": 1588888744000,
            "lastLocationUpdateTime": 1588888744000,
            "phase": "in_progress",
            "status": "SCHEDULED",
            "tripId": "1_isolated_trip",
            "tripStatus": [
                "activeTripId": "1_isolated_trip",
                "blockTripSequence": 1,
                "closestStop": "1_100",
                "closestStopTimeOffset": 0,
                "distanceAlongTrip": 100.0,
                "lastKnownDistanceAlongTrip": 0.0,
                "lastKnownOrientation": 0.0,
                "lastLocationUpdateTime": 1588888744000,
                "lastUpdateTime": 1588888744000,
                "nextStop": "1_101",
                "nextStopTimeOffset": 60,
                "orientation": 0.0,
                "phase": "in_progress",
                "predicted": true,
                "scheduleDeviation": 0,
                "scheduledDistanceAlongTrip": 100.0,
                "serviceDate": 1588834800000,
                "situationIds": [],
                "status": "SCHEDULED",
                "totalDistanceAlongTrip": 1000.0,
                "vehicleId": "1_9999"
            ] as [String: Any]
        ])
    }

    private func makeVehicle(id: String?, agency: String = "Metro Transit") throws -> AgencyVehicle {
        var dictionary: [String: Any] = ["id": "1", "name": agency]
        if let id { dictionary["vehicle_id"] = id }
        return try Fixtures.dictionaryToModel(type: AgencyVehicle.self, dictionary: dictionary)
    }

    // MARK: - Row mapping

    @Test @MainActor
    func `Rows carry one entry per result, keyed by the model's id`() throws {
        let application = makeApplication(dataLoader: MockDataLoader(testName: name))
        let stops = try Array(Fixtures.loadSomeStops().prefix(3))

        let rows = SearchResultRow.rows(
            for: stops,
            loadingVehicleID: nil,
            application: application,
            onSelectVehicle: { _ in },
            onSelect: { _ in }
        )

        #expect(rows.count == 3)
        #expect(rows.map(\.title) == stops.map(\.name))
        // Row identity comes from the stop id, not the title: two stops on opposite
        // sides of one corner share a name, which is exactly the case a
        // disambiguation list exists to handle.
        #expect(Set(rows.map(\.id)).count == 3)
        for (row, stop) in zip(rows, stops) {
            #expect(row.id.contains(stop.id))
        }
    }

    /// A vehicle needs a second request before it can be routed, so its row shows
    /// progress in place instead of navigating immediately.
    @Test @MainActor
    func `The vehicle being fetched becomes a loading row and the others stay tappable`() throws {
        let application = makeApplication(dataLoader: MockDataLoader(testName: name))
        let vehicles = [try makeVehicle(id: "1_1156"), try makeVehicle(id: "1_1157")]

        let rows = SearchResultRow.rows(
            for: vehicles,
            loadingVehicleID: "1_1156",
            application: application,
            onSelectVehicle: { _ in },
            onSelect: { _ in }
        )

        #expect(rows.count == 2)
        if case .loading = rows[0].kind {} else {
            Issue.record("The vehicle being fetched should render as a loading row")
        }
        #expect(rows[0].action == nil)

        if case .loading = rows[1].kind {
            Issue.record("Only the vehicle being fetched should render as a loading row")
        }
        #expect(rows[1].action != nil)
    }

    @Test @MainActor
    func `A tapped vehicle row selects by vehicle id rather than by result`() throws {
        let application = makeApplication(dataLoader: MockDataLoader(testName: name))
        let vehicle = try makeVehicle(id: "1_1156")
        var selectedVehicleID: String?
        var selectedResults = 0

        let rows = SearchResultRow.rows(
            for: [vehicle],
            loadingVehicleID: nil,
            application: application,
            onSelectVehicle: { selectedVehicleID = $0 },
            onSelect: { _ in selectedResults += 1 }
        )
        rows.first?.action?()

        #expect(selectedVehicleID == "1_1156")
        #expect(selectedResults == 0)
    }

    /// `AgencyVehicle.vehicleID` is optional, and a vehicle with no id can neither be
    /// fetched nor routed.
    @Test @MainActor
    func `A vehicle with no id produces no row`() throws {
        let application = makeApplication(dataLoader: MockDataLoader(testName: name))

        let rows = SearchResultRow.rows(
            for: [try makeVehicle(id: nil)],
            loadingVehicleID: nil,
            application: application,
            onSelectVehicle: { _ in },
            onSelect: { _ in }
        )

        #expect(rows.isEmpty)
    }

    @Test @MainActor
    func `A tapped non-vehicle row selects the result itself`() throws {
        let application = makeApplication(dataLoader: MockDataLoader(testName: name))
        let stop = try #require(try Fixtures.loadSomeStops().first)
        var selected: Stop?

        let rows = SearchResultRow.rows(
            for: [stop],
            loadingVehicleID: nil,
            application: application,
            onSelectVehicle: { _ in },
            onSelect: { selected = $0 as? Stop }
        )
        rows.first?.action?()

        #expect(selected === stop)
    }

    // MARK: - Inline error row

    @Test @MainActor
    func `No failure produces no error row`() {
        #expect(SearchResultRow.inlineErrorRow(
            selectionError: nil,
            failedResult: nil,
            onRetrySelect: { _ in }
        ) == nil)
    }

    /// The regression this sheet shipped with: a failed resolve was dropped on the
    /// floor, so the tapped row simply did nothing — no error, no spinner, no
    /// navigation. It has to reach the same inline row a vehicle failure does.
    @Test @MainActor
    func `A failed resolve produces an error row that retries the same result`() throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        var retried: Stop?

        let row = try #require(SearchResultRow.inlineErrorRow(
            selectionError: UnstructuredError("boom"),
            failedResult: stop,
            onRetrySelect: { retried = $0 as? Stop }
        ))
        row.action?()

        #expect(row.title == UnstructuredError("boom").localizedDescription)
        #expect(retried === stop)
    }

    // MARK: - Shared list

    /// `SearchResultsList` is drawn by this sheet and by the classic layout's
    /// `SearchResultsController`; each passes its own handlers.
    @MainActor
    private func makeList(
        results: [Any],
        selectionError: Error? = nil,
        failedResult: Any? = nil,
        onSelect: @escaping (Any) -> Void,
        onSelectVehicle: @escaping (String) -> Void
    ) -> SearchResultsList {
        let response = SearchResponse(request: SearchRequest(query: "1", type: .route), results: results, boundingRegion: nil, error: nil)
        return SearchResultsList(
            viewModel: SearchViewModel(searchResponse: response, apiService: nil),
            application: makeApplication(dataLoader: MockDataLoader(testName: name)),
            selectionError: selectionError,
            failedResult: failedResult,
            onSelect: onSelect,
            onSelectVehicle: onSelectVehicle
        )
    }

    @Test @MainActor
    func `The shared list sends a vehicle tap to its vehicle handler and any other tap to its select handler`() throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        var selected: Stop?
        var selectedVehicleID: String?

        let list = makeList(
            results: [stop, try makeVehicle(id: "1_1156")],
            onSelect: { selected = $0 as? Stop },
            onSelectVehicle: { selectedVehicleID = $0 }
        )
        list.rows[0].action?()
        list.rows[1].action?()

        #expect(selected === stop)
        #expect(selectedVehicleID == "1_1156")
    }

    @Test @MainActor
    func `The shared list's error row retries the failed result through its select handler`() throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        var retried: Stop?

        let list = makeList(
            results: [stop],
            selectionError: UnstructuredError("boom"),
            failedResult: stop,
            onSelect: { retried = $0 as? Stop },
            onSelectVehicle: { _ in }
        )
        try #require(list.errorRow).action?()

        #expect(retried === stop)
    }

    @Test @MainActor
    func `A failed vehicle lookup shows its error and retry on the vehicle row`() async throws {
        var retried: [String] = []
        let list = makeList(
            results: [try makeVehicle(id: "1_1156"), try makeVehicle(id: "1_1157")],
            onSelect: { _ in },
            onSelectVehicle: { retried.append($0) }
        )

        await list.viewModel.selectVehicle(vehicleID: "1_1156")

        let error = try #require(list.viewModel.vehicleError)
        let rows = list.rows
        #expect(rows.map(\.title) == ["1_1156", "1_1157"])
        #expect(rows[0].subtitle == "\(error.localizedDescription) · Tap to retry")
        #expect(rows[1].subtitle == "Metro Transit")
        #expect(list.errorRow == nil)

        rows[0].action?()
        #expect(retried == ["1_1156"])
    }

    @Test @MainActor
    func `Results that build no rows say they can't be shown`() throws {
        let list = makeList(
            results: [try makeVehicle(id: nil), try makeVehicle(id: nil)],
            onSelect: { _ in },
            onSelectVehicle: { _ in }
        )

        #expect(list.rows.isEmpty)
        #expect(SearchResultsList.resultsUnavailableTitle == "Results can't be shown")
        if case .resultsUnavailable = list.content {} else {
            Issue.record("Expected the results-unavailable state, got \(list.content)")
        }
    }

    @Test @MainActor
    func `Results that build rows still use the list state`() throws {
        let stop = try #require(try Fixtures.loadSomeStops().first)
        let list = makeList(
            results: [stop],
            onSelect: { _ in },
            onSelectVehicle: { _ in }
        )

        if case .rows(let rows) = list.content {
            #expect(rows.count == 1)
            #expect(rows[0].title == stop.name)
        } else {
            Issue.record("Expected the rows state, got \(list.content)")
        }
    }

    // MARK: - Selecting a row

    /// Resolve, then unwind, then present — and `popToRoot()` rather than a `pop()`
    /// per layer, because both the stacked results sheet and the `.search` route
    /// beneath it have to come off.
    @Test @MainActor
    func `Selecting a result unwinds to root and presents it`() async throws {
        let (selection, coordinator, displayModel) = makeSelection(dataLoader: MockDataLoader(testName: name))
        coordinator.push(.search)
        let stop = try #require(try Fixtures.loadSomeStops().first)
        coordinator.push(.searchResults(SearchResponse(
            request: SearchRequest(query: "1", type: .stopNumber),
            results: [stop],
            boundingRegion: nil,
            error: nil
        )))

        await selection.select(stop, coordinator: coordinator)

        #expect(selection.error == nil)
        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])
        #expect(displayModel.owner == .stopDetails(stopID: stop.id))
    }

    /// A vehicle with no trip opens nothing, only an alert on whichever sheet is
    /// on top. Unwinding first left that alert on this results sheet as SwiftUI
    /// tore it down, so the results stay up and the alert shows over them.
    @Test @MainActor
    func `Selecting a vehicle with no trip keeps the results up and still presents it`() async throws {
        var presentedVehicleIDs: [String] = []
        let (selection, coordinator, _) = makeSelection(dataLoader: MockDataLoader(testName: name)) {
            presentedVehicleIDs.append($0.vehicleID)
        }
        coordinator.push(.search)
        let vehicle = try makeTriplessVehicle()
        try #require(TripConvertible(vehicleStatus: vehicle) == nil, "Precondition: the vehicle must have no trip")
        coordinator.push(.searchResults(SearchResponse(
            request: SearchRequest(query: "9999", type: .vehicleID),
            results: [vehicle],
            boundingRegion: nil,
            error: nil
        )))
        let routesBefore = coordinator.allRoutes

        await selection.select(vehicle, coordinator: coordinator)

        // Bound to a Bool: a failing #expect that reflects a route holding a
        // search response crashes the reporter.
        let resultsStillUp = coordinator.allRoutes == routesBefore
        #expect(resultsStillUp)
        #expect(presentedVehicleIDs == ["1_9999"])
    }

    /// The Critical: `stops-for-route` fails, so there is nothing to show. The sheet
    /// has to stay up and say so rather than leave the row silently dead.
    @Test @MainActor
    func `A failed resolve keeps the sheet up and records the error and the result`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: "not json".data(using: .utf8)!) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let (selection, coordinator, _) = makeSelection(dataLoader: dataLoader)
        coordinator.push(.search)
        let route = try Fixtures.createRoute(id: "1_100002")

        await selection.select(route, coordinator: coordinator)

        #expect(selection.error != nil)
        #expect((selection.failedResult as? Route) === route)
        #expect(coordinator.currentRoute == .search, "The results sheet must stay up to show the failure")
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    /// `SearchResultRouter.resolve` returns nil with no `lastError` for a result type
    /// it doesn't handle. That's a programming error rather than anything the user
    /// did, but the row still can't be a no-op.
    @Test @MainActor
    func `An unhandled result type still reports an error`() async {
        let (selection, coordinator, _) = makeSelection(dataLoader: MockDataLoader(testName: name))

        await selection.select("not a search result", coordinator: coordinator)

        #expect(selection.error?.localizedDescription == SearchResultsSelection.unresolvableText)
        #expect(selection.failedResult != nil)
    }

    /// Retrying has to clear the previous failure, or the error row outlives the
    /// error and the sheet reports a failure that no longer happened.
    @Test @MainActor
    func `A successful retry clears the recorded failure`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: "not json".data(using: .utf8)!) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let (selection, coordinator, _) = makeSelection(dataLoader: dataLoader)
        coordinator.push(.search)
        let route = try Fixtures.createRoute(id: "1_100002")

        await selection.select(route, coordinator: coordinator)
        #expect(selection.error != nil)

        // replaceMappedResponses replaces the *entire* table, so re-register the
        // regions/agencies mocks that the Application's background tasks rely on.
        // Dropping them lets the regions refresh land on an unmocked URL, and
        // MockDataLoader's fatalError takes the whole test host down — attributed to
        // whichever test happened to be in flight, not this one.
        dataLoader.replaceMappedResponses { loader in
            stubRegions(dataLoader: loader)
            stubAgenciesWithCoverage(dataLoader: loader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            loader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
                request.url?.path.contains("/api/where/stops-for-route") ?? false
            }
        }

        await selection.select(route, coordinator: coordinator)

        #expect(selection.error == nil)
        #expect(selection.failedResult == nil)
        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes.contains { if case .routeStops = $0 { return true } else { return false } })
    }

    // MARK: - Concurrent selection races (#2172)

    /// Tapping Route A and then Route B on the same results sheet leaves
    /// `coordinator.allRoutes` unchanged across both taps. If the abandoned
    /// Route A request resolves first, it must not unwind or present Route A
    /// over the newer tap for Route B.
    @Test @MainActor
    func `Superseded route tap resolving first does not open over the newer tap`() async throws {
        let routeA = try Fixtures.createRoute(id: "1_100002")
        let routeB = try Fixtures.createRoute(id: "1_44")
        let gateA = SelectionRequestGate()
        let gateB = SelectionRequestGate()
        defer {
            gateA.release()
            gateB.release()
        }

        let dataLoader = PerPathGatedMockDataLoader(testName: name, gates: [
            "/api/where/stops-for-route/1_100002": gateA,
            "/api/where/stops-for-route/1_44": gateB
        ])
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_100002") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_route_1_44.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_44") ?? false
        }

        let (selection, coordinator, displayModel) = makeSelection(dataLoader: dataLoader)
        coordinator.push(.search)
        let resultsRoute = AppSheetRoute.searchResults(SearchResponse(
            request: SearchRequest(query: "4", type: .route),
            results: [routeA, routeB],
            boundingRegion: nil,
            error: nil
        ))
        coordinator.push(resultsRoute)

        let taskA = Task { await selection.select(routeA, coordinator: coordinator) }
        await gateA.waitUntilEntered()

        let taskB = Task { await selection.select(routeB, coordinator: coordinator) }
        await gateB.waitUntilEntered()

        // Abandoned tap A finishes first; it must be ignored while B is in flight.
        gateA.release()
        await taskA.value

        #expect(coordinator.currentRoute == .search)
        #expect(coordinator.stackedRoutes == [resultsRoute])
        #expect(displayModel.owner == nil)
        #expect(selection.error == nil)

        // Newer tap B finishes and presents Route B.
        gateB.release()
        await taskB.value

        #expect(selection.error == nil)
        #expect(coordinator.currentRoute == .home)
        if case .routeStops(let stopsForRoute) = coordinator.stackedRoutes.first {
            #expect(stopsForRoute.id == "1_44")
        } else {
            Issue.record("Expected Route B (.routeStops) to be presented, got \(coordinator.stackedRoutes)")
        }
        if case .routeStops(let stopsForRoute) = displayModel.owner {
            #expect(stopsForRoute.id == "1_44")
        } else {
            Issue.record("Expected displayModel.owner to be Route B, got \(String(describing: displayModel.owner))")
        }
    }

    /// If the newer tap fails (keeping the results sheet up with the same
    /// route stack), the abandoned earlier tap succeeding later must not
    /// unwind the sheet or replace the error with the abandoned route.
    @Test @MainActor
    func `Superseded route tap succeeding later cannot dismiss a newer tap's error`() async throws {
        let routeA = try Fixtures.createRoute(id: "1_100002")
        let routeB = try Fixtures.createRoute(id: "1_44")
        let gateA = SelectionRequestGate()
        let gateB = SelectionRequestGate()
        defer {
            gateA.release()
            gateB.release()
        }

        let dataLoader = PerPathGatedMockDataLoader(testName: name, gates: [
            "/api/where/stops-for-route/1_100002": gateA,
            "/api/where/stops-for-route/1_44": gateB
        ])
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_100002") ?? false
        }
        dataLoader.mock(data: Data("not json".utf8)) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_44") ?? false
        }

        let (selection, coordinator, displayModel) = makeSelection(dataLoader: dataLoader)
        coordinator.push(.search)
        let resultsRoute = AppSheetRoute.searchResults(SearchResponse(
            request: SearchRequest(query: "4", type: .route),
            results: [routeA, routeB],
            boundingRegion: nil,
            error: nil
        ))
        coordinator.push(resultsRoute)

        let taskA = Task { await selection.select(routeA, coordinator: coordinator) }
        await gateA.waitUntilEntered()

        let taskB = Task { await selection.select(routeB, coordinator: coordinator) }
        await gateB.waitUntilEntered()

        // Newer tap B fails first, leaving the sheet up with Route B's error.
        gateB.release()
        await taskB.value

        #expect(selection.error != nil)
        #expect((selection.failedResult as? Route) === routeB)
        #expect(coordinator.currentRoute == .search)
        #expect(coordinator.stackedRoutes == [resultsRoute])

        // Abandoned tap A succeeds later; it must not tear down the sheet or open Route A.
        gateA.release()
        await taskA.value

        #expect(coordinator.currentRoute == .search)
        #expect(coordinator.stackedRoutes == [resultsRoute])
        #expect(displayModel.owner == nil)
        #expect(selection.error != nil)
        #expect((selection.failedResult as? Route) === routeB)
    }

    /// If the abandoned earlier tap fails while the newer tap is still loading,
    /// it must not write `selection.error` or `selection.failedResult`.
    @Test @MainActor
    func `Superseded route tap failing does not clobber an in-flight newer tap`() async throws {
        let routeA = try Fixtures.createRoute(id: "1_100002")
        let routeB = try Fixtures.createRoute(id: "1_44")
        let gateA = SelectionRequestGate()
        let gateB = SelectionRequestGate()
        defer {
            gateA.release()
            gateB.release()
        }

        let dataLoader = PerPathGatedMockDataLoader(testName: name, gates: [
            "/api/where/stops-for-route/1_100002": gateA,
            "/api/where/stops-for-route/1_44": gateB
        ])
        dataLoader.mock(data: Data("not json".utf8)) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_100002") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_route_1_44.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_44") ?? false
        }

        let (selection, coordinator, displayModel) = makeSelection(dataLoader: dataLoader)
        coordinator.push(.search)
        let resultsRoute = AppSheetRoute.searchResults(SearchResponse(
            request: SearchRequest(query: "4", type: .route),
            results: [routeA, routeB],
            boundingRegion: nil,
            error: nil
        ))
        coordinator.push(resultsRoute)

        let taskA = Task { await selection.select(routeA, coordinator: coordinator) }
        await gateA.waitUntilEntered()

        let taskB = Task { await selection.select(routeB, coordinator: coordinator) }
        await gateB.waitUntilEntered()

        // Abandoned tap A fails first while tap B is still resolving.
        gateA.release()
        await taskA.value

        #expect(selection.error == nil)
        #expect(selection.failedResult == nil)

        // Newer tap B succeeds cleanly with no stale error left behind.
        gateB.release()
        await taskB.value

        #expect(selection.error == nil)
        #expect(selection.failedResult == nil)
        #expect(coordinator.currentRoute == .home)
        if case .routeStops(let stopsForRoute) = coordinator.stackedRoutes.first {
            #expect(stopsForRoute.id == "1_44")
        } else {
            Issue.record("Expected Route B (.routeStops) to be presented, got \(coordinator.stackedRoutes)")
        }
        if case .routeStops(let stopsForRoute) = displayModel.owner {
            #expect(stopsForRoute.id == "1_44")
        } else {
            Issue.record("Expected displayModel.owner to be Route B, got \(String(describing: displayModel.owner))")
        }
    }

    /// Defensive same-turn case: if a cancelled task enters `select(_:coordinator:)`
    /// after a newer selection has already started, it must exit immediately without
    /// bumping the selection generation, clearing state, or issuing a request.
    @Test @MainActor
    func `A pre-cancelled selection does not invalidate an in-flight newer tap`() async throws {
        let routeA = try Fixtures.createRoute(id: "1_100002")
        let routeB = try Fixtures.createRoute(id: "1_44")
        let gateB = SelectionRequestGate()
        defer { gateB.release() }

        let dataLoader = PerPathGatedMockDataLoader(testName: name, gates: [
            "/api/where/stops-for-route/1_44": gateB
        ])
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_100002") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_route_1_44.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_44") ?? false
        }

        let (selection, coordinator, displayModel) = makeSelection(dataLoader: dataLoader)
        dataLoader.resetRecordedRequestURLs()
        coordinator.push(.search)
        let resultsRoute = AppSheetRoute.searchResults(SearchResponse(
            request: SearchRequest(query: "4", type: .route),
            results: [routeA, routeB],
            boundingRegion: nil,
            error: nil
        ))
        coordinator.push(resultsRoute)

        let taskB = Task { await selection.select(routeB, coordinator: coordinator) }
        await gateB.waitUntilEntered()

        let cancelledTaskA = Task { await selection.select(routeA, coordinator: coordinator) }
        cancelledTaskA.cancel()
        await cancelledTaskA.value

        gateB.release()
        await taskB.value

        // Without the early return, the cancelled tap would bump the selection
        // generation and route B below would never be presented; those checks
        // catch it. This request check can't on its own: `RetryPolicy` stops a
        // cancelled task before its request reaches any loader.
        #expect(dataLoader.recordedRequestURLs.filter { $0.path.contains("/api/where/stops-for-route/1_100002") }.isEmpty)
        #expect(selection.error == nil)
        #expect(coordinator.currentRoute == .home)
        if case .routeStops(let stopsForRoute) = coordinator.stackedRoutes.first {
            #expect(stopsForRoute.id == "1_44")
        } else {
            Issue.record("Expected Route B (.routeStops) to be presented, got \(coordinator.stackedRoutes)")
        }
        if case .routeStops(let stopsForRoute) = displayModel.owner {
            #expect(stopsForRoute.id == "1_44")
        } else {
            Issue.record("Expected displayModel.owner to be Route B, got \(String(describing: displayModel.owner))")
        }
    }

    // MARK: - Observation & Lifecycle

    @Test @MainActor
    func `Observation notifies error readers on failure and clear`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Data("not json".utf8)) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let (selection, coordinator, _) = makeSelection(dataLoader: dataLoader)
        coordinator.push(.search)
        let route = try Fixtures.createRoute(id: "1_100002")
        let errorChanges = ObservedChangeCounter { _ = selection.error }

        await selection.select(route, coordinator: coordinator)
        #expect(selection.error != nil)
        #expect(errorChanges.count >= 1)

        let countAfterFailure = errorChanges.count
        dataLoader.replaceMappedResponses { loader in
            stubRegions(dataLoader: loader)
            stubAgenciesWithCoverage(dataLoader: loader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
            loader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
                request.url?.path.contains("/api/where/stops-for-route") ?? false
            }
        }

        await selection.select(route, coordinator: coordinator)
        #expect(selection.error == nil)
        #expect(errorChanges.count > countAfterFailure)
    }

    @Test @MainActor
    func `SearchResultsSelection deallocates cleanly`() {
        let application = makeApplication(dataLoader: MockDataLoader(testName: name))
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let router = SearchResultRouter(
            application: application,
            coordinator: coordinator,
            displayModel: MapSearchDisplayModel(),
            onPresentVehicleTrip: { _ in }
        )

        weak let weakSelection: SearchResultsSelection?
        do {
            let selection = SearchResultsSelection(router: router)
            weakSelection = selection
            #expect(selection.error == nil)
        }

        #expect(weakSelection == nil)
    }
}

/// Deterministic barrier holding a mocked request open until a test releases it.
private nonisolated final class SelectionRequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            entered = true
            let waiters = enteredWaiters
            enteredWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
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
        let waitersToResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            let waiters = releaseWaiters
            releaseWaiters.removeAll()
            return waiters
        }
        for waiter in waitersToResume {
            waiter.resume()
        }
    }
}

/// `MockDataLoader` subclass that suspends requests matching specific path
/// substrings on independent gates so tests can control exact completion order.
private nonisolated final class PerPathGatedMockDataLoader: MockDataLoader, @unchecked Sendable {
    private let gates: [(pathSubstring: String, gate: SelectionRequestGate)]

    init(testName: String, gates: KeyValuePairs<String, SelectionRequestGate>) {
        self.gates = gates.map { ($0.key, $0.value) }
        super.init(testName: testName)
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let result = try await super.data(for: request)
        if let path = request.url?.path,
           let match = gates.first(where: { path.contains($0.pathSubstring) }) {
            await match.gate.enterAndWait()
        }
        return result
    }
}
