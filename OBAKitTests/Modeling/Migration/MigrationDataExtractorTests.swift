//
//  MigrationDataExtractorTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class MigrationDataExtractorTests: OBATestCase {

    private var extractor: MigrationDataExtractor!

    override init() async throws {
        try await super.init()

        // Load user defaults from the plist fixture
        let testValues = try #require(Dictionary(plistPath: Fixtures.path(to: "migration_test_preferences.plist")))
        for (k, v) in testValues {
            userDefaults.set(v, forKey: k)
        }

        extractor = MigrationDataExtractor(defaults: userDefaults)
    }

    // MARK: - hasDataToMigrate Tests

    @Test func `Has data returns true when legacy data exists`() {
        #expect(extractor.hasDataToMigrate == true)
    }

    @Test func `Has data returns false when no legacy data exists`() {
        let cleanDefaults = UserDefaults(suiteName: "MigrationDataExtractorTests.clean.\(UUID().uuidString)")!
        defer { cleanDefaults.removePersistentDomain(forName: cleanDefaults.persistentDomainNames.first!) }

        let cleanExtractor = MigrationDataExtractor(defaults: cleanDefaults)
        #expect(cleanExtractor.hasDataToMigrate == false)
    }

    // MARK: - oldUserID Tests

    @Test func `Old user ID extracts correctly`() {
        #expect(extractor.oldUserID == "B72C5F1A-B8E5-4FB3-A857-CAC6EAC86DE0")
    }

    @Test func `Old user ID returns nil when not present`() {
        let cleanDefaults = UserDefaults(suiteName: "MigrationDataExtractorTests.noUserID.\(UUID().uuidString)")!
        defer { cleanDefaults.removePersistentDomain(forName: cleanDefaults.persistentDomainNames.first!) }

        let cleanExtractor = MigrationDataExtractor(defaults: cleanDefaults)
        #expect(cleanExtractor.oldUserID == nil)
    }

    // MARK: - extractRegion Tests

    @Test func `Extract region returns correct region`() {
        let region = try #require(extractor.extractRegion())

        #expect(region.name == "Puget Sound")
        #expect(region.identifier == 1)
    }

    @Test func `Extract region returns nil when not present`() {
        let cleanDefaults = UserDefaults(suiteName: "MigrationDataExtractorTests.noRegion.\(UUID().uuidString)")!
        defer { cleanDefaults.removePersistentDomain(forName: cleanDefaults.persistentDomainNames.first!) }

        let cleanExtractor = MigrationDataExtractor(defaults: cleanDefaults)
        #expect(cleanExtractor.extractRegion() == nil)
    }

    // MARK: - extractRecentStops Tests

    @Test func `Extract recent stops returns all stops`() {
        let recentStops = try #require(extractor.extractRecentStops())

        #expect(recentStops.count == 6)

        // Verify first stop (most recent)
        let firstStop = recentStops[0]
        #expect(firstStop.title == "Westlake Station - Bay A")
        #expect(firstStop.stopID == "1_29320")
        #expect(firstStop.coordinate.latitude == 47.6097)
        #expect(firstStop.coordinate.longitude == -122.3331)

        // Verify last stop (oldest)
        let lastStop = recentStops[5]
        #expect(lastStop.title == "Capitol Hill Link Station")
        #expect(lastStop.stopID == "1_99610")
    }

    @Test func `Extract recent stops returns nil when not present`() {
        let cleanDefaults = UserDefaults(suiteName: "MigrationDataExtractorTests.noRecent.\(UUID().uuidString)")!
        defer { cleanDefaults.removePersistentDomain(forName: cleanDefaults.persistentDomainNames.first!) }

        let cleanExtractor = MigrationDataExtractor(defaults: cleanDefaults)
        #expect(cleanExtractor.extractRecentStops() == nil)
    }

    @Test func `Recent stops are ordered most recent first`() {
        let recentStops = try #require(extractor.extractRecentStops())

        for i in 1..<recentStops.count {
            // The fixture stores them in reverse chronological order
            #expect(recentStops[i-1].stopID > recentStops[i].stopID)
        }
    }

    // MARK: - extractBookmarks Tests

    @Test func `Extract bookmarks returns loose bookmarks`() {
        let bookmarks = try #require(extractor.extractBookmarks())

        #expect(bookmarks.count == 2)

        let bm1 = bookmarks[0]
        #expect(bm1.name == "CHS Light Rail")
        #expect(bm1.stopID == "1_99610")
        #expect(bm1.routeShortName == "Link")
        #expect(bm1.tripHeadsign == "Beacon Hill")
        #expect(bm1.routeID == "40_100479")

        let bm2 = bookmarks[1]
        #expect(bm2.name == "Work - 10")
        #expect(bm2.stopID == "1_11370")
        #expect(bm2.routeShortName == "10")
        #expect(bm2.tripHeadsign == "Downtown Seattle")
        #expect(bm2.routeID == "1_100002")
    }

    @Test func `Extract bookmarks returns nil when not present`() {
        let cleanDefaults = UserDefaults(suiteName: "MigrationDataExtractorTests.noBookmarks.\(UUID().uuidString)")!
        defer { cleanDefaults.removePersistentDomain(forName: cleanDefaults.persistentDomainNames.first!) }

        let cleanExtractor = MigrationDataExtractor(defaults: cleanDefaults)
        #expect(cleanExtractor.extractBookmarks() == nil)
    }

    // MARK: - extractBookmarkGroups Tests

    @Test func `Extract bookmark groups returns all groups`() {
        let groups = try #require(extractor.extractBookmarkGroups())

        #expect(groups.count == 4)

        // Group 0: Untitled (empty)
        let untitledGroup = groups[0]
        #expect(untitledGroup.name == nil)
        #expect(untitledGroup.bookmarks.count == 0)
        #expect(untitledGroup.todayScreenVisible == false)
        #expect(untitledGroup.open == true)
        #expect(untitledGroup.uuid == "00000000-0000-0000-0000-000000000000")
        #expect(untitledGroup.sortOrder == 0)

        // Group 1: Work
        let workGroup = groups[1]
        #expect(workGroup.name == "Work")
        #expect(workGroup.bookmarks.count == 1)
        #expect(workGroup.todayScreenVisible == false)
        #expect(workGroup.open == true)
        #expect(workGroup.uuid == "E87AFBD5-6B61-4916-947F-458476ACBF98")
        #expect(workGroup.sortOrder == 1)

        let workBm = workGroup.bookmarks[0]
        #expect(workBm.name == "10 to Work")
        #expect(workBm.stopID == "1_11370")
        #expect(workBm.routeShortName == "10")
        #expect(workBm.tripHeadsign == "Downtown Seattle")
        #expect(workBm.routeID == "1_100002")

        // Group 2: Home
        let homeGroup = groups[2]
        #expect(homeGroup.name == "Home")
        #expect(homeGroup.bookmarks.count == 1)
        #expect(homeGroup.todayScreenVisible == false)
        #expect(homeGroup.open == true)
        #expect(homeGroup.uuid == "C8AD00F0-8C30-48B1-B194-E5167E45C80E")
        #expect(homeGroup.sortOrder == 2)

        // Group 3: Mika
        let mikaGroup = groups[3]
        #expect(mikaGroup.name == "Mika")
        #expect(mikaGroup.bookmarks.count == 2)
        #expect(mikaGroup.todayScreenVisible == false)
        #expect(mikaGroup.open == true)
        #expect(mikaGroup.uuid == "7CFB03E7-8C74-4CF6-A415-B1EEE7259812")
        #expect(mikaGroup.sortOrder == 3)
    }

    @Test func `Extract bookmark groups returns nil when not present`() {
        let cleanDefaults = UserDefaults(suiteName: "MigrationDataExtractorTests.noGroups.\(UUID().uuidString)")!
        defer { cleanDefaults.removePersistentDomain(forName: cleanDefaults.persistentDomainNames.first!) }

        let cleanExtractor = MigrationDataExtractor(defaults: cleanDefaults)
        #expect(cleanExtractor.extractBookmarkGroups() == nil)
    }

    // MARK: - MigrationBookmark isStopBookmark Tests

    @Test func `MigrationBookmark isStopBookmark true when routeShortName is nil`() {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Stop Only", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        #expect(bookmark.isStopBookmark == true)
    }

    @Test func `MigrationBookmark isStopBookmark true when tripHeadsign is nil`() {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Route Only", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode("10", forKey: "routeShortName")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        #expect(bookmark.isStopBookmark == true)
    }

    @Test func `MigrationBookmark isStopBookmark false when both routeShortName and tripHeadsign present`() {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Trip Bookmark", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode("10", forKey: "routeShortName")
        archiver.encode("Downtown", forKey: "tripHeadsign")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        #expect(bookmark.isStopBookmark == false)
    }

    // MARK: - MigrationBookmarkGroup Tests

    @Test func `MigrationBookmarkGroup decodes with correct todayScreenVisible`() {
        // todayScreenVisible is derived from bookmarkGroupType == 1
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Group", forKey: "name")
        archiver.encode("TEST-UUID-1234", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType") // 1 = today screen visible
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        #expect(group.todayScreenVisible == true)
    }

    @Test func `MigrationBookmarkGroup decodes with todayScreenVisible false when bookmarkGroupType != 1`() {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Group", forKey: "name")
        archiver.encode("TEST-UUID-1234", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(0, forKey: "bookmarkGroupType") // 0 = not today screen visible
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        #expect(group.todayScreenVisible == false)
    }

    // MARK: - MigrationRecentStop Tests

    @Test func `MigrationRecentStop decodes coordinate correctly`() {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Stop", forKey: "title")
        archiver.encode("Subtitle", forKey: "subtitle")
        archiver.encode("1_12345", forKey: "stopID")
        archiver.encode(47.6062, forKey: "latitude")
        archiver.encode(-122.3321, forKey: "longitude")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationRecentStop

        #expect(stop.title == "Test Stop")
        #expect(stop.subtitle == "Subtitle")
        #expect(stop.stopID == "1_12345")
        #expect(stop.coordinate.latitude == 47.6062)
        #expect(stop.coordinate.longitude == -122.3321)
    }

    @Test func `MigrationRecentStop returns nil when latitude missing`() {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Stop", forKey: "title")
        archiver.encode("Subtitle", forKey: "subtitle")
        archiver.encode("1_12345", forKey: "stopID")
        archiver.encode(-122.3321, forKey: "longitude")
        // Missing latitude
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRecentStop

        #expect(stop == nil)
    }

    // MARK: - Edge Cases

    @Test func `Extract handles empty bookmark arrays gracefully`() {
        let defaults = UserDefaults(suiteName: "MigrationDataExtractorTests.emptyBookmarks.\(UUID().uuidString)")!
        defaults.set("B72C5F1A-B8E5-4FB3-A857-CAC6EAC86DE0", forKey: "OBAUserID")
        defaults.set(1, forKey: "OBACurrentRegionIdentifier")
        defaults.set("Puget Sound", forKey: "OBACurrentRegionName")

        let emptyExtractor = MigrationDataExtractor(defaults: defaults)
        let bookmarks = emptyExtractor.extractBookmarks()
        let groups = emptyExtractor.extractBookmarkGroups()

        #expect(bookmarks == nil || bookmarks?.isEmpty == true)
        #expect(groups == nil || groups?.isEmpty == true)
    }

    @Test func `Extract handles corrupted data gracefully`() {
        let defaults = UserDefaults(suiteName: "MigrationDataExtractorTests.corrupted.\(UUID().uuidString)")!
        defaults.set("not-a-valid-plist", forKey: "OBABookmarks")
        defaults.set("not-a-valid-plist", forKey: "OBABookmarkGroups")
        defaults.set("not-a-valid-plist", forKey: "OBARecentStops")

        let corruptedExtractor = MigrationDataExtractor(defaults: defaults)

        // Should not crash, should return nil or empty
        let bookmarks = corruptedExtractor.extractBookmarks()
        let groups = corruptedExtractor.extractBookmarkGroups()
        let recent = corruptedExtractor.extractRecentStops()

        #expect(bookmarks == nil || bookmarks?.isEmpty == true)
        #expect(groups == nil || groups?.isEmpty == true)
        #expect(recent == nil || recent?.isEmpty == true)
    }
}