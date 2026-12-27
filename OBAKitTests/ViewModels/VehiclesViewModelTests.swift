//
//  VehiclesViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import Foundation
import Testing
import CoreLocation
import SwiftProtobuf
@testable import OBAKit
@testable import OBAKitCore

/// Tests for `VehiclesViewModel`: fetch guards, feed status generation, agency
/// enable/disable filtering, and the auto-refresh lifecycle.
///
/// The per-agency GTFS-RT vehicle fetch uses `apiService.dataLoader`, so tests can
/// stub `.pb` responses or gate requests through `MockDataLoader` and `GatedDataLoader`
/// without any live network traffic.
@Suite(.serialized)
final class VehiclesViewModelTests: OBATestCase {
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

    /// Builds an `Application` locked to Puget Sound, mirroring `MapViewModelTests`.
    ///
    /// With `withRegion: false`, no region can ever resolve: the fixed region name
    /// matches nothing and the location manager is unauthorized, so location-based
    /// auto-selection cannot kick in asynchronously and re-enable network fetches.
    ///
    /// The app starts on the fixture regions list and skips its launch-time refresh.
    /// `currentRegion` is looked up by ID in whichever list is loaded, and the app
    /// bundle's `regions.json` has Tampa at a different URL than the fixture. A refresh
    /// landing after a test switched to Tampa would also auto-select Puget Sound again.
    private func createApplication(dataLoader: MockDataLoader, transport: URLDataLoader? = nil, withRegion: Bool = true) -> Application {
        userDefaults.set(Date(), forKey: RegionsService.regionsUpdatedAtUserDefaultsKey)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        let locManager: LocationManager = withRegion
            ? MockAuthorizedLocationManager(updateLocation: TestData.mockSeattleLocation, updateHeading: TestData.mockHeading)
            : LocationManagerMock()
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: Fixtures.path(to: "regions-v3.json"),
            regionsAPIPath: regionsAPIPath,
            dataLoader: transport ?? dataLoader,
            fixedRegionName: withRegion ? Fixtures.pugetSoundRegion.name : "Nonexistent Region Name"
        )

        return Application(config: config)
    }

    /// With `withVehicle`, every agency's feed reports one vehicle in Seattle.
    private func stubVehicleFeeds(on dataLoader: MockDataLoader, withVehicle: Bool = false, timestamps: [UInt64?] = [nil]) throws {
        var message = TransitRealtime_FeedMessage()
        message.header.gtfsRealtimeVersion = "2.0"
        if withVehicle {
            message.entity = timestamps.enumerated().map { index, timestamp in
                var entity = TransitRealtime_FeedEntity()
                entity.id = "vehicle_\(index + 1)"
                entity.vehicle.position.latitude = 47.6062
                entity.vehicle.position.longitude = -122.3321
                if let timestamp { entity.vehicle.timestamp = timestamp }
                return entity
            }
        }
        let feedData = try message.serializedData()
        dataLoader.mock(data: feedData, contentType: "application/x-protobuf") { request in
            request.url?.path.contains("vehicle-positions-for-agency/") ?? false
        }
    }

    /// Agency IDs from the agencies_with_coverage.json fixture.
    private func fixtureAgencyIDs() throws -> [String] {
        let data = Fixtures.loadData(file: "agencies_with_coverage.json")
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let dataDict = json?["data"] as? [String: Any]
        let list = dataDict?["list"] as? [[String: Any]]
        return try #require(list?.compactMap { $0["agencyId"] as? String })
    }

    /// Disables every agency in the fixture so `fetchVehicles()` makes no live network calls.
    private func disableAllAgencies(in application: Application) throws {
        for agencyID in try fixtureAgencyIDs() {
            application.userDataStore.setAgencyEnabledForVehicleFeed(false, agencyID: agencyID)
        }
    }

    // MARK: - Initial State

    @Test @MainActor
    func `Init has empty state`() {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let viewModel = VehiclesViewModel(application: app)

        #expect(viewModel.vehicles.isEmpty)
        #expect(viewModel.feedStatuses.isEmpty)
        #expect(!viewModel.isLoading)
        #expect(viewModel.error == nil)
        #expect(viewModel.lastUpdated == nil)
    }

    // MARK: - Fetch Guards

    @Test @MainActor
    func `Fetch vehicles without current region is a no op`() async {
        let app = createApplication(dataLoader: MockDataLoader(testName: name), withRegion: false)
        let viewModel = VehiclesViewModel(application: app)

        await viewModel.fetchVehicles()

        #expect(viewModel.vehicles.isEmpty)
        #expect(viewModel.feedStatuses.isEmpty)
        #expect(viewModel.lastUpdated == nil)
        #expect(!viewModel.isLoading)
    }

    // MARK: - Fetch

    @Test @MainActor
    func `Fetch vehicles all agencies disabled produces skipped statuses without network calls`() async throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)

        await viewModel.fetchVehicles()

        let agencyCount = try fixtureAgencyIDs().count
        #expect(viewModel.feedStatuses.count == agencyCount)
        // Spelled as a closure rather than `allSatisfy(\.isSkipped)`: inside the
        // #expect expansion the key-path-as-function conversion loses its
        // non-throwing signature, so `allSatisfy` reads as `rethrows`-that-throws
        // and the compiler demands a `try` the call does not need.
        #expect(viewModel.feedStatuses.allSatisfy { $0.isSkipped })
        #expect(viewModel.vehicles.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.lastUpdated != nil)
        #expect(!viewModel.isLoading)
    }

    @Test @MainActor
    func `Fetch vehicles sorts feed statuses by agency name`() async throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)

        await viewModel.fetchVehicles()

        let names = viewModel.feedStatuses.map(\.agencyName)
        #expect(names == names.sorted())
    }

    @Test(arguments: [true, false]) @MainActor
    func `Feed status separates the latest position time from the fetch time`(hasReportTimes: Bool) async throws {
        let dataLoader = MockDataLoader(testName: name)
        let latest: UInt64 = 1_700_001_800
        try stubVehicleFeeds(
            on: dataLoader,
            withVehicle: true,
            timestamps: hasReportTimes ? [latest, 0, latest - 60, nil] : [0, nil]
        )
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = VehiclesViewModel(application: app)

        await viewModel.fetchVehicles()

        let status = try #require(viewModel.feedStatuses.first { $0.isSuccess })
        let fetchedAt = try #require(status.lastFetchedAt)
        let expectedPosition = hasReportTimes ? Date(timeIntervalSince1970: TimeInterval(latest)) : nil
        #expect(status.latestPositionAt == expectedPosition)
        #expect(status.latestPositionAt != fetchedAt)
    }

    @Test @MainActor
    func `Agency counts reflect disabled agencies`() async throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)

        await viewModel.fetchVehicles()

        #expect(viewModel.totalAgencyCount == viewModel.feedStatuses.count)
        #expect(viewModel.enabledAgencyCount == 0)
        #expect(!viewModel.allAgenciesEnabled)
    }

    // MARK: - Agency Filtering

    @Test @MainActor
    func `Agency enabled defaults to true and persists changes`() {
        // No-region app: the fetch spawned by setAgencyEnabled() no-ops safely.
        let app = createApplication(dataLoader: MockDataLoader(testName: name), withRegion: false)
        let viewModel = VehiclesViewModel(application: app)

        #expect(viewModel.isAgencyEnabled("40"))
        #expect(viewModel.allAgenciesEnabled)

        viewModel.setAgencyEnabled(false, agencyID: "40")

        #expect(!viewModel.isAgencyEnabled("40"))
        #expect(!viewModel.allAgenciesEnabled)
        #expect(app.userDataStore.disabledVehicleFeedAgencyIDs == ["40"])

        viewModel.setAgencyEnabled(true, agencyID: "40")

        #expect(viewModel.isAgencyEnabled("40"))
        #expect(viewModel.allAgenciesEnabled)
        #expect(app.userDataStore.disabledVehicleFeedAgencyIDs.isEmpty)
    }

    @MainActor
    private func runFilterActionDuringActiveFetch(
        _ action: (VehiclesViewModel) -> Void
    ) async throws -> (viewModel: VehiclesViewModel, dataLoader: MockDataLoader) {
        let dataLoader = MockDataLoader(testName: name)
        try stubVehicleFeeds(on: dataLoader)
        let gateEnabled = SendableBox(true)
        let gate = GatedDataLoader(dataLoader) { [gateEnabled] request in
            guard gateEnabled.value else { return false }
            return request.url?.path.contains("vehicle-positions-for-agency/1.pb") ?? false
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        try disableAllAgencies(in: app)
        app.userDataStore.setAgencyEnabledForVehicleFeed(true, agencyID: "1")
        let viewModel = VehiclesViewModel(application: app)
        dataLoader.resetRecordedRequestURLs()

        let initialFetch = Task { await viewModel.fetchVehicles() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        gateEnabled.value = false
        action(viewModel)
        gate.releaseRequest()

        await initialFetch.value
        return (viewModel, dataLoader)
    }

    @Test @MainActor
    func `Toggling an agency during an active fetch schedules a follow up refresh`() async throws {
        let (viewModel, dataLoader) = try await runFilterActionDuringActiveFetch { viewModel in
            viewModel.setAgencyEnabled(false, agencyID: "1")
        }

        #expect(!viewModel.isLoading)
        #expect(viewModel.enabledAgencyCount == 0)
        #expect(viewModel.feedStatuses.first { $0.id == "1" }?.isSkipped == true)
        let coverageRequests = dataLoader.recordedRequestURLs.filter { $0.path.contains("agencies-with-coverage.json") }
        #expect(coverageRequests.count == 2)
        let vehicleFeedRequests = dataLoader.recordedRequestURLs.filter { $0.path.contains("vehicle-positions-for-agency/") }
        #expect(vehicleFeedRequests.count == 1)
    }

    @Test @MainActor
    func `Toggling all agencies during an active fetch schedules a follow up refresh`() async throws {
        let (viewModel, dataLoader) = try await runFilterActionDuringActiveFetch { viewModel in
            viewModel.toggleAllAgencies()
        }

        let agencyCount = try fixtureAgencyIDs().count
        #expect(!viewModel.isLoading)
        #expect(viewModel.allAgenciesEnabled)
        #expect(viewModel.enabledAgencyCount == agencyCount)
        #expect(viewModel.feedStatuses.allSatisfy { !$0.isSkipped })
        let coverageRequests = dataLoader.recordedRequestURLs.filter { $0.path.contains("agencies-with-coverage.json") }
        #expect(coverageRequests.count == 2)
    }

    @Test @MainActor
    func `All agencies enabled and toggle all agencies ignore disabled IDs from other regions`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        try stubVehicleFeeds(on: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        app.userDataStore.setAgencyEnabledForVehicleFeed(false, agencyID: "other_region_agency")
        let viewModel = VehiclesViewModel(application: app)

        await viewModel.fetchVehicles()

        let agencyCount = try fixtureAgencyIDs().count
        #expect(viewModel.totalAgencyCount == agencyCount)
        #expect(viewModel.enabledAgencyCount == agencyCount)
        #expect(viewModel.allAgenciesEnabled)

        viewModel.toggleAllAgencies()

        #expect(!viewModel.allAgenciesEnabled)
        #expect(app.userDataStore.disabledVehicleFeedAgencyIDs.contains("other_region_agency"))
        await poll(until: { !viewModel.isLoading && viewModel.feedStatuses.allSatisfy { $0.isSkipped } }, "toggleAllAgencies never finished disabling current region agencies")

        viewModel.toggleAllAgencies()

        #expect(viewModel.allAgenciesEnabled)
        #expect(app.userDataStore.disabledVehicleFeedAgencyIDs == ["other_region_agency"])
        await poll(until: { !viewModel.isLoading && viewModel.feedStatuses.allSatisfy { !$0.isSkipped } }, "toggleAllAgencies never finished re-enabling current region agencies")
    }

    // MARK: - Bulk Toggle Without Loaded Agencies

    @Test @MainActor
    func `Toggle all agencies with no loaded agencies is a no op`() {
        // No fetch has run, so no agency IDs have loaded — the agencies
        // request never completed (offline, server error). The toggle must
        // not wipe the disabled set, whatever the button label says.
        let app = createApplication(dataLoader: MockDataLoader(testName: name), withRegion: false)
        app.userDataStore.setAgencyEnabledForVehicleFeed(false, agencyID: "40")
        let viewModel = VehiclesViewModel(application: app)

        #expect(!viewModel.hasLoadedAgencies)
        #expect(!viewModel.allAgenciesEnabled)

        viewModel.toggleAllAgencies()

        #expect(app.userDataStore.disabledVehicleFeedAgencyIDs == ["40"])
        #expect(!viewModel.hasLoadedAgencies)
    }

    @Test @MainActor
    func `Agencies count as loaded after a fetch`() async throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)

        #expect(!viewModel.hasLoadedAgencies)

        await viewModel.fetchVehicles()

        #expect(viewModel.hasLoadedAgencies)
    }

    // MARK: - Region Change

    @Test @MainActor
    func `Region change clears stale agency IDs`() async throws {
        // The Tampa refetch the region change triggers has no stubbed backend
        // here, so it must fail cleanly instead of taking the suite down with
        // the mock's default fatalError on unmatched requests.
        let dataLoader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        let app = createApplication(dataLoader: dataLoader)
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)

        await viewModel.fetchVehicles()

        #expect(viewModel.hasLoadedAgencies)
        #expect(!viewModel.feedStatuses.isEmpty)

        let disabledBefore = app.userDataStore.disabledVehicleFeedAgencyIDs

        // The region changes while the vehicles screen is open. The previous
        // region's IDs must go immediately — a bulk toggle in the window
        // before the next fetch completes must not act on them.
        app.regionsService.currentRegion = Fixtures.tampaRegion

        #expect(viewModel.feedStatuses.isEmpty)
        #expect(!viewModel.hasLoadedAgencies)

        viewModel.toggleAllAgencies()

        #expect(app.userDataStore.disabledVehicleFeedAgencyIDs == disabledBefore)

        // Let the triggered refetch settle: it fails for Tampa here, and the
        // cleared state must survive it.
        await poll(until: { viewModel.error != nil }, "region-change refetch never settled")
        #expect(viewModel.feedStatuses.isEmpty)
        #expect(!viewModel.hasLoadedAgencies)
        #expect(app.userDataStore.disabledVehicleFeedAgencyIDs == disabledBefore)
    }

    @Test @MainActor
    func `Region change clears the previous region's vehicles`() async throws {
        let dataLoader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        try stubVehicleFeeds(on: dataLoader, withVehicle: true)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = VehiclesViewModel(application: app)

        await viewModel.fetchVehicles()
        #expect(!viewModel.vehicles.isEmpty)

        app.regionsService.currentRegion = Fixtures.tampaRegion
        #expect(viewModel.vehicles.isEmpty)

        // The Tampa refetch fails here; the Puget Sound markers must not come back.
        await poll(until: { viewModel.error != nil }, "region-change refetch never settled")
        #expect(viewModel.vehicles.isEmpty)
    }

    @Test @MainActor
    func `Region change during an active fetch discards the stale fetch results`() async throws {
        let dataLoader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        try stubVehicleFeeds(on: dataLoader)
        let gateEnabled = SendableBox(true)
        let gate = GatedDataLoader(dataLoader) { [gateEnabled] request in
            guard gateEnabled.value else { return false }
            return request.url?.path.contains("agencies-with-coverage.json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)
        dataLoader.resetRecordedRequestURLs()

        let initialFetch = Task { await viewModel.fetchVehicles() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        // The region changes while the coverage request is still in flight.
        app.regionsService.currentRegion = Fixtures.tampaRegion
        #expect(viewModel.feedStatuses.isEmpty)
        #expect(!viewModel.hasLoadedAgencies)

        gateEnabled.value = false
        gate.releaseRequest()

        await initialFetch.value

        // The stale Puget Sound fetch must not repopulate the cleared IDs,
        // and neither must the follow-up refetch for Tampa.
        #expect(!viewModel.hasLoadedAgencies)
        #expect(viewModel.feedStatuses.isEmpty)
    }

    @Test @MainActor
    func `Region change during a failing fetch does not surface the stale region error`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        // Register the failing Puget Sound stub before createApplication() adds
        // its default success stub (MockDataLoader uses first-match order).
        let pugetHost = Fixtures.pugetSoundRegion.OBABaseURL.host
        dataLoader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.badServerResponse),
            matcher: { request in
                request.url?.host == pugetHost && (request.url?.path.contains("agencies-with-coverage.json") ?? false)
            },
            label: "failing Puget Sound agencies-with-coverage"
        ))
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)

        let gateEnabled = SendableBox(true)
        let gate = GatedDataLoader(dataLoader) { [gateEnabled] request in
            guard gateEnabled.value else { return false }
            return request.url?.host == pugetHost && (request.url?.path.contains("agencies-with-coverage.json") ?? false)
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)

        var publishedErrors: [Error] = []
        let cancellable = viewModel.$error
            .compactMap { $0 }
            .sink { publishedErrors.append($0) }
        defer { cancellable.cancel() }

        let initialFetch = Task { await viewModel.fetchVehicles() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        // The region changes while the Puget Sound coverage request is still in flight.
        app.regionsService.currentRegion = Fixtures.tampaRegion

        gateEnabled.value = false
        gate.releaseRequest()

        await initialFetch.value

        #expect(publishedErrors.isEmpty)
        #expect(viewModel.error == nil)
        #expect(viewModel.hasLoadedAgencies)
    }

    @Test @MainActor
    func `Cancelling an active fetch does not record a cancellation error`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = GatedDataLoader(dataLoader) { request in
            request.url?.path.contains("agencies-with-coverage.json") ?? false
        }
        let app = createApplication(dataLoader: dataLoader, transport: gate)
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)

        let fetchTask = Task { await viewModel.fetchVehicles() }
        await gate.waitForRequest()
        #expect(viewModel.isLoading)

        fetchTask.cancel()
        gate.releaseRequest()

        await fetchTask.value

        #expect(viewModel.error == nil)
        #expect(!viewModel.isLoading)
    }

    // MARK: - Auto-Refresh Lifecycle

    @Test @MainActor
    func `Start auto refresh triggers a fetch and stop cancels`() async throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        try disableAllAgencies(in: app)
        let viewModel = VehiclesViewModel(application: app)

        viewModel.startAutoRefresh()

        // `startAutoRefresh` spawns a non-terminating fetch/sleep loop, so there is
        // no completion to await — this is the one place polling is the right tool.
        await poll(until: { viewModel.lastUpdated != nil }, "startAutoRefresh never fetched")

        viewModel.stopAutoRefresh()

        // Stopping twice (or without having started) must be safe.
        viewModel.stopAutoRefresh()
    }

    @Test @MainActor
    func `ViewModel deallocates without calling stopAutoRefresh`() async throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        try disableAllAgencies(in: app)

        weak var weakViewModel: VehiclesViewModel?
        do {
            let viewModel = VehiclesViewModel(application: app)
            weakViewModel = viewModel
            viewModel.startAutoRefresh()

            // Wait until the first fetch finishes and the auto-refresh loop
            // enters its sleep interval.
            await poll(until: { viewModel.lastUpdated != nil && !viewModel.isLoading }, "startAutoRefresh never finished its first fetch")
        }

        // Dropping the last external reference must deallocate the view model
        // (and cancel refreshTask in deinit) instead of retaining self forever
        // inside the auto-refresh loop.
        await poll(until: { weakViewModel == nil }, "VehiclesViewModel leaked while auto-refresh was running")
        #expect(weakViewModel == nil)
    }

    @Test @MainActor
    func `Stop auto refresh without start is safe`() {
        let app = createApplication(dataLoader: MockDataLoader(testName: name), withRegion: false)
        let viewModel = VehiclesViewModel(application: app)

        viewModel.stopAutoRefresh()
    }
}
