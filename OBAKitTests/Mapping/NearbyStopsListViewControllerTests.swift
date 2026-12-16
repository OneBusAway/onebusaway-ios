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
        var committedViewControllers: [UIViewController] = []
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

        func commitPreviewViewController(_ viewController: UIViewController) {
            committedViewControllers.append(viewController)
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

    private func makeViewController(
        dataSource: MockDataSource,
        delegate: MockDelegate
    ) throws -> (NearbyStopsListViewController, UICollectionView, UIWindow) {
        let vc = NearbyStopsListViewController()
        vc.dataSource = dataSource
        vc.delegate = delegate

        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = vc
        window.isHidden = false
        vc.view.layoutIfNeeded()
        RunLoop.main.run(until: Date())

        let collectionView = try #require(
            vc.view.subviews.compactMap { $0 as? UICollectionView }.first
        )
        return (vc, collectionView, window)
    }

    // MARK: - Data Source & Section Layout

    @Test func `Emptying the data source renders zero sections`() throws {
        let dataSource = MockDataSource()
        dataSource.stops = [try makeStop(id: "1_1", name: "First Ave")]
        let delegate = MockDelegate()
        let (vc, collectionView, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        vc.updateList()
        collectionView.layoutIfNeeded()
        // Start from a populated list, so an updateList() that skips empty
        // snapshots would leave this section behind.
        #expect(collectionView.numberOfSections == 1)

        dataSource.stops = []
        vc.updateList()
        collectionView.layoutIfNeeded()
        #expect(collectionView.numberOfSections == 0)
    }

    @Test func `Stops only renders one section with header and stop items`() throws {
        let dataSource = MockDataSource()
        dataSource.stops = [
            try makeStop(id: "1_1", name: "First Ave"),
            try makeStop(id: "1_2", name: "Second Ave")
        ]
        let delegate = MockDelegate()
        let (vc, collectionView, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        vc.updateList()
        collectionView.layoutIfNeeded()
        #expect(collectionView.numberOfSections == 1)
        #expect(collectionView.numberOfItems(inSection: 0) == 3)
    }

    @Test func `Alerts and stops render two sections with alerts first`() throws {
        let dataSource = MockDataSource()
        dataSource.highSeverityAlerts = [try makeAlert()]
        dataSource.stops = [try makeStop(id: "1_1", name: "First Ave")]
        let delegate = MockDelegate()
        let (vc, collectionView, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        vc.updateList()
        collectionView.layoutIfNeeded()
        #expect(collectionView.numberOfSections == 2)
        #expect(collectionView.numberOfItems(inSection: 0) == 2)
        #expect(collectionView.numberOfItems(inSection: 1) == 2)
    }

    // MARK: - Selection & Context Menu

    @Test func `Selecting header row does not notify delegate`() throws {
        let dataSource = MockDataSource()
        dataSource.stops = [try makeStop(id: "1_1", name: "First Ave")]
        let delegate = MockDelegate()
        let (vc, collectionView, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        vc.updateList()
        collectionView.layoutIfNeeded()
        vc.collectionView(collectionView, didSelectItemAt: IndexPath(item: 0, section: 0))

        #expect(delegate.selectedStopIDs.isEmpty)
        #expect(delegate.selectedAlerts.isEmpty)
    }

    @Test func `Selecting stop row notifies delegate with stopID`() throws {
        let dataSource = MockDataSource()
        dataSource.stops = [try makeStop(id: "1_42", name: "Pike St")]
        let delegate = MockDelegate()
        let (vc, collectionView, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        vc.updateList()
        collectionView.layoutIfNeeded()
        vc.collectionView(collectionView, didSelectItemAt: IndexPath(item: 1, section: 0))

        #expect(delegate.selectedStopIDs == ["1_42"])
        #expect(delegate.selectedAlerts.isEmpty)
    }

    @Test func `Selecting alert row notifies delegate with AgencyAlert`() throws {
        let dataSource = MockDataSource()
        let alert = try makeAlert()
        dataSource.highSeverityAlerts = [alert]
        dataSource.stops = [try makeStop(id: "1_1", name: "First Ave")]
        let delegate = MockDelegate()
        let (vc, collectionView, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        vc.updateList()
        collectionView.layoutIfNeeded()
        vc.collectionView(collectionView, didSelectItemAt: IndexPath(item: 1, section: 0))

        #expect(delegate.selectedAlerts.count == 1)
        #expect(delegate.selectedStopIDs.isEmpty)
    }

    @Test func `Context menu configuration is returned only for stop rows`() throws {
        let dataSource = MockDataSource()
        dataSource.highSeverityAlerts = [try makeAlert()]
        dataSource.stops = [try makeStop(id: "1_99", name: "Capitol Hill")]
        let delegate = MockDelegate()
        delegate.previewControllerToReturn = UIViewController()
        let (vc, collectionView, window) = try makeViewController(dataSource: dataSource, delegate: delegate)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        vc.updateList()
        collectionView.layoutIfNeeded()

        let alertHeaderMenu = vc.collectionView(collectionView, contextMenuConfigurationForItemsAt: [IndexPath(item: 0, section: 0)], point: .zero)
        let alertRowMenu = vc.collectionView(collectionView, contextMenuConfigurationForItemsAt: [IndexPath(item: 1, section: 0)], point: .zero)
        let stopHeaderMenu = vc.collectionView(collectionView, contextMenuConfigurationForItemsAt: [IndexPath(item: 0, section: 1)], point: .zero)
        let stopRowMenu = vc.collectionView(collectionView, contextMenuConfigurationForItemsAt: [IndexPath(item: 1, section: 1)], point: .zero)

        #expect(alertHeaderMenu == nil)
        #expect(alertRowMenu == nil)
        #expect(stopHeaderMenu == nil)
        #expect(stopRowMenu != nil)
        #expect(delegate.previewRequestedStopIDs == ["1_99"])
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
