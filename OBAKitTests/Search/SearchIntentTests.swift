//
//  SearchIntentTests.swift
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

/// The Search intent: its text reaching `Application`, held until the UI and a
/// region exist, then opening search on either layout as if the rider had
/// typed it.
@Suite(.serialized)
@MainActor
final class SearchIntentTests: OBATestCase {

    private func makeApplication() -> Application {
        buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name))
    }

    private func inbox(of panel: MapPanelRootController) throws -> SearchQueryInbox {
        try #require(panel.factory?.searchQueryInbox)
    }

    /// Search on the base sheet, with nothing stacked over it.
    private func isShowingSearch(_ panel: MapPanelRootController) -> Bool {
        panel.coordinator.currentRoute == .search && panel.coordinator.stackedRoutes.isEmpty
    }

    /// Whether `interactor` lists the quick searches for `text`, as typing it does.
    private func listsQuickSearches(for text: String, in interactor: SearchInteractor) -> Bool {
        guard let rows = interactor.sections.first(where: { $0.id == .quickSearch })?.content, !rows.isEmpty else { return false }
        return rows.allSatisfy { $0.accessibilityLabel.hasSuffix(text) }
    }

    private func makeSearchSheet(inbox: SearchQueryInbox) -> SearchSheetViewModel {
        let application = makeApplication()
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let router = SearchResultRouter(application: application, coordinator: coordinator, displayModel: MapSearchDisplayModel(), onPresentVehicleTrip: { _ in })
        return SearchSheetViewModel(application: application, coordinator: coordinator, router: router, voiceSearch: MockVoiceSearchController(), queryInbox: inbox)
    }

    // MARK: - The intent

    /// Siri, Shortcuts and Spotlight reach the app only through `perform()`.
    /// The test app has no root UI, so the text is held for it.
    @Test func `The intent hands its text to the app`() async throws {
        let application = makeApplication()

        _ = try await SearchIntent(term: "Pike Place").perform()

        await poll(until: { application.pendingSearchText == "Pike Place" }, "The intent's text never reached the app")
    }

    // MARK: - Holding and draining

    /// A cold launch or onboarding has no root UI to show search in yet. Drop
    /// the hold and the rider's search is lost; drop the clearing and every
    /// later foreground opens it again.
    @Test func `Search waits for the UI, then opens once with the newest text`() throws {
        let application = makeApplication()
        let panel = MapPanelRootController(application: application)

        application.queueOrShowSearch("Pike", isUIReady: false, from: panel)
        application.queueOrShowSearch("Pike Place", isUIReady: false, from: panel)

        let held = application.pendingSearchText
        let openedTooEarly = panel.coordinator.currentRoute == .search
        #expect(held == "Pike Place")
        #expect(!openedTooEarly)

        application.drainPendingSearch(isUIReady: true, from: panel)

        let heldAfterDrain = application.pendingSearchText
        let opened = isShowingSearch(panel)
        #expect(heldAfterDrain == nil)
        #expect(opened)
        #expect(try inbox(of: panel).take() == "Pike Place")

        application.viewRouter.rootNavigateTo(page: .more, from: panel)
        application.drainPendingSearch(isUIReady: true, from: panel)

        let reopened = isShowingSearch(panel)
        #expect(!reopened)
    }

    /// Onboarding can finish before the region loads, and search has nothing
    /// to search until it has. Drop the region check and it opens without one.
    @Test func `Search waits for a region`() throws {
        let application = makeApplication()
        let panel = MapPanelRootController(application: application)
        let regionKey = RegionsService.currentRegionIdentifierUserDefaultsKey
        let regionID = try #require(userDefaults.object(forKey: regionKey) as? Int)
        userDefaults.removeObject(forKey: regionKey)
        try #require(application.currentRegion == nil)

        application.queueOrShowSearch("Pike Place", isUIReady: true, from: panel)

        let held = application.pendingSearchText
        let openedTooEarly = panel.coordinator.currentRoute == .search
        #expect(held == "Pike Place")
        #expect(!openedTooEarly)

        userDefaults.set(regionID, forKey: regionKey)
        application.drainPendingSearch(isUIReady: true, from: panel)

        let opened = isShowingSearch(panel)
        #expect(opened)
        #expect(try inbox(of: panel).take() == "Pike Place")
    }

    // MARK: - The newest request wins

    private static let pikePlace = TripDestination.place(regionID: 1, name: "Pike Place Market", coordinate: .init(latitude: 47.609421, longitude: -122.34219))

    /// Of Plan Trip, Open Route and Search, the newest request wins. A trip
    /// still looking its stop up when the rider asks for a search must not
    /// open over that search once the stop loads.
    @Test(.timeLimit(.minutes(1)))
    func `A search after a trip still looking its stop up stops the trip, and opens`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(hangs: { $0.url?.path.contains("/api/where/stop/1_1121") ?? false })
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let panel = MapPanelRootController(application: application)
        application.queueOrPlanTrip(.stop(regionID: 1, stopID: "1_1121", name: nil, coordinate: nil), isUIReady: true)
        let trip = try #require(application.tripPlannerOpening)
        await poll(until: { dataLoader.recordedRequestURLs.contains { $0.path.contains("/api/where/stop/1_1121") } }, "The trip's stop lookup never started")

        application.queueOrShowSearch("Pike Place", isUIReady: true, from: panel)

        let opened = isShowingSearch(panel)
        #expect(opened)
        #expect(try inbox(of: panel).take() == "Pike Place")
        let tripCancelled = trip.isCancelled
        try #require(tripCancelled, "The trip can still open over the search")
        await trip.value
    }

    /// The same for a route still loading.
    @Test(.timeLimit(.minutes(1)))
    func `A search after a route still loading stops the route`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(hangs: { $0.url?.path.contains("/api/where/stops-for-route/1_44") ?? false })
        let application = buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
        let panel = MapPanelRootController(application: application)
        application.queueOrOpenRoute(RouteDestination(regionID: 1, routeID: "1_44"), isUIReady: true)
        let route = try #require(application.routeOpening)
        await poll(until: { dataLoader.recordedRequestURLs.contains { $0.path.contains("/api/where/stops-for-route/1_44") } }, "The route's lookup never started")

        application.queueOrShowSearch("Pike Place", isUIReady: true, from: panel)

        let routeCancelled = route.isCancelled
        try #require(routeCancelled, "The route can still open over the search")
        await route.value
    }

    /// Through a cold launch, a trip and a route held before the search are
    /// dropped, so once the UI exists only the search opens.
    @Test func `A search drops a trip and a route still held for the UI`() throws {
        let application = makeApplication()
        let panel = MapPanelRootController(application: application)
        application.pendingTripPlannerDestination = Self.pikePlace
        application.pendingRouteDestination = RouteDestination(regionID: 1, routeID: "1_44")

        application.queueOrShowSearch("Pike Place", isUIReady: false, from: panel)

        let heldTrip = application.pendingTripPlannerDestination
        let heldRoute = application.pendingRouteDestination
        let heldSearch = application.pendingSearchText
        #expect(heldTrip == nil)
        #expect(heldRoute == nil)
        #expect(heldSearch == "Pike Place")

        application.drainPendingTripPlanner(isUIReady: true)
        application.drainPendingRoute(isUIReady: true)
        application.drainPendingSearch(isUIReady: true, from: panel)

        let tripOpening = application.tripPlannerOpening
        let routeOpening = application.routeOpening
        let opened = isShowingSearch(panel)
        #expect(tripOpening == nil)
        #expect(routeOpening == nil)
        #expect(opened)
    }

    /// And the reverse: a Plan Trip or Open Route request after a held search
    /// drops it, even a route refused for another region.
    @Test func `A trip or a route after a held search drops the search`() {
        let application = makeApplication()
        let panel = MapPanelRootController(application: application)

        application.queueOrShowSearch("Pike Place", isUIReady: false, from: panel)
        application.queueOrPlanTrip(Self.pikePlace, isUIReady: false)
        let afterTrip = application.pendingSearchText
        #expect(afterTrip == nil)

        application.queueOrShowSearch("Pike Place", isUIReady: false, from: panel)
        application.queueOrOpenRoute(RouteDestination(regionID: 1, routeID: "1_44"), isUIReady: false)
        let afterRoute = application.pendingSearchText
        #expect(afterRoute == nil)

        application.queueOrShowSearch("Pike Place", isUIReady: false, from: panel)
        application.queueOrOpenRoute(RouteDestination(regionID: 999, routeID: "999_44"), isUIReady: false)
        let afterRefusedRoute = application.pendingSearchText
        #expect(afterRefusedRoute == nil)

        application.drainPendingSearch(isUIReady: true, from: panel)
        let opened = isShowingSearch(panel)
        #expect(!opened)
    }

    // MARK: - The text

    /// Asked to search for nothing, the rider still gets search, to type in.
    @Test func `Empty text opens search with nothing typed`() throws {
        let application = makeApplication()
        let panel = MapPanelRootController(application: application)

        application.queueOrShowSearch(" \n ", isUIReady: true, from: panel)

        let opened = isShowingSearch(panel)
        #expect(opened)
        #expect(try inbox(of: panel).take() == "")
    }

    /// The search field holds one line, and Shortcuts can pass a whole document.
    @Test func `Text opens on one line, cut to the longest search`() {
        #expect(InAppSearchRequest.searchText(from: "  Pike\nPlace\t Market  ") == "Pike Place Market")

        let long = InAppSearchRequest.searchText(from: String(repeating: "🚌", count: 500))
        #expect(long.count == InAppSearchRequest.maximumLength)
        #expect(long.allSatisfy { $0 == "🚌" })
    }

    // MARK: - Map panel

    /// Search shows on the base sheet, so a stop sheet over it has to close.
    @Test func `On the map panel, the sheets over search close and search gets the text`() throws {
        let application = makeApplication()
        let panel = MapPanelRootController(application: application)
        application.viewRouter.navigate(to: .stopDetails(stopID: "1_75403"), from: panel)

        application.viewRouter.showSearch("Pike Place", from: panel)

        let opened = isShowingSearch(panel)
        #expect(opened)
        #expect(try inbox(of: panel).take() == "Pike Place")
    }

    /// SwiftUI builds the search sheet after the panel opens it, as on a cold launch.
    @Test func `A search sheet built after the text arrived opens with it, its suggestions listed`() {
        let inbox = SearchQueryInbox()
        inbox.deliver("Pike Place")

        let viewModel = makeSearchSheet(inbox: inbox)
        viewModel.reportSearchOpened()

        #expect(viewModel.query == "Pike Place")
        #expect(listsQuickSearches(for: "Pike Place", in: viewModel.searchInteractor))
        #expect(inbox.take() == nil)
    }

    /// Search was already open, so the text replaces what was typed there.
    @Test func `A search sheet already open takes the text as if typed`() {
        let inbox = SearchQueryInbox()
        let viewModel = makeSearchSheet(inbox: inbox)
        viewModel.reportSearchOpened()
        viewModel.updateQuery("cap hill")

        inbox.deliver("Pike Place")

        #expect(viewModel.query == "Pike Place")
        #expect(listsQuickSearches(for: "Pike Place", in: viewModel.searchInteractor))
    }

    // MARK: - Classic tabs

    /// The search drawer is on the Map tab, under anything pushed there.
    @Test func `On the classic tabs, the map is popped to and its drawer searches the text`() throws {
        let application = makeApplication()
        let classicRoot = ClassicApplicationRootController(application: application)
        classicRoot.selectedIndex = ClassicApplicationRootController.Page.more.rawValue
        let mapNavigation = try #require(classicRoot.mapController.navigationController)
        mapNavigation.pushViewController(UIViewController(), animated: false)

        application.viewRouter.showSearch("Pike Place", from: classicRoot.moreController)

        let drawer = classicRoot.mapController.panelBridge.mapPanelController
        #expect(classicRoot.selectedIndex == ClassicApplicationRootController.Page.map.rawValue)
        #expect(mapNavigation.topViewController === classicRoot.mapController)
        #expect(drawer.inSearchMode)
        #expect(drawer.searchBarText == "Pike Place")
        #expect(listsQuickSearches(for: "Pike Place", in: drawer.searchInteractor))
    }
}
