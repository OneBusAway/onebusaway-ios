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

    public convenience init(userDefaults: UserDefaults) {
        self.init(userDefaults: userDefaults, quarantineLogger: nil)
    }

    init(userDefaults: UserDefaults, quarantineLogger: ((String) -> Void)?) {
        self.userDefaults = userDefaults
        if let data = userDefaults.data(forKey: Self.payloadKey) {
            do {
                self.payload = try WatchSyncPayload.decode(fromBinaryPlist: data)
            } catch {
                quarantineCorruptedPayload(data, error: error, quarantineLogger: quarantineLogger)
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
