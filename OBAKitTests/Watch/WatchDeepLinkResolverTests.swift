//
//  WatchDeepLinkResolverTests.swift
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

@MainActor
@Suite(.serialized)
final class WatchDeepLinkResolverTests: OBATestCase {
    private var locationManager: LocationManagerMock!
    private var locationService: LocationService!
    private var dataLoader: MockDataLoader!
    private var mockFileStorage: MockRegionsFileStorage!
    private var bookmarkStore: WatchBookmarkStore!
    private var router: URLSchemeRouter!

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
        router = URLSchemeRouter(scheme: "onebusaway")
    }

    private func makeRegionsService() -> RegionsService {
        RegionsService(
            apiService: buildRegionsAPIService(dataLoader: dataLoader),
            locationService: locationService,
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsPath,
            apiPath: regionsAPIPath,
            fileStorage: mockFileStorage
        )
    }

    private func makeAPIService(for region: Region) -> RESTAPIService {
        RESTAPIService.standalone(
            region: region,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: uuid,
            dataLoader: dataLoader
        )
    }

    @Test func `cold launch queues deep link without region and resolves once region loads`() async throws {
        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let resolver = WatchDeepLinkResolver()

        // Mock stop lookup for Puget Sound stop 1_1121
        dataLoader.mock(data: Fixtures.loadData(file: "stop_1_1121.json")) { request in
            request.url?.path.contains("/api/where/stop/1_1121") == true
        }

        let url = try #require(URL(string: "onebusaway://stop?stop_id=1_1121"))
        #expect(resolver.enqueue(url: url, router: router))
        #expect(resolver.pendingStopData == StopURLData(stopID: "1_1121", regionID: nil))

        // Before a region resolves, pending link stays queued.
        let beforeRegion = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: nil,
            activateRegion: { regionsService.currentRegion = $0 },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )
        #expect(beforeRegion == nil)
        #expect(resolver.pendingStopData != nil)

        // Once the region resolves, the queued link completes and clears pending state.
        let pugetSound = Fixtures.pugetSoundRegion
        let resolved = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: pugetSound,
            activateRegion: { regionsService.currentRegion = $0 },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )
        #expect(resolved?.stop.id == "1_1121")
        #expect(resolved?.regionID == pugetSound.regionIdentifier)
        #expect(resolved?.matchedBookmarkID == nil)
        #expect(resolver.pendingStopData == nil)
    }

    @Test func `A cold-launch stop link waits for its custom region`() async throws {
        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let region = Fixtures.customMinneapolisRegion
        let resolver = WatchDeepLinkResolver()
        let url = router.encodeViewStop(stopID: "stop_1", regionID: region.regionIdentifier)
        #expect(resolver.enqueue(url: url, router: router))

        let beforeSync = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: nil,
            activateRegion: { regionsService.currentRegion = $0 },
            apiServiceForRegion: { _ in nil }
        )
        #expect(beforeSync == nil)
        #expect(resolver.pendingStopData?.regionID == region.regionIdentifier)

        let bookmark = WatchBookmark(
            id: UUID(),
            name: "My stop",
            regionIdentifier: Int32(region.regionIdentifier),
            stopID: "stop_1",
            stopName: "My stop",
            latitude: 44.98,
            longitude: -93.27,
            isFavorite: false
        )
        let payload = try WatchSyncPayload(
            schemaVersion: 1,
            sequenceNumber: 1,
            epoch: UUID(),
            bookmarks: [bookmark],
            groups: [],
            region: region
        )
        #expect(bookmarkStore.update(payload: payload))
        try regionsService.saveCustomRegion(region)

        let afterSync = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: region,
            activateRegion: { regionsService.currentRegion = $0 },
            apiServiceForRegion: { _ in nil }
        )
        #expect(afterSync?.stop.id == "stop_1")
        #expect(afterSync?.matchedBookmarkID == bookmark.id)
        #expect(resolver.pendingStopData == nil)
    }

    @Test func `universal link switches region and selects matching bookmark without network`() async throws {
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let bookmarkID = UUID()
        let bookmark = WatchBookmark(
            id: bookmarkID,
            name: "University Area TC",
            regionIdentifier: Int32(tampa.regionIdentifier),
            stopID: "2_1001",
            stopName: "University Area TC",
            latitude: 28.06,
            longitude: -82.43,
            isFavorite: true
        )
        let payload = try WatchSyncPayload(
            schemaVersion: 1,
            sequenceNumber: 1,
            epoch: UUID(),
            bookmarks: [bookmark],
            groups: [],
            region: Fixtures.pugetSoundRegion
        )
        #expect(bookmarkStore.update(payload: payload))

        let resolver = WatchDeepLinkResolver()
        let universalURL = try #require(URL(string: "https://onebusaway.co/regions/\(tampa.regionIdentifier)/stops/2_1001"))
        #expect(resolver.enqueue(url: universalURL, router: router))

        var activatedRegion: Region?
        let target = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: Fixtures.pugetSoundRegion,
            activateRegion: { region in
                activatedRegion = region
                regionsService.currentRegion = region
            },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )

        #expect(activatedRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(target?.stop.id == "2_1001")
        #expect(target?.regionID == tampa.regionIdentifier)
        #expect(target?.matchedBookmarkID == bookmarkID)
    }

    @Test func `warm open supersedes earlier queued link`() async throws {
        let regionsService = makeRegionsService()
        let resolver = WatchDeepLinkResolver()

        dataLoader.mock(data: Fixtures.loadData(file: "stop_1_29261.json")) { request in
            request.url?.path.contains("/api/where/stop/1_29261") == true
        }

        let firstURL = try #require(URL(string: "onebusaway://stop?stop_id=1_1121&region_id=1"))
        let secondURL = try #require(URL(string: "onebusaway://stop?stop_id=1_29261&region_id=1"))
        #expect(resolver.enqueue(url: firstURL, router: router))
        #expect(resolver.enqueue(url: secondURL, router: router))

        let target = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: Fixtures.pugetSoundRegion,
            activateRegion: { regionsService.currentRegion = $0 },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )

        #expect(target?.stop.id == "1_29261")
        #expect(resolver.pendingStopData == nil)
    }

    @Test func `invalid region and invalid stop fall back cleanly without changing region`() async throws {
        let regionsService = makeRegionsService()
        let resolver = WatchDeepLinkResolver()
        let pugetSound = Fixtures.pugetSoundRegion
        regionsService.currentRegion = pugetSound

        // Unknown region ID falls back cleanly and leaves currentRegion intact.
        let badRegionURL = try #require(URL(string: "onebusaway://stop?stop_id=1_75403&region_id=999999"))
        #expect(resolver.enqueue(url: badRegionURL, router: router))

        let badRegionTarget = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: pugetSound,
            activateRegion: { regionsService.currentRegion = $0 },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )
        #expect(badRegionTarget == nil)
        #expect(resolver.pendingStopData == nil)
        #expect(regionsService.currentRegion?.regionIdentifier == pugetSound.regionIdentifier)

        // Unknown stop ID (404) clears pending without throwing or navigating.
        dataLoader.mock(data: Data("{\"code\":404}".utf8), statusCode: 404) { request in
            request.url?.path.contains("/api/where/stop/1_missing") == true
        }
        let badStopURL = try #require(URL(string: "onebusaway://stop?stop_id=1_missing&region_id=1"))
        #expect(resolver.enqueue(url: badStopURL, router: router))

        let badStopTarget = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: pugetSound,
            activateRegion: { regionsService.currentRegion = $0 },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )
        #expect(badStopTarget == nil)
        #expect(resolver.pendingStopData == nil)
    }

    @Test func `bare stop link matching cross-region bookmark activates bookmark region and preserves sync`() async throws {
        let regionsService = makeRegionsService()
        let pugetSound = Fixtures.pugetSoundRegion
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let provider = StandaloneAPIServiceProvider(
            regionsService: regionsService,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: uuid,
            dataLoader: dataLoader,
            observesRegionChanges: false
        )
        let coordinator = WatchRegionCoordinator(
            regionsService: regionsService,
            apiServiceProvider: provider,
            bookmarkStore: bookmarkStore,
            userDefaults: userDefaults
        )
        let payload = try WatchSyncPayload(
            schemaVersion: 1,
            sequenceNumber: 1,
            epoch: UUID(),
            bookmarks: [
                WatchBookmark(
                    id: UUID(),
                    name: "Tampa Stop",
                    regionIdentifier: Int32(tampa.regionIdentifier),
                    stopID: "2_9001",
                    stopName: "Tampa Stop",
                    latitude: 28.0,
                    longitude: -82.4,
                    isFavorite: false
                )
            ],
            groups: [],
            region: pugetSound
        )
        #expect(bookmarkStore.update(payload: payload))
        #expect(coordinator.applySyncedRegionIfNeeded(pugetSound))
        #expect(coordinator.isRegionFromSync)

        let resolver = WatchDeepLinkResolver()
        let bareURL = try #require(URL(string: "onebusaway://stop?stop_id=2_9001"))
        #expect(resolver.enqueue(url: bareURL, router: router))

        let target = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: coordinator.currentRegion,
            activateRegion: { coordinator.applyDeepLinkRegion($0) },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )

        #expect(target?.stop.id == "2_9001")
        #expect(target?.regionID == tampa.regionIdentifier)
        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(provider.apiService?.regionIdentifier == tampa.regionIdentifier)
        #expect(coordinator.isRegionFromSync)
    }

    @Test func `unresolvable bookmark region does not open against unrelated active region`() async throws {
        let regionsService = makeRegionsService()
        let pugetSound = Fixtures.pugetSoundRegion
        regionsService.currentRegion = pugetSound

        let payload = try WatchSyncPayload(
            schemaVersion: 1,
            sequenceNumber: 1,
            epoch: UUID(),
            bookmarks: [
                WatchBookmark(
                    id: UUID(),
                    name: "Ghost Stop",
                    regionIdentifier: 888888,
                    stopID: "ghost_1",
                    stopName: "Ghost Stop",
                    latitude: 0,
                    longitude: 0,
                    isFavorite: false
                )
            ],
            groups: [],
            region: pugetSound
        )
        #expect(bookmarkStore.update(payload: payload))

        let resolver = WatchDeepLinkResolver()
        let bareURL = try #require(URL(string: "onebusaway://stop?stop_id=ghost_1"))
        #expect(resolver.enqueue(url: bareURL, router: router))

        let target = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: pugetSound,
            activateRegion: { regionsService.currentRegion = $0 },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )
        #expect(target == nil)
        #expect(regionsService.currentRegion?.regionIdentifier == pugetSound.regionIdentifier)
    }

    @Test func `404 stop in another region does not switch active region`() async throws {
        let regionsService = makeRegionsService()
        let pugetSound = Fixtures.pugetSoundRegion
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        regionsService.currentRegion = pugetSound

        dataLoader.mock(data: Data("{\"code\":404}".utf8), statusCode: 404) { request in
            request.url?.path.contains("/api/where/stop/2_missing") == true
        }

        let resolver = WatchDeepLinkResolver()
        let url = try #require(URL(string: "onebusaway://stop?stop_id=2_missing&region_id=\(tampa.regionIdentifier)"))
        #expect(resolver.enqueue(url: url, router: router))

        var activated = false
        let target = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: pugetSound,
            activateRegion: {
                activated = true
                regionsService.currentRegion = $0
            },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )

        #expect(target == nil)
        #expect(!activated)
        #expect(regionsService.currentRegion?.regionIdentifier == pugetSound.regionIdentifier)
    }

    @Test func `deep link after manual region selection switches region without re-enabling automatic selection`() async throws {
        let regionsService = makeRegionsService()
        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        let pugetSound = Fixtures.pugetSoundRegion
        let provider = StandaloneAPIServiceProvider(
            regionsService: regionsService,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: uuid,
            dataLoader: dataLoader,
            observesRegionChanges: false
        )
        let coordinator = WatchRegionCoordinator(
            regionsService: regionsService,
            apiServiceProvider: provider,
            bookmarkStore: bookmarkStore,
            userDefaults: userDefaults
        )

        coordinator.selectRegionManually(tampa)
        #expect(coordinator.currentRegion?.regionIdentifier == tampa.regionIdentifier)
        #expect(!regionsService.automaticallySelectRegion)
        #expect(!coordinator.isRegionFromSync)

        dataLoader.mock(data: Fixtures.loadData(file: "stop_1_1121.json")) { request in
            request.url?.path.contains("/api/where/stop/1_1121") == true
        }

        let resolver = WatchDeepLinkResolver()
        let url = try #require(URL(string: "onebusaway://stop?stop_id=1_1121&region_id=\(pugetSound.regionIdentifier)"))
        #expect(resolver.enqueue(url: url, router: router))

        let target = await resolver.resolvePending(
            regionsService: regionsService,
            bookmarkStore: bookmarkStore,
            currentRegion: coordinator.currentRegion,
            activateRegion: { coordinator.applyDeepLinkRegion($0) },
            apiServiceForRegion: { self.makeAPIService(for: $0) }
        )

        #expect(target?.stop.id == "1_1121")
        #expect(target?.regionID == pugetSound.regionIdentifier)
        #expect(coordinator.currentRegion?.regionIdentifier == pugetSound.regionIdentifier)
        #expect(provider.apiService?.regionIdentifier == pugetSound.regionIdentifier)
        #expect(!regionsService.automaticallySelectRegion)
        #expect(!coordinator.isRegionFromSync)
    }
}
