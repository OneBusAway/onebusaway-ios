//
//  AgencyAlertsViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SafariServices
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class AgencyAlertsViewControllerTests: OBATestCase {

    var queue: OperationQueue!
    var app: Application!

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
        app = buildApplication(queue: queue, dataLoader: dataLoader)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Tests

    @Test func testInitializationAndDefaultProperties() {
        let controller = AgencyAlertsViewController(application: app)
        controller.loadViewIfNeeded()

        let expectedTitle = OBAKit.OBALoc("agency_alerts_controller.title", value: "Alerts", comment: "The title of the Agency Alerts controller.")
        #expect(controller.title == expectedTitle)
        #expect(controller.listView.obaDataSource === controller)
        #expect(controller.listView.collapsibleSectionsDelegate === controller)
        #expect(controller.listView.contextMenuDelegate === controller)
        #expect(controller.collapsedSections.isEmpty)
    }

    @Test func testEmptyDataProvidesStandardViewModelWithRegionName() {
        let controller = AgencyAlertsViewController(application: app)
        let emptyData = controller.emptyData(for: controller.listView)

        guard case .standard(let viewModel) = emptyData else {
            Issue.record("Expected standard empty data view model")
            return
        }

        #expect(viewModel.title == Strings.emptyAlertTitle)
        #expect(viewModel.body == Fixtures.pugetSoundRegion.name)
    }

    @Test func testPreviewAlertReturnsSafariViewControllerForURL() {
        let controller = AgencyAlertsViewController(application: app)
        let alertWithURL = MockAlert(
            titleText: "Alert with Link",
            bodyText: "Body",
            urlValue: URL(string: "https://example.com/alerts/1")
        )
        let item = TransitAlertDataListViewModel(alertWithURL, forLocale: Locale(identifier: "en"))

        let previewController = controller.previewAlert(item)

        #expect(previewController is SFSafariViewController)
        #expect(controller.previewingVC?.identifier == item.id)
        #expect(controller.previewingVC?.vc === previewController)
    }

    @Test func testPreviewAlertReturnsAlertPageWhenNoURL() {
        let controller = AgencyAlertsViewController(application: app)
        let alertWithoutURL = MockAlert(
            titleText: "Alert without Link",
            bodyText: "Body only",
            urlValue: nil
        )
        let item = TransitAlertDataListViewModel(alertWithoutURL, forLocale: Locale(identifier: "en"))

        let previewController = controller.previewAlert(item)

        #expect(previewController is UIHostingController<TransitAlertDetailView>)
        #expect(controller.previewingVC?.identifier == item.id)
        #expect(controller.previewingVC?.vc === previewController)
    }

    @Test(arguments: [
        "tel:2065550100",
        "mailto:alerts@example.com",
        "javascript:alert(1)",
        "ftp://files.example.com/detour.pdf"
    ])
    func `Preview alert falls back to the alert page for non HTTP(S) URLs`(urlString: String) throws {
        let controller = AgencyAlertsViewController(application: app)
        let alert = MockAlert(
            titleText: "Alert with Non-Web Link",
            bodyText: "Body",
            urlValue: try #require(URL(string: urlString))
        )
        let item = TransitAlertDataListViewModel(alert, forLocale: Locale(identifier: "en"))

        let previewController = controller.previewAlert(item)

        #expect(previewController is UIHostingController<TransitAlertDetailView>)
        #expect(controller.previewingVC?.identifier == item.id)
        #expect(controller.previewingVC?.vc === previewController)
    }

    @Test func `Committing an alert page preview pushes the page`() {
        let controller = AgencyAlertsViewController(application: app)
        let navigation = UINavigationController(rootViewController: controller)
        let item = TransitAlertDataListViewModel(
            MockAlert(titleText: "Alert without Link", bodyText: "Body only", urlValue: nil),
            forLocale: Locale(identifier: "en")
        )

        let previewController = controller.previewAlert(item)
        controller.performPreviewActionAlert(item)

        #expect(navigation.viewControllers.last === previewController)
        #expect(controller.presentedViewController == nil)
    }

    @Test func testContextMenuConfigurationForAlertItem() {
        let controller = AgencyAlertsViewController(application: app)
        let alert = MockAlert(
            titleText: "Detour",
            bodyText: "Detour description",
            urlValue: URL(string: "https://example.com/detour")
        )
        let item = TransitAlertDataListViewModel(alert, forLocale: Locale(identifier: "en"))

        let menuActions = controller.contextMenu(controller.listView, for: item.typeErased)

        #expect(menuActions != nil)
        let resolvedPreview = menuActions?.previewProvider?()
        #expect(resolvedPreview is SFSafariViewController)

        let menu = menuActions?.contextMenuProvider?([])
        #expect(menu?.children.count == 1)
        let shareAction = menu?.children.first as? UIAction
        #expect(shareAction?.title == Strings.share)
        #expect(shareAction?.image == Icons.share)
    }

    @Test func testContextMenuConfigurationReturnsNilForUnrecognizedItem() {
        let controller = AgencyAlertsViewController(application: app)
        let unrecognizedItem = OBAListRowView.DefaultViewModel(title: "Generic Item").typeErased

        let menuActions = controller.contextMenu(controller.listView, for: unrecognizedItem)
        #expect(menuActions == nil)
    }

    // MARK: - Collapsible Sections Delegation

    @Test func testCollapsedSectionsForwardingToViewModel() {
        let controller = AgencyAlertsViewController(application: app)
        controller.loadViewIfNeeded()

        #expect(controller.collapsedSections.isEmpty)

        controller.collapsedSections = ["agency_1", "agency_2"]
        #expect(controller.collapsedSections == ["agency_1", "agency_2"])
        #expect(controller.collapsedSections.contains("agency_1"))
        #expect(controller.collapsedSections.contains("agency_2"))

        controller.collapsedSections.remove("agency_1")
        #expect(controller.collapsedSections == ["agency_2"])
    }

    // MARK: - Context Menu Lifetime

    @Test func `Context menu closures do not retain AgencyAlertsViewController`() {
        let item = TransitAlertDataListViewModel(
            MockAlert(titleText: "Detour", bodyText: "Detour description", urlValue: URL(string: "https://example.com/detour")),
            forLocale: Locale(identifier: "en")
        )

        weak var weakController: AgencyAlertsViewController?
        let menuActions: OBAListViewMenuActions?
        do {
            let controller = AgencyAlertsViewController(application: app)
            weakController = controller
            menuActions = controller.contextMenu(controller.listView, for: item.typeErased)
        }

        #expect(weakController == nil)
        #expect(menuActions?.previewProvider?() == nil)
        menuActions?.performPreviewAction?()
        #expect(menuActions?.contextMenuProvider?([]) == nil)
    }

    @Test func `Triggering listView context menu does not leak AgencyAlertsViewController`() throws {
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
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
        feedEntity.id = "retain-cycle-alert"
        feedEntity.alert = transitAlert

        let agencyAlert = try AgencyAlert(feedEntity: feedEntity, agency: agency)
        app.alertsStore.insertAlerts([agencyAlert])

        weak var weakController: AgencyAlertsViewController?
        try autoreleasepool {
            let controller = AgencyAlertsViewController(application: app)
            weakController = controller
            controller.loadViewIfNeeded()
            controller.listView.applyData(animated: false)

            _ = try #require(
                controller.listView.collectionView(
                    controller.listView,
                    contextMenuConfigurationForItemAt: IndexPath(item: 1, section: 0),
                    point: .zero
                )
            )
        }

        #expect(weakController == nil)
    }
}
