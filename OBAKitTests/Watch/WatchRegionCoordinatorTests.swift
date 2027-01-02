//
//  WatchRegionCoordinatorTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

private struct TestRegionsListResponse: Encodable {
    struct DataPayload: Encodable {
        let list: [Region]
    }
    var code: Int = 200
    var text: String = "OK"
    var version: Int = 3
    let data: DataPayload

    init(regions: [Region]) {
        self.data = DataPayload(list: regions)
    }
}

@MainActor
@Suite(.serialized)
final class WatchRegionCoordinatorTests: OBATestCase {
    private var locationManager: LocationManagerMock!
    private var locationService: LocationService!
    private var dataLoader: MockDataLoader!
    private var mockFileStorage: MockRegionsFileStorage!
    private var bookmarkStore: WatchBookmarkStore!

    override init() async throws {
        try await super.init()
        locationManager = LocationManagerMock()
        locationService = LocationService(
            userDefaults: userDefaults,
            locationManager: locationManager,
            startsUpdatesOnAuthorization: false
        )
        dataLoader = MockDataLoader(testName: name)
        mockFileStorage = MockRegionsFileStorage()
        bookmarkStore = WatchBookmarkStore(userDefaults: userDefaults)
    }

    private func makeRegionsService(dataLoader: MockDataLoader? = nil) -> RegionsService {
        RegionsService(
            apiService: buildRegionsAPIService(dataLoader: dataLoader ?? self.dataLoader),
            locationService: locationService,
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsPath,
            apiPath: regionsAPIPath,
            fileStorage: mockFileStorage
        )
    }

    private func makeProvider(_ regionsService: RegionsService) -> StandaloneAPIServiceProvider {
        StandaloneAPIServiceProvider(
            regionsService: regionsService,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: uuid,
            dataLoader: dataLoader,
            observesRegionChanges: false
        )
    }

    private func makeCoordinator(
        regionsService: RegionsService,
        provider: StandaloneAPIServiceProvider,
        onRegionChanged: (@MainActor (Region?) -> Void)? = nil,
        onComplicationDataChanged: (@MainActor () -> Void)? = nil
    ) -> WatchRegionCoordinator {
        let coordinator = WatchRegionCoordinator(
            regionsService: regionsService,
            apiServiceProvider: provider,
            bookmarkStore: bookmarkStore,
            userDefaults: userDefaults,
            onCurrentRegionChanged: onRegionChanged
        )
        coordinator.onComplicationDataChanged = onComplicationDataChanged
        return coordinator
    }

    private func makePayload(sequenceNumber: Int64, region: Region?, epoch: UUID = UUID()) throws -> WatchSyncPayload {
        let bookmark = WatchBookmark(
            id: UUID(),
            name: "Test Stop",
            regionIdentifier: Int32(region?.regionIdentifier ?? pugetSoundRegionIdentifier),
            stopID: "1_75403",
            stopName: "Test Stop",
            latitude: 47.6,
            longitude: -122.3,
            isFavorite: false
        )
        return try WatchSyncPayload(
            schemaVersion: 1,
            sequenceNumber: sequenceNumber,
            epoch: epoch,
            bookmarks: [bookmark],
            groups: [],
            region: region
        )
    }

    private func outsideAllRegionsLocation(timestamp: Date = Date()) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            altitude: 0,
            horizontalAccuracy: 10,
            verticalAccuracy: 10,
            timestamp: timestamp
        )
    }

    private func seattleLocation(timestamp: Date = Date()) -> CLLocation {
        CLLocation(
            coordinate: TestData.mockSeattleLocation.coordinate,
            altitude: 0,
            horizontalAccuracy: 10,
            verticalAccuracy: 10,
            timestamp: timestamp
        )
    }

    @Test func `unableToSelectRegion without synced fallback clears both currentRegion and apiService`() {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        var observedChanges: [Region?] = []
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider) { region in
            observedChanges.append(region)
        }

        #expect(coordinator.currentRegion?.regionIdentifier == pugetSoundRegionIdentifier)
        #expect(provider.apiService != nil)

        locationManager.location = outsideAllRegionsLocation()

        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)
        #expect(!coordinator.isRegionFromSync)
        #expect(observedChanges == [nil])
        #expect(bookmarkStore.bookmarks(for: coordinator.currentRegion, apiService: provider.apiService) == nil)
    }

    @Test func `unableToSelectRegion with syncedRegion preserves region and apiService without nil flicker`() throws {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let syncedRegion = Fixtures.pugetSoundRegion
        #expect(bookmarkStore.update(payload: try makePayload(sequenceNumber: 1, region: syncedRegion)))

        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        var observedChanges: [Region?] = []
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider) { region in
            observedChanges.append(region)
        }

        locationManager.location = outsideAllRegionsLocation()

        #expect(coordinator.currentRegion?.regionIdentifier == syncedRegion.regionIdentifier)
        #expect(provider.apiService?.regionIdentifier == syncedRegion.regionIdentifier)
        #expect(coordinator.isRegionFromSync)
        #expect(!observedChanges.contains(where: { $0 == nil }))
    }

    @Test func `unableToSelectRegion clears region and apiService when custom syncedRegion registration fails`() throws {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)

        let customRegion = Fixtures.customMinneapolisRegion
        #expect(bookmarkStore.update(payload: try makePayload(sequenceNumber: 1, region: customRegion)))
        mockFileStorage.saveCustomRegionError = CocoaError(.fileWriteNoPermission)

        locationManager.location = outsideAllRegionsLocation()

        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)
        #expect(!coordinator.isRegionFromSync)
    }

    @Test func `re-entering stored region restores currentRegion and apiService after unableToSelectRegion`() {
        let baseDate = Date(timeIntervalSinceNow: -300)
        locationManager.location = seattleLocation(timestamp: baseDate)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)

        #expect(coordinator.currentRegion?.regionIdentifier == pugetSoundRegionIdentifier)
        #expect(provider.apiService?.regionIdentifier == pugetSoundRegionIdentifier)

        // Move outside all regions: clears coordinator.currentRegion and apiService.
        locationManager.location = outsideAllRegionsLocation(timestamp: baseDate.addingTimeInterval(120))
        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)

        // Move back inside Puget Sound (whose ID is still stored in RegionsService).
        locationManager.location = seattleLocation(timestamp: baseDate.addingTimeInterval(240))
        #expect(coordinator.currentRegion?.regionIdentifier == pugetSoundRegionIdentifier)
        #expect(provider.apiService?.regionIdentifier == pugetSoundRegionIdentifier)
        #expect(!coordinator.isRegionFromSync)
    }

    @Test func `applySyncedRegionIfNeeded recovers after unableToSelectRegion cleared currentRegion`() throws {
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)

        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        regionsService.currentRegion = tampa
        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)

        locationManager.location = outsideAllRegionsLocation()
        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)

        // RegionsService still retains Tampa internally, yet syncing Puget Sound should succeed.
        let pugetSound = Fixtures.pugetSoundRegion
        #expect(coordinator.applySyncedRegionIfNeeded(pugetSound))
        #expect(coordinator.currentRegion?.regionIdentifier == pugetSound.regionIdentifier)
        #expect(provider.apiService?.regionIdentifier == pugetSound.regionIdentifier)
        #expect(coordinator.isRegionFromSync)
    }

    @Test func `A rejected companion payload cannot switch the region`() throws {
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let pugetSound = Fixtures.pugetSoundRegion
        let epoch = UUID()
        let latest = try makePayload(sequenceNumber: 2, region: pugetSound, epoch: epoch)
        let outdated = try makePayload(sequenceNumber: 1, region: tampa, epoch: epoch)

        #expect(coordinator.applySyncedPayload(latest))
        #expect(!coordinator.applySyncedPayload(outdated))

        #expect(bookmarkStore.syncedRegion?.regionIdentifier == pugetSound.regionIdentifier)
        #expect(coordinator.currentRegion?.regionIdentifier == pugetSound.regionIdentifier)
        #expect(provider.apiService?.regionIdentifier == pugetSound.regionIdentifier)
    }

    private func makeRefreshFixture() -> (regionsService: RegionsService, provider: StandaloneAPIServiceProvider, loader: MockDataLoader) {
        let refreshLoader = MockDataLoader(testName: name)
        let regionsService = makeRegionsService(dataLoader: refreshLoader)
        let provider = StandaloneAPIServiceProvider(
            regionsService: regionsService,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: uuid,
            dataLoader: refreshLoader,
            observesRegionChanges: false
        )
        return (regionsService, provider, refreshLoader)
    }

    private func mockRefreshResponse(_ regions: [Region], on loader: MockDataLoader) throws {
        let responseData = try JSONEncoder.RESTEncoder().encode(TestRegionsListResponse(regions: regions))
        let path = regionsAPIPath
        loader.mock(data: responseData, statusCode: 200) { $0.url?.path == path }
    }

    @Test func `updatedRegionsList retiring active region clears currentRegion and apiService`() async throws {
        let (regionsService, provider, refreshLoader) = makeRefreshFixture()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let mtaNewYork = try #require(regionsService.regions.first { $0.name == "MTA New York" })

        regionsService.currentRegion = tampa
        userDefaults.set(false, forKey: RegionsService.automaticallySelectRegionUserDefaultsKey)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)
        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(provider.apiService != nil)

        try mockRefreshResponse([mtaNewYork], on: refreshLoader)
        await regionsService.updateRegionsList(forceUpdate: true)

        #expect(regionsService.currentRegion == nil)
        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)
    }

    @Test func `unableToSelectRegion keeps currentRegion and apiService nil when syncedRegion is retired after trusted refresh`() async throws {
        let (regionsService, provider, refreshLoader) = makeRefreshFixture()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let mtaNewYork = try #require(regionsService.regions.first { $0.name == "MTA New York" })

        #expect(bookmarkStore.update(payload: try makePayload(sequenceNumber: 1, region: tampa)))
        locationManager.location = outsideAllRegionsLocation()

        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)
        #expect(coordinator.applySyncedRegionIfNeeded(tampa))
        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(provider.apiService?.regionIdentifier == tampa.regionIdentifier)

        try mockRefreshResponse([mtaNewYork], on: refreshLoader)
        await regionsService.updateRegionsList(forceUpdate: true)

        #expect(regionsService.currentRegion == nil)
        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)
        #expect(!coordinator.isRegionFromSync)
        #expect(!coordinator.applySyncedRegionIfNeeded(tampa))
    }

    @Test func `unableToSelectRegion preserves syncedRegion fallback when region remains listed after trusted refresh`() async throws {
        let (regionsService, provider, refreshLoader) = makeRefreshFixture()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let pugetSound = Fixtures.pugetSoundRegion

        #expect(bookmarkStore.update(payload: try makePayload(sequenceNumber: 1, region: tampa)))
        locationManager.location = outsideAllRegionsLocation()

        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)
        #expect(coordinator.applySyncedRegionIfNeeded(tampa))

        try mockRefreshResponse([tampa, pugetSound], on: refreshLoader)
        await regionsService.updateRegionsList(forceUpdate: true)

        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(provider.apiService?.regionIdentifier == tampa.regionIdentifier)
        #expect(coordinator.isRegionFromSync)
    }

    @Test func `unableToSelectRegion then forced updatedRegionsList keeps apiService nil`() async throws {
        let (regionsService, provider, refreshLoader) = makeRefreshFixture()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let mtaNewYork = try #require(regionsService.regions.first { $0.name == "MTA New York" })

        userDefaults.set(true, forKey: RegionsService.automaticallySelectRegionUserDefaultsKey)
        locationManager.location = outsideAllRegionsLocation()

        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)
        regionsService.currentRegion = tampa
        #expect(provider.apiService != nil)

        // `unableToSelectRegion` clears the watch-side selection without
        // clearing `RegionsService.currentRegion`'s stored identifier.
        regionsService.updateCurrentRegionFromLocation()
        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)
        #expect(regionsService.currentRegion?.regionIdentifier == tampa.regionIdentifier)

        // A later forced refresh must not let the provider independently
        // rebuild `apiService` for the stale stored region. Only the
        // coordinator calls `sync(with:)`, and it keeps the provider cleared.
        try mockRefreshResponse([tampa, mtaNewYork], on: refreshLoader)
        await regionsService.updateRegionsList(forceUpdate: true)

        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)
    }

    @Test func `standalone manual region selection persists across relaunch and ignores companion sync`() throws {
        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let mtaNewYork = try #require(regionsService.regions.first { $0.name == "MTA New York" })

        let provider = makeProvider(regionsService)
        let persister = ResolvedRegionPersister(
            regionsService: regionsService,
            store: ResolvedRegionStore(userDefaults: userDefaults)
        )
        withExtendedLifetime(persister) {
            let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)

            #expect(coordinator.currentRegion == nil)
            #expect(provider.apiService == nil)

            coordinator.selectRegionManually(tampa)

            #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
            #expect(!coordinator.isRegionFromSync)
            #expect(!regionsService.automaticallySelectRegion)
            #expect(provider.apiService?.regionIdentifier == tampa.regionIdentifier)
            #expect(provider.apiService?.baseURL == tampa.OBABaseURL)
            #expect(userDefaults.integer(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey) == tampa.regionIdentifier)
            #expect(ResolvedRegionStore(userDefaults: userDefaults).storedRegion?.regionIdentifier == tampa.regionIdentifier)

            // Companion sync for another region must not override explicit manual selection.
            #expect(!coordinator.applySyncedRegionIfNeeded(mtaNewYork))
            #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        }

        // Simulate standalone relaunch against the same app-group UserDefaults.
        let relaunchedService = makeRegionsService()
        let relaunchedProvider = makeProvider(relaunchedService)
        let relaunchedCoordinator = makeCoordinator(regionsService: relaunchedService, provider: relaunchedProvider)
        #expect(relaunchedCoordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(relaunchedProvider.apiService?.regionIdentifier == tampa.regionIdentifier)
    }

    @Test func `manual region switch invalidates previous apiService and updates endpoints`() throws {
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let mtaNewYork = try #require(regionsService.regions.first { $0.name == "MTA New York" })
        let provider = makeProvider(regionsService)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)

        coordinator.selectRegionManually(tampa)
        let firstService = try #require(provider.apiService)
        #expect(firstService.regionIdentifier == tampa.regionIdentifier)

        coordinator.selectRegionManually(mtaNewYork)
        let secondService = try #require(provider.apiService)
        #expect(secondService.regionIdentifier == mtaNewYork.regionIdentifier)
        #expect(secondService.baseURL == mtaNewYork.OBABaseURL)
        #expect(firstService !== secondService)
    }

    @Test func `enabling automatic region selection resumes location-based selection`() throws {
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let provider = makeProvider(regionsService)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)

        coordinator.selectRegionManually(tampa)
        #expect(!regionsService.automaticallySelectRegion)

        locationManager.location = seattleLocation()
        coordinator.enableAutomaticRegionSelection()

        #expect(regionsService.automaticallySelectRegion)
        #expect(coordinator.currentRegion?.regionIdentifier == pugetSoundRegionIdentifier)
        #expect(provider.apiService?.regionIdentifier == pugetSoundRegionIdentifier)
    }

    @Test func `manual pick then automatic with no location clears manual region and allows phone sync`() throws {
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let mtaNewYork = try #require(regionsService.regions.first { $0.name == "MTA New York" })
        let provider = makeProvider(regionsService)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)

        coordinator.selectRegionManually(tampa)
        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(!coordinator.isRegionFromSync)

        // With no location fix and no prior synced region, switching to Automatic
        // must clear the manual selection and allow later companion payloads to apply.
        locationManager.location = nil
        coordinator.enableAutomaticRegionSelection()

        #expect(regionsService.automaticallySelectRegion)
        #expect(coordinator.currentRegion == nil)
        #expect(provider.apiService == nil)
        #expect(ResolvedRegionStore(userDefaults: userDefaults).storedRegion == nil)

        #expect(bookmarkStore.update(payload: try makePayload(sequenceNumber: 1, region: mtaNewYork)))
        #expect(coordinator.applySyncedRegionIfNeeded(mtaNewYork))
        #expect(coordinator.currentRegion?.regionIdentifier == mtaNewYork.regionIdentifier)
        #expect(coordinator.isRegionFromSync)
        #expect(provider.apiService?.regionIdentifier == mtaNewYork.regionIdentifier)
    }

    @Test func `tapping automatic while synced with no location preserves phone sync`() throws {
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let mtaNewYork = try #require(regionsService.regions.first { $0.name == "MTA New York" })
        let provider = makeProvider(regionsService)
        let coordinator = makeCoordinator(regionsService: regionsService, provider: provider)

        #expect(bookmarkStore.update(payload: try makePayload(sequenceNumber: 1, region: tampa)))
        #expect(coordinator.applySyncedRegionIfNeeded(tampa))
        #expect(coordinator.isRegionFromSync)

        locationManager.location = nil
        coordinator.enableAutomaticRegionSelection()

        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(coordinator.isRegionFromSync)

        #expect(bookmarkStore.update(payload: try makePayload(sequenceNumber: 2, region: mtaNewYork)))
        #expect(coordinator.applySyncedRegionIfNeeded(mtaNewYork))
        #expect(coordinator.currentRegion?.regionIdentifier == mtaNewYork.regionIdentifier)
    }

    @Test func `complication change callback fires on both bookmark sync and region change`() throws {
        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let pugetSound = Fixtures.pugetSoundRegion
        let provider = makeProvider(regionsService)

        var reloadCount = 0
        let coordinator = makeCoordinator(
            regionsService: regionsService,
            provider: provider,
            onComplicationDataChanged: {
                reloadCount += 1
            }
        )
        #expect(reloadCount == 0)

        // Manual region change triggers complication refresh.
        coordinator.selectRegionManually(tampa)
        #expect(reloadCount == 1)

        // Re-selecting the same region does not spuriously refresh.
        coordinator.selectRegionManually(tampa)
        #expect(reloadCount == 1)

        // Switching to a different region triggers complication refresh.
        coordinator.selectRegionManually(pugetSound)
        #expect(reloadCount == 2)

        // Bookmark sync with the same active region triggers complication refresh.
        let epoch = UUID()
        let firstSync = try makePayload(sequenceNumber: 1, region: pugetSound, epoch: epoch)
        #expect(coordinator.applySyncedPayload(firstSync))
        #expect(reloadCount == 3)

        // A rejected/stale bookmark sync does not trigger a refresh.
        let staleSync = try makePayload(sequenceNumber: 1, region: pugetSound, epoch: epoch)
        #expect(!coordinator.applySyncedPayload(staleSync))
        #expect(reloadCount == 3)

        // A subsequent bookmark update triggers complication refresh again.
        let secondSync = try makePayload(sequenceNumber: 2, region: pugetSound, epoch: epoch)
        #expect(coordinator.applySyncedPayload(secondSync))
        #expect(reloadCount == 4)
    }

    @Test func `complication change callback fires once when synced payload updates both bookmarks and region`() throws {
        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let pugetSound = Fixtures.pugetSoundRegion
        let provider = makeProvider(regionsService)

        var reloadCount = 0
        let coordinator = makeCoordinator(
            regionsService: regionsService,
            provider: provider,
            onComplicationDataChanged: {
                reloadCount += 1
            }
        )

        let epoch = UUID()
        let initialSync = try makePayload(sequenceNumber: 1, region: tampa, epoch: epoch)
        #expect(coordinator.applySyncedPayload(initialSync))
        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(reloadCount == 1)

        // Switching synced region in a single payload fires once, not once for
        // region change and again for bookmark update.
        let regionSwitchSync = try makePayload(sequenceNumber: 2, region: pugetSound, epoch: epoch)
        #expect(coordinator.applySyncedPayload(regionSwitchSync))
        #expect(coordinator.currentRegion?.regionIdentifier == pugetSound.regionIdentifier)
        #expect(reloadCount == 2)

        // Moving outside all regions keeps Puget Sound via synced fallback, so no spurious refresh.
        locationManager.location = outsideAllRegionsLocation()
        #expect(coordinator.currentRegion?.regionIdentifier == pugetSound.regionIdentifier)
        #expect(reloadCount == 2)
    }

    @Test func `complication change callback fires on automatic location region change and region clear`() {
        let baseDate = Date(timeIntervalSinceNow: -300)
        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)

        var reloadCount = 0
        let coordinator = makeCoordinator(
            regionsService: regionsService,
            provider: provider,
            onComplicationDataChanged: {
                reloadCount += 1
            }
        )
        #expect(coordinator.currentRegion == nil)
        #expect(reloadCount == 0)

        // Entering Puget Sound selects a region and fires complication refresh.
        locationManager.location = seattleLocation(timestamp: baseDate)
        #expect(coordinator.currentRegion?.regionIdentifier == pugetSoundRegionIdentifier)
        #expect(reloadCount == 1)

        // Leaving all regions without a synced fallback clears the region and fires refresh.
        locationManager.location = outsideAllRegionsLocation(timestamp: baseDate.addingTimeInterval(120))
        #expect(coordinator.currentRegion == nil)
        #expect(reloadCount == 2)
    }
}
