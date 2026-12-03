//
//  UserDataStoreTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import CoreLocation
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_try type_name

@Suite(.serialized)
final class UserDefaultsStore_BookmarksTests: OBATestCase {
    var userDefaultsStore: UserDefaultsStore!
    var stops: [Stop]!

    override init() async throws {
        try await super.init()

        userDefaultsStore = UserDefaultsStore(userDefaults: userDefaults)
        stops = try! Fixtures.loadSomeStops()
    }

    // MARK: - Bookmark Groups

    @Test func `Bookmark groups round tripping`() {
        let group = BookmarkGroup(name: "Group!", sortOrder: 0)

        #expect(self.userDefaultsStore.bookmarkGroups == [])
        userDefaultsStore.upsert(bookmarkGroup: group)
        #expect(self.userDefaultsStore.bookmarkGroups == [group])
    }

    @Test func `Bookmark groups add duplicate`() {
        let group = BookmarkGroup(name: "Group!", sortOrder: 0)

        userDefaultsStore.upsert(bookmarkGroup: group)
        userDefaultsStore.upsert(bookmarkGroup: group)
        #expect(self.userDefaultsStore.bookmarkGroups == [group])
    }

    @Test func `Bookmark groups delete`() {
        let group = BookmarkGroup(name: "Group!", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)
        userDefaultsStore.deleteGroup(group)
        #expect(self.userDefaultsStore.bookmarkGroups == [])
    }

    @Test func `Bookmark groups delete by ID`() {
        let group = BookmarkGroup(name: "Group!", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)
        userDefaultsStore.deleteGroup(id: group.id)
        #expect(self.userDefaultsStore.bookmarkGroups == [])
    }

    @Test func `Bookmark groups delete nonexistent`() {
        let group = BookmarkGroup(name: "Group!", sortOrder: 1)
        let group2 = BookmarkGroup(name: "Group!", sortOrder: 2)
        userDefaultsStore.upsert(bookmarkGroup: group)
        userDefaultsStore.deleteGroup(group2)
        #expect(self.userDefaultsStore.bookmarkGroups == [group])
    }

    @Test func `Bookmark groups find by ID`() {
        let group = BookmarkGroup(name: "Group!", sortOrder: 1)
        userDefaultsStore.upsert(bookmarkGroup: group)

        let group2 = BookmarkGroup(name: "Group!", sortOrder: 2)
        userDefaultsStore.upsert(bookmarkGroup: group2)

        let found = userDefaultsStore.findGroup(id: group.id)
        #expect(found == group)
    }

    @Test func `Bookmark groups replacement`() {
        // Create and populate
        let keptGroup = BookmarkGroup(name: "kept", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: keptGroup)

        let renamedGroup = BookmarkGroup(name: "i will be renamed", sortOrder: 1)
        userDefaultsStore.upsert(bookmarkGroup: renamedGroup)

        let deletedGroup = BookmarkGroup(name: "deleted", sortOrder: 2)
        userDefaultsStore.upsert(bookmarkGroup: deletedGroup)

        let newGroup = BookmarkGroup(name: "i am new", sortOrder: 3)

        // Verify initial state
        #expect(self.userDefaultsStore.bookmarkGroups == [keptGroup, renamedGroup, deletedGroup])

        // Mutate
        renamedGroup.name = "i have been renamed"

        // Replace state
        userDefaultsStore.replaceBookmarkGroups(with: [keptGroup, renamedGroup, newGroup])

        // Verify new state
        #expect(self.userDefaultsStore.bookmarkGroups == [keptGroup, renamedGroup, newGroup])
        #expect(self.userDefaultsStore.findGroup(id: renamedGroup.id)!.name == "i have been renamed")
        #expect(self.userDefaultsStore.findGroup(id: deletedGroup.id) == nil)
    }

    /// Verifies that upsert and delete operations each post exactly one `.bookmarkGroupsDidChange` notification.
    @Test func `Bookmark groups notification posting count`() {
        let notificationCount = SendableBox(0)
        let token = NotificationCenter.default.addObserver(
            forName: .bookmarkGroupsDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in
            notificationCount.value += 1
        }
        defer {
            NotificationCenter.default.removeObserver(token)
        }

        var group = BookmarkGroup(name: "Test Group", sortOrder: 0)

        // Insert new group
        userDefaultsStore.upsert(bookmarkGroup: group)
        #expect(notificationCount.value == 1)

        // Update existing group
        group.name = "Updated Group"
        userDefaultsStore.upsert(bookmarkGroup: group)
        #expect(notificationCount.value == 2)

        // Delete existing group
        userDefaultsStore.deleteGroup(group)
        #expect(notificationCount.value == 3)
    }

    // MARK: - Bookmarks

    @Test func `Bookmarks retrieval not in group`() {
        let group = BookmarkGroup(name: "Group!", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)

        let stop = stops[0]

        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark, to: group, index: .max)

        let bookmark2 = Bookmark(name: "My Bookmark 2", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark2)

        #expect(self.userDefaultsStore.bookmarksInGroup(nil) == [bookmark2])
    }

    @Test func `Bookmarks retrieval in group`() {
        let group = BookmarkGroup(name: "Group!", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)

        let stop = stops[0]

        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark, to: group)

        let bookmark2 = Bookmark(name: "My Bookmark 2", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark2)

        #expect(self.userDefaultsStore.bookmarksInGroup(group) == [bookmark])
    }

    @Test func `Bookmarks property round tripping`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark)
        #expect(self.userDefaultsStore.bookmarks == [bookmark])
    }

    // MARK: - Pinning

    /// `bookmarks` is computed over `UserDefaults` — its getter decodes fresh
    /// instances — so a pin only sticks if the store writes the array back.
    @Test func `Set pinned persists through the store`() {
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bookmark)
        #expect(self.userDefaultsStore.bookmarks.first?.isPinned == false)

        userDefaultsStore.setPinned(true, for: bookmark)
        #expect(self.userDefaultsStore.bookmarks.first?.isPinned == true)
        // The caller's own instance is updated too, so a held reference doesn't
        // read stale.
        #expect(bookmark.isPinned)

        userDefaultsStore.setPinned(false, for: bookmark)
        #expect(self.userDefaultsStore.bookmarks.first?.isPinned == false)
        #expect(bookmark.isPinned == false)
    }

    /// Pinning must not disturb the user's manual ordering. Routing the write
    /// through `add(_:to:)` would have re-appended the bookmark and renumbered
    /// `sortOrder`, silently moving it to the bottom of its group.
    @Test func `Set pinned leaves sort order and group membership alone`() {
        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        let first = Bookmark(name: "First", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        let second = Bookmark(name: "Second", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[1])
        userDefaultsStore.add(first, to: group)
        userDefaultsStore.add(second, to: group)

        let orderBefore = userDefaultsStore.bookmarksInGroup(group).map { ($0.id, $0.sortOrder) }

        userDefaultsStore.setPinned(true, for: first)

        let orderAfter = userDefaultsStore.bookmarksInGroup(group).map { ($0.id, $0.sortOrder) }
        #expect(orderBefore.map(\.0) == orderAfter.map(\.0))
        #expect(orderBefore.map(\.1) == orderAfter.map(\.1))
        #expect(self.userDefaultsStore.findBookmark(id: first.id)?.groupID == group.id)
    }

    /// Consumers refresh off `.bookmarksDidChange`, so the toggle has to post it.
    @Test func `Set pinned posts bookmarksDidChange`() async {
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bookmark)

        await confirmation("bookmarksDidChange posted") { posted in
            let token = NotificationCenter.default.addObserver(
                forName: .bookmarksDidChange,
                object: userDefaultsStore,
                queue: nil
            ) { _ in posted() }
            defer { NotificationCenter.default.removeObserver(token) }

            userDefaultsStore.setPinned(true, for: bookmark)
        }
    }

    /// An edit saved with `update(_:)` keeps the bookmark where it was;
    /// `add(_:to:)` would have moved it to the bottom of its group.
    @Test func `Update saves edits without moving the bookmark`() {
        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        let first = Bookmark(name: "First", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        let second = Bookmark(name: "Second", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[1])
        userDefaultsStore.add(first, to: group)
        userDefaultsStore.add(second, to: group)

        let edited = userDefaultsStore.findBookmark(id: first.id)!
        edited.name = "Renamed"
        edited.isFavorite = false
        userDefaultsStore.update(edited)

        let stored = userDefaultsStore.bookmarksInGroup(group)
        #expect(stored.map(\.name) == ["Renamed", "Second"])
        #expect(stored.map(\.sortOrder) == [0, 1])
        #expect(stored.first?.isFavorite == false)
    }

    @Test func `Update ignores a bookmark that isn't stored`() {
        let stray = Bookmark(name: "Stray", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])

        userDefaultsStore.update(stray)

        #expect(self.userDefaultsStore.bookmarks.isEmpty)
    }

    /// Thread-safe flag — notification delivery isn't actor-isolated.
    private final class NotifiedFlag {
        private let lock = NSLock()
        nonisolated(unsafe) private(set) var value = false

        nonisolated func set() {
            lock.lock()
            defer { lock.unlock() }
            value = true
        }
    }

    /// A no-op toggle shouldn't churn storage or wake every listener.
    @Test func `Set pinned to the current value does nothing`() {
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bookmark)

        let notified = NotifiedFlag()
        let token = NotificationCenter.default.addObserver(
            forName: .bookmarksDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in notified.set() }
        defer { NotificationCenter.default.removeObserver(token) }

        userDefaultsStore.setPinned(false, for: bookmark)

        #expect(notified.value == false)
    }

    /// A bookmark that was never added has nothing to update.
    @Test func `Set pinned on an unknown bookmark is a no-op`() {
        let stranger = Bookmark(name: "Not Stored", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])

        userDefaultsStore.setPinned(true, for: stranger)

        #expect(self.userDefaultsStore.bookmarks.isEmpty)
        #expect(stranger.isPinned == false)
    }

    @Test func `Bookmark find by ID`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark)
        #expect(self.userDefaultsStore.findBookmark(id: bookmark.id) == bookmark)
    }

    @Test func `Bookmark find by stop ID`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark)
        #expect(self.userDefaultsStore.findBookmark(stopID: stop.id) == bookmark)
    }

    @Test func `Bookmark find no match`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark)
        #expect(self.userDefaultsStore.findBookmark(id: UUID()) == nil)
    }

    @Test func `Bookmark add to group group unregistered`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        let group = BookmarkGroup(name: "My Group", sortOrder: 0)
        userDefaultsStore.add(bookmark, to: group)

        #expect(self.userDefaultsStore.bookmarkGroups == [group])
        #expect(self.userDefaultsStore.bookmarks == [bookmark])
        #expect(self.userDefaultsStore.bookmarksInGroup(group) == [bookmark])
    }

    @Test func `Bookmark change group`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)

        let group = BookmarkGroup(name: "My Group", sortOrder: 0)
        userDefaultsStore.add(bookmark, to: group)

        let group2 = BookmarkGroup(name: "New Group", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group2)

        userDefaultsStore.add(bookmark, to: group2)

        #expect(self.userDefaultsStore.bookmarkGroups == [group, group2])
        #expect(self.userDefaultsStore.bookmarks.first!.id == bookmark.id)
        #expect(self.userDefaultsStore.bookmarksInGroup(group) == [])
        #expect(self.userDefaultsStore.bookmarksInGroup(group2).first!.id == bookmark.id)
    }

    @Test func `Bookmark remove from group`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)

        let group = BookmarkGroup(name: "My Group", sortOrder: 0)
        userDefaultsStore.add(bookmark, to: group)

        userDefaultsStore.add(bookmark, to: nil)

        #expect(self.userDefaultsStore.bookmarkGroups == [group])
        #expect(self.userDefaultsStore.bookmarks.first!.id == bookmark.id)
        #expect(self.userDefaultsStore.bookmarksInGroup(group) == [])
    }

    @Test func `Bookmark add to group group registered`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        let group = BookmarkGroup(name: "My Group", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)
        userDefaultsStore.add(bookmark, to: group)

        #expect(self.userDefaultsStore.bookmarkGroups == [group])
        #expect(self.userDefaultsStore.bookmarks == [bookmark])
        #expect(self.userDefaultsStore.bookmarksInGroup(group) == [bookmark])
    }

    @Test func `Bookmark add duplicate`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)

        userDefaultsStore.add(bookmark)
        userDefaultsStore.add(bookmark)

        #expect(self.userDefaultsStore.bookmarks == [bookmark])
    }

    @Test func `Bookmark delete`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)

        userDefaultsStore.add(bookmark)
        userDefaultsStore.delete(bookmark: bookmark)

        #expect(self.userDefaultsStore.bookmarks == [])
    }

    @Test func `Bookmark delete nonexistent`() {
        let stop = stops[0]
        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        let bookmark2 = Bookmark(name: "My Bookmark 2", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)

        userDefaultsStore.add(bookmark)
        userDefaultsStore.delete(bookmark: bookmark2)

        #expect(self.userDefaultsStore.bookmarks == [bookmark])
    }

    @Test func `Bookmark add existing record`() {
        let stop = stops[0]

        let bookmark = Bookmark(name: "My Bookmark", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark)
        bookmark.name = "Changed Name"
        userDefaultsStore.add(bookmark)

        #expect(self.userDefaultsStore.bookmarks.count == 1)
        #expect(self.userDefaultsStore.bookmarks.first!.name == "Changed Name")
    }

    // MARK: - Bookmark Sort Order

    @Test func `Bookmark sort order no group`() {
        let stop = stops[0]

        var bookmark0 = Bookmark(name: "Bookmark 0", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark0)

        bookmark0 = userDefaultsStore.findBookmark(id: bookmark0.id)!
        #expect(bookmark0.sortOrder == 0)

        var bookmark1 = Bookmark(name: "Bookmark 1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark1)

        bookmark1 = userDefaultsStore.findBookmark(id: bookmark1.id)!
        #expect(bookmark1.sortOrder == 1)

        var newBookmark1 = Bookmark(name: "New Bookmark 1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(newBookmark1, to: nil, index: 1)

        newBookmark1 = userDefaultsStore.findBookmark(id: newBookmark1.id)!
        #expect(newBookmark1.sortOrder == 1)

        bookmark1 = userDefaultsStore.findBookmark(id: bookmark1.id)!
        #expect(bookmark1.sortOrder == 2)

        let ids = userDefaultsStore.bookmarks.map {$0.id}
        #expect(ids == [bookmark0.id, newBookmark1.id, bookmark1.id])

        userDefaultsStore.delete(bookmark: bookmark0)

        newBookmark1 = userDefaultsStore.findBookmark(id: newBookmark1.id)!
        #expect(newBookmark1.sortOrder == 0)

        bookmark1 = userDefaultsStore.findBookmark(id: bookmark1.id)!
        #expect(bookmark1.sortOrder == 1)
    }

    @Test func `Bookmark sort order in group`() {
        let stop = stops[0]
        let group = BookmarkGroup(name: "Group!", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)

        var bookmark0 = Bookmark(name: "Bookmark 0", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark0, to: group)

        bookmark0 = userDefaultsStore.findBookmark(id: bookmark0.id)!
        #expect(bookmark0.sortOrder == 0)

        var bookmark1 = Bookmark(name: "Bookmark 1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(bookmark1, to: group)

        bookmark1 = userDefaultsStore.findBookmark(id: bookmark1.id)!
        #expect(bookmark1.sortOrder == 1)

        var newBookmark1 = Bookmark(name: "New Bookmark 1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(newBookmark1, to: group, index: 1)

        newBookmark1 = userDefaultsStore.findBookmark(id: newBookmark1.id)!
        #expect(newBookmark1.sortOrder == 1)

        bookmark1 = userDefaultsStore.findBookmark(id: bookmark1.id)!
        #expect(bookmark1.sortOrder == 2)

        let ids = userDefaultsStore.bookmarksInGroup(group).map {$0.id}
        #expect(ids == [bookmark0.id, newBookmark1.id, bookmark1.id])

        userDefaultsStore.delete(bookmark: bookmark0)

        newBookmark1 = userDefaultsStore.findBookmark(id: newBookmark1.id)!
        #expect(newBookmark1.sortOrder == 0)

        bookmark1 = userDefaultsStore.findBookmark(id: bookmark1.id)!
        #expect(bookmark1.sortOrder == 1)
    }

    @Test func `Bookmark sort order across groups`() {
        let stop = stops[0]
        let group1 = BookmarkGroup(name: "Group 1", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group1)

        let group2 = BookmarkGroup(name: "Group 2", sortOrder: 1)
        userDefaultsStore.upsert(bookmarkGroup: group2)

        let g1b1 = Bookmark(name: "Group 1/Bookmark 1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(g1b1, to: group1)

        let g1b2 = Bookmark(name: "Group 1/Bookmark 2", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(g1b2, to: group1)
        #expect(g1b2.groupID != nil)
        #expect(g1b2.groupID == group1.id)

        let g1b3 = Bookmark(name: "Group 1/Bookmark 3", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        userDefaultsStore.add(g1b3, to: group1)

        #expect(g1b1.sortOrder == 0)
        #expect(g1b2.sortOrder == 1)
        #expect(g1b3.sortOrder == 2)

        userDefaultsStore.add(g1b2, to: group2)

        #expect(self.userDefaultsStore.findBookmark(id: g1b1.id)!.sortOrder == 0)
        #expect(self.userDefaultsStore.findBookmark(id: g1b2.id)!.sortOrder == 0)
        #expect(self.userDefaultsStore.findBookmark(id: g1b3.id)!.sortOrder == 1)
    }

    // MARK: - Bookmark plist write coalescing (#548)

    /// Revert `add(_:to:index:)` to the per-row `bookmarks` get/set loop and
    /// this fails: that path wrote the full bookmark plist once per member.
    @Test func `Moving a bookmark encodes the bookmark list once`() {
        let defaults = BookmarkWriteCountingDefaults(suiteName: "bookmark-writes-move-\(UUID().uuidString)")!
        let store = UserDefaultsStore(userDefaults: defaults)
        let stop = stops[0]

        for i in 0..<12 {
            store.add(Bookmark(name: "Bookmark \(i)", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop))
        }

        defaults.bookmarkWrites = 0
        let inserted = Bookmark(name: "Inserted", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        store.add(inserted, to: nil, index: 3)

        #expect(defaults.bookmarkWrites == 1)
        #expect(store.bookmarks.map(\.name)[3] == "Inserted")
        #expect(store.bookmarks.count == 13)
    }

    /// Same coalescing guarantee on delete: one plist write, remaining
    /// sortOrder values compacted. Restoring the per-row rewrite fails this.
    @Test func `Deleting a bookmark encodes the bookmark list once`() {
        let defaults = BookmarkWriteCountingDefaults(suiteName: "bookmark-writes-delete-\(UUID().uuidString)")!
        let store = UserDefaultsStore(userDefaults: defaults)
        let stop = stops[0]

        var bookmarks: [Bookmark] = []
        for i in 0..<12 {
            let bookmark = Bookmark(name: "Bookmark \(i)", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
            store.add(bookmark)
            bookmarks.append(bookmark)
        }

        defaults.bookmarkWrites = 0
        store.delete(bookmark: bookmarks[4])

        #expect(defaults.bookmarkWrites == 1)
        #expect(store.bookmarks.count == 11)
        #expect(store.bookmarks.map(\.sortOrder) == Array(0..<11))
    }

    // MARK: - Duplicate Detection

    /// The edit-bookmark screen warns before saving a bookmark the rider
    /// already has. A new bookmark always gets a new `id`, so the check has to
    /// compare content, not identity.
    @Test func `A new bookmark for the same stop, name and region is a duplicate`() {
        let regionID = Fixtures.pugetSoundRegion.regionIdentifier
        userDefaultsStore.add(Bookmark(name: "Home", regionIdentifier: regionID, stop: stops[0]))

        let again = Bookmark(name: "Home", regionIdentifier: regionID, stop: stops[0])

        #expect(userDefaultsStore.bookmarks.first?.id != again.id)
        #expect(userDefaultsStore.checkForDuplicates(bookmark: again))
    }

    @Test func `A bookmark differing only in name or region is not a duplicate`() {
        let puget = Fixtures.pugetSoundRegion.regionIdentifier
        let tampa = Fixtures.tampaRegion.regionIdentifier
        userDefaultsStore.add(Bookmark(name: "Home", regionIdentifier: puget, stop: stops[0]))

        let renamed = Bookmark(name: "Work", regionIdentifier: puget, stop: stops[0])
        let otherRegion = Bookmark(name: "Home", regionIdentifier: tampa, stop: stops[0])

        #expect(userDefaultsStore.checkForDuplicates(bookmark: renamed) == false)
        #expect(userDefaultsStore.checkForDuplicates(bookmark: otherRegion) == false)
    }

    // MARK: - Favorites

    /// The widget lists `favoritedBookmarks`, so a bookmark the rider never
    /// starred must stay off it, whichever group it sits in.
    @Test func `Favorited bookmarks holds only starred bookmarks across groups`() {
        let regionID = Fixtures.pugetSoundRegion.regionIdentifier
        let group = BookmarkGroup(name: "Commute", sortOrder: 0)

        let starredLoose = Bookmark(name: "Starred loose", regionIdentifier: regionID, stop: stops[0])
        starredLoose.isFavorite = true
        let plainLoose = Bookmark(name: "Plain loose", regionIdentifier: regionID, stop: stops[1])
        let starredGrouped = Bookmark(name: "Starred grouped", regionIdentifier: regionID, stop: stops[2])
        starredGrouped.isFavorite = true
        let plainGrouped = Bookmark(name: "Plain grouped", regionIdentifier: regionID, stop: stops[3])

        userDefaultsStore.add(starredLoose)
        userDefaultsStore.add(plainLoose)
        userDefaultsStore.add(starredGrouped, to: group)
        userDefaultsStore.add(plainGrouped, to: group)

        #expect(userDefaultsStore.bookmarks.count == 4)
        #expect(Set(userDefaultsStore.favoritedBookmarks.map(\.name)) == ["Starred loose", "Starred grouped"])
    }

    // MARK: - Searching

    /// Search hands over whatever is in the field, stray spaces and all. The
    /// untrimmed query here can't match: "Campus Pkwy" ends the stop's name,
    /// so nothing in it is followed by two spaces. The bookmark names share
    /// nothing with the query, so the match comes from the stop's name.
    @Test func `Find bookmarks matching trims the query and ignores case`() {
        let regionID = Fixtures.pugetSoundRegion.regionIdentifier
        #expect(stops[0].name == "15th Ave NE & NE Campus Pkwy")
        #expect(stops[2].name == "Montlake Blvd NE & NE Pacific Pl - Bay 4")

        userDefaultsStore.add(Bookmark(name: "Home", regionIdentifier: regionID, stop: stops[0]))
        userDefaultsStore.add(Bookmark(name: "Work", regionIdentifier: regionID, stop: stops[2]))

        let found = userDefaultsStore.findBookmarks(matching: " \n CAMPUS PKWY  ")

        #expect(found.map(\.name) == ["Home"])
    }

    @Test func `Find bookmarks matching finds custom bookmark names`() {
        let regionID = Fixtures.pugetSoundRegion.regionIdentifier
        userDefaultsStore.add(Bookmark(name: "Home", regionIdentifier: regionID, stop: stops[0]))
        userDefaultsStore.add(Bookmark(name: "Work", regionIdentifier: regionID, stop: stops[2]))

        #expect(userDefaultsStore.findBookmarks(matching: " \n WORK  ").map(\.name) == ["Work"])
        #expect(userDefaultsStore.findBookmarks(matching: "ho").map(\.name) == ["Home"])
        #expect(userDefaultsStore.findBookmarks(matching: "   ").isEmpty)
    }

    @Test func `Find bookmarks in a region leaves out other regions and nil`() {
        let puget = Fixtures.pugetSoundRegion
        let tampa = Fixtures.tampaRegion
        userDefaultsStore.add(Bookmark(name: "Seattle stop", regionIdentifier: puget.regionIdentifier, stop: stops[0]))
        userDefaultsStore.add(Bookmark(name: "Tampa stop", regionIdentifier: tampa.regionIdentifier, stop: stops[1]))

        #expect(userDefaultsStore.findBookmarks(in: puget).map(\.name) == ["Seattle stop"])
        #expect(userDefaultsStore.findBookmarks(in: tampa).map(\.name) == ["Tampa stop"])
        #expect(userDefaultsStore.findBookmarks(in: nil).isEmpty)
    }

    // MARK: - Atomic Mutations & Rollback

    /// Failed persistence during pin toggle rolls back / prevents partial write on in-memory bookmark and emits no notification.
    @Test func `Set pinned with failed persistence prevents in-memory mutation and emits no notification`() {
        let bookmark = Bookmark(name: "Pin Test", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bookmark)

        let notificationCount = SendableBox(0)
        let token = NotificationCenter.default.addObserver(
            forName: .bookmarksDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in notificationCount.value += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        userDefaultsStore.simulatedPersistenceError = NSError(domain: "test.persistence", code: 500, userInfo: nil)
        userDefaultsStore.setPinned(true, for: bookmark)

        #expect(bookmark.isPinned == false)
        #expect(userDefaultsStore.bookmarks.first?.isPinned == false)
        #expect(notificationCount.value == 0)
    }

    /// Deleting a group with multiple bookmarks migrates all of them to ungrouped in exactly ONE bookmarksDidChange notification,
    /// appending them after existing ungrouped bookmarks in their original group order.
    @Test func `Group deletion appends migrated bookmarks after pre-existing ungrouped bookmarks with single notification`() {
        let bmU1 = Bookmark(name: "Ungrouped 1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        let bmU2 = Bookmark(name: "Ungrouped 2", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[1])
        userDefaultsStore.add(bmU1, to: nil)
        userDefaultsStore.add(bmU2, to: nil)

        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)

        let bmG1 = Bookmark(name: "Group 1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[2])
        let bmG2 = Bookmark(name: "Group 2", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[3])
        userDefaultsStore.add(bmG1, to: group)
        userDefaultsStore.add(bmG2, to: group)

        let bookmarksNotificationCount = SendableBox(0)
        let token1 = NotificationCenter.default.addObserver(
            forName: .bookmarksDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in bookmarksNotificationCount.value += 1 }
        defer { NotificationCenter.default.removeObserver(token1) }

        let groupNotificationCount = SendableBox(0)
        let token2 = NotificationCenter.default.addObserver(
            forName: .bookmarkGroupsDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in groupNotificationCount.value += 1 }
        defer { NotificationCenter.default.removeObserver(token2) }

        userDefaultsStore.deleteGroup(group)

        #expect(bookmarksNotificationCount.value == 1, "Must post exactly ONE bookmarksDidChange notification, not one per bookmark")
        #expect(groupNotificationCount.value == 1)
        #expect(userDefaultsStore.bookmarkGroups.isEmpty)

        let storedBookmarks = userDefaultsStore.bookmarksInGroup(nil)
        #expect(storedBookmarks.count == 4)
        #expect(storedBookmarks.map(\.id) == [bmU1.id, bmU2.id, bmG1.id, bmG2.id], "Group bookmarks must be appended after existing ungrouped without interleaving")
        #expect(storedBookmarks.map(\.sortOrder) == [0, 1, 2, 3])
    }

    /// Deleting a group ID not in bookmarkGroups cleans up orphaned bookmarks pointing to that group.
    @Test func `Delete group cleans up orphaned bookmarks when group record is absent`() {
        let bmU = Bookmark(name: "Ungrouped", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bmU, to: nil)

        let orphanGroupID = UUID()
        let orphanBM = Bookmark(name: "Orphan", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[1])
        orphanBM.groupID = orphanGroupID
        orphanBM.sortOrder = 0

        userDefaultsStore.bookmarks = [bmU, orphanBM]

        userDefaultsStore.deleteGroup(id: orphanGroupID)

        let ungrouped = userDefaultsStore.bookmarksInGroup(nil)
        #expect(ungrouped.count == 2)
        #expect(ungrouped.map(\.id) == [bmU.id, orphanBM.id])
        #expect(ungrouped.map(\.sortOrder) == [0, 1])
    }

    /// Failed persistence during group deletion aborts, preserving both group and bookmark memberships.
    @Test func `Group deletion with failed persistence preserves group and bookmarks`() {
        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)

        let bm = Bookmark(name: "BM1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bm, to: group)

        userDefaultsStore.simulatedPersistenceError = NSError(domain: "test.persistence", code: 500, userInfo: nil)
        userDefaultsStore.deleteGroup(group)

        #expect(userDefaultsStore.bookmarkGroups.count == 1)
        #expect(userDefaultsStore.bookmarks.first?.groupID == group.id)
    }

    /// Replacing groups migrates orphaned bookmarks to ungrouped in a single pass and single notification,
    /// preserving pre-existing ungrouped order and deleted groups' order without interleaving.
    @Test func `Replace bookmark groups preserves ungrouped and deleted group order without interleaving`() {
        let bmU1 = Bookmark(name: "Ungrouped 1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        let bmU2 = Bookmark(name: "Ungrouped 2", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[1])
        userDefaultsStore.add(bmU1, to: nil)
        userDefaultsStore.add(bmU2, to: nil)

        let g1 = BookmarkGroup(name: "Group 1", sortOrder: 0)
        let g2 = BookmarkGroup(name: "Group 2", sortOrder: 1)
        let g3 = BookmarkGroup(name: "Group 3", sortOrder: 2)
        userDefaultsStore.upsert(bookmarkGroup: g1)
        userDefaultsStore.upsert(bookmarkGroup: g2)
        userDefaultsStore.upsert(bookmarkGroup: g3)

        let bm1A = Bookmark(name: "BM 1A", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[2])
        let bm1B = Bookmark(name: "BM 1B", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bm1A, to: g1)
        userDefaultsStore.add(bm1B, to: g1)

        let bm2A = Bookmark(name: "BM 2A", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[1])
        let bm2B = Bookmark(name: "BM 2B", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[2])
        userDefaultsStore.add(bm2A, to: g2)
        userDefaultsStore.add(bm2B, to: g2)

        let bm3A = Bookmark(name: "BM 3A", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bm3A, to: g3)

        let bookmarksNotificationCount = SendableBox(0)
        let token = NotificationCenter.default.addObserver(
            forName: .bookmarksDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in bookmarksNotificationCount.value += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        // Replace keeping only g3 (deleting g1 and g2)
        userDefaultsStore.replaceBookmarkGroups(with: [g3])

        #expect(bookmarksNotificationCount.value == 1)
        #expect(userDefaultsStore.bookmarkGroups == [g3])
        #expect(userDefaultsStore.findBookmark(id: bm3A.id)?.groupID == g3.id)

        let ungrouped = userDefaultsStore.bookmarksInGroup(nil)
        #expect(ungrouped.count == 6)
        #expect(ungrouped.map(\.id) == [bmU1.id, bmU2.id, bm1A.id, bm1B.id, bm2A.id, bm2B.id], "Ungrouped bookmarks must preserve existing ungrouped order, then g1 order, then g2 order without interleaving")
        #expect(ungrouped.map(\.sortOrder) == [0, 1, 2, 3, 4, 5])
    }

    /// Moving a bookmark to the same position and group is a no-op and emits no notifications.
    @Test func `Moving bookmark to same index and group is a no-op`() {
        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: group)

        let bm1 = Bookmark(name: "BM1", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        let bm2 = Bookmark(name: "BM2", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[1])
        userDefaultsStore.add(bm1, to: group)
        userDefaultsStore.add(bm2, to: group)

        let notificationCount = SendableBox(0)
        let token = NotificationCenter.default.addObserver(
            forName: .bookmarksDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in notificationCount.value += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        // Re-adding bm1 to group at its current position (index 0)
        userDefaultsStore.add(bm1, to: group, index: 0)

        #expect(notificationCount.value == 0)
    }

    /// Moving bookmark with failed persistence rolls back in-memory bookmark group and leaves store unchanged.
    @Test func `Moving bookmark with failed persistence rolls back in-memory bookmark and store`() {
        let group1 = BookmarkGroup(name: "G1", sortOrder: 0)
        let group2 = BookmarkGroup(name: "G2", sortOrder: 1)
        userDefaultsStore.upsert(bookmarkGroup: group1)
        userDefaultsStore.upsert(bookmarkGroup: group2)

        let bm = Bookmark(name: "BM", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bm, to: group1, index: 0)

        userDefaultsStore.simulatedPersistenceError = NSError(domain: "test.persistence", code: 500, userInfo: nil)
        userDefaultsStore.add(bm, to: group2, index: 0)

        #expect(bm.groupID == group1.id)
        #expect(userDefaultsStore.findBookmark(id: bm.id)?.groupID == group1.id)
    }

    @Test func `Adding bookmark with new group rolls back bookmarkGroups when bookmark write fails`() {
        let existingGroup = BookmarkGroup(name: "G1", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: existingGroup)

        let bm = Bookmark(name: "BM", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bm, to: existingGroup, index: 0)

        let groupsNotifications = SendableBox(0)
        let groupsToken = NotificationCenter.default.addObserver(
            forName: .bookmarkGroupsDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in groupsNotifications.value += 1 }
        defer { NotificationCenter.default.removeObserver(groupsToken) }

        let bookmarksNotifications = SendableBox(0)
        let bookmarksToken = NotificationCenter.default.addObserver(
            forName: .bookmarksDidChange,
            object: userDefaultsStore,
            queue: nil
        ) { _ in bookmarksNotifications.value += 1 }
        defer { NotificationCenter.default.removeObserver(bookmarksToken) }

        let newGroup = BookmarkGroup(name: "Unsaved Group", sortOrder: 1)
        userDefaultsStore.simulatedPersistenceError = NSError(domain: "test.persistence", code: 500)
        userDefaultsStore.simulatedPersistenceErrorKey = "UserDataStore.bookmarks"
        defer {
            userDefaultsStore.simulatedPersistenceError = nil
            userDefaultsStore.simulatedPersistenceErrorKey = nil
        }

        userDefaultsStore.add(bm, to: newGroup, index: 0)

        #expect(userDefaultsStore.bookmarkGroups == [existingGroup])
        #expect(userDefaultsStore.findGroup(id: newGroup.id) == nil)
        #expect(bm.groupID == existingGroup.id)
        #expect(bm.sortOrder == 0)
        #expect(userDefaultsStore.findBookmark(id: bm.id)?.groupID == existingGroup.id)
        #expect(groupsNotifications.value == 0)
        #expect(bookmarksNotifications.value == 0)
    }

    @Test func `Adding bookmark with modified group rolls back group edit when bookmark write fails`() {
        let originalGroup = BookmarkGroup(name: "Original Name", sortOrder: 0)
        userDefaultsStore.upsert(bookmarkGroup: originalGroup)

        let bm = Bookmark(name: "BM", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        userDefaultsStore.add(bm, to: originalGroup, index: 0)

        let editedGroup = BookmarkGroup(name: "Edited Name", id: originalGroup.id, sortOrder: 0)
        userDefaultsStore.simulatedPersistenceError = NSError(domain: "test.persistence", code: 500)
        userDefaultsStore.simulatedPersistenceErrorKey = "UserDataStore.bookmarks"
        defer {
            userDefaultsStore.simulatedPersistenceError = nil
            userDefaultsStore.simulatedPersistenceErrorKey = nil
        }

        userDefaultsStore.add(bm, to: editedGroup, index: 0)

        #expect(userDefaultsStore.findGroup(id: originalGroup.id)?.name == "Original Name")
        #expect(bm.groupID == originalGroup.id)
        #expect(bm.sortOrder == 0)
    }

    @Test func `Adding and reordering bookmarks with negative index clamps to zero`() throws {
        let suiteName = "bookmark-writes-negative-\(UUID().uuidString)"
        let defaults = try #require(BookmarkWriteCountingDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsStore(userDefaults: defaults)

        let group = BookmarkGroup(name: "Commute", sortOrder: 0)
        let first = Bookmark(name: "First", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[0])
        let second = Bookmark(name: "Second", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stops[1])

        // Inserting into an empty destination with negative index clamps to 0.
        store.add(first, to: group, index: -1)
        #expect(store.bookmarksInGroup(group).map(\.id) == [first.id])
        #expect(store.findBookmark(id: first.id)?.sortOrder == 0)

        // Adding another bookmark at index -5 places it at the front (index 0).
        store.add(second, to: group, index: -5)
        let afterInsert = store.bookmarksInGroup(group)
        #expect(afterInsert.map(\.id) == [second.id, first.id])
        #expect(afterInsert.map(\.sortOrder) == [0, 1])

        // Re-adding index 0 item with negative index clamps target to 0 and acts as a no-op.
        defaults.bookmarkWrites = 0
        store.add(second, to: group, index: -3)
        #expect(defaults.bookmarkWrites == 0)
        #expect(store.bookmarksInGroup(group).map(\.id) == [second.id, first.id])

        // Re-adding index 1 item with negative index moves it to index 0.
        store.add(first, to: group, index: -2)
        let reordered = store.bookmarksInGroup(group)
        #expect(reordered.map(\.id) == [first.id, second.id])
        #expect(reordered.map(\.sortOrder) == [0, 1])
    }
}

/// Counts `UserDataStore.bookmarks` encodes. Subclassing `UserDefaults` is the
/// seam: `Bookmark` is a production type and should not grow test-only hooks.
///
/// `nonisolated` because OBAKitTests defaults to `@MainActor` and
/// `UserDefaults.set(_:forKey:)` / `init(suiteName:)` are not.
nonisolated private final class BookmarkWriteCountingDefaults: UserDefaults {
    var bookmarkWrites = 0

    override func set(_ value: Any?, forKey defaultName: String) {
        if defaultName == "UserDataStore.bookmarks" {
            bookmarkWrites += 1
        }
        super.set(value, forKey: defaultName)
    }
}
