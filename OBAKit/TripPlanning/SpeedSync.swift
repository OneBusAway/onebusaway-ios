//
//  SpeedSync.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// Supplies a rider's measured speed to a `SpeedSyncManager`.
public protocol SpeedProviding {
    /// `true` when this device can supply the speed.
    var isAvailable: Bool { get }

    /// Requests read authorization.
    /// May complete successfully even when the user denies; denial is detected by the absence of samples.
    func requestAuthorization() async throws

    /// Returns the rider's speed (m/s) over the last 30 days, or `nil` if none exists or the query fails.
    /// Does not apply range validation; the caller decides what counts as a usable sample.
    func fetchSpeed() async -> Double?
}

/// The Settings copy for speed sync. The app supplies it with the providers, because
/// it names the data source.
public struct SpeedSyncText {
    public let toggleTitle: String
    public let walkingFooter: String
    public let walkingFailureMessage: String
    public let bikeFooter: String
    public let bikeFailureMessage: String

    public init(
        toggleTitle: String,
        walkingFooter: String,
        walkingFailureMessage: String,
        bikeFooter: String,
        bikeFailureMessage: String
    ) {
        self.toggleTitle = toggleTitle
        self.walkingFooter = walkingFooter
        self.walkingFailureMessage = walkingFailureMessage
        self.bikeFooter = bikeFooter
        self.bikeFailureMessage = bikeFailureMessage
    }
}

/// An app's optional source of measured speeds, set on `AppConfig.speedSync`. Without
/// one, Settings offers only the manual walking speed picker. OBAKit deliberately knows
/// nothing about where the speeds come from.
public struct SpeedSyncConfiguration {
    public let walkingProvider: any SpeedProviding
    public let bikeProvider: any SpeedProviding
    public let text: SpeedSyncText

    public init(walkingProvider: any SpeedProviding, bikeProvider: any SpeedProviding, text: SpeedSyncText) {
        self.walkingProvider = walkingProvider
        self.bikeProvider = bikeProvider
        self.text = text
    }

    /// Whether Settings should offer the switches on this device.
    var isAvailable: Bool {
        walkingProvider.isAvailable && bikeProvider.isAvailable
    }
}

/// A speed's stored source: set by hand, or synced from the app's speed provider.
protocol SpeedSyncSource {
    static var manual: Self { get }
    static var synced: Self { get }
}

extension WalkingSpeedSource: SpeedSyncSource {}
extension BikeSpeedSource: SpeedSyncSource {}

/// Syncs one of the rider's speeds from a `SpeedProviding`, falling back to `.manual`
/// when there's no usable sample. `WalkingSpeedManager` and `BikeModeManager` say which
/// speed, so the opt-out race (#1458.3) is handled once, here.
@MainActor
class SpeedSyncManager {
    private let provider: (any SpeedProviding)?
    private let userDataStore: UserDataStore
    private let speed: WritableKeyPath<UserDataStore, Double>
    private let setSource: (_ synced: Bool) -> Void
    private let validRange: ClosedRange<Double>
    private let logPrefix: String
    private let speedAfterStopping: ((Double) -> Double)?

    /// Bumped every time the user opts out of speed sync so a sync that started earlier
    /// cannot write `.synced` back over the `.manual` the opt-out persisted (#1458.3).
    private var syncGeneration = 0

    /// - Parameters:
    ///   - speed: The stored speed, in meters per second.
    ///   - source: Where the stored speed came from.
    ///   - validRange: The speeds a sample must fall in to be stored.
    ///   - logPrefix: Names the manager in log lines.
    ///   - speedAfterStopping: The speed to store when the rider stops syncing, given the
    ///     stored one. `nil` leaves the stored speed as it is.
    init<Source: SpeedSyncSource>(
        userDataStore: UserDataStore,
        provider: (any SpeedProviding)?,
        speed: WritableKeyPath<UserDataStore, Double>,
        source: WritableKeyPath<UserDataStore, Source>,
        validRange: ClosedRange<Double>,
        logPrefix: String,
        speedAfterStopping: ((Double) -> Double)? = nil
    ) {
        self.userDataStore = userDataStore
        self.provider = provider
        self.speed = speed
        self.setSource = { synced in
            var store = userDataStore
            store[keyPath: source] = synced ? .synced : .manual
        }
        self.validRange = validRange
        self.logPrefix = logPrefix
        self.speedAfterStopping = speedAfterStopping
    }

    /// Leaves speed sync, abandoning any sync still in flight so it can't write `.synced`
    /// back over the `.manual` persisted here.
    func stopSyncing() {
        syncGeneration += 1
        setSource(false)
        if let speedAfterStopping {
            var store = userDataStore
            store[keyPath: speed] = speedAfterStopping(store[keyPath: speed])
        }
    }

    /// Requests the provider's authorization and attempts to sync the latest speed.
    ///
    /// The provider's privacy model does not surface read-permission denials: the
    /// authorization request succeeds even when the user taps "Don't Allow", and a
    /// subsequent query just returns no samples. To avoid leaving the toggle stuck ON
    /// for a denying user, success here is defined as "actually retrieved a usable
    /// sample". A user who genuinely granted access but has no recent speed samples
    /// (e.g. no Apple Watch) is also routed to `.manual` — that's intentional.
    ///
    /// A sync invalidated by `stopSyncing()` (the user opted out while it was in
    /// flight) abandons without touching the store, so the opt-out wins.
    @discardableResult
    func requestAuthorizationAndSync() async -> Bool {
        guard let provider, provider.isAvailable else {
            setSource(false)
            return false
        }

        let generation = syncGeneration

        do {
            try await provider.requestAuthorization()
        } catch {
            Logger.error("\(logPrefix): provider requestAuthorization failed: \(error)")
            guard generation == syncGeneration else { return false }
            setSource(false)
            return false
        }

        guard generation == syncGeneration else { return false }

        let didSync = await syncLatestSpeed(from: provider, expectedGeneration: generation)
        if !didSync, generation == syncGeneration {
            setSource(false)
        }
        return didSync
    }

    /// Passive refresh used at launch when the user already opted into speed sync.
    /// Updates the stored speed if a fresh sample is available, but never flips the
    /// source to `.manual` — an idle user (e.g. left their Apple Watch at home for a
    /// month) keeps their previously-synced value and their stated intent. Only the
    /// active sync path in Settings can downgrade the source.
    func refreshIfPossible() async {
        guard let provider, provider.isAvailable else { return }
        let generation = syncGeneration
        await syncLatestSpeed(from: provider, expectedGeneration: generation)
    }

    /// Fetches the latest speed and writes it to the store if it's in `validRange`.
    /// Returns `true` on a successful write; otherwise leaves the stored speed and source untouched
    /// and returns `false`. Callers decide how to react to a `false` result.
    /// When `expectedGeneration` no longer matches (opt-out raced the sync), the write is
    /// abandoned and `false` is returned without touching the store.
    @discardableResult
    private func syncLatestSpeed(from provider: any SpeedProviding, expectedGeneration: Int? = nil) async -> Bool {
        guard let mps = await provider.fetchSpeed(),
              validRange.contains(mps)
        else {
            return false
        }

        if let expectedGeneration, expectedGeneration != syncGeneration {
            return false
        }

        var store = userDataStore
        store[keyPath: speed] = mps
        setSource(true)
        return true
    }
}
