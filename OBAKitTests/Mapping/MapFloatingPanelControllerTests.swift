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

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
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

        let searchBar = try #require(findSearchBar(in: controller.view))
        return (application, controller, searchBar)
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
}
