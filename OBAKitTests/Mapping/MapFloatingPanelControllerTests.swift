//
//  MapFloatingPanelControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import FloatingPanel
import Foundation
import MapKit
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Tests `MapFloatingPanelController` search mode transitions: interactive keyboard
/// dismissal (`searchBarTextDidEndEditing`) and `performSearch` must not collapse
/// search mode, whereas cancel, search completion, and `showMapItem` must reset it cleanly.
@MainActor
@Suite(.serialized)
final class MapFloatingPanelControllerTests: OBATestCase {

    private final class SpyMapPanelDelegate: NSObject, MapPanelDelegate {
        var movedStates: [FloatingPanelState] = []
        var selectedStopIDs: [Stop.ID] = []
        var selectedMapItems: [MKMapItem] = []
        var childChangeCount = 0

        func mapPanelController(_ controller: MapFloatingPanelController, didSelectStop stopID: Stop.ID) {
            selectedStopIDs.append(stopID)
        }

        func mapPanelController(_ controller: MapFloatingPanelController, didSelectMapItem mapItem: MKMapItem) {
            selectedMapItems.append(mapItem)
        }

        func mapPanelControllerDidChangeChildViewController(_ controller: MapFloatingPanelController) {
            childChangeCount += 1
        }

        func mapPanelController(_ controller: MapFloatingPanelController, moveTo state: FloatingPanelState, animated: Bool) {
            movedStates.append(state)
        }
    }

    private var queue: OperationQueue!
    /// Holds the panel's view while a test runs; see `makeController`.
    private var window: UIWindow?

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
        window?.isHidden = true
    }

    private func makeController(
        dataLoader: MockDataLoader,
        delegate: SpyMapPanelDelegate
    ) throws -> (application: Application, controller: MapFloatingPanelController, searchBar: UISearchBar) {
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)

        let controller = MapFloatingPanelController(
            application: application,
            mapRegionManager: application.mapRegionManager,
            delegate: delegate
        )
        controller.loadViewIfNeeded()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()

        // In a window and laid out, which is when SwiftUI builds the nearby list's
        // scroll view. Not the window's root, so nothing else gets presented.
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.addSubview(controller.view)
        controller.view.frame = window.bounds
        window.isHidden = false
        controller.view.layoutIfNeeded()
        self.window = window

        let searchBar = try #require(findSearchBar(in: controller.view))
        return (application, controller, searchBar)
    }

    private func nearbyList(in controller: MapFloatingPanelController) throws -> NearbyStopsListViewController {
        try #require(controller.children.lazy.compactMap { $0 as? NearbyStopsListViewController }.first)
    }

    private func findSearchBar(in view: UIView) -> UISearchBar? {
        if let searchBar = view as? UISearchBar {
            return searchBar
        }
        for subview in view.subviews {
            if let found = findSearchBar(in: subview) {
                return found
            }
        }
        return nil
    }

    @Test func `Keyboard dismissal keeps search mode active`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let delegate = SpyMapPanelDelegate()
        let (_, controller, searchBar) = try makeController(dataLoader: dataLoader, delegate: delegate)

        controller.searchBarTextDidBeginEditing(searchBar)
        searchBar.text = "49"

        #expect(controller.inSearchMode)
        #expect(searchBar.showsCancelButton)
        #expect(controller.currentScrollView == nil)
        #expect(controller.viewModel.requestedPanelDetent == .full)
        #expect(delegate.movedStates == [.full])

        let childChangesBeforeDismiss = delegate.childChangeCount

        // The controller no longer implements `searchBarTextDidEndEditing`, so this
        // call does nothing today. It stays as a guard: if the method comes back,
        // keyboard dismissal (`.scrollDismissesKeyboard(.interactively)`) still
        // must not end search mode.
        (controller as UISearchBarDelegate).searchBarTextDidEndEditing?(searchBar)

        #expect(controller.inSearchMode)
        #expect(searchBar.showsCancelButton)
        #expect(searchBar.text == "49")
        #expect(controller.currentScrollView == nil)
        #expect(controller.viewModel.requestedPanelDetent == .full)
        #expect(delegate.movedStates == [.full])
        #expect(delegate.childChangeCount == childChangesBeforeDismiss)

        // Tapping back into the search bar while still in search mode should be a no-op.
        controller.searchBarTextDidBeginEditing(searchBar)
        #expect(controller.inSearchMode)
        #expect(delegate.movedStates == [.full])
        #expect(delegate.childChangeCount == childChangesBeforeDismiss)
    }

    @Test func `performSearch moves panel to half without resetting search mode`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_queryfail.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }

        let delegate = SpyMapPanelDelegate()
        let (application, controller, searchBar) = try makeController(dataLoader: dataLoader, delegate: delegate)

        controller.searchBarTextDidBeginEditing(searchBar)
        searchBar.text = "112423"
        delegate.movedStates.removeAll()

        let request = SearchRequest(query: "112423", type: .route)
        controller.performSearch(request: request)
        // A no-op today, kept as a guard; see the keyboard dismissal test above.
        (controller as UISearchBarDelegate).searchBarTextDidEndEditing?(searchBar)

        #expect(controller.inSearchMode)
        #expect(searchBar.showsCancelButton)
        #expect(searchBar.text == "112423")
        #expect(delegate.movedStates == [.half])

        await poll(until: { application.mapRegionManager.searchResponse != nil })
    }

    @Test func `Cancel button and showSearchResult exit search mode cleanly`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let delegate = SpyMapPanelDelegate()
        let (application, controller, searchBar) = try makeController(dataLoader: dataLoader, delegate: delegate)

        controller.searchBarTextDidBeginEditing(searchBar)
        searchBar.text = "10"
        #expect(controller.inSearchMode)
        #expect(controller.currentScrollView == nil)

        controller.searchBarCancelButtonClicked(searchBar)
        #expect(!controller.inSearchMode)
        #expect((searchBar.text ?? "").isEmpty)
        #expect(!searchBar.showsCancelButton)
        #expect(controller.viewModel.requestedPanelDetent == .tip)
        #expect(controller.currentScrollView != nil)

        controller.searchBarTextDidBeginEditing(searchBar)
        searchBar.text = "75403"
        let response = SearchResponse(
            request: SearchRequest(query: "75403", type: .stopNumber),
            results: [],
            boundingRegion: nil,
            error: nil
        )
        controller.mapRegionManager(application.mapRegionManager, showSearchResult: response)

        #expect(!controller.inSearchMode)
        #expect((searchBar.text ?? "").isEmpty)
        #expect(!searchBar.showsCancelButton)
        #expect(controller.viewModel.requestedPanelDetent == .tip)
        #expect(controller.currentScrollView != nil)
    }

    @Test func `showMapItem forwards item and cleans up search mode`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let delegate = SpyMapPanelDelegate()
        let (_, controller, searchBar) = try makeController(dataLoader: dataLoader, delegate: delegate)

        controller.searchBarTextDidBeginEditing(searchBar)
        searchBar.text = "Pike Place"

        let mapItem = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6097, longitude: -122.3425)))
        controller.showMapItem(mapItem)

        #expect(delegate.selectedMapItems.count == 1)
        #expect(delegate.selectedMapItems.first === mapItem)
        #expect(!controller.inSearchMode)
        #expect((searchBar.text ?? "").isEmpty)
        #expect(!searchBar.showsCancelButton)
        #expect(controller.viewModel.requestedPanelDetent == .tip)
    }

    private func reappear(_ controller: UIViewController) {
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
    }

    @Test func `Disappearing and reappearing in search mode keeps search list visible`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let delegate = SpyMapPanelDelegate()
        let (_, controller, searchBar) = try makeController(dataLoader: dataLoader, delegate: delegate)

        controller.searchBarTextDidBeginEditing(searchBar)
        searchBar.text = "49"
        #expect(controller.inSearchMode)
        #expect(controller.currentScrollView == nil)

        let childChangesBeforeDisappear = delegate.childChangeCount

        reappear(controller)

        #expect(controller.inSearchMode)
        #expect(searchBar.text == "49")
        #expect(searchBar.showsCancelButton)
        #expect(controller.currentScrollView == nil)
        #expect(delegate.childChangeCount == childChangesBeforeDisappear)

        // Refocusing and later canceling still behave cleanly.
        controller.searchBarTextDidBeginEditing(searchBar)
        #expect(controller.inSearchMode)
        #expect(controller.currentScrollView == nil)

        controller.searchBarCancelButtonClicked(searchBar)
        #expect(!controller.inSearchMode)
        #expect((searchBar.text ?? "").isEmpty)
        #expect(!searchBar.showsCancelButton)
        #expect(controller.currentScrollView != nil)
    }

    // MARK: - Recent routes

    private func recentRoute(_ shortName: String) throws -> Route {
        try RouteEntityMappingTests.makeRoute(id: "1_\(shortName)", shortName: shortName, region: 1)
    }

    @Test func `Opening search lists what is recent now, not the last search's rows`() throws {
        let delegate = SpyMapPanelDelegate()
        let (application, controller, searchBar) = try makeController(dataLoader: MockDataLoader(testName: name), delegate: delegate)
        let listed = { controller.searchInteractor.sections.map(\.id) }

        controller.searchBarTextDidBeginEditing(searchBar)
        controller.searchBar(searchBar, textDidChange: "44")
        #expect(listed() == [.quickSearch])
        controller.searchBarCancelButtonClicked(searchBar)
        application.userDataStore.addRecentRoute(try recentRoute("44"))

        controller.searchBarTextDidBeginEditing(searchBar)
        #expect(listed() == [.recentRoutes])
    }

    @Test func `Clearing recent routes asks first, then takes them off the list`() throws {
        let delegate = SpyMapPanelDelegate()
        let (application, controller, searchBar) = try makeController(dataLoader: MockDataLoader(testName: name), delegate: delegate)
        let store = application.userDataStore
        store.addRecentRoute(try recentRoute("44"))
        window?.rootViewController = controller
        controller.searchBarTextDidBeginEditing(searchBar)

        try #require(controller.searchInteractor.sections.last?.content.last).action?()
        let alert = try #require(controller.presentedViewController as? UIAlertController)
        #expect(alert.title == SearchInteractor.clearRecentRoutesConfirmation)
        #expect(store.recentRoutes.count == 1)

        // `UIAlertAction.handler` isn't public; other suites reach it the same way.
        let delete = try #require(alert.actions.first { $0.style == .destructive })
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        unsafeBitCast(try #require(delete.value(forKey: "handler")) as AnyObject, to: Handler.self)(delete)
        #expect(store.recentRoutes.isEmpty)
        #expect(controller.searchInteractor.sections.isEmpty)
        controller.dismiss(animated: false)
    }

    /// The map leaves search itself once the route has loaded, which mustn't stop it.
    @Test func `Cancelling search stops a picked route from opening, and leaving it for the route doesn't`() throws {
        let delegate = SpyMapPanelDelegate()
        let (application, controller, searchBar) = try makeController(dataLoader: MockDataLoader(testName: name), delegate: delegate)
        let picked = RouteDestination(regionID: 1, routeID: "1_44")
        controller.searchBarTextDidBeginEditing(searchBar)

        controller.searchInteractor(controller.searchInteractor, showRoute: picked)
        controller.exitSearchMode()
        #expect(application.pendingRouteDestination == picked)

        controller.searchBarCancelButtonClicked(searchBar)
        #expect(application.pendingRouteDestination == nil)
    }

    // MARK: - Nearby Stops & Alerts (@Published willSet, #2214)

    @Test func `Nearby stops list renders updated stops immediately on first load and subsequent pans`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let delegate = SpyMapPanelDelegate()
        let (application, controller, _) = try makeController(dataLoader: dataLoader, delegate: delegate)

        let list = try nearbyList(in: controller)
        #expect(list.model.content.isEmpty)

        let allStops = try Fixtures.loadSomeStops()
        let firstBatch = Array(allStops.prefix(2))
        let secondBatch = Array(allStops.dropFirst(2).prefix(1))
        try #require(firstBatch.count == 2 && secondBatch.count == 1)

        controller.mapRegionManager(application.mapRegionManager, stopsUpdated: firstBatch)
        #expect(list.model.content.stops.map(\.id) == firstBatch.map(\.id), "Expected the 2 nearby stops on first load")

        controller.mapRegionManager(application.mapRegionManager, stopsUpdated: secondBatch)
        #expect(list.model.content.stops.map(\.id) == secondBatch.map(\.id), "Expected the 1 nearby stop after pan")
    }

    @Test func `High-severity agency alerts render immediately when alerts store updates`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let delegate = SpyMapPanelDelegate()
        let (application, controller, _) = try makeController(dataLoader: dataLoader, delegate: delegate)

        let list = try nearbyList(in: controller)
        #expect(list.model.content.isEmpty)

        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let agency = try #require(agencies.first)

        var period = TransitRealtime_TimeRange()
        period.start = UInt64(Date().timeIntervalSince1970)

        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = agency.agencyID

        var transitAlert = TransitRealtime_Alert()
        transitAlert.severityLevel = .warning
        transitAlert.informedEntity = [entitySelector]
        transitAlert.activePeriod = [period]

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = "test-recent-high-severity"
        feedEntity.alert = transitAlert

        let agencyAlert = try AgencyAlert(feedEntity: feedEntity, agency: agency)
        application.alertsStore.insertAlerts([agencyAlert])
        controller.agencyAlertsUpdated()

        #expect(list.model.content.alerts.map(\.id) == ["test-recent-high-severity"], "Expected the 1 alert row")
        #expect(list.model.content.stops.isEmpty)
    }

    @Test func `The floating panel is handed the nearby list's scroll view, and gets it back after search`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let delegate = SpyMapPanelDelegate()
        let (_, controller, searchBar) = try makeController(dataLoader: dataLoader, delegate: delegate)

        let list = try nearbyList(in: controller)
        let scrollView = try #require(list.scrollView)
        #expect(controller.currentScrollView === scrollView)
        #expect(scrollView.isDescendant(of: controller.view))

        controller.searchBarTextDidBeginEditing(searchBar)
        #expect(controller.currentScrollView == nil)

        let childChangesBeforeCancel = delegate.childChangeCount
        controller.searchBarCancelButtonClicked(searchBar)
        controller.view.layoutIfNeeded()
        #expect(controller.currentScrollView === scrollView)
        #expect(delegate.childChangeCount == childChangesBeforeCancel + 1)
    }

    @Test func `Cancelling search mode cancels in-flight performSearch`() async throws {
        let dataLoader = PathGatedMockDataLoader(
            testName: name,
            gating: "/api/where/stops-for-location.json",
            gateInitially: false
        )
        defer { dataLoader.gate.release() }

        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let delegate = SpyMapPanelDelegate()
        let (application, controller, searchBar) = try makeController(dataLoader: dataLoader, delegate: delegate)
        let analytics = try #require(application.analytics as? AnalyticsMock)

        controller.searchBarTextDidBeginEditing(searchBar)
        searchBar.text = "1000"
        dataLoader.setGatingEnabled(true)

        controller.performSearch(request: SearchRequest(query: "1000", type: .stopNumber))
        let search = try #require(controller.searchTask)
        await dataLoader.gate.waitUntilEntered()

        controller.searchBarCancelButtonClicked(searchBar)
        dataLoader.gate.release()
        await search.value

        #expect(!controller.inSearchMode)
        #expect(application.mapRegionManager.searchResponse == nil)
        #expect(analytics.reportedErrors.isEmpty)
    }

    @Test func `Starting a second performSearch cancels and supersedes the previous search`() async throws {
        let dataLoader = PathGatedMockDataLoader(
            testName: name,
            gating: "/api/where/routes-for-location.json",
            gateInitially: true
        )
        defer { dataLoader.gate.release() }

        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_location_query.json")) { request in
            request.url?.path.contains("/api/where/routes-for-location.json") ?? false
        }
        dataLoader.mock(data: Fixtures.loadData(file: "stops_for_location_seattle.json")) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") ?? false
        }

        let delegate = SpyMapPanelDelegate()
        let (application, controller, searchBar) = try makeController(dataLoader: dataLoader, delegate: delegate)
        let analytics = try #require(application.analytics as? AnalyticsMock)

        controller.searchBarTextDidBeginEditing(searchBar)
        searchBar.text = "44"
        controller.performSearch(request: SearchRequest(query: "44", type: .route))
        let supersededSearch = try #require(controller.searchTask)
        await dataLoader.gate.waitUntilEntered()

        dataLoader.setGatingEnabled(false)
        searchBar.text = "1000"
        controller.performSearch(request: SearchRequest(query: "1000", type: .stopNumber))

        await poll(until: {
            application.mapRegionManager.searchResponse?.request.searchType == .stopNumber
        }, "superseding performSearch never published stop-number response")

        dataLoader.gate.release()
        await supersededSearch.value

        #expect(application.mapRegionManager.searchResponse?.request.searchType == .stopNumber)
        #expect(analytics.reportedErrors.isEmpty)
    }
}
