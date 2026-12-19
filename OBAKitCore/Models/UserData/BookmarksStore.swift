//
//  BookmarksStore.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public extension Notification.Name {
    /// Posted whenever bookmarks are added, updated, or deleted in the UserDataStore.
    static let bookmarksDidChange = Notification.Name("UserDataStore.bookmarksDidChange")

    /// Posted whenever bookmark groups are added, updated, reordered, or deleted in the UserDataStore.
    static let bookmarkGroupsDidChange = Notification.Name("UserDataStore.bookmarkGroupsDidChange")
}

/// Repository protocol for managing user bookmarks and bookmark groups.
@objc(OBABookmarksStoreProtocol)
public protocol BookmarksStoreProtocol: NSObjectProtocol {

    // MARK: - Bookmark Groups

    /// Retrieves a list of `BookmarkGroup` objects.
    var bookmarkGroups: [BookmarkGroup] { get }

    /// Adds the `BookmarkGroup` to the `UserDataStore`, or updates it if it's new.
    /// - Parameter bookmarkGroup: The `BookmarkGroup` to add.
    func upsert(bookmarkGroup: BookmarkGroup)

    /// Removes the specified `BookmarkGroup` from the `UserDataStore`.
    /// - Parameter group: The `BookmarkGroup` to remove.
    ///
    /// - Note: `Bookmark`s should not be deleted when their `BookmarkGroup` is deleted.
    func deleteGroup(_ group: BookmarkGroup)

    /// Removes the `BookmarkGroup` that matches `id` from the `UserDataStore`.
    /// - Parameter id: The `UUID` of the `BookmarkGroup` to remove.
    ///
    /// - Note: `Bookmark`s should not be deleted when their `BookmarkGroup` is deleted.
    func deleteGroup(id: UUID)

    /// Finds the `BookmarkGroup` with a matching `id` if it exists.
    /// - Parameter id: The `UUID` for which to search in existing bookmark groups.
    func findGroup(id: UUID?) -> BookmarkGroup?

    /// Updates, inserts, and deletes existing bookmark groups with the supplied list.
    /// - Parameter newGroups: The new, canonical list of `BookmarkGroup`s.
    func replaceBookmarkGroups(with newGroups: [BookmarkGroup])

    // MARK: - Bookmarks

    /// Retrieves a list of `Bookmark` objects.
    var bookmarks: [Bookmark] { get }

    /// Retrieves `Bookmark`s where `isFavorite == true`.
    var favoritedBookmarks: [Bookmark] { get }

    /// Returns a list of `Bookmark`s in the specified `BookmarkGroup`
    /// - Parameter bookmarkGroup: The `BookmarkGroup` for which `Bookmark`s should be returned.
    func bookmarksInGroup(_ bookmarkGroup: BookmarkGroup?) -> [Bookmark]

    /// Adds the specified `Bookmark` to the `UserDataStore`, optionally adding it to a `BookmarkGroup`.
    /// - Parameters:
    ///   - bookmark: The `Bookmark` to add to the store.
    ///   - group: Optional. The `BookmarkGroup` to which this `Bookmark` will belong.
    func add(_ bookmark: Bookmark, to group: BookmarkGroup?)

    /// Adds the specified `Bookmark` to the `UserDataStore`, optionally adding it to a `BookmarkGroup` at `index`.
    /// - Parameters:
    ///   - bookmark: The `Bookmark` to add to the store.
    ///   - group: Optional. The `BookmarkGroup` to which this `Bookmark` will belong.
    ///   - index: The sort order or index of the bookmark in its group. Pass in `Int.max` to append to the end.
    func add(_ bookmark: Bookmark, to group: BookmarkGroup?, index: Int)

    /// Sets whether `bookmark` is pinned to the top of the home sheet's bookmarks
    /// section, and persists the change.
    ///
    /// Separate from `add(_:to:)` on purpose. `bookmarks` is computed over
    /// `UserDefaults` — its getter decodes fresh instances — so mutating a
    /// `Bookmark` in memory doesn't persist, and routing the write through
    /// `add(_:to:)` would re-append the bookmark and renumber `sortOrder` within
    /// its group, quietly moving it to the bottom of the Bookmarks tab. This
    /// updates in place and leaves group membership and `sortOrder` alone.
    ///
    /// Posts `.bookmarksDidChange`. No-op if `bookmark` isn't in the store.
    /// - Parameters:
    ///   - isPinned: The new pinned state.
    ///   - bookmark: The `Bookmark` to update.
    func setPinned(_ isPinned: Bool, for bookmark: Bookmark)

    /// Saves `bookmark`'s edited fields (its name, favorite flag and so on) over
    /// the stored copy with the same `id`, without moving it.
    ///
    /// Use this rather than `add(_:to:)` for an edit that doesn't change the
    /// bookmark's group: `add` re-appends it and renumbers `sortOrder`, moving it
    /// to the bottom of its group (see `setPinned(_:for:)`). The stored
    /// `groupID` and `sortOrder` win, and are copied back onto `bookmark`; every
    /// other field is taken from `bookmark`, so pass a copy fetched just before
    /// editing (`findBookmark(id:)`), or a stale one will undo newer changes
    /// such as `setPinned`.
    ///
    /// Posts `.bookmarksDidChange`. No-op if `bookmark` isn't in the store.
    func update(_ bookmark: Bookmark)

    /// Deletes the specified `Bookmark` from the `UserDataStore`.
    /// - Parameter bookmark: The `Bookmark` to delete.
    func delete(bookmark: Bookmark)

    /// Finds the `Bookmark` with a matching `id` if it exists.
    /// - Parameter id: The `UUID` for which to search in existing bookmarks.
    func findBookmark(id: UUID) -> Bookmark?

    /// Finds the `Bookmark` with a matching `stopID` if it exists.
    /// - Parameter stopID: The Stop ID for which to search in existing bookmarks.
    func findBookmark(stopID: StopID) -> Bookmark?

    /// Finds `Bookmark`s that match the provided search text.
    /// - Parameter searchText: The text to search `Bookmark`s for.
    func findBookmarks(matching searchText: String) -> [Bookmark]

    /// Finds `Bookmark`s in the specified `Region`.
    /// - Parameter region: The region of the `Bookmark`s.
    func findBookmarks(in region: Region?) -> [Bookmark]

    /// Examines the list of bookmarks to see if a `Bookmark` exists whose contents match `bookmark`
    /// by using the method `Bookmark.isEqualish()` to determine if a match exists.
    /// - Parameter bookmark: The bookmark that will compared to the current list of bookmarks.
    func checkForDuplicates(bookmark: Bookmark) -> Bool
}

// MARK: - UserDefaultsStore + Bookmarks

extension UserDefaultsStore {

    public var bookmarks: [Bookmark] {
        get {
            decodeUserDefaultsObjects(type: [Bookmark].self, key: UserDefaultsKeys.bookmarks) ?? []
        }
        set {
            persistUserDefaultsObjects(newValue, key: UserDefaultsKeys.bookmarks, label: "bookmarks")
        }
    }

    public var favoritedBookmarks: [Bookmark] {
        bookmarks.filter { $0.isFavorite }
    }

    public func bookmarksInGroup(_ bookmarkGroup: BookmarkGroup?) -> [Bookmark] {
        let id = bookmarkGroup?.id
        return bookmarks.filter { $0.groupID == id }.sorted { $0.sortOrder < $1.sortOrder }
    }

    public func add(_ bookmark: Bookmark, to group: BookmarkGroup? = nil) {
        add(bookmark, to: group, index: .max)
    }

    public func checkForDuplicates(bookmark: Bookmark) -> Bool {
        bookmarks.contains { bookmark.isEqualish($0) }
    }

    private func groupUpdateForAdd(_ group: BookmarkGroup?) -> (original: [BookmarkGroup], updated: [BookmarkGroup])? {
        guard let group else { return nil }
        let original = bookmarkGroups
        var updated = original
        if let existingIndex = updated.firstIndex(where: { $0.id == group.id }) {
            guard updated[existingIndex] != group else { return nil }
            updated[existingIndex] = group
            return (original, updated)
        }
        updated.append(group)
        return (original, updated)
    }

    private func isNoOpBookmarkAdd(_ bookmark: Bookmark, newGroupID: UUID?, index: Int, allExisting: [Bookmark]) -> Bool {
        guard let stored = allExisting.first(where: { $0.id == bookmark.id }),
              stored.groupID == newGroupID,
              stored.isEqual(bookmark) else {
            return false
        }
        let currentGroup = allExisting
            .filter { $0.groupID == newGroupID }
            .sorted { $0.sortOrder < $1.sortOrder }
        let currentIndex = currentGroup.firstIndex(where: { $0.id == bookmark.id })
        let maxIndex = max(0, currentGroup.count - 1)
        let targetClampedIndex = max(0, min(index, maxIndex))
        return currentIndex == targetClampedIndex
    }

    private func reorderedBookmarksForAdd(
        allExisting: [Bookmark],
        bookmark: Bookmark,
        newGroupID: UUID?,
        oldGroupID: UUID?,
        index: Int
    ) -> [Bookmark] {
        var all = allExisting.filter { $0.id != bookmark.id }
        var destination = all
            .filter { $0.groupID == newGroupID }
            .sorted { $0.sortOrder < $1.sortOrder }
        let clampedIndex = max(0, min(index, destination.count))
        destination.insert(bookmark, at: clampedIndex)
        for (idx, elt) in destination.enumerated() {
            elt.sortOrder = idx
        }

        let destinationIDs = Set(destination.map(\.id))
        all.removeAll { destinationIDs.contains($0.id) }
        all.append(contentsOf: destination)

        if oldGroupID != newGroupID {
            let remaining = all
                .filter { $0.groupID == oldGroupID }
                .sorted { $0.sortOrder < $1.sortOrder }
            for (idx, elt) in remaining.enumerated() {
                elt.sortOrder = idx
            }
        }
        return all
    }

    public func add(_ bookmark: Bookmark, to group: BookmarkGroup?, index: Int) {
        let oldGroupID = bookmark.groupID
        let newGroupID = group?.id
        let groupUpdate = groupUpdateForAdd(group)
        // Decode once, mutate in memory, encode once. The previous loop called
        // `bookmarks` get/set (full plist round-trip) per row, which froze the
        // UI for several seconds with a dozen bookmarks. See #548.
        let allExisting = bookmarks

        if groupUpdate == nil && isNoOpBookmarkAdd(bookmark, newGroupID: newGroupID, index: index, allExisting: allExisting) {
            return
        }

        let originalGroupID = bookmark.groupID
        let originalSortOrder = bookmark.sortOrder
        bookmark.groupID = newGroupID

        let all = reorderedBookmarksForAdd(
            allExisting: allExisting,
            bookmark: bookmark,
            newGroupID: newGroupID,
            oldGroupID: oldGroupID,
            index: index
        )

        var wroteGroups = false
        do {
            if let groupUpdate {
                try encodeUserDefaultsObjects(groupUpdate.updated, key: UserDefaultsKeys.bookmarkGroups)
                wroteGroups = true
            }
            try encodeUserDefaultsObjects(all, key: UserDefaultsKeys.bookmarks)
        } catch {
            if let groupUpdate, wroteGroups {
                try? userDefaults.encodeUserDefaultsObjects(groupUpdate.original, key: UserDefaultsKeys.bookmarkGroups)
            }
            bookmark.groupID = originalGroupID
            bookmark.sortOrder = originalSortOrder
            Logger.error("Failed to persist bookmark add: \(error)")
            return
        }

        if groupUpdate != nil {
            NotificationCenter.default.post(name: .bookmarkGroupsDidChange, object: self)
        }
        NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
    }

    public func setPinned(_ isPinned: Bool, for bookmark: Bookmark) {
        let allBookmarks = bookmarks
        guard let index = allBookmarks.firstIndex(where: { $0.id == bookmark.id }) else { return }
        guard allBookmarks[index].isPinned != isPinned else { return }

        for b in allBookmarks where b.id == bookmark.id {
            b.isPinned = isPinned
        }

        do {
            try encodeUserDefaultsObjects(allBookmarks, key: UserDefaultsKeys.bookmarks)
        } catch {
            Logger.error("Failed to persist pinned state: \(error)")
            return
        }

        // Keep the caller's instance in step. `bookmarks`' getter decodes fresh
        // objects, so the one the caller is holding is a different instance than
        // the one just written — without this its `isPinned` would still read
        // stale to whoever kept a reference.
        bookmark.isPinned = isPinned
        NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
    }

    public func update(_ bookmark: Bookmark) {
        var all = bookmarks
        guard let index = all.firstIndex(where: { $0.id == bookmark.id }) else { return }

        bookmark.groupID = all[index].groupID
        bookmark.sortOrder = all[index].sortOrder
        all[index] = bookmark

        do {
            try encodeUserDefaultsObjects(all, key: UserDefaultsKeys.bookmarks)
        } catch {
            Logger.error("Failed to persist bookmark update: \(error)")
            return
        }

        NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
    }

    public func delete(bookmark: Bookmark) {
        var all = bookmarks
        guard let stored = all.first(where: { $0.id == bookmark.id }) else { return }
        let groupID = stored.groupID
        all.removeAll { $0.id == bookmark.id }

        let remaining = all
            .filter { $0.groupID == groupID }
            .sorted { $0.sortOrder < $1.sortOrder }
        for (idx, elt) in remaining.enumerated() {
            elt.sortOrder = idx
        }

        do {
            try encodeUserDefaultsObjects(all, key: UserDefaultsKeys.bookmarks)
        } catch {
            Logger.error("Failed to persist bookmark deletion: \(error)")
            return
        }

        NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
    }

    /// Finds the specified `Bookmark` by `id` or returns the `defaultValue`. Useful for upserts and the like.
    /// - Parameter id: The unique identifier of the `Bookmark` you want to find.
    /// - Parameter defaultValue: A `Bookmark` to replace if a match is not found for `id`.
    func findBookmark(id: UUID, defaultValue: Bookmark) -> Bookmark {
        findBookmark(id: id) ?? defaultValue
    }

    /// Finds the `Bookmark` with a matching `id` if it exists.
    /// - Parameter id: The unique identifier for which to search in existing bookmarks.
    public func findBookmark(id: UUID) -> Bookmark? {
        bookmarks.first { $0.id == id }
    }

    public func findBookmark(stopID: StopID) -> Bookmark? {
        bookmarks.first { $0.stopID == stopID }
    }

    public func findBookmarks(matching searchText: String) -> [Bookmark] {
        let cleanedText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return bookmarks.filter { $0.matchesQuery(cleanedText) }
    }

    public func findBookmarks(in region: Region?) -> [Bookmark] {
        guard let region = region else { return [] }
        return bookmarks.filter { $0.regionIdentifier == region.regionIdentifier }
    }

    func updateBookmarksWithStop(_ stop: Stop, region: Region) {
        let matchingBookmarks = bookmarks.filter { $0.stopID == stop.id && $0.regionIdentifier == region.regionIdentifier }
        for bookmark in matchingBookmarks {
            bookmark.stop = stop
            upsert(bookmark: bookmark)
        }
    }

    private func upsert(bookmark: Bookmark) {
        if let existing = findBookmark(id: bookmark.id), let index = bookmarks.firstIndex(of: existing) {
            bookmarks.remove(at: index)
            bookmarks.insert(bookmark, at: index)
        } else {
            bookmarks.append(bookmark)
        }
    }
}
