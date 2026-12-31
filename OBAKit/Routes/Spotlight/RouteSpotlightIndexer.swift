//
//  RouteSpotlightIndexer.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import CoreSpotlight
import OBAKitCore

/// Writes route entities to Spotlight and clears them. Tests substitute a fake
/// that records each call.
nonisolated protocol RouteEntityIndexing: Sendable {
    func deleteAll() async throws
    func index(_ entities: [RouteEntity], priority: Int) async throws
}

/// The app's named Spotlight index for routes, kept apart from the stops'
/// `OBAStops`. It stores only the index name and builds a `CSSearchableIndex`
/// per call, because that class isn't `Sendable`.
nonisolated struct SpotlightRouteIndex: RouteEntityIndexing {
    let name = "OBARoutes"

    func deleteAll() async throws {
        try await CSSearchableIndex(name: name).deleteAppEntities(ofType: RouteEntity.self)
    }

    func index(_ entities: [RouteEntity], priority: Int) async throws {
        try await CSSearchableIndex(name: name).indexAppEntities(entities, priority: priority)
    }
}

/// Keeps the current region's routes in Spotlight, as `StopSpotlightIndexer`
/// keeps its stops: the routes the rider bookmarked, from their own page or
/// through a trip, at priority 2, and every other cached route at 1, each route
/// once. A region sync caches every route of the region. Tapping a result opens
/// it through `OpenRouteIntent`.
///
/// `Application` creates one at launch, so only a launched app writes the
/// index. Runs happen one at a time, off the main actor. It remembers its own
/// last replace, apart from the stop indexer's.
@MainActor
final class RouteSpotlightIndexer {
    /// What Spotlight asks to have indexed again.
    nonisolated enum ReindexScope: Equatable, Sendable {
        case all
        case routes([RouteEntity.ID])
    }

    /// Thrown to Spotlight when it asks before the app has created its indexer.
    nonisolated struct NotStarted: Error {}

    /// The indexer `Application` runs, which `RouteEntityQuery` can't otherwise
    /// reach. Weak, so `Application` still owns it.
    static weak var current: RouteSpotlightIndexer?

    private let index: any RouteEntityIndexing
    private let userDataStore: UserDataStore
    private let routeCache: StopCacheRepository?
    private let userDefaults: UserDefaults
    private let currentRegion: () -> Region?
    private let isIndexingAvailable: () -> Bool
    private let now: () -> Date
    private let batchSize: Int

    /// How long a finished replace lets a launch or a region sync skip the
    /// clear. Only a replace removes a route the cache no longer holds. A week,
    /// as for stops, which matches the region sync's full interval.
    private static let replaceInterval: TimeInterval = 7 * 86_400

    private static let lastReplaceRegionKey = "RouteSpotlightIndexer.lastReplaceRegionID"
    private static let lastReplaceDateKey = "RouteSpotlightIndexer.lastReplaceDate"

    /// The run in flight, if any. Each run waits for the one before it, and
    /// throws if it failed or was cancelled. Internal so tests can await it
    /// instead of polling.
    private(set) var currentRun: Task<Void, any Error>?

    /// The newest replace, which `reindex(_:)` waits for when a replace
    /// cancels the run it asked for.
    private var latestReplace: Task<Void, any Error>?

    /// The routes the latest requested run indexes at priority 2, so a bookmark
    /// change can tell which ones lost their last bookmark.
    private var indexedBookmarks: [RouteEntity] = []

    /// `userDefaults` remembers the last finished replace across launches. It
    /// has no default, so a test can't write `UserDefaults.standard` by leaving it out.
    init(
        index: any RouteEntityIndexing = SpotlightRouteIndex(),
        userDataStore: UserDataStore,
        routeCache: StopCacheRepository?,
        userDefaults: UserDefaults,
        currentRegion: @escaping () -> Region?,
        isIndexingAvailable: @escaping () -> Bool = { CSSearchableIndex.isIndexingAvailable() },
        now: @escaping () -> Date = { Date() },
        batchSize: Int = 1_000
    ) {
        self.index = index
        self.userDataStore = userDataStore
        self.routeCache = routeCache
        self.userDefaults = userDefaults
        self.currentRegion = currentRegion
        self.isIndexingAvailable = isIndexingAvailable
        self.now = now
        self.batchSize = batchSize

        for name in [Notification.Name.bookmarksDidChange, .savedRoutesDidChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(bookmarksDidChange), name: name, object: nil)
        }
    }

    isolated deinit {
        currentRun?.cancel()
    }

    /// Indexes the current region's routes at launch and after a region sync
    /// writes them. If a replace of this region finished within
    /// `replaceInterval`, it indexes on top of what Spotlight holds, so the
    /// routes stay searchable while it runs. Otherwise it replaces.
    func indexOrReplace() {
        guard let snapshot = makeSnapshot() else { return }
        guard hasRecentReplace(of: snapshot.regionID) else {
            Logger.info("No recent Spotlight route index for region \(snapshot.regionID); rebuilding it.")
            replace(with: snapshot)
            return
        }

        let index = index
        let routeCache = routeCache
        let batchSize = batchSize
        indexedBookmarks = snapshot.bookmarked

        enqueue(cancellingPrevious: false) {
            try await Self.fill(index, from: snapshot, routeCache: routeCache, batchSize: batchSize)
        }
    }

    /// Clears the index, then fills it from the current region. Runs on region
    /// change, which is how the previous region's routes leave Spotlight, and
    /// when `indexOrReplace()` finds no recent replace.
    @discardableResult
    func replaceAll() -> Task<Void, any Error>? {
        guard let snapshot = makeSnapshot() else { return nil }
        return replace(with: snapshot)
    }

    /// Re-indexes the bookmarked routes at priority 2 without clearing, after
    /// the run in flight. A route that lost its last bookmark of either kind drops
    /// to 1, indexed from the copy the indexer last had; one the cache doesn't
    /// hold stays there until the next replace drops it.
    func indexBookmarks() {
        guard let snapshot = makeSnapshot() else { return }
        let index = index

        let bookmarkedIDs = Set(snapshot.bookmarked.map(\.routeID))
        let unbookmarked = indexedBookmarks.filter { !bookmarkedIDs.contains($0.routeID) }
        indexedBookmarks = snapshot.bookmarked

        enqueue(cancellingPrevious: false) {
            try await Self.submit(snapshot.bookmarked, priority: 2, to: index)
            try await Self.submit(unbookmarked, priority: 1, to: index)
        }
    }

    /// Answers Spotlight asking for routes again, which `RouteEntityQuery`
    /// passes on from iOS 27. Returns once they are indexed, or at once if
    /// there is nothing to index, and throws the error of a run that failed.
    ///
    /// `.all` replaces. `.routes` indexes only those routes, each at the tier a
    /// replace would give it, without clearing; one from another region, or
    /// one the app no longer has, is skipped.
    ///
    /// A replace that starts meanwhile cancels the run and refills the index
    /// for the current region, so this waits for that replace instead.
    func reindex(_ scope: ReindexScope) async throws {
        var run: Task<Void, any Error>? = switch scope {
        case .all:
            replaceAll()
        case .routes(let identifiers):
            reindexRoutes(identifiers)
        }

        while let awaited = run {
            do {
                try await awaited.value
                return
            } catch is CancellationError {
                // `replace(with:)` records a replace in the same main-actor
                // call that cancels the run before it.
                guard let replacement = latestReplace, replacement != awaited else { throw CancellationError() }
                run = replacement
            }
        }
    }

    /// Runs `scope` on `current` and returns once it is indexed, so the
    /// process stays alive for the run when Spotlight launches the app to ask.
    /// Throws `NotStarted` if the app hasn't created its indexer yet.
    static func reindexCurrent(_ scope: ReindexScope) async throws {
        guard let indexer = current else {
            Logger.warn("Spotlight asked to re-index routes before the app started indexing them.")
            throw NotStarted()
        }
        try await indexer.reindex(scope)
    }

    // MARK: - Private

    private func reindexRoutes(_ identifiers: [RouteEntity.ID]) -> Task<Void, any Error>? {
        guard let snapshot = makeSnapshot() else { return nil }
        let destinations = identifiers.compactMap(RouteEntityMapping.destination(fromIdentifier:))
        let inRegion = destinations.filter { $0.regionID == snapshot.regionID }
        if inRegion.count < identifiers.count {
            Logger.info("Spotlight asked to re-index \(identifiers.count) routes; \(identifiers.count - destinations.count) ids don't name a route and \(destinations.count - inRegion.count) are outside region \(snapshot.regionID). Skipping those.")
        }
        guard !inRegion.isEmpty else { return nil }

        let wanted = Set(inRegion.map(\.routeID))
        let bookmarked = snapshot.bookmarked.filter { wanted.contains($0.routeID) }
        let bookmarkedIDs = Set(bookmarked.map(\.routeID))
        let cachedIDs = inRegion.map(\.routeID).filter { !bookmarkedIDs.contains($0) }
        let index = index
        let routeCache = routeCache

        return enqueue(cancellingPrevious: false) {
            try await Self.submit(bookmarked, priority: 2, to: index)
            guard let routeCache, !cachedIDs.isEmpty else { return }
            try Task.checkCancellation()
            let routes = try routeCache.readRoutes(routeIDs: cachedIDs, regionId: snapshot.regionID)
            try await Self.submit(routes.map { RouteEntityMapping.entity(for: $0, regionID: snapshot.regionID) }, priority: 1, to: index)
        }
    }

    /// The main-actor reads a run needs, taken when it is requested.
    nonisolated private struct Snapshot: Sendable {
        let regionID: Int
        let bookmarked: [RouteEntity]
    }

    private func makeSnapshot() -> Snapshot? {
        guard isIndexingAvailable() else {
            Logger.info("Spotlight indexing is unavailable on this device; not indexing routes.")
            return nil
        }
        // No region yet, as on a first launch: `regionsService(_:updatedRegion:)`
        // calls `replaceAll()` once one is chosen.
        guard let region = currentRegion() else { return nil }

        let riderRoutes = RiderRoutes(saved: userDataStore.savedRoutes, bookmarks: userDataStore.findBookmarks(in: region))
        let bookmarked = RouteEntityMapping.bookmarkedRoutes(riderRoutes, regionID: region.regionIdentifier)
        return Snapshot(regionID: region.regionIdentifier, bookmarked: bookmarked)
    }

    /// Forgets the last replace before clearing, and remembers this one only
    /// once it finishes, so a launch after one that failed, was cancelled or was
    /// killed with the app replaces again instead of indexing on top.
    @discardableResult
    private func replace(with snapshot: Snapshot) -> Task<Void, any Error> {
        let index = index
        let routeCache = routeCache
        let batchSize = batchSize
        indexedBookmarks = snapshot.bookmarked
        forgetLastReplace()

        let run = enqueue(cancellingPrevious: true) { [weak self] in
            // If this fails, indexing on top of the old entries would mix regions.
            try await index.deleteAll()
            try await Self.fill(index, from: snapshot, routeCache: routeCache, batchSize: batchSize)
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
        // its age is unknown.
        let age = now().timeIntervalSince(replacedAt)
        return age >= 0 && age < Self.replaceInterval
    }

    private func forgetLastReplace() {
        userDefaults.removeObject(forKey: Self.lastReplaceRegionKey)
        userDefaults.removeObject(forKey: Self.lastReplaceDateKey)
    }

    /// Called by the run itself once it has filled the index. The cancellation
    /// check is on the main actor, where `replace(with:)` cancels, so a run that
    /// a newer replace cancelled can't record itself after that replace forgot it.
    private func rememberReplace(of regionID: Int) {
        guard !Task.isCancelled else { return }
        userDefaults.set(regionID, forKey: Self.lastReplaceRegionKey)
        userDefaults.set(now(), forKey: Self.lastReplaceDateKey)
    }

    /// Runs `work` after the run in flight ends, however it ended. `replaceAll()`
    /// cancels that run first, so a region switch stops the old region's
    /// indexing, and still waits for it, so none of its batches lands after the
    /// new region's delete.
    ///
    /// A cancelled run throws `CancellationError` even once its work is done,
    /// because the replace queued behind it clears what it wrote.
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
                Logger.error("Failed to update the Spotlight route index: \(error)")
                throw error
            }
        }
        currentRun = run
        return run
    }

    /// Indexes the snapshot's bookmarked routes, then the cached ones.
    nonisolated private static func fill(
        _ index: any RouteEntityIndexing,
        from snapshot: Snapshot,
        routeCache: StopCacheRepository?,
        batchSize: Int
    ) async throws {
        try await submit(snapshot.bookmarked, priority: 2, to: index)
        if let routeCache {
            try await indexCachedRoutes(of: snapshot, from: routeCache, into: index, batchSize: batchSize)
        }
    }

    nonisolated private static func submit(_ entities: [RouteEntity], priority: Int, to index: any RouteEntityIndexing) async throws {
        guard !entities.isEmpty else { return }
        try Task.checkCancellation()
        try await index.index(entities, priority: priority)
    }

    /// Pages through the region's cached routes, skipping any already indexed
    /// at priority 2, and checks for cancellation before each read. A read that
    /// fails throws, so the run fails rather than ending early.
    nonisolated private static func indexCachedRoutes(
        of snapshot: Snapshot,
        from routeCache: StopCacheRepository,
        into index: any RouteEntityIndexing,
        batchSize: Int
    ) async throws {
        let bookmarkedIDs = Set(snapshot.bookmarked.map(\.routeID))
        var cursor: RouteID?
        repeat {
            try Task.checkCancellation()
            let page = try routeCache.readRoutes(regionId: snapshot.regionID, after: cursor, limit: batchSize)
            let entities = page.routes
                .filter { !bookmarkedIDs.contains($0.id) }
                .map { RouteEntityMapping.entity(for: $0, regionID: snapshot.regionID) }
            try await submit(entities, priority: 1, to: index)
            cursor = page.cursor
        } while cursor != nil
    }

    /// Either store notification may be posted off the main actor, so hop rather
    /// than assuming the poster's isolation.
    @objc private nonisolated func bookmarksDidChange() {
        Task { @MainActor [weak self] in
            self?.indexBookmarks()
        }
    }
}
