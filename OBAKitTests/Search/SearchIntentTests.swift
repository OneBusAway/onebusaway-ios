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
