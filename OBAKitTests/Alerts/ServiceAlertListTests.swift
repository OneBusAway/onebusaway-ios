//
//  ServiceAlertListTests.swift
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

/// The classic layout's Service Alerts screen: `ServiceAlertList`, hosted by
/// `ServiceAlertListController`. Rows are read from the `UICollectionView`
/// behind the `List`.
@MainActor
@Suite(.serialized)
final class ServiceAlertListTests: OBATestCase {

    var queue: OperationQueue!
    var app: Application!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1

        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        app = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    /// The seven alerts in a San Diego MTS stop's arrivals.
    private func alerts() throws -> [ServiceAlert] {
        let json = try JSONSerialization.jsonObject(with: Fixtures.loadData(file: "arrivals_and_departures_for_stop_mts_11670_route_alerts.json")) as? [String: Any]
        let data = try #require(json?["data"] as? [String: Any])
        let references = try JSONSerialization.data(withJSONObject: try #require(data["references"]))
        let alerts = try JSONDecoder.RESTDecoder().decode(References.self, from: references).serviceAlerts
        try #require(alerts.count == 7)
        return alerts
    }

    /// `controller` in a window, inside a navigation controller as the stop
    /// page shows it. Hide the returned window when done.
    private func show(_ controller: UIViewController) throws -> UIWindow {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.isHidden = false
        return window
    }

    private func listRows(in controller: UIViewController) -> [Int] {
        func descendants(of view: UIView) -> [UIView] {
            view.subviews + view.subviews.flatMap(descendants(of:))
        }
        guard let collectionView = descendants(of: controller.view).lazy.compactMap({ $0 as? UICollectionView }).first else {
            return []
        }
        collectionView.layoutIfNeeded()
        return (0..<collectionView.numberOfSections).map { collectionView.numberOfItems(inSection: $0) }
    }

    @Test func `Header counts the alerts, and names just one in the singular`() {
        #expect(ServiceAlertList.headerTitle(count: 1) == "Service Alert")
        #expect(ServiceAlertList.headerTitle(count: 2) == "Service Alerts (2)")
        #expect(ServiceAlertList.headerTitle(count: 7) == "Service Alerts (7)")
    }

    @Test func `Every alert gets a row`() async throws {
        let alerts = try alerts()
        let controller = ServiceAlertListController(application: app, serviceAlerts: alerts)
        let window = try show(controller)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        await poll(until: { self.listRows(in: controller) == [7] }, "The list never showed the seven alerts")
        #expect(listRows(in: controller) == [7])
        #expect(controller.title == "Service Alerts")
    }

    @Test func `Selecting an alert opens its details`() async throws {
        let alert = try #require(try alerts().first)
        let controller = ServiceAlertListController(application: app, serviceAlerts: [alert])
        let window = try show(controller)
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        controller.rootView.onSelect(alert)

        await poll(until: {
            (controller.presentedViewController as? UINavigationController)?.topViewController is TransitAlertDetailViewController
        }, "Selecting the alert didn't open TransitAlertDetailViewController")
        #expect((controller.presentedViewController as? UINavigationController)?.topViewController is TransitAlertDetailViewController)
        controller.dismiss(animated: false)
    }
}
