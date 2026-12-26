//
//  AgencyTimeZoneProvider.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

/// The region's dominant agency zone, resolved from agencies-with-coverage
/// lazily on first use and cached for the region’s API URL.
///
/// The agencies lookup is a network request, so it must not run at launch or
/// region setup for riders who never need it (#2020): the display refresh
/// only resolves a zone when the rider opted into region-zone clocks, and the
/// offline-timetable day checks resolve it here, the first time a saved
/// timetable's day actually has to be judged. One fetch per region, shared by
/// every loader that asks; concurrent callers share the in-flight fetch.
///
/// A lookup that fails, or finds no zone, yields no zone (`nil`): callers
/// fall back to their configured zone. Only a resolved zone is cached —
/// the next lookup can reuse it while the region still uses the same API URL.
/// A failure is not cached, so a transient failure is retried on the next call.
public final class AgencyTimeZoneProvider: Sendable {
    public static let shared = AgencyTimeZoneProvider()

    private struct ResolvedZone: Sendable {
        let baseURL: URL
        let timeZone: TimeZone
    }

    private struct Lookup: Sendable {
        let baseURL: URL
        let task: Task<TimeZone?, Never>
    }

    private struct State: Sendable {
        var resolved: [Int: ResolvedZone] = [:]
        var inFlight: [Int: Lookup] = [:]
    }

    private let state = Mutex(State())

    public init() {}

    /// The zone already resolved for `regionID`, if a lazy resolution has
    /// completed for it and found one. `nil` when no zone has been resolved
    /// for the region yet — a failed or empty lookup is not stored.
    public func cachedZone(for regionID: Int) -> TimeZone? {
        state.withLock { $0.resolved[regionID]?.timeZone }
    }

    /// The cached zone for this service's region and API URL.
    public func cachedZone(for apiService: RESTAPIService) -> TimeZone? {
        guard let regionID = apiService.regionIdentifier else { return nil }
        let baseURL = apiService.baseURL
        return state.withLock { state in
            guard let cached = state.resolved[regionID], cached.baseURL == baseURL else { return nil }
            return cached.timeZone
        }
    }

    /// Resolves (or returns the cached) agency zone for the service's region.
    ///
    /// Returns `nil` when the service has no region, or when the lookup
    /// fails or finds no zone. A failed or empty lookup is not cached, so
    /// the next call retries it; only a resolved zone is stored.
    public func zone(for apiService: RESTAPIService) async -> TimeZone? {
        guard let regionID = apiService.regionIdentifier else { return nil }
        let baseURL = apiService.baseURL
        if let cached = cachedZone(for: apiService) { return cached }

        // Recheck inside the mutex: a concurrent caller may have resolved
        // the region since the unlocked fast path above, and only under
        // this mutex is a region resolved, in flight, or neither.
        let task = state.withLock { state -> Task<TimeZone?, Never> in
            if let cached = state.resolved[regionID], cached.baseURL == baseURL {
                return Task<TimeZone?, Never> { cached.timeZone }
            }
            if let existing = state.inFlight[regionID], existing.baseURL == baseURL {
                return existing.task
            }
            let newTask = Task<TimeZone?, Never> {
                do {
                    let agencies = try await apiService.getAgenciesWithCoverage().list
                    let identifiers = agencies.compactMap { $0.agency?.timeZone }
                    return TimeZone.preferredScheduleTimeZone(identifiers: identifiers)
                } catch {
                    return nil
                }
            }
            state.inFlight[regionID] = Lookup(baseURL: baseURL, task: newTask)
            return newTask
        }

        let zone = await task.value
        state.withLock { state in
            // A server edit can replace this lookup before it finishes.
            guard state.inFlight[regionID]?.task == task else { return }
            if let zone { state.resolved[regionID] = ResolvedZone(baseURL: baseURL, timeZone: zone) }
            state.inFlight[regionID] = nil
        }
        return zone
    }
}
