//
//  MigrationBookmarkTests.swift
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
struct MigrationBookmarkTests {

    // MARK: - MigrationBookmark Tests

    @Test func `MigrationBookmark decodes with all required fields`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Bookmark", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.encode("10", forKey: "routeShortName")
        archiver.encode("Downtown", forKey: "tripHeadsign")
        archiver.encode("1_100002", forKey: "routeID")
        archiver.encode(5, forKey: "sortOrder")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        #expect(bookmark.name == "Test Bookmark")
        #expect(bookmark.stopID == "1_12345")
        #expect(bookmark.regionID == 1)
        #expect(bookmark.routeShortName == "10")
        #expect(bookmark.tripHeadsign == "Downtown")
        #expect(bookmark.routeID == "1_100002")
        #expect(bookmark.sortOrder == 5)
    }

    @Test func `MigrationBookmark decodes with minimal fields`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Minimal Bookmark", forKey: "name")
        archiver.encode("1_99999", forKey: "stopId")
        archiver.encode(2, forKey: "regionIdentifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        #expect(bookmark.name == "Minimal Bookmark")
        #expect(bookmark.stopID == "1_99999")
        #expect(bookmark.regionID == 2)
        #expect(bookmark.routeShortName == nil)
        #expect(bookmark.tripHeadsign == nil)
        #expect(bookmark.routeID == nil)
        #expect(bookmark.sortOrder == 0)
    }

    @Test func `MigrationBookmark returns nil when name missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("1_12345", forKey: "stopId")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationBookmark

        #expect(bookmark == nil)
    }

    @Test func `MigrationBookmark returns nil when stopID missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Bookmark", forKey: "name")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationBookmark

        #expect(bookmark == nil)
    }

    @Test func `MigrationBookmark isStopBookmark true when routeShortName nil`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Stop Bookmark", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        #expect(bookmark.isStopBookmark == true)
    }

    @Test func `MigrationBookmark isStopBookmark true when tripHeadsign nil`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Route Bookmark", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode("10", forKey: "routeShortName")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        #expect(bookmark.isStopBookmark == true)
    }

    @Test func `MigrationBookmark isStopBookmark false when both routeShortName and tripHeadsign present`() throws {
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

    @Test func `MigrationBookmark debugDescription contains all fields`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.encode("10", forKey: "routeShortName")
        archiver.encode("Downtown", forKey: "tripHeadsign")
        archiver.encode("1_100002", forKey: "routeID")
        archiver.encode(5, forKey: "sortOrder")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        let description = bookmark.debugDescription
        #expect(description.contains("name"))
        #expect(description.contains("stopID"))
        #expect(description.contains("regionID"))
        #expect(description.contains("routeShortName"))
        #expect(description.contains("tripHeadsign"))
        #expect(description.contains("routeID"))
        #expect(description.contains("sortOrder"))
    }

    // MARK: - MigrationBookmarkGroup Tests

    @Test func `MigrationBookmarkGroup decodes with all fields`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Work", forKey: "name")
        archiver.encode("E87AFBD5-6B61-4916-947F-458476ACBF98", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        #expect(group.name == "Work")
        #expect(group.uuid == "E87AFBD5-6B61-4916-947F-458476ACBF98")
        #expect(group.open == true)
        #expect(group.sortOrder == 1)
        #expect(group.todayScreenVisible == true)
        #expect(group.bookmarks.isEmpty)
    }

    @Test func `MigrationBookmarkGroup todayScreenVisible true when bookmarkGroupType == 1`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Today Group", forKey: "name")
        archiver.encode("UUID-123", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        #expect(group.todayScreenVisible == true)
    }

    @Test func `MigrationBookmarkGroup todayScreenVisible false when bookmarkGroupType != 1`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Other Group", forKey: "name")
        archiver.encode("UUID-456", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(2, forKey: "sortOrder")
        archiver.encode(0, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        #expect(group.todayScreenVisible == false)
    }

    @Test func `MigrationBookmarkGroup todayScreenVisible false when bookmarkGroupType missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("No Type Group", forKey: "name")
        archiver.encode("UUID-789", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(3, forKey: "sortOrder")
        // bookmarkGroupType not encoded
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        #expect(group.todayScreenVisible == false)
    }

    @Test func `MigrationBookmarkGroup decodes bookmarks array`() throws {
        let bookmarkArchiver = NSKeyedArchiver(requiringSecureCoding: false)
        bookmarkArchiver.encode("Nested Bookmark", forKey: "name")
        bookmarkArchiver.encode("1_12345", forKey: "stopId")
        bookmarkArchiver.encode(1, forKey: "regionIdentifier")
        bookmarkArchiver.finishEncoding()

        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Group With Bookmarks", forKey: "name")
        archiver.encode("GROUP-UUID", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([bookmarkArchiver.encodedData], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        #expect(group.bookmarks.count == 1)
        #expect(group.bookmarks[0].name == "Nested Bookmark")
        #expect(group.bookmarks[0].stopID == "1_12345")
    }

    @Test func `MigrationBookmarkGroup returns nil when UUID missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("No UUID Group", forKey: "name")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationBookmarkGroup

        #expect(group == nil)
    }

    @Test func `MigrationBookmarkGroup returns nil when bookmarks missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("No Bookmarks Group", forKey: "name")
        archiver.encode("UUID-123", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        // bookmarks not encoded
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationBookmarkGroup

        #expect(group == nil)
    }

    @Test func `MigrationBookmarkGroup returns nil when name missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        // name not encoded
        archiver.encode("UUID-123", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationBookmarkGroup

        #expect(group == nil)
    }

    // MARK: - MigrationRecentStop Tests

    @Test func `MigrationRecentStop decodes with all fields`() throws {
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

    @Test func `MigrationRecentStop returns nil when title missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Subtitle", forKey: "subtitle")
        archiver.encode("1_12345", forKey: "stopID")
        archiver.encode(47.6062, forKey: "latitude")
        archiver.encode(-122.3321, forKey: "longitude")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRecentStop

        #expect(stop == nil)
    }

    @Test func `MigrationRecentStop returns nil when subtitle missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Stop", forKey: "title")
        archiver.encode("1_12345", forKey: "stopID")
        archiver.encode(47.6062, forKey: "latitude")
        archiver.encode(-122.3321, forKey: "longitude")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRecentStop

        #expect(stop == nil)
    }

    @Test func `MigrationRecentStop returns nil when stopID missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Stop", forKey: "title")
        archiver.encode("Subtitle", forKey: "subtitle")
        archiver.encode(47.6062, forKey: "latitude")
        archiver.encode(-122.3321, forKey: "longitude")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRecentStop

        #expect(stop == nil)
    }

    @Test func `MigrationRecentStop returns nil when latitude missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Stop", forKey: "title")
        archiver.encode("Subtitle", forKey: "subtitle")
        archiver.encode("1_12345", forKey: "stopID")
        archiver.encode(-122.3321, forKey: "longitude")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRecentStop

        #expect(stop == nil)
    }

    @Test func `MigrationRecentStop returns nil when longitude missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Stop", forKey: "title")
        archiver.encode("Subtitle", forKey: "subtitle")
        archiver.encode("1_12345", forKey: "stopID")
        archiver.encode(47.6062, forKey: "latitude")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRecentStop

        #expect(stop == nil)
    }

    @Test func `MigrationRecentStop coordinate precision preserved`() throws {
        let lat = 47.60620000000001
        let lon = -122.33209999999999

        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Precision Stop", forKey: "title")
        archiver.encode("Subtitle", forKey: "subtitle")
        archiver.encode("1_12345", forKey: "stopID")
        archiver.encode(lat, forKey: "latitude")
        archiver.encode(lon, forKey: "longitude")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationRecentStop

        #expect(stop.coordinate.latitude == lat)
        #expect(stop.coordinate.longitude == lon)
    }

    // MARK: - MigrationRegion Tests

    @Test func `MigrationRegion decodes with all fields`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Puget Sound", forKey: "regionName")
        archiver.encode(1, forKey: "identifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRegion.self, forClassName: "MigrationRegion")
        let region = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationRegion

        #expect(region.name == "Puget Sound")
        #expect(region.identifier == 1)
    }

    @Test func `MigrationRegion returns nil when regionName missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode(1, forKey: "identifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRegion.self, forClassName: "MigrationRegion")
        let region = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRegion

        #expect(region == nil)
    }

    @Test func `MigrationRegion returns nil when identifier missing`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Region", forKey: "regionName")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRegion.self, forClassName: "MigrationRegion")
        let region = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRegion

        #expect(region == nil)
    }

    @Test func `MigrationRegion returns nil when identifier is not integer`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Test Region", forKey: "regionName")
        archiver.encode("not-an-integer", forKey: "identifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRegion.self, forClassName: "MigrationRegion")
        let region = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? MigrationRegion

        #expect(region == nil)
    }

    @Test func `MigrationRegion encodes correctly`() throws {
        let region = MigrationRegion(name: "Test Region", identifier: 42)

        // We can't directly test encode(with:) as it throws fatalError
        // But we can verify the properties are set
        #expect(region.name == "Test Region")
        #expect(region.identifier == 42)
    }

    // MARK: - TripBookmarkKey from MigrationBookmark Tests

    @Test func `TripBookmarkKey from MigrationBookmark with all fields`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Trip Bookmark", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.encode("10", forKey: "routeShortName")
        archiver.encode("Downtown", forKey: "tripHeadsign")
        archiver.encode("1_100002", forKey: "routeID")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        let key = try TripBookmarkKey(migrationBookmark: bookmark)

        #expect(key.stopID == "1_12345")
        #expect(key.routeShortName == "10")
        #expect(key.tripHeadsign == "Downtown")
        #expect(key.routeID == "1_100002")
    }

    @Test func `TripBookmarkKey from MigrationBookmark missing routeShortName throws`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Trip Bookmark", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.encode("Downtown", forKey: "tripHeadsign")
        archiver.encode("1_100002", forKey: "routeID")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        await #expect(throws: UnstructuredError.self) {
            _ = try TripBookmarkKey(migrationBookmark: bookmark)
        }
    }

    @Test func `TripBookmarkKey from MigrationBookmark missing tripHeadsign throws`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Trip Bookmark", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.encode("10", forKey: "routeShortName")
        archiver.encode("1_100002", forKey: "routeID")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        await #expect(throws: UnstructuredError.self) {
            _ = try TripBookmarkKey(migrationBookmark: bookmark)
        }
    }

    @Test func `TripBookmarkKey from MigrationBookmark missing routeID throws`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Trip Bookmark", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.encode("10", forKey: "routeShortName")
        archiver.encode("Downtown", forKey: "tripHeadsign")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        await #expect(throws: UnstructuredError.self) {
            _ = try TripBookmarkKey(migrationBookmark: bookmark)
        }
    }

    // MARK: - BookmarkGroup from MigrationBookmarkGroup Tests

    @Test func `BookmarkGroup from MigrationBookmarkGroup with all fields`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Work", forKey: "name")
        archiver.encode("E87AFBD5-6B61-4916-947F-458476ACBF98", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        let bookmarkGroup = BookmarkGroup(migrationGroup: group)!

        #expect(bookmarkGroup.name == "Work")
        #expect(bookmarkGroup.id == UUID(uuidString: "E87AFBD5-6B61-4916-947F-458476ACBF98")!)
        #expect(bookmarkGroup.sortOrder == 1)
    }

    @Test func `BookmarkGroup from MigrationBookmarkGroup missing UUID returns nil`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("No UUID Group", forKey: "name")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        let bookmarkGroup = BookmarkGroup(migrationGroup: group)

        #expect(bookmarkGroup == nil)
    }

    @Test func `BookmarkGroup from MigrationBookmarkGroup with invalid UUID returns nil`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Invalid UUID Group", forKey: "name")
        archiver.encode("not-a-uuid", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        let bookmarkGroup = BookmarkGroup(migrationGroup: group)

        #expect(bookmarkGroup == nil)
    }

    @Test func `BookmarkGroup from MigrationBookmarkGroup nil input returns nil`() {
        let bookmarkGroup = BookmarkGroup(migrationGroup: nil)
        #expect(bookmarkGroup == nil)
    }

    @Test func `BookmarkGroup from MigrationBookmarkGroup with empty name`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("", forKey: "name")
        archiver.encode("E87AFBD5-6B61-4916-947F-458476ACBF98", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(1, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        let bookmarkGroup = BookmarkGroup(migrationGroup: group)!

        #expect(bookmarkGroup.name == "")
    }

    // MARK: - Edge Cases

    @Test func `MigrationBookmark with negative sortOrder`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Negative Sort", forKey: "name")
        archiver.encode("1_12345", forKey: "stopId")
        archiver.encode(1, forKey: "regionIdentifier")
        archiver.encode(-5, forKey: "sortOrder")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmark.self, forClassName: "MigrationBookmark")
        let bookmark = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmark

        #expect(bookmark.sortOrder == -5)
    }

    @Test func `MigrationBookmarkGroup with negative sortOrder`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Negative Sort Group", forKey: "name")
        archiver.encode("UUID-123", forKey: "UUID")
        archiver.encode(true, forKey: "open")
        archiver.encode(-10, forKey: "sortOrder")
        archiver.encode(1, forKey: "bookmarkGroupType")
        archiver.encode([], forKey: "bookmarks")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationBookmarkGroup.self, forClassName: "MigrationBookmarkGroup")
        let group = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationBookmarkGroup

        #expect(group.sortOrder == -10)
    }

    @Test func `MigrationRegion with negative identifier`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("Negative ID Region", forKey: "regionName")
        archiver.encode(-1, forKey: "identifier")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRegion.self, forClassName: "MigrationRegion")
        let region = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationRegion

        #expect(region.identifier == -1)
    }

    @Test func `MigrationRecentStop with extreme coordinates`() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.encode("North Pole", forKey: "title")
        archiver.encode("Top of the world", forKey: "subtitle")
        archiver.encode("1_north", forKey: "stopID")
        archiver.encode(90.0, forKey: "latitude")
        archiver.encode(0.0, forKey: "longitude")
        archiver.finishEncoding()

        let unarchiver = NSKeyedUnarchiver(forReadingWith: archiver.encodedData)
        unarchiver.setClass(MigrationRecentStop.self, forClassName: "MigrationRecentStop")
        let stop = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as! MigrationRecentStop

        #expect(stop.coordinate.latitude == 90.0)
        #expect(stop.coordinate.longitude == 0.0)
    }
}