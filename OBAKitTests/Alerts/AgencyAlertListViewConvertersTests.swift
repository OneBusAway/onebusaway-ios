//
//  AgencyAlertListViewConvertersTests.swift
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

@MainActor
@Suite(.serialized)
final class AgencyAlertListViewConvertersTests: OBATestCase {

    var queue: OperationQueue!
    var app: Application!
    var mockController: MockAlertConverterController!

    final class MockAlertConverterController: UIViewController, AgencyAlertListViewConverters {
        let application: Application
        var presentedAlerts: [TransitAlertDataListViewModel] = []

        init(application: Application) {
            self.application = application
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func presentAlert(_ alert: TransitAlertDataListViewModel) {
            presentedAlerts.append(alert)
        }
    }

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1

        let dataLoader = MockDataLoader(testName: name)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        app = buildApplication(queue: queue, dataLoader: dataLoader)
        mockController = MockAlertConverterController(application: app)
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func loadServiceAlert() throws -> ServiceAlert {
        let data = Fixtures.loadData(file: "arrival-and-departure-for-stop-MTS_11589.json")
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<ArrivalDeparture>.self, from: data)
        return try #require(response.references?.serviceAlerts.first)
    }

    // MARK: - listSection(serviceAlerts:showSectionTitle:sectionID:) Tests

    @Test func testListSectionMultipleServiceAlertsDisplaysCountInTitle() throws {
        let alert1 = try loadServiceAlert()
        let alert2 = try loadServiceAlert()

        let section = mockController.listSection(
            serviceAlerts: [alert1, alert2],
            showSectionTitle: true,
            sectionID: "custom_service_alerts"
        )

        #expect(section.id == "custom_service_alerts")
        #expect(section.hasHeader == true)
        #expect(section.title == "\(Strings.serviceAlerts) (2)")
        #expect(section.contents.count == 2)
    }

    @Test func testListSectionSingleServiceAlertDisplaysSingularTitle() throws {
        let alert = try loadServiceAlert()

        let section = mockController.listSection(
            serviceAlerts: [alert],
            showSectionTitle: true
        )

        #expect(section.id == "service_alerts")
        #expect(section.hasHeader == true)
        #expect(section.title == Strings.serviceAlert)
        #expect(section.contents.count == 1)
    }

    @Test func testListSectionWithoutSectionTitleHidesHeader() throws {
        let alert = try loadServiceAlert()

        let section = mockController.listSection(
            serviceAlerts: [alert],
            showSectionTitle: false
        )

        #expect(section.hasHeader == false)
        #expect(section.title == nil)
        #expect(section.contents.count == 1)
    }

    @Test func testListSectionOnSelectActionTriggersPresentAlert() throws {
        let alert = try loadServiceAlert()
        let section = mockController.listSection(
            serviceAlerts: [alert],
            showSectionTitle: true
        )

        guard let item = section.contents.first?.as(TransitAlertDataListViewModel.self) else {
            Issue.record("Expected TransitAlertDataListViewModel item in service alert section")
            return
        }

        #expect(mockController.presentedAlerts.isEmpty)
        item.onSelectAction?(item)
        #expect(mockController.presentedAlerts.count == 1)
    }
}
