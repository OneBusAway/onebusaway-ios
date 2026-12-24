//
//  NearbyStopsListViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import SwiftProtobuf
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class NearbyStopsListViewControllerTests: OBATestCase {

    // MARK: - Mocks

    private final class MockDataSource: NearbyStopsListDataSource {
        var highSeverityAlerts: [AgencyAlert] = []
        var stops: [Stop] = []
        var userLocation: CLLocation?
    }

    private final class MockDelegate: NearbyStopsListDelegate {
        var selectedStopIDs: [Stop.ID] = []
        var selectedAlerts: [AgencyAlert] = []
        var previewRequestedStopIDs: [Stop.ID] = []
        var previewControllerToReturn: UIViewController?

        func didSelect(stopID: Stop.ID) {
            selectedStopIDs.append(stopID)
        }

        func didSelect(agencyAlert: AgencyAlert) {
            selectedAlerts.append(agencyAlert)
        }

        func previewViewController(for stopID: Stop.ID) -> UIViewController? {
            previewRequestedStopIDs.append(stopID)
            return previewControllerToReturn
        }
    }

    // MARK: - Fixtures

    private func makeStop(
        id: String = "1_100",
        name: String = "Westlake Station",
        code: String = "100",
        direction: Direction = .n,
        lat: Double = 47.6114,
        lon: Double = -122.3375
    ) throws -> Stop {
        let dict: [String: Any] = [
            "id": id,
            "name": name,
            "code": code,
            "direction": direction.canonicalAbbreviation ?? "",
            "lat": lat,
            "lon": lon,
            "locationType": 0,
            "routeIds": [],
            "routes": [],
            "wheelchairBoarding": "ACCESSIBLE"
        ]
        return try Fixtures.dictionaryToModel(type: Stop.self, dictionary: dict)
    }

    private func makeAlert() throws -> AgencyAlert {
        let agencies = try Fixtures.loadRESTAPIPayload(
            type: [AgencyWithCoverage].self,
            fileName: "agencies_with_coverage.json"
        )
        let agency = try #require(agencies.first)

        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = agency.agencyID

        var titleTranslation = TransitRealtime_TranslatedString.Translation()
        titleTranslation.language = "en"
        titleTranslation.text = "Service Disruption"

        var transitAlert = TransitRealtime_Alert()
        transitAlert.severityLevel = .warning
        transitAlert.informedEntity = [entitySelector]
        transitAlert.headerText.translation = [titleTranslation]

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = "nearby-stops-alert"
        feedEntity.alert = transitAlert

        return try AgencyAlert(feedEntity: feedEntity, agency: agency)
    }

    /// The controller in a window and laid out, which is when SwiftUI builds the list.
    private func makeViewController(
        dataSource: MockDataSource,
        delegate: MockDelegate
    ) throws -> (NearbyStopsListViewController, UIWindow) {
        let vc = NearbyStopsListViewController()
        vc.dataSource = dataSource
        vc.delegate = delegate

        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = vc
        window.isHidden = false
        vc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date())

        return (vc, window)
    }

    private func tearDown(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    // MARK: - Content

    @Test func `Emptying the data source empties the list`() throws {
        let dataSource = MockDataSource()
        dataSource.stops = [try makeStop(id: "1_1", name: "First Ave")]
        let (vc, window) = try makeViewController(dataSource: dataSource, delegate: MockDelegate())
        defer { tearDown(window) }

        vc.updateList()
        // Start from a populated list, so an updateList() that skips empty
        // content would leave the stop behind.
        #expect(vc.model.content.stops.map(\.id) == ["1_1"])
        #expect(!vc.model.content.isEmpty)

        dataSource.stops = []
        vc.updateList()
        #expect(vc.model.content.isEmpty)
    }

    @Test func `Stops only fill the stops section, in order`() throws {
        let dataSource = MockDataSource()
        dataSource.stops = [
            try makeStop(id: "1_1", name: "First Ave"),
            try makeStop(id: "1_2", name: "Second Ave")
        ]
        let (vc, window) = try makeViewController(dataSource: dataSource, delegate: MockDelegate())
        defer { tearDown(window) }

        vc.updateList()
        #expect(vc.model.content.alerts.isEmpty)
        #expect(vc.model.content.stops.map(\.id) == ["1_1", "1_2"])
    }

    @Test func `Alerts and stops both show`() throws {
        let dataSource = MockDataSource()
        let alert = try makeAlert()
        dataSource.highSeverityAlerts = [alert]
        dataSource.stops = [try makeStop(id: "1_1", name: "First Ave")]
        let (vc, window) = try makeViewController(dataSource: dataSource, delegate: MockDelegate())
        defer { tearDown(window) }

        vc.updateList()
        #expect(vc.model.content.alerts.map(\.id) == [alert.id])
        #expect(vc.model.content.stops.map(\.id) == ["1_1"])
    }

    @Test func `Alerts alone keep the empty state away`() throws {
        let content = NearbyStopsListContent(alerts: [try makeAlert()], stops: [], userLocation: nil)
        #expect(!content.isEmpty)
        #expect(NearbyStopsListContent.empty.isEmpty)
    }

    // MARK: - Selection & Preview

    @Test func `Selecting a stop row tells the delegate the stop`() throws {
        let dataSource = MockDataSource()
        dataSource.stops = [try makeStop(id: "1_42", name: "Pike St")]
        let delegate = MockDelegate()
        let (vc, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer { tearDown(window) }

        vc.updateList()
        vc.hostingController.rootView.actions.selectStop("1_42")

        #expect(delegate.selectedStopIDs == ["1_42"])
        #expect(delegate.selectedAlerts.isEmpty)
    }

    @Test func `Selecting an alert row tells the delegate the alert`() throws {
        let dataSource = MockDataSource()
        let alert = try makeAlert()
        dataSource.highSeverityAlerts = [alert]
        let delegate = MockDelegate()
        let (vc, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer { tearDown(window) }

        vc.updateList()
        vc.hostingController.rootView.actions.selectAlert(alert)

        #expect(delegate.selectedAlerts.map(\.id) == [alert.id])
        #expect(delegate.selectedStopIDs.isEmpty)
    }

    @Test func `Search Wider Area calls onExpandSearchTapped`() throws {
        let dataSource = MockDataSource()
        let (vc, window) = try makeViewController(dataSource: dataSource, delegate: MockDelegate())
        defer { tearDown(window) }

        var expandCount = 0
        vc.onExpandSearchTapped = { expandCount += 1 }
        vc.updateList()
        #expect(vc.model.content.isEmpty)
        vc.hostingController.rootView.actions.expandSearch()

        #expect(expandCount == 1)
    }

    @Test func `A stop row's preview comes from the delegate`() throws {
        let delegate = MockDelegate()
        let preview = UIViewController()
        delegate.previewControllerToReturn = preview
        let (vc, window) = try makeViewController(dataSource: MockDataSource(), delegate: delegate)
        defer { tearDown(window) }

        let controller = vc.hostingController.rootView.actions.previewStop("1_99")

        #expect(controller === preview)
        #expect(delegate.previewRequestedStopIDs == ["1_99"])
    }

    @Test func `A stop row's long-press menu has an Open item that selects the stop`() throws {
        let delegate = MockDelegate()
        let (vc, window) = try makeViewController(dataSource: MockDataSource(), delegate: delegate)
        defer { tearDown(window) }

        // SwiftUI drops a menu that has no items, and the long-press preview with it.
        let items = vc.hostingController.rootView.stopMenuItems(for: "1_42")
        #expect(items.count == 1)
        let open = try #require(items.first)
        open.action()

        #expect(delegate.selectedStopIDs == ["1_42"])
        #expect(delegate.previewRequestedStopIDs.isEmpty)
    }

    // MARK: - Scroll View

    @Test func `The list's scroll view is found on layout and reported once`() throws {
        let dataSource = MockDataSource()
        dataSource.stops = [try makeStop(id: "1_1", name: "First Ave")]
        let vc = NearbyStopsListViewController()
        vc.dataSource = dataSource
        var reports = 0
        vc.onScrollViewChange = { reports += 1 }
        #expect(vc.scrollView == nil)

        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = vc
        window.isHidden = false
        defer { tearDown(window) }
        vc.updateList()
        vc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date())

        let scrollView = try #require(vc.scrollView)
        #expect(scrollView.isDescendant(of: vc.view))
        #expect(reports == 1)

        // Emptying the list keeps its scroll view, so the panel keeps tracking it.
        dataSource.stops = []
        vc.updateList()
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date())
        #expect(vc.scrollView === scrollView)
        #expect(reports == 1)
    }

    // MARK: - Accessibility Label

    @Test func `accessibilityLabel appends formatted distance when userLocation is provided`() throws {
        let stop = try makeStop(id: "1_10", name: "3rd & Pine", lat: 47.6101, lon: -122.3370)
        let baseLabel = NearbyStopsListViewController.accessibilityLabel(for: stop, from: nil)
        let withLocation = NearbyStopsListViewController.accessibilityLabel(
            for: stop,
            from: CLLocation(latitude: 47.6062, longitude: -122.3321)
        )

        #expect(baseLabel == Formatters.formattedAccessibilityLabel(stop: stop))
        #expect(withLocation.hasPrefix(baseLabel))
        #expect(withLocation.count > baseLabel.count)
    }
}
