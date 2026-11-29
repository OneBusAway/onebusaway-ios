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
/// Before resolution — or when the lookup fails or finds no zone — the device
/// zone is returned, which is the previous behaviour.
public final class AgencyTimeZoneProvider: Sendable {
    public static let shared = AgencyTimeZoneProvider()

    private let lock = NSLock()

    // `nonisolated(unsafe)`: every access to these goes through `lock`;
    // Swift 6 mode cannot see that, so the unsafety is declared here, as in
    // `RegionsFileStorage`.
    nonisolated(unsafe) private var resolved: [Int: TimeZone] = [:]
    nonisolated(unsafe) private var inFlight: [Int: Task<TimeZone, Never>] = [:]

    public init() {}

    /// The zone already resolved for `regionID`, if a lazy resolution has
    /// completed for it.
    public func cachedZone(for regionID: Int) -> TimeZone? {
        lock.withLock { resolved[regionID] }
    }

    /// Resolves (or returns the cached) agency zone for the service's region.
    /// Never throws: a failed or empty lookup resolves to the device zone.
    public func zone(for apiService: RESTAPIService) async -> TimeZone {
        guard let regionID = apiService.regionIdentifier else { return .autoupdatingCurrent }
        if let cached = cachedZone(for: regionID) { return cached }

        let task = lock.withLock { () -> Task<TimeZone, Never> in
            if let existing = inFlight[regionID] { return existing }
            let newTask = Task {
                do {
                    let agencies = try await apiService.getAgenciesWithCoverage().list
                    let identifiers = agencies.compactMap { $0.agency?.timeZone }
                    return TimeZone.preferredScheduleTimeZone(identifiers: identifiers) ?? .autoupdatingCurrent
                } catch {
                    return .autoupdatingCurrent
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
