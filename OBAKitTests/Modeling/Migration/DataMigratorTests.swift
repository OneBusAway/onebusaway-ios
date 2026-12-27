//
//  DataMigratorTests.swift
//  OBAKitTests
//
//  Created by Alan Chu on 1/1/23.
//

import Testing
import Foundation
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class DataMigrator_Tests: OBATestCase {

    var dataLoader: MockDataLoader!
    var migrator: DataMigrator!

    private var dataStore: DataStore!
    private var migrationParameters: DataMigrator.MigrationParameters!

    override init() async throws {
        try await super.init()

        // Load user defaults from the plist fixture.
        let userDefaults = buildUserDefaults()
        let migrationPrefs: [String: Any] = try #require(try Dictionary(plistPath: Fixtures.path(to: "migration_test_preferences.plist")))

        for (key, value) in migrationPrefs {
            userDefaults.set(value, forKey: key)
        }

        // Get API service ready
        self.dataLoader = try #require(restService.dataLoader as? MockDataLoader)

        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

        mockRecentStops()
        mockArrivalsAndDepartures()

        self.migrator = DataMigrator(userDefaults: userDefaults)
        self.dataStore = DataStore()
        self.migrationParameters = DataMigrator.MigrationParameters(forceMigration: false, regionIdentifier: pugetSoundRegionIdentifier, delegate: dataStore)
    }

    override var host: String {
        return "api.pugetsound.onebusaway.org"
    }

    private func mockRecentStops() {
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/stop/1_1121.json", with: Fixtures.loadData(file: "stop_1_1121.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/stop/1_11250.json", with: Fixtures.loadData(file: "stop_1_11250.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/stop/1_11370.json", with: Fixtures.loadData(file: "stop_1_11370.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/stop/1_29270.json", with: Fixtures.loadData(file: "stop_1_29270.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/stop/1_29320.json", with: Fixtures.loadData(file: "stop_1_29320.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/stop/1_99610.json", with: Fixtures.loadData(file: "stop_1_99610.json"))
    }

    private func mockArrivalsAndDepartures() {
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/1_1121.json", with: Fixtures.loadData(file: "arrivals-and-departures_1_1121.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/1_11250.json", with: Fixtures.loadData(file: "arrivals-and-departures_1_11250.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/1_29270.json", with: Fixtures.loadData(file: "arrivals-and-departures_1_29270.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/1_29320.json", with: Fixtures.loadData(file: "arrivals-and-departures_1_29320.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/1_11370.json", with: Fixtures.loadData(file: "arrivals-and-departures_1_11370.json"))
        dataLoader.mock(URLString: "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/1_99610.json", with: Fixtures.loadData(file: "arrivals-and-departures_1_99610.json"))
    }

    @Test func `Migration basic properties`() async throws {
        let report = try await self.migrator.performMigration(migrationParameters, apiService: self.restService)

        // Check results metadata
        #expect(report.dateFinished != nil)
        #expect(report.isFinished)

        // Check User ID
        let userIDMigrationResult = try #require(report.userIDMigrationResult)
        #expect(throws: Never.self, "Expected User ID migration to be successful") {
            try userIDMigrationResult.get()
        }

        let storedUserID = try #require(dataStore.userID, "Expected the userID to be stored.")
        #expect(storedUserID == "B72C5F1A-B8E5-4FB3-A857-CAC6EAC86DE0")

        // Check region
        let storedRegion = try #require(dataStore.region, "Expected the region to be stored.")
        #expect(storedRegion.name == "Puget Sound")
        #expect(storedRegion.identifier == pugetSoundRegionIdentifier, "Expected the region identifier to be stored as \(pugetSoundRegionIdentifier)")
    }

    @Test func `Migration recent stops`() async throws {
        let results = try await self.migrator.performMigration(migrationParameters, apiService: self.restService)

        let recentStopErrors = results.recentStopsMigrationResult.filter { key, value in
            if case Result.failure = value {
                return true
            } else {
                return false
            }
        }

        #expect(recentStopErrors.isEmpty, "Recent stops migration should have no errors")

        // The production delegate prepends each stop. Reverse the recorded calls
        // to check the visible order against the legacy fixture.
        #expect(dataStore.recentStops.reversed().map(\.id) == [
            "1_1121", "1_99610", "1_29320", "1_11370", "1_11250", "1_29270"
        ])

        // Check stops
        let stops = dataStore.recentStops.sorted(by: { $0.id > $1.id })
        #expect(stops.count == 6)

        let firstStop = try #require(stops.first)
        #expect(firstStop.name == "Capitol Hill Link Station")
        #expect(firstStop.id == "1_99610")
        expectClose(firstStop.coordinate.latitude, 47.6196, within: 0.0001)
        expectClose(firstStop.coordinate.longitude, -122.3204, within: 0.0001)
        #expect(firstStop.routeIDs == ["40_100479"])
        #expect(firstStop.routes.count == 1)

        #expect(stops[1].name == "24th Ave E & E Galer St")
        #expect(stops[2].name == "E John St & Broadway  E")
        #expect(stops[3].name == "15th Ave E & E Galer St")
        #expect(stops[4].name == "10th Ave E & E Galer St")
        #expect(stops[5].name == "Westlake Station - Bay A")
    }

    @Test func `Migration bookmark groups`() async throws {
        _ = try await self.migrator.performMigration(migrationParameters, apiService: self.restService)

        let groups = dataStore.bookmarkGroups.sorted(by: { $1.sortOrder > $0.sortOrder })
        #expect(groups.count == 3)

        #expect(groups[0].name == "Work")
        #expect(groups[0].id.uuidString == "E87AFBD5-6B61-4916-947F-458476ACBF98")
        #expect(groups[0].sortOrder == 1)

        #expect(groups[1].name == "Home")
        #expect(groups[1].id.uuidString == "C8AD00F0-8C30-48B1-B194-E5167E45C80E")
        #expect(groups[1].sortOrder == 2)

        #expect(groups[2].name == "Mika")
        #expect(groups[2].id.uuidString == "7CFB03E7-8C74-4CF6-A415-B1EEE7259812")
        #expect(groups[2].sortOrder == 3)
    }

    @Test func `Migration bookmarks`() async throws {
        let report = try await self.migrator.performMigration(migrationParameters, apiService: self.restService)

        // MARK: Testing the graceful handling of migration failures
        // Get the failing `BookmarkMigration` object, so we can test the dictionary key.
        let failingBookmark = try #require(report.bookmarksMigrationResult.keys.first { bookmark in
            return bookmark.stopID == "1_99610"
        }, "Expected to find a bookmark with a Stop ID of 1_99610")

        // Testing the dictionary key retrieval
        let failingBookmarkResult = try #require(report.bookmarksMigrationResult[failingBookmark], "Expected the migration report to contain Bookmark Migration Results for bookmark with Stop ID 1_99610")

        // Testing that the specific migration error is surfaced in the report.
        // Expected to fail because the bookmark's stop has no active trips.
        #expect(throws: DataMigrationBookmarkError.noActiveTrips) {
            try failingBookmarkResult.get()
        }

        // MARK: Testing the successful bookmark migrations

        let bookmarks = self.dataStore.bookmarks.sorted { lhs, rhs in
            if lhs.routeShortName == rhs.routeShortName {
                return lhs.tripHeadsign! < rhs.tripHeadsign!
            } else {
                return lhs.routeShortName! < rhs.routeShortName!
            }
        }

        #expect(bookmarks.count == 5)
        #expect(bookmarks[0].groupID?.uuidString == "C8AD00F0-8C30-48B1-B194-E5167E45C80E")
        #expect(bookmarks[0].name == "10 to Home")
        #expect(bookmarks[0].regionIdentifier == pugetSoundRegionIdentifier)
        #expect(bookmarks[0].stopID == "1_29270")
        #expect(bookmarks[0].stop.id == bookmarks[0].stopID)
        #expect(!bookmarks[0].isFavorite)
        #expect(bookmarks[0].routeShortName == "10")
        #expect(bookmarks[0].routeID == "1_100002")
        #expect(bookmarks[0].sortOrder == Int.max)
        #expect(bookmarks[0].tripHeadsign == "Capitol Hill Via 15th Ave E")

        #expect(bookmarks[1].groupID?.uuidString == "E87AFBD5-6B61-4916-947F-458476ACBF98")
        #expect(bookmarks[1].name == "10 to Work")
        #expect(bookmarks[1].regionIdentifier == pugetSoundRegionIdentifier)
        #expect(bookmarks[1].stopID == "1_11370")
        #expect(bookmarks[1].stop.id == bookmarks[1].stopID)
        #expect(!bookmarks[1].isFavorite)
        #expect(bookmarks[1].routeShortName == "10")
        #expect(bookmarks[1].routeID == "1_100002")
        #expect(bookmarks[1].sortOrder == Int.max)
        #expect(bookmarks[1].tripHeadsign == "Downtown Seattle")

        #expect(bookmarks[2].groupID?.uuidString == "7CFB03E7-8C74-4CF6-A415-B1EEE7259812")
        #expect(bookmarks[2].name == "48 to UW")
        #expect(bookmarks[2].regionIdentifier == pugetSoundRegionIdentifier)
        #expect(bookmarks[2].stopID == "1_29320")
        #expect(bookmarks[2].stop.id == bookmarks[2].stopID)
        #expect(!bookmarks[2].isFavorite)
        #expect(bookmarks[2].routeShortName == "48")
        #expect(bookmarks[2].routeID == "1_100228")
        #expect(bookmarks[2].sortOrder == Int.max)
        #expect(bookmarks[2].tripHeadsign == "University District")

        #expect(bookmarks[3].groupID?.uuidString == "7CFB03E7-8C74-4CF6-A415-B1EEE7259812")
        #expect(bookmarks[3].name == "49 to UW")
        #expect(bookmarks[3].regionIdentifier == pugetSoundRegionIdentifier)
        #expect(bookmarks[3].stopID == "1_11250")
        #expect(bookmarks[3].stop.id == bookmarks[3].stopID)
        #expect(!bookmarks[3].isFavorite)
        #expect(bookmarks[3].routeShortName == "49")
        #expect(bookmarks[3].routeID == "1_100447")
        #expect(bookmarks[3].sortOrder == Int.max)
        #expect(bookmarks[3].tripHeadsign == "University District")

        #expect(bookmarks[4].groupID == nil)
        #expect(bookmarks[4].name == "Link to CHS")
        #expect(bookmarks[4].regionIdentifier == pugetSoundRegionIdentifier)
        #expect(bookmarks[4].stopID == "1_1121")
        #expect(bookmarks[4].stop.id == bookmarks[4].stopID)
        #expect(!bookmarks[4].isFavorite)
        #expect(bookmarks[4].routeShortName == "Link")
        #expect(bookmarks[4].routeID == "40_100479")
        #expect(bookmarks[4].sortOrder == Int.max)
        #expect(bookmarks[4].tripHeadsign == "University Of Washington Station")
    }

    // MARK: - Migration Failure Preconditions and Edge Paths

    @Test func `Migration throws invalidAPIService when region identifier does not match apiService`() async {
        let mismatchedParams = DataMigrator.MigrationParameters(
            forceMigration: true,
            regionIdentifier: 99999, // Mismatched region ID
            delegate: dataStore
        )

        await #expect {
            _ = try await self.migrator.performMigration(mismatchedParams, apiService: self.restService)
        } throws: { error in
            guard case DataMigrationError.invalidAPIService = error else { return false }
            return true
        }
    }

    @Test func `Migration throws noDataToMigrate when defaults have no legacy data`() async throws {
        let suiteName = "DataMigrator_Tests.empty.\(UUID().uuidString)"
        let cleanDefaults = buildUserDefaults(suiteName: suiteName)
        defer { cleanDefaults.removePersistentDomain(forName: suiteName) }

        let emptyMigrator = DataMigrator(userDefaults: cleanDefaults)

        #expect(!emptyMigrator.hasDataToMigrate)
        #expect(!emptyMigrator.shouldPerformMigration)

        await #expect {
            _ = try await emptyMigrator.performMigration(self.migrationParameters, apiService: self.restService)
        } throws: { error in
            guard case DataMigrationError.noDataToMigrate = error else { return false }
            return true
        }
    }

    @Test func `Migration throws noMigrationPending when migration not pending and forceMigration is false`() async throws {
        // `isMigrationPending` is still true from the registered default here, so
        // this first run would proceed without `forceMigration` too.
        let forcedParams = DataMigrator.MigrationParameters(
            forceMigration: true,
            regionIdentifier: pugetSoundRegionIdentifier,
            delegate: dataStore
        )
        let report = try await self.migrator.performMigration(forcedParams, apiService: self.restService)
        #expect(report.isFinished)

        // Successful migration clears isMigrationPending
        #expect(!migrator.isMigrationPending)
        #expect(!migrator.shouldPerformMigration)

        let unforcedParams = DataMigrator.MigrationParameters(
            forceMigration: false,
            regionIdentifier: pugetSoundRegionIdentifier,
            delegate: dataStore
        )

        await #expect {
            _ = try await self.migrator.performMigration(unforcedParams, apiService: self.restService)
        } throws: { error in
            guard case DataMigrationError.noMigrationPending = error else { return false }
            return true
        }

        // With the flag cleared, `forceMigration` still proceeds.
        let forcedAgain = try await self.migrator.performMigration(forcedParams, apiService: self.restService)
        #expect(forcedAgain.isFinished)
    }

    @Test func `Interrupted migration resumes from checkpoint without duplicating items or touching UserDefaults.standard`() async throws {
        // First run fails critically mid-way (after userID & region already checkpointed)
        let failingLoader = MockDataLoader(testName: "\(name)-failing")
        stubRegions(dataLoader: failingLoader)
        stubAgenciesWithCoverage(dataLoader: failingLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: failingLoader)
        failingLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.notConnectedToInternet)) {
            $0.url?.path.contains("/where/stop/") == true || $0.url?.path.contains("arrivals-and-departures-for-stop") == true
        })

        let failingService = buildRESTService(dataLoader: failingLoader)
        await #expect(throws: URLError.self) {
            _ = try await self.migrator.performMigration(self.migrationParameters, apiService: failingService)
        }

        #expect(migrator.isMigrationPending)
        #expect(migrator.hasCheckpoint)
        #expect(dataStore.userID == "B72C5F1A-B8E5-4FB3-A857-CAC6EAC86DE0")
        #expect(dataStore.region?.identifier == pugetSoundRegionIdentifier)

        let countingStore = CountingDelegate()
        let resumeParams = DataMigrator.MigrationParameters(
            forceMigration: false,
            regionIdentifier: pugetSoundRegionIdentifier,
            delegate: countingStore
        )

        let resumed = try await self.migrator.performMigration(resumeParams, apiService: self.restService)
        #expect(resumed.isFinished)
        #expect(!migrator.isMigrationPending)
        #expect(!migrator.hasCheckpoint)

        // Checkpointed userID and region were skipped on resume.
        #expect(countingStore.userIDCalls == 0)
        #expect(countingStore.regionCalls == 0)
        // Remaining items were migrated cleanly once each.
        #expect(countingStore.recentStops.count == 6)
        #expect(countingStore.bookmarks.count == 5)
        #expect(UserDefaults.standard.data(forKey: "DataMigrator.checkpoint") == nil)
    }

    private final class CountingDelegate: DataMigrationDelegate {
        var userIDCalls = 0
        var regionCalls = 0
        var recentStops: [Stop] = []
        var bookmarks: [Bookmark] = []

        func migrate(userID: String) { userIDCalls += 1 }
        func migrate(region: MigrationRegion) { regionCalls += 1 }
        func migrate(recentStop: Stop) { recentStops.append(recentStop) }
        func migrate(bookmark: Bookmark, group: BookmarkGroup?) { bookmarks.append(bookmark) }
    }

    // MARK: - TestDelegate

    private class DataStore: DataMigrationDelegate {

        var userID: String?
        var region: MigrationRegion?
        var recentStops = [Stop]()
        var bookmarks = [Bookmark]()

        private var groupsInternal = Set<BookmarkGroup>()
        var bookmarkGroups: [BookmarkGroup] {
            groupsInternal.allObjects
        }

        func migrate(userID: String) {
            self.userID = userID
        }

        func migrate(region: MigrationRegion) {
            self.region = region
        }

        func migrate(recentStop: Stop) {
            recentStops.append(recentStop)
        }

        func migrate(bookmark: Bookmark, group: BookmarkGroup?) {
            bookmark.groupID = group?.id
            bookmarks.append(bookmark)
            if let group = group {
                groupsInternal.insert(group)
            }
        }
    }
}
