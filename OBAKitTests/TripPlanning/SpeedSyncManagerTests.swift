//
//  SpeedSyncManagerTests.swift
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

@Suite(.serialized)
final class SpeedSyncManagerTests: OBATestCase {

    private var userDataStore: UserDataStore!
    private var mockWalkingProvider: MockSpeedProvider!
    private var mockBikeProvider: MockSpeedProvider!

    override init() async throws {
        try await super.init()

        userDataStore = UserDataStore(userDefaults: userDefaults)
        mockWalkingProvider = MockSpeedProvider()
        mockBikeProvider = MockSpeedProvider()
    }

    // MARK: - Walking Speed Sync Tests

    @Test func `Walking speed sync succeeds with valid provider response`() async throws {
        let manager = makeWalkingManager(provider: mockWalkingProvider)
        mockWalkingProvider.mockSpeed = 1.4 // m/s, within valid range

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == true)
        #expect(userDataStore.walkingSpeedMetersPerSecond == 1.4)
        #expect(userDataStore.walkingSpeedSource == .synced)
    }

    @Test func `Walking speed sync fails when provider returns speed outside valid range`() async throws {
        let manager = makeWalkingManager(provider: mockWalkingProvider)
        mockWalkingProvider.mockSpeed = 10.0 // Outside valid range

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDataStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync fails when provider is unavailable`() async throws {
        let manager = makeWalkingManager(provider: nil)

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDataStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync fails when authorization throws`() async throws {
        let manager = makeWalkingManager(provider: mockWalkingProvider)
        mockWalkingProvider.shouldThrowOnAuthorization = true

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDataStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed sync respects opt-out race condition`() async throws {
        let manager = makeWalkingManager(provider: mockWalkingProvider)
        mockWalkingProvider.mockSpeed = 1.4
        mockWalkingProvider.delayBeforeReturningSpeed = 0.05 // 50ms delay

        // Start sync
        let syncTask = Task { await manager.requestAuthorizationAndSync() }

        // Opt out before sync completes
        try await Task.sleep(nanoseconds: 10_000_000) // 10ms
        manager.stopSyncing()

        let result = await syncTask.value

        #expect(result == false)
        #expect(userDataStore.walkingSpeedSource == .manual)
    }

    @Test func `Walking speed refresh does not downgrade source to manual`() async throws {
        let manager = makeWalkingManager(provider: mockWalkingProvider)
        mockWalkingProvider.mockSpeed = 1.4

        // Initial sync
        let initialResult = await manager.requestAuthorizationAndSync()
        #expect(initialResult == true)
        #expect(userDataStore.walkingSpeedSource == .synced)

        // Simulate provider returning no speed (e.g., watch not worn)
        mockWalkingProvider.mockSpeed = nil

        // Refresh should not change source
        await manager.refreshIfPossible()

        #expect(userDataStore.walkingSpeedSource == .synced)
        #expect(userDataStore.walkingSpeedMetersPerSecond == 1.4)
    }

    @Test func `Walking speed refresh updates speed when new valid sample available`() async throws {
        let manager = makeWalkingManager(provider: mockWalkingProvider)
        mockWalkingProvider.mockSpeed = 1.4

        // Initial sync
        let initialResult = await manager.requestAuthorizationAndSync()
        #expect(initialResult == true)
        #expect(userDataStore.walkingSpeedMetersPerSecond == 1.4)

        // New valid speed
        mockWalkingProvider.mockSpeed = 1.5

        await manager.refreshIfPossible()

        #expect(userDataStore.walkingSpeedMetersPerSecond == 1.5)
        #expect(userDataStore.walkingSpeedSource == .synced)
    }

    @Test func `Walking stopSyncing applies speedAfterStopping transformation`() async throws {
        let manager = makeWalkingManager(
            provider: mockWalkingProvider,
            speedAfterStopping: { $0 * 0.5 }
        )
        mockWalkingProvider.mockSpeed = 1.4

        await manager.requestAuthorizationAndSync()
        #expect(userDataStore.walkingSpeedMetersPerSecond == 1.4)

        manager.stopSyncing()

        #expect(userDataStore.walkingSpeedMetersPerSecond == 0.7)
        #expect(userDataStore.walkingSpeedSource == .manual)
    }

    // MARK: - Bike Speed Sync Tests

    @Test func `Bike speed sync succeeds with valid provider response`() async throws {
        let manager = makeBikeManager(provider: mockBikeProvider)
        mockBikeProvider.mockSpeed = 5.0 // m/s, within valid range

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == true)
        #expect(userDataStore.bikeSpeedMetersPerSecond == 5.0)
        #expect(userDataStore.bikeSpeedSource == .synced)
    }

    @Test func `Bike speed sync fails when provider returns speed outside valid range`() async throws {
        let manager = makeBikeManager(provider: mockBikeProvider)
        mockBikeProvider.mockSpeed = 20.0 // Outside valid range

        let result = await manager.requestAuthorizationAndSync()

        #expect(result == false)
        #expect(userDataStore.bikeSpeedSource == .manual)
    }

    @Test func `Bike speed sync respects opt-out race condition`() async throws {
        let manager = makeBikeManager(provider: mockBikeProvider)
        mockBikeProvider.mockSpeed = 5.0
        mockBikeProvider.delayBeforeReturningSpeed = 0.05

        let syncTask = Task { await manager.requestAuthorizationAndSync() }

        try await Task.sleep(nanoseconds: 10_000_000)
        manager.stopSyncing()

        let result = await syncTask.value

        #expect(result == false)
        #expect(userDataStore.bikeSpeedSource == .manual)
    }

    @Test func `Bike stopSyncing applies speedAfterStopping transformation`() async throws {
        let manager = makeBikeManager(
            provider: mockBikeProvider,
            speedAfterStopping: { max($0 - 1.0, 1.0) }
        )
        mockBikeProvider.mockSpeed = 5.0

        await manager.requestAuthorizationAndSync()
        #expect(userDataStore.bikeSpeedMetersPerSecond == 5.0)

        manager.stopSyncing()

        #expect(userDataStore.bikeSpeedMetersPerSecond == 4.0)
        #expect(userDataStore.bikeSpeedSource == .manual)
    }

    // MARK: - Generation Isolation Tests

    @Test func `Concurrent sync and stopSyncing increments generation correctly`() async throws {
        let manager = makeWalkingManager(provider: mockWalkingProvider)
        mockWalkingProvider.mockSpeed = 1.4
        mockWalkingProvider.delayBeforeReturningSpeed = 0.1

        // Start multiple syncs with opt-outs in between
        let sync1 = Task { await manager.requestAuthorizationAndSync() }
        try await Task.sleep(nanoseconds: 5_000_000)
        manager.stopSyncing()

        let sync2 = Task { await manager.requestAuthorizationAndSync() }
        try await Task.sleep(nanoseconds: 5_000_000)
        manager.stopSyncing()

        let sync3 = Task { await manager.requestAuthorizationAndSync() }

        let r1 = await sync1.value
        let r2 = await sync2.value
        let r3 = await sync3.value

        // First two should fail due to opt-out, third should succeed
        #expect(r1 == false)
        #expect(r2 == false)
        #expect(r3 == true)
        #expect(userDataStore.walkingSpeedSource == .synced)
    }

    // MARK: - Helpers

    private func makeWalkingManager(
        provider: MockSpeedProvider?,
        speedAfterStopping: ((Double) -> Double)? = nil
    ) -> SpeedSyncManager {
        SpeedSyncManager(
            userDataStore: userDataStore,
            provider: provider,
            speed: \.walkingSpeedMetersPerSecond,
            source: \.walkingSpeedSource,
            validRange: WalkingSpeedManager.validSpeedRange,
            logPrefix: "WalkingSpeedTest",
            speedAfterStopping: speedAfterStopping
        )
    }

    private func makeBikeManager(
        provider: MockSpeedProvider?,
        speedAfterStopping: ((Double) -> Double)? = nil
    ) -> SpeedSyncManager {
        SpeedSyncManager(
            userDataStore: userDataStore,
            provider: provider,
            speed: \.bikeSpeedMetersPerSecond,
            source: \.bikeSpeedSource,
            validRange: BikeModeManager.validSpeedRange,
            logPrefix: "BikeSpeedTest",
            speedAfterStopping: speedAfterStopping
        )
    }
}

// MARK: - Mock Speed Provider

final class MockSpeedProvider: NSObject, SpeedProviding, @unchecked Sendable {
    var mockSpeed: Double?
    var shouldThrowOnAuthorization = false
    var delayBeforeReturningSpeed: TimeInterval = 0
    var isAvailableValue = true

    var isAvailable: Bool { isAvailableValue }

    func requestAuthorization() async throws {
        if shouldThrowOnAuthorization {
            throw NSError(domain: "TestError", code: -1, userInfo: nil)
        }
    }

    func fetchSpeed() async -> Double? {
        if delayBeforeReturningSpeed > 0 {
            try? await Task.sleep(nanoseconds: UInt64(delayBeforeReturningSpeed * 1_000_000_000))
        }
        return mockSpeed
    }
}