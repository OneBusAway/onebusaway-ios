//
//  WatchBookmarkStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation

/// Reads and writes the cached `WatchSyncPayload` in the on-watch app group container.
@MainActor
@Observable
public final class WatchBookmarkStore {
    public struct QuarantineMetadata: Codable, Sendable, Equatable {
        public let quarantinedAt: Date
        public let byteCount: Int
        public let errorDescription: String

        public init(quarantinedAt: Date, byteCount: Int, errorDescription: String) {
            self.quarantinedAt = quarantinedAt
            self.byteCount = byteCount
            self.errorDescription = errorDescription
        }
    }

    public static let payloadKey = "watch_sync_payload"
    public static let quarantinedPayloadKey = "watch_sync_payload_quarantine"
    public static let quarantineMetadataKey = "watch_sync_payload_quarantine_metadata"

    @ObservationIgnored private let userDefaults: UserDefaults

    public private(set) var payload: WatchSyncPayload?
    public private(set) var didQuarantineCorruptedPayload = false

    public var quarantinedPayloadData: Data? {
        userDefaults.data(forKey: Self.quarantinedPayloadKey)
    }

    public var quarantineMetadata: QuarantineMetadata? {
        guard let data = userDefaults.data(forKey: Self.quarantineMetadataKey) else { return nil }
        return try? JSONDecoder().decode(QuarantineMetadata.self, from: data)
    }

    public var bookmarks: [WatchBookmark] {
        payload?.bookmarks ?? []
    }

    public var groups: [WatchBookmarkGroup] {
        payload?.groups ?? []
    }

    public var syncedRegion: Region? {
        payload?.region
    }

    public var alerts: [WatchServiceAlert] {
        alerts(at: Date())
    }

    public func alerts(at date: Date) -> [WatchServiceAlert] {
        (payload?.alerts ?? []).filter { $0.isActive(at: date) }
    }

    /// True when the synced payload's region matches `currentRegionIdentifier`
    /// (or when either region is unknown so legacy/test payloads still work).
    public func isAlertScopeCompatible(withRegionIdentifier currentRegionIdentifier: Int?) -> Bool {
        guard let currentRegionIdentifier, let syncedRegion = payload?.region else {
            return true
        }
        return currentRegionIdentifier == syncedRegion.regionIdentifier
    }

    public func alerts(forRegionIdentifier currentRegionIdentifier: Int?, at date: Date = Date()) -> [WatchServiceAlert] {
        guard isAlertScopeCompatible(withRegionIdentifier: currentRegionIdentifier) else {
            return []
        }
        return alerts(at: date)
    }

    public func alerts(for bookmark: WatchBookmark, currentRegionIdentifier: Int? = nil, at date: Date = Date()) -> [WatchServiceAlert] {
        alerts(forRegionIdentifier: currentRegionIdentifier, at: date).filter { $0.matches(bookmark: bookmark) }
    }

    public func alerts(
        for stop: Stop,
        arrivals: [ArrivalDeparture] = [],
        currentRegionIdentifier: Int? = nil,
        at date: Date = Date()
    ) -> [WatchServiceAlert] {
        alerts(forRegionIdentifier: currentRegionIdentifier, at: date).filter { $0.matches(stop: stop, arrivals: arrivals) }
    }

    /// Filters stored bookmarks for the active watch region.
    ///
    /// Returns `nil` when either `currentRegion` or `apiService` is unavailable so
    /// callers show a no-region state instead of dropping the filter and querying
    /// every region's bookmarks against an unrelated server.
    public func bookmarks(for currentRegion: Region?, apiService: RESTAPIService?) -> [WatchBookmark]? {
        guard let currentRegion, apiService != nil else {
            return nil
        }
        return bookmarks.filter { Int($0.regionIdentifier) == currentRegion.regionIdentifier }
    }

    public convenience init(userDefaults: UserDefaults, quarantineCorrupted: Bool = true) {
        self.init(userDefaults: userDefaults, quarantineCorrupted: quarantineCorrupted, quarantineLogger: nil)
    }

    init(userDefaults: UserDefaults, quarantineCorrupted: Bool = true, quarantineLogger: ((String) -> Void)?) {
        self.userDefaults = userDefaults
        if let data = userDefaults.data(forKey: Self.payloadKey) {
            do {
                self.payload = try WatchSyncPayload.decode(fromBinaryPlist: data)
            } catch {
                if quarantineCorrupted {
                    quarantineCorruptedPayload(data, error: error, quarantineLogger: quarantineLogger)
                } else {
                    self.payload = nil
                }
            }
        }
    }

    /// Updates the stored payload.
    ///
    /// A payload from a different epoch than the stored one always applies: the phone
    /// starts a new epoch when its sequence counter can't be trusted (a reinstall or a
    /// backup restore), so sequence numbers only compare within one epoch.
    ///
    /// Within an epoch, ignores duplicate payloads (identical revision) and out-of-order
    /// deliveries (older sequence number), and resolves ties deterministically by
    /// comparing revision hashes.
    ///
    /// - Parameter payload: The candidate payload received from the companion device.
    /// - Returns: `true` if the payload was applied and persisted; `false` if rejected.
    @discardableResult
    public func update(payload: WatchSyncPayload) -> Bool {
        if let current = self.payload {
            let isSameEpoch: Bool
            if let currentEpoch = current.epoch, let newEpoch = payload.epoch {
                isSameEpoch = (currentEpoch == newEpoch)
            } else if current.epoch == nil && payload.epoch == nil {
                isSameEpoch = true
            } else {
                isSameEpoch = false
            }

            if isSameEpoch {
                // 1. Duplicate payload check: if revision is identical and sequence does not advance, ignore.
                guard current.revision != payload.revision
                    || payload.sequenceNumber > current.sequenceNumber else {
                    return false
                }

                // 2. Out-of-order check: if both payloads have positive sequence numbers,
                // reject an older sequence number arriving late.
                if current.sequenceNumber > 0, payload.sequenceNumber > 0 {
                    if payload.sequenceNumber < current.sequenceNumber {
                        return false
                    }
                    if payload.sequenceNumber == current.sequenceNumber {
                        // Same sequence number: tie-break deterministically using revision hash comparison.
                        if payload.revision <= current.revision {
                            return false
                        }
                    }
                }
            }
        }

        do {
            let data = try payload.encodeToBinaryPlist()
            self.payload = payload
            userDefaults.set(data, forKey: Self.payloadKey)
            clearQuarantine()
            return true
        } catch {
            Logger.error("WatchBookmarkStore: Failed to encode WatchSyncPayload: \(error.localizedDescription)")
            return false
        }
    }

    /// Clears the stored payload and removes it from UserDefaults.
    public func clear() {
        self.payload = nil
        userDefaults.removeObject(forKey: Self.payloadKey)
        clearQuarantine()
    }

    private func quarantineCorruptedPayload(
        _ data: Data,
        error: Error,
        quarantineLogger: ((String) -> Void)?
    ) {
        self.payload = nil
        self.didQuarantineCorruptedPayload = true

        userDefaults.set(data, forKey: Self.quarantinedPayloadKey)
        let metadata = QuarantineMetadata(
            quarantinedAt: Date(),
            byteCount: data.count,
            errorDescription: error.localizedDescription
        )
        if let metadataData = try? JSONEncoder().encode(metadata) {
            userDefaults.set(metadataData, forKey: Self.quarantineMetadataKey)
        }
        userDefaults.removeObject(forKey: Self.payloadKey)

        let message = "WatchBookmarkStore: Quarantined malformed payload (\(data.count) bytes): \(error.localizedDescription)"
        Logger.error(message)
        quarantineLogger?(message)
    }

    private func clearQuarantine() {
        didQuarantineCorruptedPayload = false
        userDefaults.removeObject(forKey: Self.quarantinedPayloadKey)
        userDefaults.removeObject(forKey: Self.quarantineMetadataKey)
    }
}

/// Evaluates watch bookmark arrival batch results to transition cleanly between
/// fresh, stale-retained, offline, and error phases without silently wiping departures.
public struct WatchBookmarkOfflineStateTracker: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// `updatedAt` is omitted when no fresh fetch timestamp or saved departure
        /// timestamp exists so callers never display `now` for unrefreshed data.
        case loaded(stale: Bool, updatedAt: Date?)
        case offline
        case failed
    }

    public struct Evaluation: Equatable, Sendable {
        public let departures: [UUID: WatchBookmarkDeparture]
        public let status: Status
    }

    private var lastGoodDepartures: [UUID: WatchBookmarkDeparture] = [:]
    private var lastGoodAt: Date?
    private var consecutiveTotalOfflineFailures = 0

    /// The region the last good departures came from.
    private var regionIdentifier: RegionIdentifier?

    /// Number of consecutive all-offline batches during which still-upcoming last-good
    /// departures are retained under a stale banner before transitioning to the explicit
    /// `.offline` screen. A default of 1 bridges single transient drops while ensuring a
    /// persistent outage surfaces recovery instead of keeping stale data indefinitely.
    private let maxRetainedOfflineFailures: Int

    public init(maxRetainedOfflineFailures: Int = 1) {
        self.maxRetainedOfflineFailures = maxRetainedOfflineFailures
    }

    /// Forgets the last good departures and the region they came from.
    public mutating func reset() {
        lastGoodDepartures.removeAll()
        lastGoodAt = nil
        consecutiveTotalOfflineFailures = 0
        regionIdentifier = nil
    }

    /// Call before evaluating a batch for `regionIdentifier`. Resets the tracker
    /// when its data came from another region, so an offline batch never shows
    /// the old region's last live time.
    public mutating func setRegion(_ regionIdentifier: RegionIdentifier) {
        guard regionIdentifier != self.regionIdentifier else { return }
        reset()
        self.regionIdentifier = regionIdentifier
    }

    public mutating func evaluate(
        batch: WatchBookmarkDeparturesBatch,
        now: Date = Date()
    ) -> Evaluation {
        // Total offline failure with no saved fallback arrivals.
        if batch.allStopsFailedOffline {
            consecutiveTotalOfflineFailures += 1
            let retained = activeLastGoodDepartures(at: now)
            if !retained.isEmpty, consecutiveTotalOfflineFailures <= maxRetainedOfflineFailures {
                let timestamp = lastGoodAt ?? retained.values.compactMap(\.savedAt).min()
                return Evaluation(
                    departures: retained,
                    status: .loaded(stale: true, updatedAt: timestamp)
                )
            }
            return Evaluation(departures: [:], status: .offline)
        }

        consecutiveTotalOfflineFailures = 0

        // Retain still-upcoming last-good departures only for bookmarks whose stops failed
        // due to connectivity; non-network failures (e.g. 404/5xx) drop the row instead of
        // mislabeling it as "Offline, saved".
        var merged = batch.departures
        for (bookmarkID, prior) in activeLastGoodDepartures(at: now)
        where merged[bookmarkID] == nil && batch.offlineBookmarkIDs.contains(bookmarkID) {
            merged[bookmarkID] = prior
        }

        guard !merged.isEmpty else {
            return Evaluation(departures: [:], status: batch.offlineStopCount > 0 ? .offline : .failed)
        }

        let hasLiveDepartures = batch.hasLiveDepartures
        if hasLiveDepartures {
            lastGoodAt = now
        }
        lastGoodDepartures = merged

        // Only surface the offline banner when at least one stop failed due to connectivity;
        // a non-network partial failure (e.g. a removed stop returning 404 or 5xx) keeps
        // the list live so one bad stop doesn't show "Connection unavailable" over live data.
        let isStale = batch.offlineStopCount > 0
        let updatedAt = hasLiveDepartures
            ? now
            : (lastGoodAt ?? merged.values.compactMap(\.savedAt).min())

        return Evaluation(
            departures: merged,
            status: .loaded(stale: isStale, updatedAt: updatedAt)
        )
    }

    private func activeLastGoodDepartures(at now: Date) -> [UUID: WatchBookmarkDeparture] {
        var active = [UUID: WatchBookmarkDeparture]()
        for (bookmarkID, departure) in lastGoodDepartures {
            guard let date = departure.date, date > now else { continue }
            active[bookmarkID] = WatchBookmarkDeparture(
                arrival: departure.arrival,
                scheduledDeparture: departure.scheduledDeparture,
                savedAt: departure.savedAt ?? lastGoodAt
            )
        }
        return active
    }
}
