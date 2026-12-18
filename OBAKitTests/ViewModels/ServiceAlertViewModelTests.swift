//
//  ServiceAlertViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `ServiceAlertViewModel`. Verifies sanitized native content
/// construction, idempotent `viewDidAppear()`, and mark-as-read side effect.
@Suite(.serialized)
final class ServiceAlertViewModelTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func createApplication(dataLoader: MockDataLoader) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )

        return Application(config: config)
    }

    private func loadServiceAlert() throws -> ServiceAlert {
        let data = Fixtures.loadData(file: "arrival-and-departure-for-stop-MTS_11589.json")
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<ArrivalDeparture>.self, from: data)
        return try #require(response.references?.serviceAlerts.first)
    }

    // MARK: - Tests

    @Test @MainActor
    func `Content is populated immediately with sanitized title and core sections`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let alert = try loadServiceAlert()

        let viewModel = ServiceAlertViewModel(serviceAlert: alert, application: app)
        #expect(!viewModel.content.title.isEmpty)
        #expect(!viewModel.content.createdAtText.isEmpty)
        // The fixture's situation has at least one active window.
        #expect(viewModel.content.sections.contains(where: { $0.id == "in_effect" }))
        #expect(!viewModel.hasMarkedRead)
    }

    @Test @MainActor
    func `View did appear marks alert as read`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let alert = try loadServiceAlert()

        #expect(app.userDataStore.isUnread(serviceAlert: alert))

        let viewModel = ServiceAlertViewModel(serviceAlert: alert, application: app)
        viewModel.viewDidAppear()

        #expect(viewModel.hasMarkedRead)
        #expect(!app.userDataStore.isUnread(serviceAlert: alert))
    }

    @Test @MainActor
    func `View did appear is idempotent`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let alert = try loadServiceAlert()

        let viewModel = ServiceAlertViewModel(serviceAlert: alert, application: app)
        let initialContent = viewModel.content
        viewModel.viewDidAppear()
        #expect(viewModel.hasMarkedRead)

        viewModel.viewDidAppear()
        #expect(viewModel.hasMarkedRead)
        #expect(viewModel.content == initialContent)
    }
}
