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
        walkingProvider = FakeSpeedProvider()
        bikeProvider = FakeSpeedProvider()
    }

    // MARK: - Walking Speed Sync Tests

    @Test func `Walking speed sync succeeds with valid provider response`() async throws {
        let walkingProvider = FakeSpeedProvider(sampleSpeed: 1.4)
        let manager = makeWalkingManager(provider: walkingProvider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == true)
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.4)
        #expect(userDefaultsStore.walkingSpeedSource == .synced)
    }

    @Test func `Walking speed sync fails when provider returns speed outside valid range`() async throws {
        let walkingProvider = FakeSpeedProvider(sampleSpeed: 10.0) // Outside valid range (0.5...5.0)
        let manager = makeWalkingManager(provider: walkingProvider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync fails when provider is unavailable`() async throws {
        let manager = makeWalkingManager(provider: nil)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync fails when authorization throws`() async throws {
        let walkingProvider = FakeSpeedProvider(authorizationError: NSError(domain: "TestError", code: -1, userInfo: nil))
        let manager = makeWalkingManager(provider: walkingProvider)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync respects opt-out race condition`() async throws {
        let gate = SpeedFetchGate()
        let provider = GatedSpeedProvider(gate: gate)
        let manager = makeWalkingManager(provider: provider)

        // Start sync
        let syncTask = Task { await manager.requestAuthorizationAndSync() }

        // Wait until fetch is parked at the gate
        await gate.waitUntilFetching()

        // Opt out before sync completes
        manager.stopSyncing()

        // Release the fetch
        await gate.resume(returning: 1.4)

        let result = await syncTask.value

        #expect(result == false)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed refresh does not downgrade source to manual`() async throws {
        let walkingProvider = FakeSpeedProvider(sampleSpeed: 1.4)
        let manager = makeWalkingManager(provider: walkingProvider)

        // Initial sync
        let initialResult = await manager.requestAuthorizationAndSync()
        #expect(initialResult == true)
        #expect(userDefaultsStore.walkingSpeedSource == .synced)

        // Simulate provider returning no speed (e.g., watch not worn)
        walkingProvider.sampleSpeed = nil

        // Refresh should not change source
        await manager.refreshIfPossible()

        #expect(userDefaultsStore.walkingSpeedSource == .synced)
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.4)
    }

    @Test func `Walking speed refresh updates speed when new valid sample available`() async throws {
        let walkingProvider = FakeSpeedProvider(sampleSpeed: 1.4)
        let manager = makeWalkingManager(provider: walkingProvider)

        // Initial sync
        let initialResult = await manager.requestAuthorizationAndSync()
        #expect(initialResult == true)
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.4)

        // New valid speed
        walkingProvider.sampleSpeed = 1.5

        await manager.refreshIfPossible()

        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.5)
        #expect(userDefaultsStore.walkingSpeedSource == .synced)
    }

    @Test func `Walking stopSyncing applies speedAfterStopping transformation`() async throws {
        let manager = makeWalkingManager(
            provider: FakeSpeedProvider(sampleSpeed: 1.4),
            speedAfterStopping: { $0 * 0.5 }
        )

        await manager.requestAuthorizationAndSync()
        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 1.4)

        manager.stopSyncing()

        #expect(userDefaultsStore.walkingSpeedMetersPerSecond == 0.7)
        #expect(userDefaultsStore.walkingSpeedSource == .manual)
    }

    // MARK: - Bike Speed Sync Tests

    @Test func `Bike speed sync succeeds with valid provider response`() async throws {
        let manager = makeBikeManager(provider: FakeSpeedProvider(sampleSpeed: 5.0)) // m/s, within valid range (2.0...20.0)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == true)
        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 5.0)
        #expect(userDefaultsStore.bikeSpeedSource == .synced)
    }

    @Test func `Bike speed sync fails when provider returns speed outside valid range`() async throws {
        let manager = makeBikeManager(provider: FakeSpeedProvider(sampleSpeed: BikeSpeed.validRange.upperBound + 1)) // 21.0, outside valid range

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDefaultsStore.bikeSpeedSource == .manual)
    }

    @Test func `Bike speed sync respects opt-out race condition`() async throws {
        let gate = SpeedFetchGate()
        let provider = GatedSpeedProvider(gate: gate)
        let manager = makeBikeManager(provider: provider)

        // Start sync
        let syncTask = Task { await manager.requestAuthorizationAndSync() }

        // Wait until fetch is parked at the gate
        await gate.waitUntilFetching()

        // Opt out before sync completes
        manager.stopSyncing()

        // Release the fetch
        await gate.resume(returning: 5.0)

        let result = await syncTask.value

        #expect(result == false)
        #expect(userDefaultsStore.bikeSpeedSource == .manual)
    }

    @Test func `Bike stopSyncing applies speedAfterStopping transformation`() async throws {
        let manager = makeBikeManager(
            provider: FakeSpeedProvider(sampleSpeed: 5.0),
            speedAfterStopping: { max($0 - 1.0, 1.0) }
        )

        await manager.requestAuthorizationAndSync()
        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 5.0)

        manager.stopSyncing()

        #expect(userDefaultsStore.bikeSpeedMetersPerSecond == 4.0)
        #expect(userDefaultsStore.bikeSpeedSource == .manual)
    }

    // MARK: - Generation Isolation Tests

    @Test func `Concurrent sync and stopSyncing increments generation correctly`() async throws {
        let gate = SpeedFetchGate()
        let provider = GatedSpeedProvider(gate: gate)
        let manager = makeWalkingManager(provider: provider)

        // Start first sync
        let sync1 = Task { await manager.requestAuthorizationAndSync() }
        await gate.waitUntilFetching()
        manager.stopSyncing()
        await gate.resume(returning: 1.4)

        // Start second sync
        let sync2 = Task { await manager.requestAuthorizationAndSync() }
        await gate.waitUntilFetching()
        manager.stopSyncing()
        await gate.resume(returning: 1.4)

        // Start third sync
        let sync3 = Task { await manager.requestAuthorizationAndSync() }
        await gate.waitUntilFetching()
        await gate.resume(returning: 1.4)

        let r1 = await sync1.value
        let r2 = await sync2.value
        let r3 = await sync3.value

        // First two should fail due to opt-out, third should succeed
        #expect(r1 == false)
        #expect(r2 == false)
        #expect(r3 == true)
        #expect(userDefaultsStore.walkingSpeedSource == .synced)
    }

    // MARK: - Helpers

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
}