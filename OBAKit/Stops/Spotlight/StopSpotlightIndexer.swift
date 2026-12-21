//
//  StopSpotlightIndexer.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import CoreSpotlight
import OBAKitCore

/// Writes stop entities to Spotlight and clears them. Tests substitute a fake
/// that records each call.
nonisolated protocol StopEntityIndexing: Sendable {
    func deleteAll() async throws
    func delete(identifiers: [String]) async throws
    func index(_ entities: [StopEntity], priority: Int) async throws
}

/// The app's named Spotlight index for stops. It stores only the index name
/// and builds a `CSSearchableIndex` per call, because that class isn't `Sendable`.
nonisolated struct SpotlightStopIndex: StopEntityIndexing {
    let name = "OBAStops"

    func deleteAll() async throws {
        try await CSSearchableIndex(name: name).deleteAppEntities(ofType: StopEntity.self)
    }

    func delete(identifiers: [String]) async throws {
        guard !identifiers.isEmpty else { return }
        try await CSSearchableIndex(name: name).deleteAppEntities(identifiedBy: identifiers, ofType: StopEntity.self)
    }

    func index(_ entities: [StopEntity], priority: Int) async throws {
        try await CSSearchableIndex(name: name).indexAppEntities(entities, priority: priority)
    }
}

/// Keeps the current region's stops in Spotlight (#1555): bookmarked stops at
/// priority 3, recent ones at 2, and every other cached stop at 1, each stop
/// once, at its highest tier. The cache holds the stops browsed on the map, or
/// the whole region where `RegionStopSyncService` has synced it. Tapping a
/// result opens the stop through `OpenStopIntent`.
///
/// `Application` creates one at launch and keeps it, so only a launched app
/// writes the index. Runs happen one at a time, off the main actor.
@MainActor
final class StopSpotlightIndexer {
    /// What Spotlight asks to have indexed again.
    nonisolated enum ReindexScope: Equatable, Sendable {
        case all
        case stops([StopEntity.ID])
    }

    /// Thrown to Spotlight when it asks before the app has created its indexer.
    nonisolated struct NotStarted: Error {}

    /// The indexer `Application` runs, which `StopEntityQuery` can't otherwise
    /// reach. Weak, so `Application` still owns it.
    static weak var current: StopSpotlightIndexer?

    private let index: any StopEntityIndexing
    private let userDataStore: UserDataStore
    private let stopCache: StopCacheRepository?
    private let userDefaults: UserDefaults
    private let currentRegion: () -> Region?
    private let isIndexingAvailable: () -> Bool
    private let now: () -> Date
    private let batchSize: Int

    /// How long a finished replace lets a launch or a region sync skip the clear.
    /// Only a replace removes the stops the 30-day cache purge or a sync drops,
    /// and otherwise only a region change would trigger one. A week
    /// matches the sync's own full interval (`RegionStopSyncPolicy.fullSyncInterval`).
    private static let replaceInterval: TimeInterval = 7 * 86_400

    /// How long a finished full (non-clearing) pass lets incremental runs skip
    /// unchanged stops. A periodic full pass heals any entries Spotlight drops
    /// without clearing the index on iOS versions without system reindex hooks.
    private static let fullRefreshInterval: TimeInterval = 86_400

    private static let lastReplaceRegionKey = "StopSpotlightIndexer.lastReplaceRegionID"
    private static let lastReplaceDateKey = "StopSpotlightIndexer.lastReplaceDate"
    private static let lastFullIndexDateKey = "StopSpotlightIndexer.lastFullIndexDate"
    nonisolated private static let signatureVersion = "v1"

    /// The run in flight, if any. Each run waits for the one before it, and
    /// throws if it failed or was cancelled. Internal so tests can await it
    /// instead of polling.
    private(set) var currentRun: Task<Void, any Error>?

    /// The newest replace. Only a replace cancels a run, and it refills the
    /// index for the current region, so `reindex(_:)` waits for this one
    /// instead of the run it cancelled.
    private var latestReplace: Task<Void, any Error>?

    /// The stops the latest requested run indexes at priority 3, so a bookmark
    /// change can tell which ones lost their bookmark. Set on request, not on
    /// success, so a run that fails leaves it ahead of the index until the next
    /// replace.
    private var indexedBookmarks: [StopEntity] = []

    /// Observes `NotificationCenter.default` because that is where
    /// `UserDefaultsStore` posts `.bookmarksDidChange`. Selector-based
    /// observation is removed on dealloc.
    ///
    /// `userDefaults` remembers the last finished replace across launches. It has
    /// no default, so a test can't write `UserDefaults.standard` by leaving it out.
    init(
        index: any StopEntityIndexing = SpotlightStopIndex(),
        userDataStore: UserDataStore,
        stopCache: StopCacheRepository?,
        userDefaults: UserDefaults,
        currentRegion: @escaping () -> Region?,
        isIndexingAvailable: @escaping () -> Bool = { CSSearchableIndex.isIndexingAvailable() },
        now: @escaping () -> Date = { Date() },
        batchSize: Int = 1_000
    ) {
        self.index = index
        self.userDataStore = userDataStore
        self.stopCache = stopCache
        self.userDefaults = userDefaults
        self.currentRegion = currentRegion
        self.isIndexingAvailable = isIndexingAvailable
        self.now = now
        self.batchSize = batchSize

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(bookmarksDidChange),
            name: .bookmarksDidChange,
            object: nil
        )
    }

    isolated deinit {
        currentRun?.cancel()
    }

    /// Indexes the current region's stops at launch and after a region sync
    /// writes them.
    ///
    /// - If no replace of this region finished within `replaceInterval`, clears
    ///   Spotlight first and rebuilds the entire region (removing stale entries).
    /// - Else if no full pass finished within `fullRefreshInterval` (or no stop
    ///   cache is available), performs a non-clearing full pass to heal any
    ///   entries Spotlight may have dropped while keeping stops searchable.
    /// - Otherwise performs an incremental diff against content signatures stored
    ///   in `StopCacheRepository`, indexing only added/changed stops and deleting
    ///   removed IDs.
    func indexOrReplace() {
        guard let snapshot = makeSnapshot() else { return }
        guard hasRecentReplace(of: snapshot.regionID) else {
            Logger.info("No recent Spotlight stop index for region \(snapshot.regionID); rebuilding it.")
            replace(with: snapshot)
            return
        }

        let index = index
        let stopCache = stopCache
        let batchSize = batchSize
        let needsFullPass = stopCache == nil || !hasRecentFullIndex()
        indexedBookmarks = snapshot.bookmarked

        enqueue(cancellingPrevious: false) { [weak self] in
            let nextHashes: [String: String]
            if needsFullPass {
                nextHashes = try await Self.fill(index, from: snapshot, stopCache: stopCache, batchSize: batchSize)
            } else if let stopCache {
                let previousHashes = try stopCache.spotlightSignatures(regionId: snapshot.regionID)
                nextHashes = try await Self.fillIncremental(
                    index,
                    from: snapshot,
                    stopCache: stopCache,
                    batchSize: batchSize,
                    previousHashes: previousHashes.isEmpty ? nil : previousHashes
                )
            } else {
                nextHashes = try await Self.fill(index, from: snapshot, stopCache: nil, batchSize: batchSize)
            }
            if let stopCache {
                try Task.checkCancellation()
                try stopCache.replaceSpotlightSignatures(nextHashes, regionId: snapshot.regionID)
            }
            if needsFullPass {
                await self?.rememberFullIndex()
            }
        }
    }

    /// Clears the index, then fills it from the current region and replaces all
    /// persisted signatures in `StopCacheRepository`. Runs on region change
    /// (removing the previous region's stops from Spotlight) and when
    /// `indexOrReplace()` finds no recent replace within `replaceInterval`.
    ///
    /// Periodic cache pruning runs out-of-band via `BackgroundMaintenanceHandler`,
    /// so Spotlight may keep a recently expired stop until the next full replace
    /// (at most `replaceInterval` later), where that stop still opens normally.
    @discardableResult
    func replaceAll() -> Task<Void, any Error>? {
        guard let snapshot = makeSnapshot() else { return nil }
        return replace(with: snapshot)
    }

    /// Re-indexes bookmarked stops at priority 3 without clearing anything, so
    /// Spotlight stays populated during bookmark edits, and updates only the
    /// affected signatures in `StopCacheRepository`.
    ///
    /// Waits for the run in flight rather than racing it: a replace that took
    /// its snapshot before this bookmark existed would otherwise delete this
    /// upsert.
    ///
    /// A stop that lost its bookmark drops to the tier a replace would give it:
    /// 2 if it's recent, otherwise 1. A recent one is indexed from its recent
    /// copy: a visit refreshes the stop's recent copy and its bookmark's without
    /// posting `.bookmarksDidChange`, so `indexedBookmarks` can hold an older
    /// one. Any other is indexed from `indexedBookmarks`, and one that isn't
    /// cached either stays at 1 until the next replace drops it.
    func indexBookmarks() {
        guard let snapshot = makeSnapshot() else { return }
        let index = index
        let stopCache = stopCache

        let bookmarkedIDs = Set(snapshot.bookmarked.map(\.stopID))
        let recentIDs = Set(snapshot.recent.map(\.stopID))
        let unbookmarked = indexedBookmarks.filter { !bookmarkedIDs.contains($0.stopID) }
        let unbookmarkedIDs = Set(unbookmarked.map(\.stopID))
        let nowRecent = snapshot.recent.filter { unbookmarkedIDs.contains($0.stopID) }
        let nowCached = unbookmarked.filter { !recentIDs.contains($0.stopID) }
        indexedBookmarks = snapshot.bookmarked

        enqueue(cancellingPrevious: false) {
            try await Self.submit(snapshot.bookmarked, priority: 3, to: index)
            try await Self.submit(nowRecent, priority: 2, to: index)
            try await Self.submit(nowCached, priority: 1, to: index)

            if let stopCache {
                var delta: [String: String] = [:]
                for entity in snapshot.bookmarked {
                    delta[entity.id] = Self.signature(for: entity, priority: 3)
                }
                for entity in nowRecent {
                    delta[entity.id] = Self.signature(for: entity, priority: 2)
                }
                for entity in nowCached {
                    delta[entity.id] = Self.signature(for: entity, priority: 1)
                }
                try Task.checkCancellation()
                try stopCache.upsertSpotlightSignatures(delta, regionId: snapshot.regionID)
            }
        }
    }

    /// Answers Spotlight asking for stops again, which `StopEntityQuery` passes
    /// on from iOS 27. Returns once they are indexed, or at once if there is
    /// nothing to index, and throws the error of a run that failed.
    ///
    /// `.all` replaces: Spotlight has likely lost its copy, and a replace also
    /// restarts `replaceInterval`.
    ///
    /// `.stops` indexes only those stops, each at the tier a replace would give
    /// it, without clearing. A stop from another region, or one the app no
    /// longer has, is skipped, which leaves it out of Spotlight as a replace
    /// would. The cache has no lookup by id, so this pages through the region's
    /// cached stops as a replace does.
    ///
    /// A replace that starts meanwhile, after a region sync or a region change,
    /// cancels the run and refills the index for the current region, so this
    /// waits for that replace instead, and for the next one if it is cancelled
    /// too.
    func reindex(_ scope: ReindexScope) async throws {
        var run: Task<Void, any Error>? = switch scope {
        case .all:
            replaceAll()
        case .stops(let identifiers):
            reindexStops(identifiers)
        }

        while let awaited = run {
            do {
                try await awaited.value
                return
            } catch is CancellationError {
                // `replace(with:)` records a replace in the same main-actor
                // call that cancels the run before it. This method holds the
                // indexer, so `deinit` can't have cancelled it.
                guard let replacement = latestReplace, replacement != awaited else { throw CancellationError() }
                run = replacement
            }
        }
    }

    /// Runs `scope` on `current` and returns once it is indexed, so the
    /// process stays alive for the run when Spotlight launches the app to ask.
    /// Throws `NotStarted` if the app hasn't created its indexer yet, and the
    /// run's error if it failed.
    static func reindexCurrent(_ scope: ReindexScope) async throws {
        guard let indexer = current else {
            Logger.warn("Spotlight asked to re-index stops before the app started indexing them.")
            throw NotStarted()
        }
        try await indexer.reindex(scope)
    }

    // MARK: - Private

    private func reindexStops(_ identifiers: [StopEntity.ID]) -> Task<Void, any Error>? {
        guard let snapshot = makeSnapshot() else { return nil }
        let destinations = identifiers.compactMap(StopEntityMapping.destination(fromIdentifier:))
        let inRegion = destinations.filter { $0.regionID == snapshot.regionID }
        if inRegion.count < identifiers.count {
            Logger.info("Spotlight asked to re-index \(identifiers.count) stops; \(identifiers.count - destinations.count) ids don't name a stop and \(destinations.count - inRegion.count) are outside region \(snapshot.regionID). Skipping those.")
        }
        guard !inRegion.isEmpty else { return nil }
        let wanted = Set(inRegion.map(\.stopID))

        let index = index
        let stopCache = stopCache
        let batchSize = batchSize

        return enqueue(cancellingPrevious: false) {
            try await Self.submit(snapshot.bookmarked.filter { wanted.contains($0.stopID) }, priority: 3, to: index)
            try await Self.submit(snapshot.recent.filter { wanted.contains($0.stopID) }, priority: 2, to: index)
            if let stopCache {
                try await Self.indexCachedStops(of: snapshot, from: stopCache, into: index, batchSize: batchSize, only: wanted)
            }
        }
    }

    /// The main-actor reads a run needs, taken when it is requested.
    nonisolated private struct Snapshot: Sendable {
        let regionID: Int
        let bookmarked: [StopEntity]
        let recent: [StopEntity]
    }

    private func makeSnapshot() -> Snapshot? {
        guard isIndexingAvailable() else {
            Logger.info("Spotlight indexing is unavailable on this device; not indexing stops.")
            return nil
        }
        // No region yet, as on a first launch: `regionsService(_:updatedRegion:)`
        // calls `replaceAll()` once one is chosen.
        guard let region = currentRegion() else { return nil }

        let tiers = StopEntityMapping.tiers(
            bookmarks: userDataStore.findBookmarks(in: region),
            recentStops: userDataStore.recentStops(in: region),
            regionID: region.regionIdentifier
        )
        return Snapshot(regionID: region.regionIdentifier, bookmarked: tiers.bookmarked, recent: tiers.recent)
    }

    /// Forgets the last replace before clearing, and remembers this one only
    /// once it finishes, so a launch after one that failed, was cancelled or was
    /// killed with the app replaces again instead of indexing on top.
    @discardableResult
    private func replace(with snapshot: Snapshot) -> Task<Void, any Error> {
        let index = index
        let stopCache = stopCache
        let batchSize = batchSize
        indexedBookmarks = snapshot.bookmarked
        forgetLastReplace()

        let run = enqueue(cancellingPrevious: true) { [weak self] in
            // If this fails, indexing on top of the old entries would mix regions.
            try await index.deleteAll()
            try? stopCache?.clearSpotlightSignatures()
            let hashes = try await Self.fill(index, from: snapshot, stopCache: stopCache, batchSize: batchSize)
            if let stopCache {
                try Task.checkCancellation()
                try stopCache.replaceSpotlightSignatures(hashes, regionId: snapshot.regionID)
            }
            await self?.rememberReplace(of: snapshot.regionID)
        }
        latestReplace = run
        return run
    }

    private func hasRecentReplace(of regionID: Int) -> Bool {
        guard userDefaults.object(forKey: Self.lastReplaceRegionKey) as? Int == regionID,
              let replacedAt = userDefaults.object(forKey: Self.lastReplaceDateKey) as? Date else {
            return false
        }
        // A date still to come means the clock went back since the replace, so
        // its age is unknown; treating it as recent would skip clears until the
        // clock caught up.
        let age = now().timeIntervalSince(replacedAt)
        return age >= 0 && age < Self.replaceInterval
    }

    private func hasRecentFullIndex() -> Bool {
        guard let indexedAt = userDefaults.object(forKey: Self.lastFullIndexDateKey) as? Date else {
            return false
        }
        let age = now().timeIntervalSince(indexedAt)
        return age >= 0 && age < Self.fullRefreshInterval
    }

    private func forgetLastReplace() {
        userDefaults.removeObject(forKey: Self.lastReplaceRegionKey)
        userDefaults.removeObject(forKey: Self.lastReplaceDateKey)
        userDefaults.removeObject(forKey: Self.lastFullIndexDateKey)
    }

    /// Called by the run itself once it has filled the index. The cancellation
    /// check is on the main actor, where `replace(with:)` cancels, so a run that
    /// a newer replace cancelled can't record itself after that replace forgot it.
    private func rememberReplace(of regionID: Int) {
        guard !Task.isCancelled else { return }
        let timestamp = now()
        userDefaults.set(regionID, forKey: Self.lastReplaceRegionKey)
        userDefaults.set(timestamp, forKey: Self.lastReplaceDateKey)
        userDefaults.set(timestamp, forKey: Self.lastFullIndexDateKey)
    }

    private func rememberFullIndex() {
        guard !Task.isCancelled else { return }
        userDefaults.set(now(), forKey: Self.lastFullIndexDateKey)
    }

    /// Runs `work` after the run in flight ends, however it ended. `replaceAll()`
    /// cancels that run first, so a region switch stops the old region's
    /// indexing, and still waits for it, so none of its batches lands after the
    /// new region's delete.
    ///
    /// The run throws `CancellationError` if it was cancelled, even once its
    /// work is done, because the replace queued behind it clears what it wrote.
    /// It logs any other error before throwing it, for the callers that don't
    /// wait for it.
    @discardableResult
    private func enqueue(cancellingPrevious: Bool, _ work: @escaping @Sendable () async throws -> Void) -> Task<Void, any Error> {
        let previous = currentRun
        if cancellingPrevious {
            previous?.cancel()
        }

        let run = Task.detached(priority: .utility) {
            // Cancelling this run cancels the one it is waiting for, too.
            await withTaskCancellationHandler {
                _ = await previous?.result
            } onCancel: {
                previous?.cancel()
            }

            do {
                try Task.checkCancellation()
                try await work()
                try Task.checkCancellation()
            } catch let error where !(error is CancellationError) {
                Logger.error("Failed to update the Spotlight stop index: \(error)")
                throw error
            }
        }
        currentRun = run
        return run
    }

    /// Indexes the snapshot's bookmarked and recent stops, then the cached ones,
    /// returning deterministic content signatures keyed by entity ID.
    nonisolated private static func fill(
        _ index: any StopEntityIndexing,
        from snapshot: Snapshot,
        stopCache: StopCacheRepository?,
        batchSize: Int
    ) async throws -> [String: String] {
        var signatures: [String: String] = [:]
        try await submit(snapshot.bookmarked, priority: 3, to: index)
        recordSignatures(snapshot.bookmarked, priority: 3, into: &signatures)

        try await submit(snapshot.recent, priority: 2, to: index)
        recordSignatures(snapshot.recent, priority: 2, into: &signatures)

        if let stopCache {
            try await indexCachedStops(of: snapshot, from: stopCache, into: index, batchSize: batchSize, onPage: { entities in
                recordSignatures(entities, priority: 1, into: &signatures)
            })
        }
        return signatures
    }

    /// Incrementally updates only changed/added items and deletes removed IDs
    /// when prior content signatures exist for the current region.
    nonisolated private static func fillIncremental(
        _ index: any StopEntityIndexing,
        from snapshot: Snapshot,
        stopCache: StopCacheRepository?,
        batchSize: Int,
        previousHashes: [String: String]?
    ) async throws -> [String: String] {
        guard let previousHashes else {
            return try await fill(index, from: snapshot, stopCache: stopCache, batchSize: batchSize)
        }

        var nextHashes: [String: String] = [:]
        let changedBookmarks = changedEntities(snapshot.bookmarked, priority: 3, previousHashes: previousHashes, into: &nextHashes)
        try await submit(changedBookmarks, priority: 3, to: index)

        let changedRecents = changedEntities(snapshot.recent, priority: 2, previousHashes: previousHashes, into: &nextHashes)
        try await submit(changedRecents, priority: 2, to: index)

        if let stopCache {
            try await indexCachedStops(
                of: snapshot,
                from: stopCache,
                into: index,
                batchSize: batchSize,
                filter: { entities in
                    changedEntities(entities, priority: 1, previousHashes: previousHashes, into: &nextHashes)
                }
            )
        }

        let removedIDs = previousHashes.keys.filter { nextHashes[$0] == nil }.sorted()
        if !removedIDs.isEmpty {
            try Task.checkCancellation()
            try await index.delete(identifiers: removedIDs)
        }

        return nextHashes
    }

    nonisolated private static func changedEntities(
        _ entities: [StopEntity],
        priority: Int,
        previousHashes: [String: String],
        into nextHashes: inout [String: String]
    ) -> [StopEntity] {
        var changed: [StopEntity] = []
        for entity in entities {
            let sig = signature(for: entity, priority: priority)
            nextHashes[entity.id] = sig
            if previousHashes[entity.id] != sig {
                changed.append(entity)
            }
        }
        return changed
    }

    nonisolated private static func recordSignatures(
        _ entities: [StopEntity],
        priority: Int,
        into signatures: inout [String: String]
    ) {
        for entity in entities {
            signatures[entity.id] = signature(for: entity, priority: priority)
        }
    }

    /// Deterministic FNV-1a 64-bit hash so signatures remain stable across app launches.
    nonisolated private static func signature(for entity: StopEntity, priority: Int) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211

        func mixBytes(_ bytes: some Sequence<UInt8>) {
            for byte in bytes {
                hash ^= UInt64(byte)
                hash &*= prime
            }
            hash ^= 0xFF
            hash &*= prime
        }

        func mixString(_ value: String?) {
            if let value {
                mixBytes(value.utf8)
            } else {
                mixBytes([0])
            }
        }

        mixString(entity.id)
        mixString(entity.name)
        mixString(entity.code)
        mixString(entity.subtitle)
        mixString(entity.latitude.map { String($0.bitPattern) })
        mixString(entity.longitude.map { String($0.bitPattern) })

        return "\(signatureVersion):\(priority):\(String(hash, radix: 16))"
    }

    nonisolated private static func submit(_ entities: [StopEntity], priority: Int, to index: any StopEntityIndexing) async throws {
        guard !entities.isEmpty else { return }
        try Task.checkCancellation()
        try await index.index(entities, priority: priority)
    }

    /// Pages through the region's cached stops, skipping any already indexed at
    /// a higher priority, and checks for cancellation before each read. A read
    /// that fails throws, so the run fails rather than ending early. With
    /// `wanted`, it indexes only those stops.
    nonisolated private static func indexCachedStops(
        of snapshot: Snapshot,
        from stopCache: StopCacheRepository,
        into index: any StopEntityIndexing,
        batchSize: Int,
        only wanted: Set<StopID>? = nil,
        filter: (([StopEntity]) -> [StopEntity])? = nil,
        onPage: (([StopEntity]) -> Void)? = nil
    ) async throws {
        let indexedIDs = Set((snapshot.bookmarked + snapshot.recent).map(\.stopID))
        if let wanted {
            let neededIDs = Array(wanted.subtracting(indexedIDs))
            guard !neededIDs.isEmpty else { return }
            try Task.checkCancellation()
            let stops = try stopCache.readStops(stopIDs: neededIDs, regionId: snapshot.regionID)
            let entities = stops.map { StopEntityMapping.entity(for: $0, regionID: snapshot.regionID) }
            try await Self.submit(entities, priority: 1, to: index)
            return
        }

        var cursor: StopID?
        repeat {
            try Task.checkCancellation()
            let page = try stopCache.readStops(regionId: snapshot.regionID, after: cursor, limit: batchSize)
            let entities = page.stops
                .filter { !indexedIDs.contains($0.id) }
                .map { StopEntityMapping.entity(for: $0, regionID: snapshot.regionID) }
            onPage?(entities)
            let toSubmit = filter?(entities) ?? entities
            try await Self.submit(toSubmit, priority: 1, to: index)
            cursor = page.cursor
        } while cursor != nil
    }

    /// `.bookmarksDidChange` may be posted off the main actor, so hop rather than
    /// assuming the poster's isolation, as `BookmarkWidgetRefresher` does.
    @objc private nonisolated func bookmarksDidChange() {
        Task { @MainActor [weak self] in
            self?.indexBookmarks()
        }
    }
}
