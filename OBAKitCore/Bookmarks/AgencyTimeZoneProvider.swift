//
//  AgencyTimeZoneProvider.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// The region's dominant agency zone, resolved from agencies-with-coverage
/// lazily on first use and cached per region.
///
/// The agencies lookup is a network request, so it must not run at launch or
/// region setup for riders who never need it (#2020): the display refresh
/// only resolves a zone when the rider opted into region-zone clocks, and the
/// offline-timetable day checks resolve it here, the first time a saved
/// timetable's day actually has to be judged. One fetch per region, shared by
/// every loader that asks; concurrent callers share the in-flight fetch.
///
/// A lookup that fails, or finds no zone, yields no zone (`nil`): callers
/// fall back to their configured zone. The failure is cached like a success,
/// so a failing endpoint is not retried on every batch — a transient failure
/// sticks until the provider is recreated. That is safe: the fallback is the
/// device zone, which is the previous behaviour, and the zone itself never
/// changes for a region, so there is nothing to gain by retrying.
public final class AgencyTimeZoneProvider: Sendable {
    public static let shared = AgencyTimeZoneProvider()

    private let lock = NSLock()

    // `nonisolated(unsafe)`: every access to these goes through `lock`;
    // Swift 6 mode cannot see that, so the unsafety is declared here, as in
    // `RegionsFileStorage`.
    // `resolved` maps a region to its resolution outcome: a key present
    // means a lookup has completed for the region, and a `nil` value means
    // it failed or found no zone.
    nonisolated(unsafe) private var resolved: [Int: TimeZone?] = [:]
    nonisolated(unsafe) private var inFlight: [Int: Task<TimeZone?, Never>] = [:]

    public init() {}

    /// The zone already resolved for `regionID`, if a lazy resolution has
    /// completed for it and found one. `nil` when no resolution has
    /// completed, or when it completed without a zone.
    public func cachedZone(for regionID: Int) -> TimeZone? {
        lock.withLock { resolved[regionID] ?? nil }
    }

    /// Resolves (or returns the cached) agency zone for the service's region.
    ///
    /// Returns `nil` when the service has no region, or when the lookup
    /// fails or finds no zone. A failed lookup is cached like a success, so
    /// the endpoint is not retried on every batch.
    public func zone(for apiService: RESTAPIService) async -> TimeZone? {
        guard let regionID = apiService.regionIdentifier else { return nil }
        if let cached = cachedZone(for: regionID) { return cached }

        // Recheck inside the lock: a concurrent caller may have resolved
        // the region since the unlocked fast path above, and only under
        // this lock is a region resolved, in flight, or neither.
        let task = lock.withLock { () -> Task<TimeZone?, Never> in
            if let cached = resolved[regionID] { return Task { cached } }
            if let existing = inFlight[regionID] { return existing }
            let newTask = Task<TimeZone?, Never> {
                do {
                    let agencies = try await apiService.getAgenciesWithCoverage().list
                    let identifiers = agencies.compactMap { $0.agency?.timeZone }
                    return TimeZone.preferredScheduleTimeZone(identifiers: identifiers)
                } catch {
                    return nil
                }
            }
            inFlight[regionID] = newTask
            return newTask
        }

        let zone = await task.value
        lock.withLock {
            resolved[regionID] = zone
            inFlight[regionID] = nil
        }
        return zone
    }
}
