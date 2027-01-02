//
//  SearchSheetViewModelTests.swift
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

/// The search session: what `MapFloatingPanelController` does for the UIKit panel.
@Suite(.serialized)
final class SearchSheetViewModelTests: OBATestCase {

    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    @MainActor
    private func makeViewModel(
        dataLoader: MockDataLoader,
        voiceSearch: VoiceSearchControlling = MockVoiceSearchController(),
        bundledRegionsFilePath: String? = nil
    ) -> (SearchSheetViewModel, Application, SheetCoordinator<AppSheetRoute>, MockVoiceSearchController?) {
        let application = buildApplication(queue: queue, dataLoader: dataLoader, bundledRegionsFilePath: bundledRegionsFilePath)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let displayModel = MapSearchDisplayModel()
        let router = SearchResultRouter(
            application: application,
            coordinator: coordinator,
            displayModel: displayModel,
            onPresentVehicleTrip: { _ in }
        )
        let viewModel = SearchSheetViewModel(
            application: application,
            coordinator: coordinator,
            router: router,
            voiceSearch: voiceSearch
        )
        return (viewModel, application, coordinator, voiceSearch as? MockVoiceSearchController)
    }

    @Test @MainActor
    func `Typing rebuilds the interactor sections`() {
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))

        viewModel.updateQuery("cap hill")

        #expect(viewModel.searchInteractor.sections.isEmpty == false)
    }

    /// Quick-search rows are only offered for vehicles when Obaco is running, which
    /// is what `isVehicleSearchAvailable` gates.
    @Test @MainActor
    func `Vehicle search availability mirrors the obaco feature`() {
        let (viewModel, application, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))

        #expect(viewModel.isVehicleSearchAvailable == (application.features.obaco == .running))
    }

    /// A spoken vehicle query used to search vehicles even where typed search
    /// offers no vehicle search.
    @Test @MainActor
    func `A spoken vehicle query isn't a vehicle search where none is available`() throws {
        // A region without an Obaco sidecar has no vehicle search.
        let (viewModel, _, _, _) = makeViewModel(
            dataLoader: MockDataLoader(testName: name),
            bundledRegionsFilePath: Fixtures.path(to: "regions-puget-sound-no-sidecar.json")
        )
        try #require(!viewModel.isVehicleSearchAvailable)

        let request = viewModel.voiceSearchRequest(from: "vehicle 4351")

        #expect(request.searchType == .address)
    }

    @Test @MainActor
    func `Showing a stop pops search and pushes stop details`() async throws {
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        coordinator.push(.search)
        let stop = try #require(try Fixtures.loadSomeStops().first)

        viewModel.searchInteractor(viewModel.searchInteractor, showStop: stop)
        // `SearchDelegate` is synchronous, so presentation runs in a detached task.
        await viewModel.pendingPresentation?.value

        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes.contains(.stopDetails(stopID: stop.id)))
    }

    /// Closing search has to take a resolving presentation with it. Otherwise it
    /// lands afterwards and hands the rider a detail sheet they already backed out of.
    @Test @MainActor
    func `Closing search cancels an in-flight presentation`() async throws {
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        coordinator.push(.search)
        let stop = try #require(try Fixtures.loadSomeStops().first)

        viewModel.searchInteractor(viewModel.searchInteractor, showStop: stop)
        viewModel.close()
        await viewModel.pendingPresentation?.value

        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    @Test @MainActor
    func `Showing a map item records it as a recent search`() async {
        let (viewModel, application, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        item.name = "Pike Place Market"

        viewModel.showMapItem(item)
        // The detached presentation task pops search and pushes the map item. The
        // suite is `.serialized`, so leaving it in flight lets it land during the
        // next test.
        await viewModel.pendingPresentation?.value

        #expect(application.userDataStore.recentMapItems.isEmpty == false)
    }

    @Test @MainActor
    func `Clearing recent searches empties the store and rebuilds sections`() {
        let (viewModel, application, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        item.name = "Pike Place Market"
        application.userDataStore.addRecentMapItem(item)

        viewModel.confirmClearRecentSearches()

        #expect(application.userDataStore.recentMapItems.isEmpty)
    }

    @Test @MainActor
    func `Clearing recent routes asks first, then takes them off the list`() throws {
        let (viewModel, application, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        let store = application.userDataStore
        store.addRecentRoute(try RouteEntityMappingTests.makeRoute(id: "1_44", shortName: "44", region: 1))
        viewModel.scope = .routes

        try #require(viewModel.searchInteractor.sections.last?.content.last).action?()
        #expect(viewModel.isConfirmingClearRecentRoutes)
        #expect(!viewModel.isConfirmingClearRecents)
        #expect(store.recentRoutes.count == 1)

        viewModel.confirmClearRecentRoutes()
        #expect(store.recentRoutes.isEmpty)
        #expect(viewModel.searchInteractor.sections.isEmpty)
    }

    /// `Application` holds the route until there's a root UI, which this test has
    /// none of.
    @Test @MainActor
    func `Picking a route replaces a search still running, and keeps search up while it loads`() throws {
        let (viewModel, application, coordinator, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        application.userDataStore.addRecentRoute(try RouteEntityMappingTests.makeRoute(id: "1_44", shortName: "44", region: 1))
        coordinator.push(.search)
        viewModel.scope = .routes
        viewModel.performSearch(request: SearchRequest(query: "8", type: .route))
        let search = try #require(viewModel.searchTask)

        try #require(viewModel.searchInteractor.sections.first?.content.first).action?()

        #expect(search.isCancelled)
        #expect(!viewModel.isSearching)
        #expect(application.pendingRouteDestination == RouteDestination(regionID: 1, routeID: "1_44"))
        #expect(coordinator.currentRoute == .search)
    }

    /// `Application` holds the route here; one still loading stops the same way.
    @Test(arguments: ["close", "stop", "search"]) @MainActor
    func `Moving on from a picked route stops it from opening`(action: String) async throws {
        let (viewModel, application, coordinator, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        coordinator.push(.search)
        let picked = RouteDestination(regionID: 1, routeID: "1_44")
        viewModel.searchInteractor(viewModel.searchInteractor, showRoute: picked)
        try #require(application.pendingRouteDestination == picked)

        switch action {
        case "close": viewModel.close()
        case "stop": viewModel.searchInteractor(viewModel.searchInteractor, showStop: try #require(try Fixtures.loadSomeStops().first))
        default: viewModel.performSearch(request: SearchRequest(query: "8", type: .route))
        }

        #expect(application.pendingRouteDestination == nil)
        viewModel.searchTask?.cancel()
        await viewModel.pendingPresentation?.value
    }

    /// A search that matches nothing raises a message, which the view turns into the
    /// same alert the UIKit path shows.
    @Test @MainActor
    func `A search with no results raises a no results message`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "zzzz", type: .route))

        #expect(viewModel.message?.kind == .noResults)
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    /// The message carries a fresh identity per occurrence, so repeating a search
    /// that fails the same way twice raises two distinct values — otherwise, once
    /// the alert had been dismissed, the second failure would look like no change
    /// and never present.
    @Test @MainActor
    func `Repeating a failed search raises a distinct message each time`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader)
        let request = SearchRequest(query: "zzzz", type: .route)

        await viewModel.performSearchAndWait(request: request)
        let first = try #require(viewModel.message)

        await viewModel.performSearchAndWait(request: request)
        let second = try #require(viewModel.message)

        #expect(first.text == second.text)
        #expect(first != second)
    }

    @Test @MainActor
    func `Typing clears a pending message`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "zzzz", type: .route))
        #expect(viewModel.message != nil)

        viewModel.updateQuery("cap hill")

        #expect(viewModel.message == nil)
    }

    // MARK: - Single-result sequencing

    /// A single result is resolved *before* search is left, so the sheet stack never
    /// sits empty across the network call and the user isn't dropped on home while a
    /// request is still in flight.
    @Test @MainActor
    func `A single result leaves search only once it resolves`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "10", type: .route))

        #expect(viewModel.message == nil)
        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes.contains { if case .routeStops = $0 { return true } else { return false } })
    }

    /// The regression: search used to be popped *before* the route was resolved, so a
    /// failure set `message` on a view model whose view — and whose alert — had
    /// already been torn down. The user landed on home with no explanation. Search has
    /// to stay up so it can report the failure.
    @Test @MainActor
    func `A single result that fails to resolve keeps search up and reports the error`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: "not json".data(using: .utf8)!) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "10", type: .route))

        #expect(viewModel.message?.kind == .error)
        #expect(coordinator.currentRoute == .search, "Search must stay up to show the failure")
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    /// Search failures go through `ErrorClassifier`, the same as
    /// `StopViewModel.operationErrorMessage`, rather than surfacing a raw
    /// `localizedDescription`.
    @Test @MainActor
    func `A resolve failure is reported with classified copy`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: "not json".data(using: .utf8)!) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let router = SearchResultRouter(
            application: application,
            coordinator: coordinator,
            displayModel: MapSearchDisplayModel(),
            onPresentVehicleTrip: { _ in }
        )
        let viewModel = SearchSheetViewModel(
            application: application,
            coordinator: coordinator,
            router: router,
            voiceSearch: MockVoiceSearchController()
        )
        coordinator.push(.search)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "10", type: .route))

        let rawError = try #require(router.lastError)
        let expected = ErrorClassifier.classify(
            rawError,
            regionName: application.currentRegionName,
            isCellularDataRestricted: application.isCellularDataRestricted
        ).localizedDescription
        #expect(viewModel.message?.text == expected)
    }

    // MARK: - Alert title

    /// An empty result isn't a failure, so the alert must not be titled "Error".
    @Test @MainActor
    func `A no results message is titled no results rather than error`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "zzzz", type: .route))

        let message = try #require(viewModel.message)
        #expect(message.title == SearchResultsSheetView.noResultsTitle)
        #expect(message.title != Strings.error)
        #expect(viewModel.messageTitle == message.title)
    }

    @Test @MainActor
    func `An error message is titled error`() {
        #expect(SearchSheetMessage(kind: .error, text: "x").title == Strings.error)
    }

    /// The alert reads `messageTitle`, which must not snap back to "Error" while a
    /// no-results alert is animating away.
    @Test @MainActor
    func `Dismissing a message keeps its title`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "zzzz", type: .route))
        viewModel.dismissMessage()

        #expect(viewModel.message == nil)
        #expect(viewModel.messageTitle == SearchResultsSheetView.noResultsTitle)
    }

    // MARK: - Vehicle search

    /// The vehicle exists; its *details* request is what failed. `fetchVehicleID` used
    /// to swallow that and hand back an empty response, which classifies as
    /// `.noResults` — telling the user their query matched nothing and sending them
    /// off rewording a search that was fine. It has to read as the failure it is.
    @Test @MainActor
    func `A failed vehicle details fetch reports an error rather than no results`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let vehicles = #"[{"id": "1", "name": "Metro Transit", "vehicle_id": "1_4351"}]"#
        dataLoader.mock(data: Data(vehicles.utf8)) { request in
            request.url?.path.contains("/api/v1/regions/") ?? false
        }
        dataLoader.mock(data: "not json".data(using: .utf8)!) { request in
            request.url?.path.contains("/api/where/vehicle/") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "4351", type: .vehicleID))

        #expect(viewModel.message?.kind == .error)
        #expect(viewModel.message?.text != SearchSheetViewModel.noResultsText)
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    @Test @MainActor
    func `A single-match idle vehicle without tripId reports noTripsAvailable instead of raw DecodingError`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let vehicles = #"[{"id": "1", "name": "Metro Transit", "vehicle_id": "1_4351"}]"#
        dataLoader.mock(data: Data(vehicles.utf8)) { request in
            request.url?.path.contains("/vehicles") ?? false
        }
        let noTripVehicleJSON = #"""
        {"code":200,"currentTime":1588888802143,"data":{"entry":{"lastUpdateTime":1588888744000,"lastLocationUpdateTime":1588888744000,"phase":"in_progress","status":"SCHEDULED","tripStatus":{"activeTripId":"","blockTripSequence":0,"closestStop":"","closestStopTimeOffset":0,"distanceAlongTrip":0,"lastKnownDistanceAlongTrip":0,"lastLocationUpdateTime":0,"lastUpdateTime":0,"nextStop":"","nextStopTimeOffset":0,"orientation":0,"phase":"","position":{"lat":0,"lon":0},"predicted":false,"scheduleDeviation":0,"scheduledDistanceAlongTrip":0,"serviceDate":0,"situationIds":[],"status":"","totalDistanceAlongTrip":0,"vehicleId":""},"vehicleId":"1_4351"},"references":{"agencies":[],"routes":[],"situations":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """#
        dataLoader.mock(data: Data(noTripVehicleJSON.utf8)) { request in
            request.url?.path.contains("/api/where/vehicle/") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)

        await viewModel.performSearchAndWait(request: SearchRequest(query: "4351", type: .vehicleID))

        #expect(viewModel.message?.kind == .error)
        #expect(viewModel.message?.text == SearchError.noTripsAvailable.localizedDescription)
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    // MARK: - Superseded searches

    /// Cancelling `searchTask` doesn't stop the request already in flight, so a
    /// superseded search runs to completion. It must not report, navigate, or clear
    /// `isSearching` — that flag belongs to the search that replaced it, and clearing
    /// it dismisses the progress HUD while the newer search is still running.
    @Test @MainActor
    func `A cancelled search neither reports nor navigates`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)

        let search = Task { await viewModel.performSearchAndWait(request: SearchRequest(query: "zzzz", type: .route)) }
        search.cancel()
        await search.value

        #expect(viewModel.message == nil, "A search the user abandoned must not raise an alert")
        #expect(viewModel.isSearching, "Clearing this would dismiss the HUD out from under the newer search")
        #expect(coordinator.currentRoute == .search)
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    // MARK: - Analytics

    /// The sheet system tears a sheet's content view down and rebuilds it without the
    /// user going anywhere, so `onAppear` can fire more than once per entry into
    /// search. The event is documented as once per entry.
    @Test @MainActor
    func `Reporting search opened more than once counts once`() throws {
        let (viewModel, application, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        let analytics = try #require(application.analytics as? AnalyticsMock)

        viewModel.reportSearchOpened()
        viewModel.reportSearchOpened()
        viewModel.reportSearchOpened()

        let opens = analytics.reportedEvents.filter { $0.label == AnalyticsLabels.searchSelected }
        #expect(opens.count == 1)
    }

    // MARK: - Outcome classification

    /// A `nil` response means the search never ran (no API service, no Obaco service,
    /// no map rect) — a different thing from a query that ran and matched nothing.
    /// Reporting the first as "no results" would send the user off rewording a query
    /// that never left the device.
    ///
    /// Asserted against the pure classifier because the `nil` case can't be produced
    /// through the test `Application`, which always has a region, an API service, and
    /// an Obaco service.
    @Test @MainActor
    func `A nil response is unavailable rather than no results`() {
        #expect(SearchSheetViewModel.SearchOutcome(response: nil) == .unavailable)
    }

    @Test @MainActor
    func `An empty response is no results`() {
        let response = SearchResponse(
            request: SearchRequest(query: "zzzz", type: .route),
            results: [],
            boundingRegion: nil,
            error: nil
        )

        #expect(SearchSheetViewModel.SearchOutcome(response: response) == .noResults)
    }

    @Test @MainActor
    func `One result routes straight through and several disambiguate`() throws {
        let stops = try Fixtures.loadSomeStops()
        let request = SearchRequest(query: "1", type: .stopNumber)

        let one = SearchResponse(request: request, results: Array(stops.prefix(1)), boundingRegion: nil, error: nil)
        let many = SearchResponse(request: request, results: Array(stops.prefix(3)), boundingRegion: nil, error: nil)

        #expect(SearchSheetViewModel.SearchOutcome(response: one) == .single(one))
        #expect(SearchSheetViewModel.SearchOutcome(response: many) == .disambiguate(many))
    }

    // MARK: - Voice search

    @Test @MainActor
    func `Partial voice results rewrite the query without searching`() async {
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name), voiceSearch: voice)

        viewModel.startVoiceSearch()
        voice.emit(.partial("Pike"))

        for _ in 0..<50 where viewModel.query != "Pike" {
            await Task.yield()
        }

        #expect(viewModel.query == "Pike")
        #expect(viewModel.isListening)
        #expect(viewModel.isSearching == false)
    }

    @Test @MainActor
    func `A final voice result classifies and runs search`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader, voiceSearch: voice)

        viewModel.startVoiceSearch()
        voice.emit(.final("route zzzz"))

        for _ in 0..<200 where viewModel.message == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(viewModel.query == "route zzzz")
        #expect(viewModel.isListening == false)
        #expect(viewModel.message?.kind == .noResults)
    }

    @Test @MainActor
    func `Clearing the query stops listening`() async {
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name), voiceSearch: voice)

        viewModel.startVoiceSearch()
        for _ in 0..<50 where voice.startCount < 1 {
            await Task.yield()
        }
        #expect(viewModel.isListening)
        let stopsBeforeClear = voice.stopCount

        viewModel.updateQuery("")

        #expect(viewModel.isListening == false)
        #expect(voice.stopCount > stopsBeforeClear)
    }

    @Test @MainActor
    func `Stopping before the voice task runs never starts recognition`() async {
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name), voiceSearch: voice)

        viewModel.startVoiceSearch()
        viewModel.stopVoiceSearch()

        for _ in 0..<20 {
            await Task.yield()
        }

        #expect(voice.startCount == 0)
        #expect(viewModel.isListening == false)
    }

    @Test @MainActor
    func `Typing while listening stops the mic`() async {
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name), voiceSearch: voice)

        viewModel.startVoiceSearch()
        for _ in 0..<50 where voice.startCount < 1 {
            await Task.yield()
        }
        #expect(viewModel.isListening)

        viewModel.updateQuery("typed")
        voice.emit(.partial("should not land"))

        for _ in 0..<20 {
            await Task.yield()
        }

        #expect(viewModel.isListening == false)
        #expect(viewModel.query == "typed")
    }

    @Test @MainActor
    func `Voice search availability mirrors the controller`() {
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name), voiceSearch: voice)

        voice.isAvailable = true
        #expect(viewModel.isVoiceSearchAvailable)

        voice.isAvailable = false
        #expect(viewModel.isVoiceSearchAvailable == false)
    }

    /// A partial refreshes suggestion rows while the mic is still open. Tapping one
    /// leaves search via `coordinator.pop()` — that has to stop recognition, or a
    /// later `.final` runs `performSearch` on a sheet the rider already left, and
    /// the task's strong `self` keeps the mic hot after the view is gone.
    @Test @MainActor
    func `Leaving search for a stop stops the mic so a later final cannot search`() async throws {
        let voice = MockVoiceSearchController()
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: MockDataLoader(testName: name), voiceSearch: voice)
        coordinator.push(.search)
        let stop = try #require(try Fixtures.loadSomeStops().first)

        viewModel.startVoiceSearch()
        voice.emit(.partial("Pike"))
        for _ in 0..<50 where viewModel.query != "Pike" {
            await Task.yield()
        }
        #expect(viewModel.isListening)
        let stopsBeforeLeave = voice.stopCount

        viewModel.searchInteractor(viewModel.searchInteractor, showStop: stop)
        await viewModel.pendingPresentation?.value

        #expect(voice.stopCount > stopsBeforeLeave)
        #expect(viewModel.isListening == false)
        #expect(coordinator.currentRoute == .home)

        voice.emit(.final("route zzzz"))
        for _ in 0..<30 {
            await Task.yield()
        }
        #expect(viewModel.query == "Pike")
        #expect(viewModel.isSearching == false)
    }

    /// Quick-search rows leave through `performSearch` → `present(.single)`, which
    /// also pops without stopping the mic. Stop as soon as that search starts, not
    /// after the fetch — a `.final` during the request is the same late search.
    @Test @MainActor
    func `A search that leaves the sheet stops the mic first`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let voice = MockVoiceSearchController()
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader, voiceSearch: voice)
        coordinator.push(.search)

        viewModel.startVoiceSearch()
        for _ in 0..<50 where voice.startCount < 1 {
            await Task.yield()
        }
        #expect(viewModel.isListening)
        let stopsBeforeSearch = voice.stopCount

        viewModel.performSearch(request: SearchRequest(query: "10", type: .route))
        for _ in 0..<20 where voice.stopCount <= stopsBeforeSearch {
            await Task.yield()
        }

        #expect(voice.stopCount > stopsBeforeSearch)
        #expect(viewModel.isListening == false)

        await viewModel.pendingPresentation?.value
        // Search task is unstructured; yield until the sheet has left search.
        for _ in 0..<200 where coordinator.currentRoute == .search {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.currentRoute == .home)
    }

    @Test @MainActor
    func `A voice failure raises an error message`() async {
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name), voiceSearch: voice)

        viewModel.startVoiceSearch()
        voice.emit(.failed("no mic"))

        for _ in 0..<50 where viewModel.message == nil {
            await Task.yield()
        }

        #expect(viewModel.isListening == false)
        #expect(viewModel.message?.kind == .error)
        #expect(viewModel.message?.text == "no mic")
    }

    // MARK: - Scoping tags

    @Test @MainActor
    func `Changing scope rebuilds interactor sections and clears a pending message`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader)

        viewModel.updateQuery("10")
        await viewModel.performSearchAndWait(request: SearchRequest(query: "zzzz", type: .route))
        #expect(viewModel.message != nil)

        viewModel.scope = .routes

        #expect(viewModel.message == nil)
        let quickSearch = try #require(viewModel.searchInteractor.sections.first { $0.id == .quickSearch })
        #expect(quickSearch.content.map(\.kind.stableIdentifier) == ["quickSearch-\(SearchType.route.rawValue)"])
    }

    @Test @MainActor
    func `Submitting under routes scope dispatches a route search`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)

        viewModel.scope = .routes
        viewModel.updateQuery(" 10 ")
        viewModel.submitSearch()

        for _ in 0..<200 where coordinator.currentRoute == .search {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes.contains { if case .routeStops = $0 { return true } else { return false } })
    }

    @Test @MainActor
    func `Submitting under stops scope dispatches a stop number search`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)

        viewModel.scope = .stops
        viewModel.updateQuery("1000")
        viewModel.submitSearch()

        for _ in 0..<200 where coordinator.stackedRoutes.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coordinator.stackedRoutes.contains {
            if case .searchResults(let response) = $0 {
                return response.request.searchType == .stopNumber && response.request.query == "1000"
            }
            return false
        })
    }

    @Test @MainActor
    func `Submitting under all scope or with blank query does not start a search`() async {
        let dataLoader = MockDataLoader(testName: name)
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader)
        dataLoader.resetRecordedRequestURLs()

        viewModel.scope = .all
        viewModel.updateQuery("10")
        viewModel.submitSearch()
        await viewModel.searchTask?.value
        await Task.yield()
        #expect(viewModel.searchTask == nil)
        #expect(dataLoader.recordedRequestURLs.filter { $0.path.contains("/api/where/") }.isEmpty)

        viewModel.scope = .routes
        viewModel.updateQuery("   ")
        viewModel.submitSearch()
        await viewModel.searchTask?.value
        await Task.yield()
        #expect(viewModel.searchTask == nil)
        #expect(dataLoader.recordedRequestURLs.filter { $0.path.contains("/api/where/") }.isEmpty)
    }

    @Test @MainActor
    func `Voice search honors active non-all scope`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader, voiceSearch: voice)
        viewModel.scope = .routes

        viewModel.startVoiceSearch()
        // Without scoping, "44" classifies as a stop number; under .routes it must query routes.
        voice.emit(.final("44"))

        for _ in 0..<200 where viewModel.message == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(viewModel.query == "44")
        #expect(viewModel.message?.kind == .noResults)
        let routeRequestURL = try #require(dataLoader.recordedRequestURLs.last { $0.path.contains("/api/where/routes-for-location.json") })
        let queryItems = URLComponents(url: routeRequestURL, resolvingAgainstBaseURL: false)?.queryItems
        #expect(queryItems?.first { $0.name == "query" }?.value == "44")
    }

    @Test @MainActor
    func `Voice search under routes scope strips spoken route cue`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let voice = MockVoiceSearchController()
        let (viewModel, _, _, _) = makeViewModel(dataLoader: dataLoader, voiceSearch: voice)
        viewModel.scope = .routes

        viewModel.startVoiceSearch()
        voice.emit(.final("Route 44"))

        for _ in 0..<200 where viewModel.message == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let routeRequestURL = try #require(dataLoader.recordedRequestURLs.last { $0.path.contains("/api/where/routes-for-location.json") })
        let queryItems = URLComponents(url: routeRequestURL, resolvingAgainstBaseURL: false)?.queryItems
        #expect(queryItems?.first { $0.name == "query" }?.value == "44")
    }

    @Test @MainActor
    func `Voice search under stops scope strips spoken stop cues`() {
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        viewModel.scope = .stops

        let stop = viewModel.voiceSearchRequest(from: "Stop 75403")
        #expect(stop.searchType == .stopNumber)
        #expect(stop.query == "75403")

        let busStop = viewModel.voiceSearchRequest(from: "Bus stop 1020")
        #expect(busStop.searchType == .stopNumber)
        #expect(busStop.query == "1020")

        let findStop = viewModel.voiceSearchRequest(from: "Find stop 1020")
        #expect(findStop.searchType == .stopNumber)
        #expect(findStop.query == "1020")
    }

    @Test @MainActor
    func `Voice search under routes scope ignores non-route cues`() {
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        viewModel.scope = .routes

        let route = viewModel.voiceSearchRequest(from: "Route 44")
        #expect(route.searchType == .route)
        #expect(route.query == "44")

        let vehicle = viewModel.voiceSearchRequest(from: "Vehicle 4351")
        #expect(vehicle.searchType == .route)
        #expect(vehicle.query == "Vehicle 4351")

        let stop = viewModel.voiceSearchRequest(from: "Stop 44")
        #expect(stop.searchType == .route)
        #expect(stop.query == "Stop 44")
    }

    @Test @MainActor
    func `Voice search under places scope preserves spoken cues`() {
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        viewModel.scope = .places

        let diner = viewModel.voiceSearchRequest(from: "Route 66 Diner")
        #expect(diner.searchType == .address)
        #expect(diner.query == "Route 66 Diner")

        let stopPhrase = viewModel.voiceSearchRequest(from: "Stop 75403")
        #expect(stopPhrase.searchType == .address)
        #expect(stopPhrase.query == "Stop 75403")
    }

    @Test @MainActor
    func `Reporting search opened populates initial interactor sections`() {
        let (viewModel, application, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        item.name = "Pike Place Market"
        application.userDataStore.addRecentMapItem(item)

        viewModel.reportSearchOpened()

        #expect(viewModel.searchInteractor.sections.map(\.id) == [.recentMapItems])
    }

    // MARK: - Search and presentation cancellation (#2049)

    /// While a route search is awaiting `fetchResults`, tapping a stop must cancel
    /// the search so its `.single` result cannot later pop the opened stop sheet.
    @Test @MainActor
    func `Tapping a stop while a single-result search is fetching cancels the search`() async throws {
        let dataLoader = GatedMockDataLoader(testName: name, gating: "/api/where/routes-for-location.json")
        defer { dataLoader.gate.release() }
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)
        let stop = try #require(try Fixtures.loadSomeStops().first)

        viewModel.performSearch(request: SearchRequest(query: "10", type: .route))
        let supersededSearch = try #require(viewModel.searchTask)
        await dataLoader.gate.waitUntilEntered()
        #expect(viewModel.isSearching)

        viewModel.searchInteractor(viewModel.searchInteractor, showStop: stop)
        await viewModel.pendingPresentation?.value
        #expect(viewModel.isSearching == false)
        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])

        dataLoader.gate.release()
        await supersededSearch.value

        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])
        #expect(viewModel.isSearching == false)
    }

    /// Second suspension window: `fetchResults` has returned a single route and
    /// `resolveSingleResult` is awaiting `stops-for-route`. Tapping a stop during
    /// that resolve must still cancel the search so it cannot pop Stop Details.
    @Test @MainActor
    func `Tapping a stop while a single-result route is resolving cancels the search`() async throws {
        let dataLoader = GatedMockDataLoader(testName: name, gating: "/api/where/stops-for-route")
        defer { dataLoader.gate.release() }
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops-for-route-1_100002.json")) { request in
            request.url?.path.contains("/api/where/stops-for-route") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)
        let stop = try #require(try Fixtures.loadSomeStops().first)

        viewModel.performSearch(request: SearchRequest(query: "10", type: .route))
        let supersededSearch = try #require(viewModel.searchTask)
        await dataLoader.gate.waitUntilEntered()
        #expect(viewModel.isSearching)

        viewModel.searchInteractor(viewModel.searchInteractor, showStop: stop)
        await viewModel.pendingPresentation?.value
        #expect(viewModel.isSearching == false)
        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])

        dataLoader.gate.release()
        await supersededSearch.value

        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes == [.stopDetails(stopID: stop.id)])
        #expect(viewModel.isSearching == false)
    }

    /// Tapping a map item while a multi-result search is in flight must cancel the
    /// search so `.disambiguate` does not stack `.searchResults` over the map item.
    @Test @MainActor
    func `Tapping a map item while a multi-result search is fetching cancels the search`() async throws {
        let dataLoader = GatedMockDataLoader(testName: name, gating: "/api/where/stops-for-location.json")
        defer { dataLoader.gate.release() }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        item.name = "Pike Place Market"

        viewModel.performSearch(request: SearchRequest(query: "1000", type: .stopNumber))
        let supersededSearch = try #require(viewModel.searchTask)
        await dataLoader.gate.waitUntilEntered()
        #expect(viewModel.isSearching)

        viewModel.showMapItem(item)
        await viewModel.pendingPresentation?.value
        #expect(viewModel.isSearching == false)
        #expect(coordinator.stackedRoutes == [.mapItem(item)])

        dataLoader.gate.release()
        await supersededSearch.value

        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes == [.mapItem(item)])
        #expect(viewModel.isSearching == false)
    }

    /// Closing search while a fetch is suspended cancels the search without starting
    /// a replacement, so `isSearching` must reset to `false`.
    @Test @MainActor
    func `Closing search while a fetch is in flight resets isSearching`() async throws {
        let dataLoader = GatedMockDataLoader(testName: name, gating: "/api/where/routes-for-location.json")
        defer { dataLoader.gate.release() }
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)

        viewModel.performSearch(request: SearchRequest(query: "10", type: .route))
        let supersededSearch = try #require(viewModel.searchTask)
        await dataLoader.gate.waitUntilEntered()
        #expect(viewModel.isSearching)

        viewModel.close()
        #expect(viewModel.isSearching == false)

        dataLoader.gate.release()
        await supersededSearch.value

        #expect(viewModel.isSearching == false)
        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    /// Defensive same-turn case: overwriting `pendingPresentation` without cancelling
    /// the earlier task leaves it orphaned so a subsequent `close()` misses it.
    @Test @MainActor
    func `Overwriting a pending presentation cancels the earlier task before close`() async throws {
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        coordinator.push(.search)
        let stops = try Fixtures.loadSomeStops()
        let firstStop = try #require(stops.first)
        let secondStop = try #require(stops.dropFirst().first)

        viewModel.searchInteractor(viewModel.searchInteractor, showStop: firstStop)
        let firstPresentation = try #require(viewModel.pendingPresentation)
        viewModel.searchInteractor(viewModel.searchInteractor, showStop: secondStop)
        let secondPresentation = try #require(viewModel.pendingPresentation)
        viewModel.close()

        await firstPresentation.value
        await secondPresentation.value

        #expect(coordinator.currentRoute == .home)
        #expect(coordinator.stackedRoutes.isEmpty)
    }

    /// Defensive same-turn case: starting a search supersedes a queued presentation.
    @Test @MainActor
    func `Starting a search cancels a pending presentation`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_outofrange.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        coordinator.push(.search)
        let stop = try #require(try Fixtures.loadSomeStops().first)

        viewModel.searchInteractor(viewModel.searchInteractor, showStop: stop)
        let pending = try #require(viewModel.pendingPresentation)
        viewModel.performSearch(request: SearchRequest(query: "zzzz", type: .route))
        let search = try #require(viewModel.searchTask)

        await pending.value
        await search.value

        #expect(coordinator.currentRoute == .search)
        #expect(coordinator.stackedRoutes.isEmpty)
        #expect(viewModel.message?.kind == .noResults)
    }

    /// Defensive same-turn case: cancelling a newly queued `searchTask` before it
    /// starts must not enter `performSearchAndWait`, issue a request, or flip `isSearching`.
    @Test @MainActor
    func `Closing search before a queued search runs never starts searching`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes-for-location-10.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        let (viewModel, _, coordinator, _) = makeViewModel(dataLoader: dataLoader)
        dataLoader.resetRecordedRequestURLs()
        coordinator.push(.search)

        viewModel.performSearch(request: SearchRequest(query: "10", type: .route))
        let search = try #require(viewModel.searchTask)
        viewModel.close()
        await search.value

        #expect(viewModel.isSearching == false)
        #expect(dataLoader.recordedRequestURLs.filter { $0.path.contains("/api/where/routes-for-location") }.isEmpty)
    }

    // MARK: - Observation & Lifecycle

    @Test @MainActor
    func `Observation tracks query independently of unrelated state`() {
        let (viewModel, _, _, _) = makeViewModel(dataLoader: MockDataLoader(testName: name))
        let queryChanges = ObservedChangeCounter { _ = viewModel.query }
        let searchingChanges = ObservedChangeCounter { _ = viewModel.isSearching }

        viewModel.scope = .routes
        viewModel.isConfirmingClearRecents = true
        viewModel.isConfirmingClearRecentRoutes = true
        #expect(queryChanges.count == 0)
        #expect(searchingChanges.count == 0)

        viewModel.updateQuery("44")
        #expect(queryChanges.count == 1)
        #expect(searchingChanges.count == 0)
    }

    @Test @MainActor
    func `Deallocating SearchSheetViewModel unregisters from SearchQueryInbox`() {
        let inbox = SearchQueryInbox()
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let router = SearchResultRouter(
            application: application,
            coordinator: coordinator,
            displayModel: MapSearchDisplayModel(),
            onPresentVehicleTrip: { _ in }
        )

        weak let weakViewModel: SearchSheetViewModel?
        do {
            let viewModel = SearchSheetViewModel(
                application: application,
                coordinator: coordinator,
                router: router,
                voiceSearch: MockVoiceSearchController(),
                queryInbox: inbox
            )
            weakViewModel = viewModel
            inbox.deliver("cap hill")
            #expect(viewModel.query == "cap hill")
            #expect(inbox.take() == nil)
        }

        #expect(weakViewModel == nil)
        inbox.deliver("Pike Place")
        #expect(inbox.take() == "Pike Place")
    }
}

/// Coordinates holding a matched request open until a test explicitly releases it,
/// letting cancellation tests act deterministically mid-flight without sleeping.
private nonisolated final class RequestGate: @unchecked Sendable {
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

/// `MockDataLoader` subclass that suspends requests matching `gatedPathSubstring`
/// after building the mocked response, so a test can interleave actions mid-flight
/// and then deliver the response even after cancellation.
private nonisolated final class GatedMockDataLoader: MockDataLoader, @unchecked Sendable {
    let gate = RequestGate()
    private let gatedPathSubstring: String

    init(testName: String, gating pathSubstring: String) {
        self.gatedPathSubstring = pathSubstring
        super.init(testName: testName)
    }

    override func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let result = try await super.data(for: request)
        if request.url?.path.contains(gatedPathSubstring) == true {
            await gate.enterAndWait()
        }
        return result
    }
}
