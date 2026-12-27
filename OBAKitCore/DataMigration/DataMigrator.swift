//
//  DataMigrator.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

// swiftlint:disable cyclomatic_complexity function_body_length

@MainActor
public protocol DataMigrationDelegate: AnyObject, Sendable {
    func migrate(recentStop: Stop) async throws
    func migrate(userID: String) async throws
    func migrate(region: MigrationRegion) async throws
    func migrate(bookmark: Bookmark, group: BookmarkGroup?) async throws
}

public enum DataMigrationError: Error {
    case invalidAPIService(String)
    case noAPIServiceAvailable
    case noDataToMigrate
    case noMigrationPending
}

public enum DataMigrationBookmarkError: Error {
    case noActiveTrips
    case unresolvedStopReference
}

// @unchecked Sendable: stored state is an immutable extractor and a UserDefaults
// reference (thread-safe); `isMigrationPending` delegates to UserDefaults.
/// `DataMigrator` decodes classic-OBA-encoded objects from UserDefaults, fetches the latest information from the API, then stores it in the new OBAKit format.
public final class DataMigrator: @unchecked Sendable {
    public struct MigrationParameters: Sendable {
        public var forceMigration: Bool
        public var regionIdentifier: RegionIdentifier
        public weak var delegate: DataMigrationDelegate?

        public init(forceMigration: Bool, regionIdentifier: RegionIdentifier, delegate: DataMigrationDelegate?) {
            self.forceMigration = forceMigration
            self.regionIdentifier = regionIdentifier
            self.delegate = delegate
        }
    }

    private struct UserDefaultsKeys {
        static let migrationPending = "DataMigrator.migrationPending"
        static let migrationCheckpoint = "DataMigrator.checkpoint"
    }

    private struct MigrationCheckpoint: Codable, Sendable, Equatable {
        var userIDMigrated = false
        var regionMigrated = false
        var migratedRecentStopIDs: Set<String> = []
        var migratedBookmarkGroupIDs: Set<String> = []
        var migratedBookmarkKeys: Set<String> = []

        var hasProgress: Bool {
            userIDMigrated ||
            regionMigrated ||
            !migratedRecentStopIDs.isEmpty ||
            !migratedBookmarkGroupIDs.isEmpty ||
            !migratedBookmarkKeys.isEmpty
        }
    }

    // MARK: - DataMigrator properties -

    private let extractor: MigrationDataExtractor
    private let userDefaults: UserDefaults

    public required init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
        self.extractor = MigrationDataExtractor(defaults: userDefaults)

        self.userDefaults.register(defaults: [
            UserDefaultsKeys.migrationPending: true
        ])
    }

    /// The `DataMigrator` for `UserDefaults.standard`.
    public static let standard = DataMigrator(userDefaults: .standard)

    public private(set) var isMigrationPending: Bool {
        get {
            return userDefaults.bool(forKey: UserDefaultsKeys.migrationPending)
        } set {
            userDefaults.set(newValue, forKey: UserDefaultsKeys.migrationPending)
        }
    }

    /// Returns whether we should prompt the user to perform a data migration.
    /// If the user has performed the migration before, this returns `false`.
    public var shouldPerformMigration: Bool {
        return extractor.hasDataToMigrate && isMigrationPending
    }

    /// Returns whether the `UserDefaults.standard` has data to migrate.
    public var hasDataToMigrate: Bool {
        return extractor.hasDataToMigrate
    }

    /// Returns whether the injected `UserDefaults` contains partial migration
    /// progress from an interrupted or partially failed run.
    public var hasCheckpoint: Bool {
        loadCheckpoint().hasProgress
    }

    /// Clears any saved partial-migration checkpoint in the injected `UserDefaults`.
    public func resetCheckpoint() {
        userDefaults.removeObject(forKey: UserDefaultsKeys.migrationCheckpoint)
    }

    private func loadCheckpoint() -> MigrationCheckpoint {
        guard let data = userDefaults.data(forKey: UserDefaultsKeys.migrationCheckpoint),
              let decoded = try? JSONDecoder().decode(MigrationCheckpoint.self, from: data) else {
            return MigrationCheckpoint()
        }
        return decoded
    }

    private func saveCheckpoint(_ checkpoint: MigrationCheckpoint) {
        if let data = try? JSONEncoder().encode(checkpoint) {
            userDefaults.set(data, forKey: UserDefaultsKeys.migrationCheckpoint)
        }
    }

    private static func bookmarkCheckpointKey(_ bookmark: MigrationBookmark, groupUUID: String?) -> String {
        let groupPart = groupUUID ?? "ungrouped"
        let routePart = bookmark.routeID ?? bookmark.routeShortName ?? ""
        let headsignPart = bookmark.tripHeadsign ?? ""
        return "\(groupPart)|\(bookmark.stopID)|\(bookmark.name)|\(routePart)|\(headsignPart)"
    }

    /// Perform migration, with the specified `parameters`, against the provided `apiService`. See source code for implementation details.
    /// - precondition: `parameters.regionIdentifier` must be equal to `apiService.configuration.regionIdentifier`, or else this will throw an error.
    /// - precondition: `extractor.hasDataToMigrate == true`, or else this will throw an error.
    public func performMigration(_ parameters: MigrationParameters, apiService: RESTAPIService) async throws -> MigrationReport {
        // High level implementation details of migration procedure
        //    ┌───────────┐
        //    │   START   │
        //    └─────┬─────┘
        //          ▼
        // ┌─────────────────────────────┐         ╔════════════════════════════╗
        // │ extractor.hasDataToMigrate? │──<NO>──▶︎║ throw .noDataToMigrate     ║
        // └────────┬────────────────────┘         ╚════════════════════════════╝
        //          │ <YES>
        //          ▼
        // ┌───────────────────┐              ╭─────────────────────────────────╮
        // │ Migrate User ID   │┄┄┄┄┄┄┄┄┄┄┄┄┄▶︎│ delegate.migrate(userID:)       │
        // └────────┬──────────┘              ╰─────────────────────────────────╯
        //          ▼
        // ┌───────────────────┐              ╭─────────────────────────────────╮
        // │ Migrate Region ID │┄┄┄┄┄┄┄┄┄┄┄┄┄▶︎│ delegate.migrate(regionID:)     │
        // └────────┬──────────┘              ╰─────────────────────────────────╯
        //          ▼
        // ┌───────────────────────────────────────────┐
        // │ Decode classic-OBA object, then           │
        // | get new-OBA object via APIService:        │
        // │   ╭───────────────────╮  ╮                │
        // │   │ Recent Stops      │  │                │
        // │   ╰───────────────────╯  │                │
        // │   ╭───────────────────╮  │ await until    │
        // │   │ Loose Bookmarks   │  │ all finished   │
        // │   ╰───────────────────╯  │     │          │
        // │   ╭───────────────────╮  │     │          │
        // │   │ Grouped Bookmarks │  │     │          │
        // │   ╰───────────────────╯  ╯     │          │
        // │        ┌───────────────────────┘          │
        // └────────┼──────────────────────────────────┘
        //          │
        //          ▼
        // ┌───────────────────────────────┐
        // │                               │                ╔═══════════════════╗
        // │ Check for any critical errors │ ─<has error>─▶︎ ║ rethrow error     ║
        // │                               │                ╚═══════════════════╝
        // └────────┬──────────────────────┘
        //          │ <no error>
        //          ▼
        // ┌───────────────────────────┐      ╭───────────────────────────────────╮
        // │ Migrate Recent Stops      │┄┄┄┄┄▶︎│ delegate.migrate(recentStop:)     │
        // └────────┬──────────────────┘      ╰───────────────────────────────────╯
        //          ▼
        // ┌───────────────────────────┐      ╭───────────────────────────────────╮
        // │ Migrate Loose Bookmarks   │┄┄┄┄┄▶︎│ delegate.migrate(bookmark:group:) │
        // └────────┬──────────────────┘      ╰───────────────────────────────────╯
        //          ▼
        // ┌───────────────────────────┐      ╭───────────────────────────────────╮
        // │ Migrate Grouped Bookmarks │┄┄┄┄┄▶︎│ delegate.migrate(bookmark:group:) │
        // └────────┬──────────────────┘      ╰───────────────────────────────────╯
        //          ▼
        //    ╔═══════════════╗
        //    ║ return report ║
        //    ╚═══════════════╝

        // The API service must be configured to the same region as parameters.regionIdentifier.
        guard let apiServiceRegionIdentifier = apiService.configuration.regionIdentifier,
              apiServiceRegionIdentifier == parameters.regionIdentifier else {
            throw DataMigrationError.invalidAPIService("The API must be configured to the same region as parameters.regionIdentifier")
        }

        guard extractor.hasDataToMigrate else {
            throw DataMigrationError.noDataToMigrate
        }

        if !parameters.forceMigration && !isMigrationPending {
            throw DataMigrationError.noMigrationPending
        }

        // A forced re-run after migration already completed starts clean.
        // While migration is still pending, preserve checkpoints so interrupted runs resume cleanly.
        if parameters.forceMigration && !isMigrationPending {
            resetCheckpoint()
        }

        var checkpoint = loadCheckpoint()
        var results = MigrationReport(dateStarted: Date())

        if let userID = extractor.oldUserID {
            if checkpoint.userIDMigrated {
                results.userIDMigrationResult = .success(())
            } else {
                do {
                    try await parameters.delegate?.migrate(userID: userID)
                    results.userIDMigrationResult = .success(())
                    checkpoint.userIDMigrated = true
                    saveCheckpoint(checkpoint)
                } catch {
                    results.userIDMigrationResult = .failure(error)
                }
            }
        }

        // Migrating region must be done in sequence since `dataStorer.migrate(region:)`
        // might change the application's current region, which may be a prerequisite
        // of the other migration operations below.
        if let region = extractor.extractRegion() {
            if checkpoint.regionMigrated {
                results.regionMigrationResult = .success(())
            } else {
                do {
                    try await parameters.delegate?.migrate(region: region)
                    results.regionMigrationResult = .success(())
                    checkpoint.regionMigrated = true
                    saveCheckpoint(checkpoint)
                } catch {
                    results.regionMigrationResult = .failure(error)
                }
            }
        }

        let recentStopsToMigrate = deduplicateRecentStops(
            extractor.extractRecentStops() ?? [],
            excluding: checkpoint.migratedRecentStopIDs
        )
        let bookmarksToMigrate = deduplicateBookmarks(
            extractor.extractBookmarks() ?? [],
            groupUUID: nil,
            excluding: checkpoint.migratedBookmarkKeys
        )
        let bookmarkGroupsToMigrate = deduplicateBookmarkGroups(
            extractor.extractBookmarkGroups() ?? []
        )

        // Migration is making network calls, which may be parallelized.
        async let migratedRecentStops = await migrateRecentStops(recentStopsToMigrate, apiService: apiService)
        async let migratedBookmarkGroups = await migrateBookmarkGroups(
            bookmarkGroupsToMigrate,
            excludingBookmarkKeys: checkpoint.migratedBookmarkKeys,
            regionIdentifier: parameters.regionIdentifier,
            apiService: apiService
        )

        async let migratedBookmarks = await migrateBookmarks(
            bookmarksToMigrate,
            group: nil,
            regionIdentifier: parameters.regionIdentifier,
            apiService: apiService
        )

        // Wait for the parallelized operations to finish.
        _ = await [migratedRecentStops, migratedBookmarkGroups, migratedBookmarks]

        // Check for any critical errors.
        try await throwCriticalErrorIfAny(migratedRecentStops.values)
        try await throwCriticalErrorIfAny(migratedBookmarks.values)
        for group in await migratedBookmarkGroups {
            try throwCriticalErrorIfAny(group.bookmarks.values)
        }

        // If the network operations seem OK, proceed with actually migrating.
        let recentStopResults = await migratedRecentStops
        // The archive lists newest first, and the store inserts each stop at the front.
        for archivedStop in recentStopsToMigrate.reversed() {
            guard let fetchedStop = recentStopResults[archivedStop] else { continue }
            let result = await doTaskIfNoError(fetchedStop) { stop in
                try await parameters.delegate?.migrate(recentStop: stop)
            }
            results.recentStopsMigrationResult[archivedStop] = result
            if case .success = result {
                checkpoint.migratedRecentStopIDs.insert(archivedStop.stopID)
                saveCheckpoint(checkpoint)
            }
        }

        for migratedBookmarkGroup in await migratedBookmarkGroups {
            let bookmarkGroup = BookmarkGroup(migrationGroup: migratedBookmarkGroup.bookmarkGroup)
            var newResults = MigrationBookmarkGroupResult(bookmarkGroup: migratedBookmarkGroup.bookmarkGroup, bookmarks: [:])
            for migratedBookmark in migratedBookmarkGroup.bookmarks {
                let result = await doTaskIfNoError(migratedBookmark.value) { bookmark in
                    try await parameters.delegate?.migrate(bookmark: bookmark, group: bookmarkGroup)
                }
                newResults.bookmarks[migratedBookmark.key] = result
                if case .success = result {
                    checkpoint.migratedBookmarkKeys.insert(
                        Self.bookmarkCheckpointKey(migratedBookmark.key, groupUUID: migratedBookmarkGroup.bookmarkGroup.uuid)
                    )
                    checkpoint.migratedBookmarkGroupIDs.insert(migratedBookmarkGroup.bookmarkGroup.uuid)
                    saveCheckpoint(checkpoint)
                }
            }

            results.bookmarkGroupsMigrationResult[migratedBookmarkGroup.bookmarkGroup] = newResults
        }

        for migratedBookmark in await migratedBookmarks {
            let result = await doTaskIfNoError(migratedBookmark.value) { bookmark in
                try await parameters.delegate?.migrate(bookmark: bookmark, group: nil)
            }
            results.bookmarksMigrationResult[migratedBookmark.key] = result
            if case .success = result {
                checkpoint.migratedBookmarkKeys.insert(
                    Self.bookmarkCheckpointKey(migratedBookmark.key, groupUUID: nil)
                )
                saveCheckpoint(checkpoint)
            }
        }

        // Mark the migration as complete.
        results.dateFinished = Date()

        self.isMigrationPending = false
        resetCheckpoint()

        return results
    }

    private func deduplicateRecentStops(_ stops: [MigrationRecentStop], excluding completedIDs: Set<String>) -> [MigrationRecentStop] {
        var seen = completedIDs
        return stops.filter { seen.insert($0.stopID).inserted }
    }

    private func deduplicateBookmarks(
        _ bookmarks: [MigrationBookmark],
        groupUUID: String?,
        excluding completedKeys: Set<String>
    ) -> [MigrationBookmark] {
        var seen = completedKeys
        return bookmarks.filter { seen.insert(Self.bookmarkCheckpointKey($0, groupUUID: groupUUID)).inserted }
    }

    private func deduplicateBookmarkGroups(_ groups: [MigrationBookmarkGroup]) -> [MigrationBookmarkGroup] {
        var seenGroups: Set<String> = []
        return groups.filter { seenGroups.insert($0.uuid).inserted }
    }

    /// An `NSURLError` is considered a "critical error".
    nonisolated func throwCriticalErrorIfAny<ResultType>(_ results: Dictionary<some Hashable, Result<ResultType, Error>>.Values) throws {
        for result in results {
            if case let .failure(failure as NSError) = result {
                if failure.domain == NSURLErrorDomain {
                    throw failure
                }
            }
        }
    }

    /// Helper method for doing additional work (`nextTask`) on a result. If the provided result already contains a failure, then the additional work is not executed and this method will return the original error.
    func doTaskIfNoError<ResultType>(_ result: Result<ResultType, Error>, block: (ResultType) async throws -> Void) async -> Result<ResultType, Error> {
        switch result {
        case .failure(let error):
            return .failure(error)
        case .success(let resultType):
            do {
                try await block(resultType)
                return .success(resultType)
            } catch {
                return .failure(error)
            }
        }
    }

    // MARK: - Bookmarks
    public struct MigrationBookmarkGroupResult: Sendable {
        public let bookmarkGroup: MigrationBookmarkGroup
        public internal(set) var bookmarks: [MigrationBookmark: Result<Bookmark, Error>]
    }

    private func migrateBookmarkGroups(
        _ bookmarkGroups: [MigrationBookmarkGroup],
        excludingBookmarkKeys completedKeys: Set<String>,
        regionIdentifier: RegionIdentifier,
        apiService: RESTAPIService
    ) async -> [MigrationBookmarkGroupResult] {
        // Parallelize migrationBookmarks.
        return await withTaskGroup(of: MigrationBookmarkGroupResult.self) { taskGroup in
            for bookmarkGroup in bookmarkGroups {
                let pending = deduplicateBookmarks(
                    bookmarkGroup.bookmarks,
                    groupUUID: bookmarkGroup.uuid,
                    excluding: completedKeys
                )
                taskGroup.addTask {
                    let bookmarks = await self.migrateBookmarks(pending, group: bookmarkGroup, regionIdentifier: regionIdentifier, apiService: apiService)
                    return MigrationBookmarkGroupResult(bookmarkGroup: bookmarkGroup, bookmarks: bookmarks)
                }
            }

            // Combine results.
            var results: [MigrationBookmarkGroupResult] = []
            results.reserveCapacity(bookmarkGroups.count)

            for await result in taskGroup {
                results.append(result)
            }

            return results
        }
    }

    private func migrateBookmarks(_ bookmarks: [MigrationBookmark], group: MigrationBookmarkGroup?, regionIdentifier: RegionIdentifier, apiService: RESTAPIService) async -> [MigrationBookmark: Result<Bookmark, Error>] {

        @Sendable
        func migrateBookmark(_ migrationBookmark: MigrationBookmark) async -> Result<Bookmark, Error> {
            do {
                let newBookmark: Bookmark
                if migrationBookmark.isStopBookmark {
                    newBookmark = try await migrateStopBookmark(migrationBookmark, group: group, regionIdentifier: regionIdentifier, apiService: apiService)
                } else {
                    newBookmark = try await migrateTripBookmark(migrationBookmark, group: group, regionIdentifier: regionIdentifier, apiService: apiService)
                }
                return .success(newBookmark)
            } catch {
                return .failure(error)
            }
        }

        return await withTaskGroup(of: (MigrationBookmark, Result<Bookmark, Error>).self) { taskGroup in
            var results: [MigrationBookmark: Result<Bookmark, Error>] = [:]
            results.reserveCapacity(bookmarks.count)

            for bookmark in bookmarks {
                taskGroup.addTask {
                    return (bookmark, await migrateBookmark(bookmark))
                }
            }

            for await (migrationBookmark, migrationResult) in taskGroup {
                results[migrationBookmark] = migrationResult
            }

            return results
        }
    }

    private func migrateStopBookmark(_ migrationBookmark: MigrationBookmark, group: MigrationBookmarkGroup?, regionIdentifier: RegionIdentifier, apiService: RESTAPIService) async throws -> Bookmark {
        let stop = try await apiService.getStop(id: migrationBookmark.stopID)
        return Bookmark(name: migrationBookmark.name, regionIdentifier: regionIdentifier, stop: stop.entry)
    }

    private func migrateTripBookmark(_ migrationBookmark: MigrationBookmark, group: MigrationBookmarkGroup?, regionIdentifier: RegionIdentifier, apiService: RESTAPIService) async throws -> Bookmark {
        let tripKey = try TripBookmarkKey(migrationBookmark: migrationBookmark)
        let response = try await apiService.getArrivalsAndDeparturesForStop(id: migrationBookmark.stopID, minutesBefore: 0, minutesAfter: 60)

        guard let arrDep = response.list.arrivalsAndDepartures.tripKeyGroupedElements[tripKey]?.first else {
            throw DataMigrationBookmarkError.noActiveTrips
        }

        guard let bookmark = Bookmark(name: migrationBookmark.name, regionIdentifier: regionIdentifier, arrivalDeparture: arrDep) else {
            throw DataMigrationBookmarkError.unresolvedStopReference
        }
        return bookmark
    }

    // MARK: - Recent Stops
    private func migrateRecentStops(_ recentStops: [MigrationRecentStop], apiService: RESTAPIService) async -> [MigrationRecentStop: Result<Stop, Error>] {

        return await withTaskGroup(of: (MigrationRecentStop, Result<Stop, Error>).self) { group in
            var results: [MigrationRecentStop: Result<Stop, Error>] = [:]
            results.reserveCapacity(recentStops.count)

            for recentStop in recentStops {
                group.addTask {
                    do {
                        let response = try await apiService.getStop(id: recentStop.stopID)
                        return (recentStop, .success(response.entry))
                    } catch {
                        return (recentStop, .failure(error))
                    }
                }
            }

            for await (migrationRecentStop, migrationResult) in group {
                results[migrationRecentStop] = migrationResult
            }

            return results
        }
    }
}

// swiftlint:enable cyclomatic_complexity function_body_length
