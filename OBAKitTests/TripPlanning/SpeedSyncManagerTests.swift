//
//  SpeedSyncManagerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class SpeedSyncManagerTests: OBATestCase {

    private var userDefaultsStore: UserDefaultsStore!
    private var walkingProvider: FakeSpeedProvider!
    private var bikeProvider: FakeSpeedProvider!

    override init() async throws {
        try await super.init()
        userDefaultsStore = UserDefaultsStore(userDefaults: userDefaults)
        walkingProvider = FakeSpeedProvider(sampleSpeed: 1.4)
        bikeProvider = FakeSpeedProvider(sampleSpeed: 5.0)
    }

    private func makeWalkingManager(
        provider: (any SpeedProviding)?,
        speedAfterStopping: ((Double) -> Double)? = nil
    ) -> SpeedSyncManager {
        SpeedSyncManager(
            userDataStore: userDefaultsStore,
            provider: provider,
            speed: \.walkingSpeedMetersPerSecond,
            source: \.walkingSpeedSource,
            validRange: WalkingSpeed.validRange,
            logPrefix: "WalkingSpeedTest",
            speedAfterStopping: speedAfterStopping
        )
    }

    private func makeBikeManager(
        provider: (any SpeedProviding)?,
        speedAfterStopping: ((Double) -> Double)? = nil
    ) -> SpeedSyncManager {
        SpeedSyncManager(
            userDataStore: userDefaultsStore,
            provider: provider,
            speed: \.bikeSpeedMetersPerSecond,
            source: \.bikeSpeedSource,
            validRange: BikeSpeed.validRange,
            logPrefix: "BikeSpeedTest",
            speedAfterStopping: speedAfterStopping
        )
    }

    // MARK: - Walking Speed

    @Test func `Walking speed sync succeeds with valid provider response`() async throws {
        let manager = makeWalkingManager(provider: walkingProvider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == true)
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.4)
        #expect(userDefaultsStore.walkingSpeedSource == .synced)
    }

    @Test func `Walking speed sync fails when sample is outside valid range`() async throws {
        let provider = FakeSpeedProvider(sampleSpeed: 10.0) // outside 0.5...5.0
        let manager = makeWalkingManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == WalkingSpeed.defaultMetersPerSecond)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync fails when provider throws authorization error`() async throws {
        let provider = FakeSpeedProvider(authorizationError: NSError(domain: "test", code: 1))
        let manager = makeWalkingManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync fails when provider is unavailable`() async throws {
        let provider = FakeSpeedProvider(isAvailable: false, sampleSpeed: 1.4)
        let manager = makeWalkingManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync fails when provider returns nil`() async throws {
        let provider = FakeSpeedProvider(sampleSpeed: nil)
        let manager = makeWalkingManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed opt-out race: stopSyncing before sync completes abandons sync`() async throws {
        let gate = SpeedFetchGate()
        let provider = GatedSpeedProvider(gate: gate)
        let manager = makeWalkingManager(provider: provider)

        let syncTask = Task { await manager.requestAuthorizationAndSync() }

        // Wait for the fetch to start
        await gate.waitUntilFetching()

        // Opt out before sync completes
        manager.stopSyncing()

        // Release the fetch
        await gate.resume(returning: 1.4)

        let result = await syncTask.value

        // Sync should be abandoned, opt-out wins
        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed opt-out after sync completes keeps synced value`() async throws {
        let manager = makeWalkingManager(provider: walkingProvider)

        let result = await manager.requestAuthorizationAndSync()
        #expect(result == true)
        #expect(userDefaultsStore.walkingSpeedSource == .synced)

        // Opt out after sync
        manager.stopSyncing()

        #expect(userDefaultsStore.walkingSpeedSource == .manual)
        // Speed should be transformed by speedAfterStopping if provided
    }

    @Test func `Walking speed stopSyncing applies speedAfterStopping transformation`() async throws {
        let manager = makeWalkingManager(
            provider: walkingProvider,
            speedAfterStopping: { $0 * 0.5 }
        )

        let result = await manager.requestAuthorizationAndSync()
        #expect(result == true)
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.4)

        manager.stopSyncing()

        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 0.7)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed refreshIfPossible updates speed when provider has fresh sample`() async throws {
        // Use SpySpeedProvider so we can mutate the sample after manager creation
        let provider = SpySpeedProvider()
        provider.sampleSpeed = 1.4
        let manager = makeWalkingManager(provider: provider)

        // Initial sync
        let result = await manager.requestAuthorizationAndSync()
        #expect(result == true)
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.4)

        // Update provider sample
        provider.sampleSpeed = 1.5

        // Refresh
        await manager.refreshIfPossible()

        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.5)
        #expect(userDefaultsStore.walkingSpeedSource == .synced)
    }

    @Test func `Walking speed refreshIfPossible does not downgrade source to manual on nil sample`() async throws {
        let provider = SpySpeedProvider()
        provider.sampleSpeed = 1.4
        let manager = makeWalkingManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()
        #expect(result == true)

        // Provider returns nil
        provider.sampleSpeed = nil

        // Refresh should not change source
        await manager.refreshIfPossible()

        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.4)
        #expect(userDefaultsStore.walkingSpeedSource == .synced)
    }

    // MARK: - Bike Speed

    @Test func `Bike speed sync succeeds with valid provider response`() async throws {
        let manager = makeBikeManager(provider: bikeProvider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == true)
        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 5.0)
        #expect(userDefaultsStore.bikeSpeedSource == .synced)
    }

    @Test func `Bike speed sync fails when sample is outside valid range`() async throws {
        let provider = FakeSpeedProvider(sampleSpeed: 25.0) // outside 2.0...20.0
        let manager = makeBikeManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == BikeSpeed.defaultMetersPerSecond)
        #expect(userDefaultsStore.bikeSpeedSource == .manual)
    }

    @Test func `Bike speed sync fails when provider throws authorization error`() async throws {
        let provider = FakeSpeedProvider(authorizationError: NSError(domain: "test", code: 1))
        let manager = makeBikeManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.bikeSpeedSource == .manual)
    }

    @Test func `Bike speed opt-out race: stopSyncing before sync completes abandons sync`() async throws {
        let gate = SpeedFetchGate()
        let provider = GatedSpeedProvider(gate: gate)
        let manager = makeBikeManager(provider: provider)

        let syncTask = Task { await manager.requestAuthorizationAndSync() }

        await gate.waitUntilFetching()
        manager.stopSyncing()
        await gate.resume(returning: 5.0)

        let result = await syncTask.value

        #expect(result == false)
        #expect(userDefaultsStore.bikeSpeedSource == .manual)
    }

    @Test func `Bike speed stopSyncing applies speedAfterStopping transformation`() async throws {
        let manager = makeBikeManager(
            provider: bikeProvider,
            speedAfterStopping: { max($0 - 1.0, 2.0) }
        )

        let result = await manager.requestAuthorizationAndSync()
        #expect(result == true)
        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 5.0)

        manager.stopSyncing()

        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 4.0)
        #expect(userDefaultsStore.bikeSpeedSource == .manual)
    }

    @Test func `Bike speed refreshIfPossible updates speed when provider has fresh sample`() async throws {
        let provider = SpySpeedProvider()
        provider.sampleSpeed = 5.0
        let manager = makeBikeManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()
        #expect(result == true)
        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 5.0)

        provider.sampleSpeed = 6.0
        await manager.refreshIfPossible()

        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 6.0)
        #expect(userDefaultsStore.bikeSpeedSource == .synced)
    }

    @Test func `Bike speed refreshIfPossible does not downgrade source to manual on nil sample`() async throws {
        let provider = SpySpeedProvider()
        provider.sampleSpeed = 5.0
        let manager = makeBikeManager(provider: provider)

        let result = await manager.requestAuthorizationAndSync()
        #expect(result == true)

        provider.sampleSpeed = nil
        await manager.refreshIfPossible()

        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 5.0)
        #expect(userDefaultsStore.bikeSpeedSource == .synced)
    }

    // MARK: - Generation Isolation

    @Test func `Speed sync generation isolation prevents stale sync from overwriting`() async throws {
        let gate1 = SpeedFetchGate()
        let gate2 = SpeedFetchGate()
        let provider1 = GatedSpeedProvider(gate: gate1)
        let provider2 = GatedSpeedProvider(gate: gate2)

        let manager1 = makeWalkingManager(provider: provider1)

        // Start first sync
        let sync1 = Task { await manager1.requestAuthorizationAndSync() }
        await gate1.waitUntilFetching()

        // Opt out (increments generation)
        manager1.stopSyncing()

        // Start second sync with new provider
        let manager2 = makeWalkingManager(provider: provider2)
        let sync2 = Task { await manager2.requestAuthorizationAndSync() }
        await gate2.waitUntilFetching()

        // Release first fetch - should be abandoned due to generation mismatch
        await gate1.resume(returning: 1.4)
        let result1 = await sync1.value
        #expect(result1 == false)

        // Release second fetch - should succeed
        await gate2.resume(returning: 1.5)
        let result2 = await sync2.value
        #expect(result2 == true)
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.5)
    }

    @Test func `No provider configured results in immediate failure`() async throws {
        let manager = makeWalkingManager(provider: nil)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }
}