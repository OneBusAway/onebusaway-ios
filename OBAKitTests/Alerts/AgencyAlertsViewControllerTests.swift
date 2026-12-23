//
//  AgencyAlertsViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
import SafariServices
@testable import OBAKit
@testable import OBAKitCore

/// The classic layout's Alerts screen, which hosts the map panel's alerts list.
/// Rows are counted on the hosted `List`'s collection view, and a tap or a long
/// press is driven through the `Host` the controller hands that list.
/// `AgencyAlertsViewModelTests` covers the list's grouping, sharing and loading.
@MainActor
@Suite(.serialized)
final class AgencyAlertsViewControllerTests: OBATestCase {

    var queue: OperationQueue!
    var app: Application!
    private var window: UIWindow?

    /// Holds the alerts store's load at its first request, so the store shows
    /// only the alerts a test puts in it.
    private var gate: GatedDataLoader!

    private struct MockAlert: TransitAlertViewModel, Hashable {
        let titleText: String?
        let bodyText: String?
        let urlValue: URL?

        func title(forLocale locale: Locale) -> String? { titleText }
        func body(forLocale locale: Locale) -> String? { bodyText }
        func url(forLocale locale: Locale) -> URL? { urlValue }
    }

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1

        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        gate = GatedDataLoader(dataLoader, gating: { $0.url?.path.contains("agencies-with-coverage") ?? false })
        app = buildApplication(queue: queue, dataLoader: dataLoader, transport: gate)
    }

    isolated deinit {
        gate.releaseRequest()
        window?.rootViewController?.dismiss(animated: false)
        window?.rootViewController = nil
        window?.isHidden = true
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    /// An alert for the first agency in `agencies_with_coverage.json`.
    private func makeAgencyAlert(id: String = "alert-1", title: String = "Service Disruption", urlString: String? = nil) throws -> AgencyAlert {
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let agency = try #require(agencies.first)

        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = agency.agencyID

        var titleTranslation = TransitRealtime_TranslatedString.Translation()
        titleTranslation.language = "en"
        titleTranslation.text = title

        var transitAlert = TransitRealtime_Alert()
        transitAlert.severityLevel = .warning
        transitAlert.informedEntity = [entitySelector]
        transitAlert.headerText.translation = [titleTranslation]

        if let urlString {
            var urlTranslation = TransitRealtime_TranslatedString.Translation()
            urlTranslation.language = "en"
            urlTranslation.text = urlString
            transitAlert.url.translation = [urlTranslation]
        }

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = id
        feedEntity.alert = transitAlert

        return try AgencyAlert(feedEntity: feedEntity, agency: agency)
    }

    /// Puts `controller` on screen, where SwiftUI builds the list and the
    /// controller can present.
    private func show(_ controller: UIViewController) throws {
        let window = UIWindow(windowScene: try testWindowScene())
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        controller.view.layoutIfNeeded()
    }

    /// Rows per section of the hosted `List`, or none when no list is on screen.
    /// Read from its collection view: SwiftUI's accessibility elements only exist
    /// while the simulator's accessibility runtime is on.
    private func listRows(in controller: UIViewController) -> [Int] {
        guard let collectionView = controller.view.nearestDescendantScrollView() as? UICollectionView else { return [] }
        collectionView.layoutIfNeeded()
        return (0..<collectionView.numberOfSections).map { collectionView.numberOfItems(inSection: $0) }
    }

    // MARK: - Screen

    @Test func `The screen is titled Alerts and hosts the alerts list`() {
        let controller = AgencyAlertsViewController(application: app)
        controller.loadViewIfNeeded()

        #expect(controller.title == OBAKit.OBALoc("agency_alerts_controller.title", value: "Alerts", comment: "The title of the Agency Alerts controller."))
        #expect(controller.rootView.host != nil)
    }

    @Test func `The list shows a row for each alert, under its agency`() async throws {
        app.alertsStore.insertAlerts([
            try makeAgencyAlert(id: "alert-1", title: "Route 44 Detour"),
            try makeAgencyAlert(id: "alert-2", title: "Route 48 Reroute")
        ])
        let controller = AgencyAlertsViewController(application: app)
        try show(controller)

        await poll(until: { self.listRows(in: controller) == [2] }, "The list never showed one agency with two alerts")
        #expect(listRows(in: controller) == [2])
    }

    @Test func `With no alerts there is no list`() async throws {
        let controller = AgencyAlertsViewController(application: app)
        try show(controller)
        try await Task.sleep(for: .milliseconds(300))

        #expect(app.alertsStore.agencyAlerts.isEmpty)
        #expect(listRows(in: controller).isEmpty)
    }

    // MARK: - Opening an alert

    @Test func `Tapping an alert opens its details`() async throws {
        let alert = try makeAgencyAlert(title: "Tap Me")
        let controller = AgencyAlertsViewController(application: app)
        try show(controller)

        controller.rootView.host?.open(alert)

        await poll(until: { controller.presentedViewController != nil }, "Tapping the alert presented nothing")
        let navigation = try #require(controller.presentedViewController as? UINavigationController)
        #expect(navigation.topViewController is TransitAlertDetailViewController)
    }

    // MARK: - Long-press preview

    @Test func `An alert with a web link previews its page`() throws {
        let controller = AgencyAlertsViewController(application: app)
        let alertWithURL = MockAlert(
            titleText: "Alert with Link",
            bodyText: "Body",
            urlValue: URL(string: "https://example.com/alerts/1")
        )

        #expect(controller.previewController(for: alertWithURL) is SFSafariViewController)
    }

    @Test func `An alert with no link previews its details`() {
        let controller = AgencyAlertsViewController(application: app)
        let alertWithoutURL = MockAlert(
            titleText: "Alert without Link",
            bodyText: "Body only",
            urlValue: nil
        )

        #expect(controller.previewController(for: alertWithoutURL) is TransitAlertDetailViewController)
    }

    @Test(arguments: [
        "tel:2065550100",
        "mailto:alerts@example.com",
        "javascript:alert(1)",
        "ftp://files.example.com/detour.pdf"
    ])
    func `Preview alert falls back to detail controller for non HTTP(S) URLs`(urlString: String) throws {
        let controller = AgencyAlertsViewController(application: app)
        let alert = MockAlert(
            titleText: "Alert with Non-Web Link",
            bodyText: "Body",
            urlValue: try #require(URL(string: urlString))
        )

        #expect(controller.previewController(for: alert) is TransitAlertDetailViewController)
    }

    /// The preview the list's long-press menu shows is the controller's.
    @Test func `A row's long-press preview comes from the controller`() throws {
        let controller = AgencyAlertsViewController(application: app)
        let host = try #require(controller.rootView.host)

        #expect(host.preview(try makeAgencyAlert(urlString: "https://example.com/detour")) is SFSafariViewController)
        #expect(host.preview(try makeAgencyAlert()) is TransitAlertDetailViewController)
    }

    // MARK: - Lifetime

    @Test func `The list's closures do not retain the controller`() throws {
        let alert = try makeAgencyAlert(urlString: "https://example.com/detour")

        weak var weakController: AgencyAlertsViewController?
        let host: MoreAlertsView.Host?
        do {
            let controller = AgencyAlertsViewController(application: app)
            weakController = controller
            host = controller.rootView.host
        }

        #expect(weakController == nil)
        #expect(host?.preview(alert) == nil)
        host?.open(alert)
    }

    @Test func `Showing the list does not leak the controller`() async throws {
        app.alertsStore.insertAlerts([try makeAgencyAlert(id: "retain-cycle-alert")])

        weak var weakController: AgencyAlertsViewController?
        do {
            let controller = AgencyAlertsViewController(application: app)
            weakController = controller
            try show(controller)
            await poll(until: { self.listRows(in: controller) == [1] }, "The list never showed the alert")
            window?.rootViewController = nil
            window?.isHidden = true
            window = nil
        }

        await poll(until: { weakController == nil }, timeout: .seconds(5), "The controller was never released")
        #expect(weakController == nil)
    }
}
