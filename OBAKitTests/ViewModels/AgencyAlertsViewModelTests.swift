//
//  AgencyAlertsViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import Combine
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `AgencyAlertsViewModel`. Covers `isLoading` flag transitions,
/// `collapsedSections` round-trip, error-delegate handling, both branches of
/// `shareItem(for:)`, the empty state's text, a pull to refresh waiting for
/// its load, and deduplication via `dedupedAlerts()`.
@Suite(.serialized)
final class AgencyAlertsViewModelTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    /// Builds an `AgencyAlert`: region-wide (no agency, empty agencyID) unless
    /// `agencyName` names an agency in `agencies_with_coverage.json`.
    /// Accepting an explicit `id` lets callers create two alerts that share the
    /// same id but differ in proto content, so both survive `Set<AgencyAlert>`
    /// insertion while `dedupedAlerts()` still collapses them to one.
    private func makeAgencyAlert(
        id: String,
        title: String,
        agencyName: String? = nil,
        body: String = "",
        urlString: String? = nil
    ) throws -> AgencyAlert {
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let matchedAgency = agencies.first { $0.agency.name == agencyName }

        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = matchedAgency?.agencyID ?? ""

        var titleTranslation = TransitRealtime_TranslatedString.Translation()
        titleTranslation.language = "en"
        titleTranslation.text = title

        var bodyTranslation = TransitRealtime_TranslatedString.Translation()
        bodyTranslation.language = "en"
        bodyTranslation.text = body

        var transitAlert = TransitRealtime_Alert()
        transitAlert.informedEntity = [entitySelector]
        transitAlert.headerText.translation = [titleTranslation]
        transitAlert.descriptionText.translation = [bodyTranslation]

        if let urlString {
            var urlTranslation = TransitRealtime_TranslatedString.Translation()
            urlTranslation.language = "en"
            urlTranslation.text = urlString
            transitAlert.url.translation = [urlTranslation]
        }

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = id
        feedEntity.alert = transitAlert

        return try AgencyAlert(feedEntity: feedEntity, agency: matchedAgency)
    }

    private func createApplication(
        dataLoader: MockDataLoader,
        locationManager: LocationManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        ),
        fixedRegionName: String? = Fixtures.pugetSoundRegion.name,
        transport: URLDataLoader? = nil
    ) -> Application {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locationService = LocationService(userDefaults: userDefaults, locationManager: locationManager)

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
            dataLoader: transport ?? dataLoader,
            fixedRegionName: fixedRegionName
        )

        return Application(config: config)
    }

    // MARK: - Tests

    @Test @MainActor
    func `Init empty alerts and not loading`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = AgencyAlertsViewModel(application: app)

        #expect(viewModel.alerts.isEmpty)
        #expect(!viewModel.isLoading)
        #expect(viewModel.collapsedSections.isEmpty)
    }

    @Test @MainActor
    func `Reload server data sets is loading true`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        // Wait briefly for the region to settle so apiService is non-nil.
        for _ in 0..<20 where app.apiService == nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        let viewModel = AgencyAlertsViewModel(application: app)
        viewModel.reloadServerData()

        #expect(viewModel.isLoading)
    }

    @Test @MainActor
    func `Reload server data with nil API service does not stay loading`() {
        let dataLoader = MockDataLoader(testName: name)
        // Unauthorized location manager and no fixed region, so no region
        // resolves and the store has no API service to fetch with: its
        // update returns without calling any delegate.
        let app = createApplication(
            dataLoader: dataLoader,
            locationManager: LocationManagerMock(),
            fixedRegionName: nil
        )
        #expect(app.apiService == nil)

        let viewModel = AgencyAlertsViewModel(application: app)
        viewModel.reloadServerData()

        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Agency alerts updated clears is loading`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = AgencyAlertsViewModel(application: app)
        viewModel.reloadServerData()
        viewModel.agencyAlertsUpdated()

        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Collapsed sections survives refresh`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = AgencyAlertsViewModel(application: app)
        viewModel.collapsedSections = ["agency_1", "agency_2"]

        // Simulate a store-driven refresh cycle.
        viewModel.reloadServerData()
        viewModel.agencyAlertsUpdated()

        #expect(viewModel.collapsedSections == ["agency_1", "agency_2"])
    }

    @Test @MainActor
    func `Display error clears is loading`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let viewModel = AgencyAlertsViewModel(application: app)
        viewModel.reloadServerData()
        viewModel.agencyAlertsStore(app.alertsStore, displayError: URLError(.badServerResponse))
        #expect(viewModel.loadFailed)

        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Sharing an alert with a link shares the link`() throws {
        let alert = try makeAgencyAlert(
            id: "share-test-link",
            title: "Service Disruption",
            body: "Buses delayed due to traffic.",
            urlString: "https://alerts.example.com/1"
        )

        let item = AgencyAlertsViewModel.shareItem(for: alert, locale: Locale(identifier: "en"))

        #expect(item == .link(try #require(URL(string: "https://alerts.example.com/1"))))
    }

    @Test @MainActor
    func `Deduped alerts collapses alerts with same ID`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = AgencyAlertsViewModel(application: app)

        // Two alerts share the same id string but differ in proto content (title).
        // AgencyAlert equality uses full proto content, so both occupy distinct
        // slots in the store's Set<AgencyAlert>.
        let sharedID = "dedup-test-alert"
        let alertA = try makeAgencyAlert(id: sharedID, title: "Version A")
        let alertB = try makeAgencyAlert(id: sharedID, title: "Version B")

        app.alertsStore.insertAlerts([alertA, alertB])

        // Pre-condition: the store holds both objects. If this is 1, the Set
        // already deduplicated by content and dedupedAlerts() has nothing to do.
        #expect(app.alertsStore.agencyAlerts.count == 2)

        // agencyAlertsUpdated() is the only caller of dedupedAlerts().
        viewModel.agencyAlertsUpdated()

        #expect(viewModel.alerts.count == 1)
        #expect(viewModel.alerts.first?.id == sharedID)
    }

    @Test @MainActor
    func `Sharing an alert without a link shares its title and body`() throws {
        let alert = try makeAgencyAlert(
            id: "share-test-text",
            title: "Service Disruption",
            body: "Buses delayed due to traffic."
        )

        let item = AgencyAlertsViewModel.shareItem(for: alert, locale: Locale(identifier: "en"))

        #expect(item == .text("Service Disruption\n\nBuses delayed due to traffic."))
    }

    // MARK: - Sections

    @Test @MainActor
    func `Alerts are grouped by agency, with sections and their alerts in order`() throws {
        let alertKCM1 = try makeAgencyAlert(id: "1", title: "Route 44 Detour", agencyName: "Metro Transit")
        let alertKCM2 = try makeAgencyAlert(id: "2", title: "Route 48 Reroute", agencyName: "Metro Transit")
        let alertST = try makeAgencyAlert(id: "3", title: "Link Light Rail Delay", agencyName: "Sound Transit")
        let alertRegionWide = try makeAgencyAlert(id: "4", title: "Snow Route Activation")

        let sections = AgencyAlertsViewModel.groupedAlertSections(
            from: [alertKCM2, alertST, alertRegionWide, alertKCM1],
            locale: Locale(identifier: "en")
        )

        // Sorted by section ID, the region-wide alerts' empty agency name first.
        #expect(sections.map(\.id) == ["agency_alerts_", "agency_alerts_Metro Transit", "agency_alerts_Sound Transit"])
        #expect(sections.map(\.title) == ["", "Metro Transit", "Sound Transit"])
        // Within a section, by title: Route 44 comes before Route 48.
        #expect(sections.map { $0.alerts.map(\.id) } == [["4"], ["1", "2"], ["3"]])
    }

    // MARK: - Collapsing

    @Test @MainActor
    func `Tapping a section's header collapses it, and tapping again expands it`() {
        let dataLoader = MockDataLoader(testName: name)
        let viewModel = AgencyAlertsViewModel(application: createApplication(dataLoader: dataLoader))

        viewModel.toggleCollapsed("agency_alerts_Metro Transit")
        viewModel.toggleCollapsed("agency_alerts_Sound Transit")
        #expect(viewModel.collapsedSections == ["agency_alerts_Metro Transit", "agency_alerts_Sound Transit"])

        viewModel.toggleCollapsed("agency_alerts_Metro Transit")
        #expect(viewModel.collapsedSections == ["agency_alerts_Sound Transit"])
    }

    // MARK: - Store updates

    /// The store's read marks and the region aren't observable, and `alerts`
    /// tells nobody of an update that leaves it equal.
    @Test @MainActor
    func `An update with the same alerts still redraws the read marks and the region`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let viewModel = AgencyAlertsViewModel(application: app)
        let alert = try makeAgencyAlert(id: "1", title: "Route 44 Detour")
        app.alertsStore.insertAlerts([alert])
        viewModel.agencyAlertsUpdated()
        try #require(viewModel.alerts == [alert])
        #expect(viewModel.unreadAlertIDs == [alert.id])
        let markRedraws = ObservedChangeCounter { _ = viewModel.unreadAlertIDs }
        let regionRedraws = ObservedChangeCounter { _ = viewModel.emptyStateDescription }

        app.alertsStore.markAlertRead(alert)
        viewModel.agencyAlertsUpdated()

        #expect(viewModel.unreadAlertIDs.isEmpty)
        #expect(markRedraws.count == 1)
        #expect(regionRedraws.count == 1)

        viewModel.agencyAlertsStore(app.alertsStore, displayError: URLError(.badServerResponse))
        #expect(regionRedraws.count == 2)
    }

    // MARK: - Empty state

    @Test @MainActor
    func `With no alerts the empty state says so and names the region`() {
        let dataLoader = MockDataLoader(testName: name)
        let viewModel = AgencyAlertsViewModel(application: createApplication(dataLoader: dataLoader))

        #expect(viewModel.emptyStateTitle == Strings.emptyAlertTitle)
        #expect(viewModel.emptyStateDescription == Fixtures.pugetSoundRegion.name)
    }

    @Test @MainActor
    func `After a failed load the empty state says the alerts could not be loaded`() {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = AgencyAlertsViewModel(application: app)

        viewModel.agencyAlertsStore(app.alertsStore, displayError: URLError(.badServerResponse))

        #expect(viewModel.emptyStateTitle == ErrorReport.Subject.serviceAlerts.title)
        #expect(viewModel.emptyStateTitle != Strings.emptyAlertTitle)
    }

    // MARK: - Pull to refresh

    /// The store's load is held at its first request, so the pull can only end
    /// by the delegate call the test makes, or by the load the test lets go.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    @MainActor
    func `A pull to refresh ends when its load does`(loadSucceeds: Bool) async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = GatedDataLoader(dataLoader, gating: { $0.url?.path.contains("agencies-with-coverage") ?? false })
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        for _ in 0..<20 where app.apiService == nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let viewModel = AgencyAlertsViewModel(application: app)
        var refreshEnded = false

        let pull = Task {
            await viewModel.refresh()
            refreshEnded = true
        }
        await poll(until: { viewModel.isLoading }, "the pull never started a load")
        // Long enough for a pull that didn't wait to have ended already.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!refreshEnded)

        if loadSucceeds {
            gate.releaseRequest()
        } else {
            viewModel.agencyAlertsStore(app.alertsStore, displayError: URLError(.badServerResponse))
        }
        await pull.value
        gate.releaseRequest()

        #expect(refreshEnded)
        #expect(!viewModel.isLoading)
        #expect(viewModel.loadFailed == !loadSucceeds)
    }

    /// SwiftUI cancels a pull when its screen goes away. The load goes on.
    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func `A cancelled pull to refresh ends without waiting for its load`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = GatedDataLoader(dataLoader, gating: { $0.url?.path.contains("agencies-with-coverage") ?? false })
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        for _ in 0..<20 where app.apiService == nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let viewModel = AgencyAlertsViewModel(application: app)

        let pull = Task { await viewModel.refresh() }
        await poll(until: { viewModel.isLoading }, "the pull never started a load")
        pull.cancel()
        await pull.value

        #expect(viewModel.isLoading)
        gate.releaseRequest()
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func `A pull to refresh with nothing to load ends at once`() async {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader, locationManager: LocationManagerMock(), fixedRegionName: nil)
        #expect(app.apiService == nil)
        let viewModel = AgencyAlertsViewModel(application: app)

        await viewModel.refresh()

        #expect(!viewModel.isLoading)
    }
}
