//
//  RegionStopSyncService.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

/// Serializes stop-cache syncs for the same region on a ``StopCacheRepository``
/// so foreground (``RegionStopSyncScheduler``) and background
/// (``BackgroundStopSyncHandler``) syncs never stage rows concurrently or purge
/// each other's staged snapshots.
final class RegionStopSyncGate: Sendable {
    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct RegionState {
        var isRunning = false
        var waiters: [Waiter] = []
    }

    private struct State {
        var nextWaiterID: UInt64 = 0
        var byRegion: [Int: RegionState] = [:]
    }

    private enum QueueDecision {
        case acquired
        case cancelled
        case queued
    }

    private let state = Mutex(State())

    /// Acquires exclusive sync ownership for `regionID`, suspending until any
    /// in-flight sync for that region finishes. Returns `false` if the calling
    /// task is cancelled before acquiring ownership.
    func acquire(regionID: Int) async -> Bool {
        guard !Task.isCancelled else { return false }

        if tryAcquireImmediately(regionID: regionID) {
            return true
        }

        let waiterID = nextWaiterID()
        return await withTaskCancellationHandler {
            await waitForTurn(regionID: regionID, waiterID: waiterID)
        } onCancel: {
            cancelWaiter(regionID: regionID, waiterID: waiterID)
        }
    }

    func release(regionID: Int) {
        let nextContinuation = state.withLock { state -> CheckedContinuation<Bool, Never>? in
            guard var region = state.byRegion[regionID] else { return nil }
            if !region.waiters.isEmpty {
                let next = region.waiters.removeFirst()
                state.byRegion[regionID] = region
                // Keep `isRunning == true`: ownership transfers directly to `next`.
                return next.continuation
            }
            state.byRegion.removeValue(forKey: regionID)
            return nil
        }
        nextContinuation?.resume(returning: true)
    }

    private func tryAcquireImmediately(regionID: Int) -> Bool {
        state.withLock { state -> Bool in
            var region = state.byRegion[regionID, default: RegionState()]
            guard !region.isRunning else { return false }
            region.isRunning = true
            state.byRegion[regionID] = region
            return true
        }
    }

    private func nextWaiterID() -> UInt64 {
        state.withLock { state in
            let id = state.nextWaiterID
            state.nextWaiterID &+= 1
            return id
        }
    }

    private func waitForTurn(regionID: Int, waiterID: UInt64) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let decision = state.withLock { state -> QueueDecision in
                if Task.isCancelled {
                    return .cancelled
                }
                var region = state.byRegion[regionID, default: RegionState()]
                if !region.isRunning {
                    region.isRunning = true
                    state.byRegion[regionID] = region
                    return .acquired
                }
                region.waiters.append(Waiter(id: waiterID, continuation: continuation))
                state.byRegion[regionID] = region
                return .queued
            }
            switch decision {
            case .acquired:
                continuation.resume(returning: true)
            case .cancelled:
                continuation.resume(returning: false)
            case .queued:
                break
            }
        }
    }

    private func cancelWaiter(regionID: Int, waiterID: UInt64) {
        let cancelledContinuation = state.withLock { state -> CheckedContinuation<Bool, Never>? in
            guard var region = state.byRegion[regionID],
                  let index = region.waiters.firstIndex(where: { $0.id == waiterID }) else {
                return nil
            }
            let waiter = region.waiters.remove(at: index)
            state.byRegion[regionID] = region
            return waiter.continuation
        }
        cancelledContinuation?.resume(returning: false)
    }
}

/// The server calls a region sync makes. `RESTAPIService` is the real one; tests
/// substitute a fake.
protocol StopsForAgencyFetching: Sendable {
    func getAgencyIDs() async throws -> [String]
    func isMaglevServer() async throws -> Bool
    func getStopsForAgency(id: String, ifNoneMatch etag: String?, ifModifiedSince lastModified: String?) async throws -> StopsForAgencyResult
    func getRoutesForAgency(id: String) async throws -> [Route]
}

extension RESTAPIService: StopsForAgencyFetching {
    nonisolated func getAgencyIDs() async throws -> [String] {
        try await getAgenciesWithCoverage().list.map(\.agencyID)
    }

    /// `getRoutesForAgency(agencyID:)` for a sync, which the rider didn't ask for:
    /// like the stops, its routes don't download on Low Data Mode.
    nonisolated func getRoutesForAgency(id: String) async throws -> [Route] {
        try await getData(
            for: urlBuilder.getRoutesForAgency(id: id),
            decodeRESTAPIResponseAs: [Route].self,
            using: decoder,
            allowsConstrainedNetworkAccess: false
        ).list
    }
}

/// Keeps a copy of every stop in a region in the stop cache, from
/// `stops-for-agency` (#1555), so the map has stops offline and the whole
/// region can be searched.
///
/// Agencies are fetched one at a time, in order. Only the first agency can
/// prove the server lacks the endpoint; a later failure makes the sync partial.
/// Only a complete sync deletes the stops the server no longer lists.
///
/// A server without the endpoint still lists each agency's routes, so those are
/// cached instead, and a route search there covers the region too.
///
/// No mutable state, so `Sendable` without being an actor. Runs from a detached
/// task (see `RegionStopSyncScheduler`): decoding a large region takes about a
/// second and must stay off the main actor.
final class RegionStopSyncService: Sendable {
    private let repository: StopCacheRepository
    private let appVersion: String
    private let now: @Sendable () -> Date
    private let batchSize: Int
    private let networkPathPolicy: NetworkPathPolicy?
    private let skipMultiAgencyMaglev: Bool

    init(
        repository: StopCacheRepository,
        appVersion: String,
        now: @escaping @Sendable () -> Date = { Date() },
        batchSize: Int = 500,
        networkPathPolicy: NetworkPathPolicy? = nil,
        skipMultiAgencyMaglev: Bool = true
    ) {
        self.repository = repository
        self.appVersion = appVersion
        self.now = now
        self.batchSize = batchSize
        self.networkPathPolicy = networkPathPolicy
        self.skipMultiAgencyMaglev = skipMultiAgencyMaglev
    }

    /// Syncs `regionID` through `fetcher` if `RegionStopSyncPolicy` says it's due.
    /// Returns whether it wrote stops, or routes alone where the server lists no
    /// stops, so the caller can rebuild what it derives from the cache.
    ///
    /// Cancelling the calling task stops it before its next request or publication,
    /// so staged rows from an interrupted region switch remain invisible. Once the
    /// publication marker is committed, the sync completes and reports its result.
    @discardableResult
    func sync(regionID: Int, using fetcher: any StopsForAgencyFetching) async -> Bool {
        guard await repository.syncGate.acquire(regionID: regionID) else {
            return false
        }
        defer { repository.syncGate.release(regionID: regionID) }

        let previous: RegionStopSyncState?
        do {
            previous = try repository.syncState(regionId: regionID)
        } catch {
            Logger.error("Region stop sync: couldn't read the sync state of region \(regionID): \(error)")
            return false
        }

        let useConditionalHeaders: Bool
        let constraints = networkPathPolicy?.currentConstraints ?? .unconstrained
        switch RegionStopSyncPolicy.decision(for: previous, now: now(), appVersion: appVersion, constraints: constraints) {
        case .skip:
            return false
        case .full:
            useConditionalHeaders = false
        case .conditional:
            useConditionalHeaders = true
        }

        let start = now()
        let syncID = UUID().uuidString
        do {
            return try await Logger.Signpost.measureAsync("RegionStopSync") {
                try await run(
                    regionID: regionID,
                    fetcher: fetcher,
                    start: start,
                    useConditionalHeaders: useConditionalHeaders,
                    previous: previous,
                    syncID: syncID
                )
            }
        } catch is CancellationError {
            try? repository.discardStagedStops(regionId: regionID, syncID: syncID)
            return false
        } catch {
            try? repository.discardStagedStops(regionId: regionID, syncID: syncID)
            // URLSession reports a cancelled request as URLError.cancelled, not
            // CancellationError; either way a cancelled sync records nothing.
            if Task.isCancelled { return false }
            Logger.error("Region stop sync of region \(regionID) failed: \(error)")
            recordFailed(regionID: regionID, at: start, previous: previous)
            return false
        }
    }

    /// Returns whether it wrote anything.
    private func run(
        regionID: Int,
        fetcher: any StopsForAgencyFetching,
        start: Date,
        useConditionalHeaders: Bool,
        previous: RegionStopSyncState?,
        syncID: String
    ) async throws -> Bool {
        let agencyIDs = try await fetcher.getAgencyIDs()
        try Task.checkCancellation()
        guard !agencyIDs.isEmpty else {
            Logger.warn("Region stop sync: region \(regionID)'s server lists no agencies.")
            recordFailed(regionID: regionID, at: start, previous: previous)
            return false
        }

        let isMaglev = try await fetcher.isMaglevServer()
        try Task.checkCancellation()
        if isMaglev && skipMultiAgencyMaglev && agencyIDs.count > 1 {
            // maglev lists a stop shared by two agencies under each of them with a
            // different ID, and the map would show both. The issue's interim answer
            // is to skip such regions; every live multi-agency region runs Java.
            Logger.info("Region stop sync: skipping region \(regionID), a maglev server with \(agencyIDs.count) agencies.")
            record(.skippedMultiAgency, regionID: regionID, at: start, lastSuccessAt: nil, etag: nil, publishedSyncID: previous?.publishedSyncID)
            return false
        }

        let pass = try await fetchAgencies(
            agencyIDs,
            regionID: regionID,
            fetcher: fetcher,
            start: start,
            useConditionalHeaders: useConditionalHeaders,
            isMaglev: isMaglev,
            previous: previous,
            syncID: syncID
        )
        if case .unsupported = pass {
            return try await syncRoutes(ofAgencies: agencyIDs, regionID: regionID, fetcher: fetcher, start: start, previous: previous)
        }
        guard case let .finished(failedAgencies, notModifiedAgencyIDs, newValidators, wroteAny) = pass else { return false }

        // Cancellation is checked before publication. Once the marker is saved,
        // the snapshot is committed and cancellation must not turn it into a
        // reported failure.
        try Task.checkCancellation()

        return try publish(
            regionID: regionID,
            firstAgencyID: agencyIDs.first,
            start: start,
            newValidators: newValidators,
            previous: previous,
            syncID: syncID,
            failedAgencies: failedAgencies,
            notModifiedAgencyIDs: notModifiedAgencyIDs,
            totalAgencies: agencyIDs.count,
            wroteAny: wroteAny,
            isMaglev: isMaglev
        )
    }

    private func publish(
        regionID: Int,
        firstAgencyID: String?,
        start: Date,
        newValidators: [String: AgencySyncValidator],
        previous: RegionStopSyncState?,
        syncID: String,
        failedAgencies: Int,
        notModifiedAgencyIDs: Set<String>,
        totalAgencies: Int,
        wroteAny: Bool,
        isMaglev: Bool
    ) throws -> Bool {
        if failedAgencies == totalAgencies {
            recordFailed(regionID: regionID, at: start, previous: previous)
            return wroteAny
        }
        if failedAgencies > 0 {
            return try publishPartial(
                regionID: regionID,
                firstAgencyID: firstAgencyID,
                start: start,
                newValidators: newValidators,
                previous: previous,
                syncID: syncID,
                wroteAny: wroteAny,
                isMaglev: isMaglev
            )
        }

        let firstValidator = firstAgencyID.flatMap { newValidators[$0] }
        let hasCarriedOverAgencies = !notModifiedAgencyIDs.isEmpty
        var carriedOverAny = false
        if hasCarriedOverAgencies, let previousSyncID = previous?.publishedSyncID {
            carriedOverAny = try repository.carryOverStagedStops(
                regionId: regionID,
                fromSyncID: previousSyncID,
                toSyncID: syncID,
                agencyIDs: notModifiedAgencyIDs
            )
        }

        // Every agency empty is more likely a server problem than a region with
        // no stops, so it doesn't empty the stops the map already cached.
        guard wroteAny || carriedOverAny else {
            record(
                .complete,
                regionID: regionID,
                at: start,
                lastSuccessAt: hasCarriedOverAgencies ? previous?.lastSuccessAt : start,
                etag: firstValidator?.etag,
                lastModified: firstValidator?.lastModified,
                agencyValidators: newValidators,
                publishedSyncID: previous?.publishedSyncID
            )
            return false
        }

        let state = RegionStopSyncState(
            regionId: regionID,
            outcome: .complete,
            lastAttemptAt: start,
            lastSuccessAt: hasCarriedOverAgencies ? (previous?.lastSuccessAt ?? start) : start,
            etag: firstValidator?.etag,
            appVersion: appVersion,
            publishedSyncID: syncID,
            lastModified: firstValidator?.lastModified,
            agencyValidators: newValidators
        )
        do {
            try repository.publishCompleteSync(state)
        } catch {
            Logger.error("Region stop sync: couldn't publish complete snapshot for region \(regionID): \(error)")
            try? repository.discardStagedStops(regionId: regionID, syncID: syncID)
            return false
        }
        cleanupAfterPublish(
            regionID: regionID,
            currentSyncID: syncID,
            purgeLegacyOlderThan: hasCarriedOverAgencies ? nil : start
        )
        return true
    }

    private func publishPartial(
        regionID: Int,
        firstAgencyID: String?,
        start: Date,
        newValidators: [String: AgencySyncValidator],
        previous: RegionStopSyncState?,
        syncID: String,
        wroteAny: Bool,
        isMaglev: Bool
    ) throws -> Bool {
        guard wroteAny else {
            recordFailed(regionID: regionID, at: start, previous: previous)
            return false
        }
        if let previousSyncID = previous?.publishedSyncID {
            try repository.carryOverStagedStops(regionId: regionID, fromSyncID: previousSyncID, toSyncID: syncID)
        }
        let persistedETag: String?
        let persistedLastModified: String?
        let persistedValidators: [String: AgencySyncValidator]
        if isMaglev {
            var mergedValidators = previous?.agencyValidators ?? [:]
            for (agencyID, validator) in newValidators {
                mergedValidators[agencyID] = validator
            }
            let firstValidator = firstAgencyID.flatMap { mergedValidators[$0] }
            persistedETag = firstValidator?.etag ?? previous?.etag
            persistedLastModified = firstValidator?.lastModified ?? previous?.lastModified
            persistedValidators = mergedValidators
        } else {
            persistedETag = nil
            persistedLastModified = nil
            persistedValidators = [:]
        }
        guard record(
            .partial,
            regionID: regionID,
            at: start,
            lastSuccessAt: previous?.lastSuccessAt,
            etag: persistedETag,
            lastModified: persistedLastModified,
            agencyValidators: persistedValidators,
            publishedSyncID: syncID
        ) else {
            try? repository.discardStagedStops(regionId: regionID, syncID: syncID)
            return false
        }
        cleanupAfterPublish(regionID: regionID, currentSyncID: syncID)
        return true
    }

    private func cleanupAfterPublish(regionID: Int, currentSyncID: String, purgeLegacyOlderThan date: Date? = nil) {
        do {
            try repository.purgeSupersededStagedStops(regionId: regionID, currentSyncID: currentSyncID, purgeLegacyOlderThan: date)
        } catch {
            Logger.error("Failed to purge superseded staged stops for region \(regionID): \(error)")
        }
    }

    /// Caches the routes of a server without stops-for-agency. Deletes nothing:
    /// a route the server drops expires like any cached row. Returns whether it
    /// wrote any.
    private func syncRoutes(
        ofAgencies agencyIDs: [String],
        regionID: Int,
        fetcher: any StopsForAgencyFetching,
        start: Date,
        previous: RegionStopSyncState?
    ) async throws -> Bool {
        var failedAgencies = 0
        var wroteAny = false
        for agencyID in agencyIDs {
            try Task.checkCancellation()
            if networkPathPolicy?.currentConstraints.isConstrained == true {
                Logger.info("Region stop sync: Low Data Mode is on, so the rest of region \(regionID)'s routes wait.")
                failedAgencies += 1
                break
            }
            do {
                let routes = try await fetcher.getRoutesForAgency(id: agencyID)
                try Task.checkCancellation()
                try repository.writeSyncedRoutes(routes, regionId: regionID, syncedAt: start)
                wroteAny = wroteAny || !routes.isEmpty
            } catch {
                // URLSession reports a cancelled request as URLError.cancelled.
                if Task.isCancelled { throw CancellationError() }
                failedAgencies += 1
                if (error as? URLError)?.networkUnavailableReason == .constrained {
                    // Low Data Mode refuses every agency alike; the retry comes later.
                    Logger.info("Region stop sync: Low Data Mode refused the routes of agency \(agencyID), so the rest of region \(regionID)'s wait.")
                    break
                }
                Logger.warn("Region stop sync: the routes of agency \(agencyID) in region \(regionID) failed: \(error)")
            }
        }

        if failedAgencies == 0 {
            record(.unsupported, regionID: regionID, at: start, lastSuccessAt: nil, etag: nil, publishedSyncID: previous?.publishedSyncID)
        } else {
            // Tries again in an hour, rather than in the week an unsupported server waits.
            recordFailed(regionID: regionID, at: start, previous: previous)
        }
        return wroteAny
    }

    /// How fetching every agency ended: with an outcome already recorded (nothing
    /// changed, or Low Data Mode), on a server without the endpoint, or with
    /// what's left for `run` to record.
    private enum AgencyPass {
        case recorded
        case unsupported
        case finished(
            failedAgencies: Int,
            notModifiedAgencyIDs: Set<String>,
            newValidators: [String: AgencySyncValidator],
            wroteAny: Bool
        )
    }

    /// Fetches and writes each agency in order. Only the first agency can prove
    /// the endpoint is missing; a later failure is counted and the rest go on.
    private func fetchAgencies(
        _ agencyIDs: [String],
        regionID: Int,
        fetcher: any StopsForAgencyFetching,
        start: Date,
        useConditionalHeaders: Bool,
        isMaglev: Bool,
        previous: RegionStopSyncState?,
        syncID: String
    ) async throws -> AgencyPass {
        let sendConditionalHeaders = useConditionalHeaders && isMaglev
        var failedAgencies = 0
        var notModifiedAgencyIDs = Set<String>()
        var newValidators: [String: AgencySyncValidator] = [:]
        var wroteAny = false
        for (index, agencyID) in agencyIDs.enumerated() {
            try Task.checkCancellation()
            let requestValidator = sendConditionalHeaders
                ? previous?.validator(forAgencyID: agencyID, isFirstAgency: index == 0)
                : nil
            let result: StopsForAgencyResult
            do {
                result = try await fetcher.getStopsForAgency(
                    id: agencyID,
                    ifNoneMatch: requestValidator?.etag,
                    ifModifiedSince: requestValidator?.lastModified
                )
            } catch let error as APIError where index == 0 && error.meansStopsForAgencyUnsupported {
                Logger.info("Region stop sync: region \(regionID)'s server has no stops-for-agency.")
                return .unsupported
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // URLSession reports a cancelled request as URLError.cancelled.
                if Task.isCancelled { throw CancellationError() }
                if (error as? URLError)?.networkUnavailableReason == .constrained {
                    // Low Data Mode refuses every agency alike; the retry comes later.
                    Logger.info("Region stop sync: Low Data Mode is on, so region \(regionID) waits.")
                    try? repository.discardStagedStops(regionId: regionID, syncID: syncID)
                    recordFailed(regionID: regionID, at: start, previous: previous)
                    return .recorded
                }
                Logger.warn("Region stop sync: agency \(agencyID) of region \(regionID) failed: \(error)")
                failedAgencies += 1
                continue
            }

            switch result {
            case .notModified:
                notModifiedAgencyIDs.insert(agencyID)
                if isMaglev, let requestValidator {
                    newValidators[agencyID] = requestValidator
                }
            case .stops(let stops, let responseETag, let responseLastModified):
                // Only maglev's validators identify the feed: the Java server's ETag
                // changes on every response and never answers 304, so persisting Java
                // validators would trigger daily full downloads instead of weekly ones.
                if isMaglev {
                    let validator = AgencySyncValidator(etag: responseETag, lastModified: responseLastModified)
                    if !validator.isEmpty {
                        newValidators[agencyID] = validator
                    }
                }
                try stageStops(stops, regionID: regionID, agencyID: agencyID, syncID: syncID, syncedAt: start)
                wroteAny = wroteAny || !stops.isEmpty
            }
        }

        // Fetching is cancellable; the publication marker below is the visibility
        // boundary for the whole sync. Staged batches remain invisible until it.
        try Task.checkCancellation()

        // Fast freshness renewal when every agency returned 304 Not Modified:
        // update attempt timestamp without touching SQLite stop/route rows.
        if notModifiedAgencyIDs.count == Set(agencyIDs).count && failedAgencies == 0 && !wroteAny {
            record(
                .complete,
                regionID: regionID,
                at: start,
                lastSuccessAt: previous?.lastSuccessAt,
                etag: isMaglev ? previous?.etag : nil,
                lastModified: isMaglev ? previous?.lastModified : nil,
                agencyValidators: isMaglev ? (previous?.agencyValidators ?? [:]) : [:],
                publishedSyncID: previous?.publishedSyncID
            )
            return .recorded
        }

        return .finished(
            failedAgencies: failedAgencies,
            notModifiedAgencyIDs: notModifiedAgencyIDs,
            newValidators: newValidators,
            wroteAny: wroteAny
        )
    }

    private func stageStops(_ stops: [Stop], regionID: Int, agencyID: String, syncID: String, syncedAt: Date) throws {
        var batchStart = 0
        while batchStart < stops.count {
            let batchEnd = min(batchStart + batchSize, stops.count)
            try Task.checkCancellation()
            try repository.stageSyncedStops(
                Array(stops[batchStart..<batchEnd]),
                regionId: regionID,
                syncID: syncID,
                syncedAt: syncedAt,
                agencyID: agencyID
            )
            batchStart = batchEnd
        }
    }

    @discardableResult
    private func recordFailed(regionID: Int, at attempt: Date, previous: RegionStopSyncState?) -> Bool {
        record(
            .failed,
            regionID: regionID,
            at: attempt,
            lastSuccessAt: previous?.lastSuccessAt,
            etag: previous?.etag,
            lastModified: previous?.lastModified,
            agencyValidators: previous?.agencyValidators ?? [:],
            publishedSyncID: previous?.publishedSyncID
        )
    }

    @discardableResult
    private func record(
        _ outcome: RegionStopSyncState.Outcome,
        regionID: Int,
        at attempt: Date,
        lastSuccessAt: Date?,
        etag: String?,
        lastModified: String? = nil,
        agencyValidators: [String: AgencySyncValidator] = [:],
        publishedSyncID: String? = nil
    ) -> Bool {
        let state = RegionStopSyncState(
            regionId: regionID,
            outcome: outcome,
            lastAttemptAt: attempt,
            lastSuccessAt: lastSuccessAt,
            etag: etag,
            appVersion: appVersion,
            publishedSyncID: publishedSyncID,
            lastModified: lastModified,
            agencyValidators: agencyValidators
        )
        do {
            try repository.saveSyncState(state)
            return true
        } catch {
            Logger.error("Region stop sync: couldn't record \(outcome) for region \(regionID): \(error)")
            return false
        }
    }
}
