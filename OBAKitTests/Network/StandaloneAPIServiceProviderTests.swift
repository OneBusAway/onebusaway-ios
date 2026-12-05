//
//  StandaloneAPIServiceProviderTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class StandaloneAPIServiceProviderTests: OBATestCase {

    private var locationManager: LocationManagerMock!
    private var locationService: LocationService!
    private var dataLoader: MockDataLoader!
    private var mockFileStorage: MockRegionsFileStorage!

    override init() async throws {
        try await super.init()
        locationManager = LocationManagerMock()
        locationService = LocationService(userDefaults: userDefaults, locationManager: locationManager, startsUpdatesOnAuthorization: false)
        dataLoader = MockDataLoader(testName: name)
        mockFileStorage = MockRegionsFileStorage()
        stubRegions(dataLoader: dataLoader)
    }

    private func makeRegionsService(fileStorage: RegionsFileStorageProtocol? = nil) -> RegionsService {
        RegionsService(
            apiService: buildRegionsAPIService(dataLoader: dataLoader),
            locationService: locationService,
            userDefaults: userDefaults,
            bundledRegionsFilePath: bundledRegionsPath,
            apiPath: regionsAPIPath,
            fileStorage: fileStorage ?? mockFileStorage
        )
    }

    private func makeProvider(
        _ regionsService: RegionsService,
        observesRegionChanges: Bool = true
    ) -> StandaloneAPIServiceProvider {
        StandaloneAPIServiceProvider(
            regionsService: regionsService,
            apiKey: apiKey,
            appVersion: appVersion,
            uuid: uuid,
            dataLoader: dataLoader,
            observesRegionChanges: observesRegionChanges
        )
    }

    @Test func `Seeds from the current region at init`() {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        #expect(regionsService.currentRegion?.name == "Puget Sound")

        let provider = makeProvider(regionsService)

        #expect(provider.apiService != nil)
    }

    @Test func `Is nil with no region`() {
        let regionsService = makeRegionsService()
        #expect(regionsService.currentRegion == nil)

        let provider = makeProvider(regionsService)

        #expect(provider.apiService == nil)
    }

    @Test func `Rebuilds on updatedRegion`() throws {
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)

        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        regionsService.currentRegion = tampa

        #expect(provider.apiService != nil)
    }

    @Test func `Rebuilds on updatedRegionsList`() async throws {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        let before = try #require(provider.apiService)

        try await regionsService.refreshRegions()

        let after = try #require(provider.apiService)
        #expect(before !== after)
    }

    /// Pins the property `WatchAppHost` relies on: a provider that does not
    /// observe region changes is owned exclusively by `WatchRegionCoordinator`,
    /// so a `RegionsService` list update must not revive a service for the stale
    /// `RegionsService.currentRegion` after `unableToSelectRegion` cleared it.
    @Test func `Non-observing provider stays cleared when RegionsService publishes a regions list update`() async throws {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService, observesRegionChanges: false)
        #expect(provider.apiService != nil)

        // The coordinator clears the service on `unableToSelectRegion` while
        // `RegionsService` keeps its stored region identifier.
        provider.sync(with: nil)
        #expect(provider.apiService == nil)
        #expect(regionsService.currentRegion != nil)

        try await regionsService.refreshRegions()

        #expect(regionsService.currentRegion != nil)
        #expect(provider.apiService == nil)
    }

    /// The counterpart to the test above: `observesRegionChanges: true` keeps
    /// the original delegate-driven behavior, so the flag is shown to matter.
    @Test func `Observing provider rebuilds when RegionsService publishes a regions list update`() async throws {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService, observesRegionChanges: true)
        #expect(provider.apiService != nil)

        provider.sync(with: nil)
        #expect(provider.apiService == nil)
        #expect(regionsService.currentRegion != nil)

        try await regionsService.refreshRegions()

        #expect(provider.apiService != nil)
    }

    @Test func `Rebuilds on updatedRegion when region matches stored identifier but was previously nil`() throws {
        let customRegion = Fixtures.customMinneapolisRegion
        userDefaults.set(customRegion.regionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)

        // On cold launch, if the custom region is not yet in storage or cache, currentRegion resolves to nil.
        let regionsService = makeRegionsService()
        #expect(regionsService.currentRegion == nil)

        let provider = makeProvider(regionsService)
        #expect(provider.apiService == nil)

        // When the custom region is registered, registerCustomRegionIfNeeded notifies delegates
        // because storedIdentifier in userDefaults matches customRegion.regionIdentifier.
        try regionsService.registerCustomRegionIfNeeded(customRegion)

        #expect(provider.apiService != nil)
    }

    @Test func `sync(with:) clears apiService when region is nil even if RegionsService retains a prior region`() {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        #expect(provider.apiService != nil)

        locationManager.location = CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 0, longitude: 0),
            altitude: 0,
            horizontalAccuracy: 10,
            verticalAccuracy: 10,
            timestamp: Date()
        )
        #expect(regionsService.currentRegion != nil)

        provider.sync(with: nil)

        #expect(provider.apiService == nil)
    }

    @Test func `sync(with:) reuses unchanged service and rebuilds when cleared or switched`() throws {
        userDefaults.set(pugetSoundRegionIdentifier, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        let regionsService = makeRegionsService()
        let provider = makeProvider(regionsService)
        let initial = try #require(provider.apiService)
        let pugetSound = try #require(regionsService.currentRegion)

        provider.sync(with: pugetSound)
        #expect(provider.apiService === initial)

        provider.sync(with: nil)
        #expect(provider.apiService == nil)

        provider.sync(with: pugetSound)
        let restored = try #require(provider.apiService)
        #expect(restored !== initial)
        #expect(restored.regionIdentifier == pugetSound.regionIdentifier)

        let tampa = try #require(regionsService.regions.first { $0.name == "Tampa Bay" })
        provider.sync(with: tampa)
        #expect(provider.apiService?.regionIdentifier == tampa.regionIdentifier)
    }

    @Test func `Is retained by nothing but its owner`() {
        let regionsService = makeRegionsService()
        weak var weakProvider: StandaloneAPIServiceProvider?
        do {
            let provider = makeProvider(regionsService)
            weakProvider = provider
            #expect(weakProvider != nil)
        }
        #expect(weakProvider == nil, "RegionsService holds delegates weakly; the host must retain the provider")
    }
}

