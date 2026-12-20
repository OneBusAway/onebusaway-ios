//
//  UserDefaultsStore+BookmarkGroups.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

// MARK: - UserDefaultsStore + Bookmark Groups

extension UserDefaultsStore {

    public var bookmarkGroups: [BookmarkGroup] {
        get {
            let groups: [BookmarkGroup] = decodeUserDefaultsObjects(type: [BookmarkGroup].self, key: UserDefaultsKeys.bookmarkGroups) ?? []
            return groups.sorted { $0.sortOrder < $1.sortOrder }
        }
        set {
            do {
                try encodeUserDefaultsObjects(newValue, key: UserDefaultsKeys.bookmarkGroups)
                NotificationCenter.default.post(name: .bookmarkGroupsDidChange, object: self)
            } catch {
                Logger.error("Failed to persist bookmark groups: \(error)")
            }
        }
    }

    public func upsert(bookmarkGroup: BookmarkGroup) {
        var groups = bookmarkGroups
        if let index = groups.firstIndex(where: { $0.id == bookmarkGroup.id }) {
            guard groups[index] != bookmarkGroup else { return }
            groups[index] = bookmarkGroup
        } else {
            groups.append(bookmarkGroup)
        }
        bookmarkGroups = groups
    }

    public func deleteGroup(_ group: BookmarkGroup) {
        let groupID = group.id
        var groups = bookmarkGroups
        let groupIndex = groups.firstIndex(where: { $0.id == groupID })
        let groupExists = (groupIndex != nil)

        var allBookmarks = bookmarks
        let groupBookmarks = allBookmarks
            .filter { $0.groupID == groupID }
            .sorted { $0.sortOrder < $1.sortOrder }

        guard groupExists || !groupBookmarks.isEmpty else { return }

        let bookmarksChanged = !groupBookmarks.isEmpty
        if bookmarksChanged {
            let existingUngrouped = allBookmarks
                .filter { $0.groupID == nil }
                .sorted { $0.sortOrder < $1.sortOrder }

            let otherBookmarks = allBookmarks.filter { $0.groupID != nil && $0.groupID != groupID }

            for bm in groupBookmarks {
                bm.groupID = nil
            }

            let combinedUngrouped = existingUngrouped + groupBookmarks
            for (idx, bm) in combinedUngrouped.enumerated() {
                bm.sortOrder = idx
            }

            allBookmarks = otherBookmarks + combinedUngrouped
        }

        if let groupIndex {
            groups.remove(at: groupIndex)
        }

        let originalBookmarks = bookmarks
        let originalGroups = bookmarkGroups

        do {
            if bookmarksChanged {
                try encodeUserDefaultsObjects(allBookmarks, key: UserDefaultsKeys.bookmarks)
            }
            if groupExists {
                try encodeUserDefaultsObjects(groups, key: UserDefaultsKeys.bookmarkGroups)
            }
        } catch {
            try? encodeUserDefaultsObjects(originalBookmarks, key: UserDefaultsKeys.bookmarks)
            try? encodeUserDefaultsObjects(originalGroups, key: UserDefaultsKeys.bookmarkGroups)
            Logger.error("Failed to delete bookmark group: \(error)")
            return
        }

        if bookmarksChanged {
            NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
        }
        if groupExists {
            NotificationCenter.default.post(name: .bookmarkGroupsDidChange, object: self)
        }
    }

    public func deleteGroup(id: UUID) {
        if let group = findGroup(id: id) {
            deleteGroup(group)
        } else {
            deleteGroup(BookmarkGroup(name: "", id: id, sortOrder: 0))
        }
    }

    public func findGroup(id: UUID?) -> BookmarkGroup? {
        guard let id = id else {
            return nil
        }

        return bookmarkGroups.first { $0.id == id }
    }

    public func findGroupIndex(id: UUID) -> Int? {
        bookmarkGroups.firstIndex { $0.id == id }
    }

    public func replaceBookmarkGroups(with newGroups: [BookmarkGroup]) {
        let currentGroups = bookmarkGroups
        let currentGroupIDs = Set(currentGroups.map { $0.id })
        let newGroupIDs = Set(newGroups.map { $0.id })
        let deletedGroupIDs = currentGroupIDs.subtracting(newGroupIDs)

        var allBookmarks = bookmarks
        let orphanedBookmarks = allBookmarks.filter { bm in
            guard let gid = bm.groupID else { return false }
            return deletedGroupIDs.contains(gid)
        }

        let bookmarksChanged = !orphanedBookmarks.isEmpty
        if bookmarksChanged {
            allBookmarks = migrateDeletedGroupBookmarks(
                deletedGroupIDs: deletedGroupIDs,
                from: currentGroups,
                in: allBookmarks
            )
        }

        let groupsChanged = (currentGroups != newGroups)
        guard groupsChanged || bookmarksChanged else { return }

        let originalBookmarks = bookmarks
        let originalGroups = bookmarkGroups

        do {
            if bookmarksChanged {
                try encodeUserDefaultsObjects(allBookmarks, key: UserDefaultsKeys.bookmarks)
            }
            if groupsChanged {
                try encodeUserDefaultsObjects(newGroups, key: UserDefaultsKeys.bookmarkGroups)
            }
        } catch {
            try? encodeUserDefaultsObjects(originalBookmarks, key: UserDefaultsKeys.bookmarks)
            try? encodeUserDefaultsObjects(originalGroups, key: UserDefaultsKeys.bookmarkGroups)
            Logger.error("Failed to replace bookmark groups: \(error)")
            return
        }

        if bookmarksChanged {
            NotificationCenter.default.post(name: .bookmarksDidChange, object: self)
        }
        if groupsChanged {
            NotificationCenter.default.post(name: .bookmarkGroupsDidChange, object: self)
        }
    }

    private func migrateDeletedGroupBookmarks(
        deletedGroupIDs: Set<UUID>,
        from currentGroups: [BookmarkGroup],
        in allBookmarks: [Bookmark]
    ) -> [Bookmark] {
        let existingUngrouped = allBookmarks
            .filter { $0.groupID == nil }
            .sorted { $0.sortOrder < $1.sortOrder }

        let survivingBookmarks = allBookmarks.filter { bm in
            guard let gid = bm.groupID else { return false }
            return !deletedGroupIDs.contains(gid)
        }

        let orderedDeletedGroups = currentGroups.filter { deletedGroupIDs.contains($0.id) }
        var movedBookmarks: [Bookmark] = []
        for group in orderedDeletedGroups {
            let bookmarksInDeletedGroup = allBookmarks
                .filter { $0.groupID == group.id }
                .sorted { $0.sortOrder < $1.sortOrder }
            movedBookmarks.append(contentsOf: bookmarksInDeletedGroup)
        }

        let knownDeletedIDs = Set(orderedDeletedGroups.map(\.id))
        let otherOrphanedIDs = deletedGroupIDs.subtracting(knownDeletedIDs)
        if !otherOrphanedIDs.isEmpty {
            let otherOrphanedBookmarks = allBookmarks
                .filter { bm in bm.groupID.map(otherOrphanedIDs.contains) == true }
                .sorted { $0.sortOrder < $1.sortOrder }
            movedBookmarks.append(contentsOf: otherOrphanedBookmarks)
        }

        for bm in movedBookmarks {
            bm.groupID = nil
        }

        let combinedUngrouped = existingUngrouped + movedBookmarks
        for (idx, bm) in combinedUngrouped.enumerated() {
            bm.sortOrder = idx
        }

        return survivingBookmarks + combinedUngrouped
    }
}
