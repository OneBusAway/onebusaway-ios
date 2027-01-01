//
//  OBABackupArchive.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Errors thrown while decoding, validating, or applying a portable `.obabackup` archive.
public enum OBABackupArchiveError: Error, Equatable, LocalizedError {
    case unsupportedSchemaVersion(Int)
    case corruptedArchive
    case duplicateGroupIdentifier(UUID)
    case duplicateBookmarkIdentifier(UUID)

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let version):
            return String.localizedStringWithFormat(
                OBALoc(
                    "backup_archive.error.unsupported_schema_version",
                    value: "Unsupported backup archive version %d.",
                    comment: "Error shown when importing a backup archive with an unsupported schema version."
                ),
                version
            )
        case .corruptedArchive:
            return OBALoc(
                "backup_archive.error.corrupted",
                value: "The backup archive is corrupted or malformed.",
                comment: "Error shown when a backup archive cannot be decoded."
            )
        case .duplicateGroupIdentifier(let id):
            return String.localizedStringWithFormat(
                OBALoc(
                    "backup_archive.error.duplicate_group_id",
                    value: "Backup archive contains duplicate group identifier %@.",
                    comment: "Error shown when a backup archive contains duplicate bookmark group UUIDs."
                ),
                id.uuidString
            )
        case .duplicateBookmarkIdentifier(let id):
            return String.localizedStringWithFormat(
                OBALoc(
                    "backup_archive.error.duplicate_bookmark_id",
                    value: "Backup archive contains duplicate bookmark identifier %@.",
                    comment: "Error shown when a backup archive contains duplicate bookmark UUIDs."
                ),
                id.uuidString
            )
        }
    }
}

/// Strategy used when restoring a backup archive into an existing `UserDataStore`.
public enum OBABackupRestoreMode: String, Sendable {
    /// Preserves existing bookmarks, groups, and saved routes, and inserts missing entries from the archive.
    case merge
    /// Replaces bookmarks, groups, and saved routes with the archive's snapshot.
    case replace
}

/// Portable, versioned export/import archive for user bookmarks, bookmark groups,
/// saved routes, and custom regions.
public struct OBABackupArchive: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let exportedAt: Date
    public let appVersion: String?
    public let bookmarkGroups: [BookmarkGroup]
    public let bookmarks: [Bookmark]
    public let customRegions: [Region]

    /// `nil` in an archive made before routes could be saved. Optional rather than a
    /// new `schemaVersion`, which older versions of the app would refuse to import.
    public let savedRoutes: [SavedRoute]?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: Date = Date(),
        appVersion: String? = nil,
        bookmarkGroups: [BookmarkGroup],
        bookmarks: [Bookmark],
        customRegions: [Region],
        savedRoutes: [SavedRoute]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.bookmarkGroups = bookmarkGroups
        self.bookmarks = bookmarks
        self.customRegions = customRegions
        self.savedRoutes = savedRoutes
    }

    /// Leaves out a saved route that can't be read, as `UserDataStore` does, rather
    /// than refusing the rider's whole backup for it.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        exportedAt = try container.decode(Date.self, forKey: .exportedAt)
        appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion)
        bookmarkGroups = try container.decode([BookmarkGroup].self, forKey: .bookmarkGroups)
        bookmarks = try container.decode([Bookmark].self, forKey: .bookmarks)
        customRegions = try container.decode([Region].self, forKey: .customRegions)
        savedRoutes = try container.decodeIfPresent([ReadableElement<SavedRoute>].self, forKey: .savedRoutes)?.compactMap(\.element)
    }

    /// Exports current user bookmarks, groups, saved routes, and custom regions into a validated archive.
    public static func export(
        from userDataStore: UserDataStore,
        customRegions: [Region],
        appVersion: String? = nil,
        exportedAt: Date = Date()
    ) -> OBABackupArchive {
        OBABackupArchive(
            schemaVersion: currentSchemaVersion,
            exportedAt: exportedAt,
            appVersion: appVersion,
            bookmarkGroups: userDataStore.bookmarkGroups,
            bookmarks: userDataStore.bookmarks,
            customRegions: customRegions.filter { $0.isCustom == true },
            savedRoutes: userDataStore.savedRoutes
        )
    }

    /// Serializes the archive as deterministic pretty-printed ISO-8601 JSON data.
    public func encodedJSONData() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    private struct SchemaEnvelope: Decodable {
        let schemaVersion: Int
    }

    /// Decodes and validates a `.obabackup` JSON payload.
    /// Reads `schemaVersion` from a minimal envelope first so future versions
    /// with incompatible shapes report `.unsupportedSchemaVersion` instead of `.corruptedArchive`.
    public static func decode(from data: Data) throws -> OBABackupArchive {
        let envelopeDecoder = JSONDecoder()
        let envelope: SchemaEnvelope
        do {
            envelope = try envelopeDecoder.decode(SchemaEnvelope.self, from: data)
        } catch {
            throw OBABackupArchiveError.corruptedArchive
        }
        guard envelope.schemaVersion == Self.currentSchemaVersion else {
            throw OBABackupArchiveError.unsupportedSchemaVersion(envelope.schemaVersion)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive: OBABackupArchive
        do {
            archive = try decoder.decode(OBABackupArchive.self, from: data)
        } catch {
            throw OBABackupArchiveError.corruptedArchive
        }
        try archive.validate()
        return archive
    }

    /// Verifies schema compatibility and identifier uniqueness across all collections.
    public func validate() throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw OBABackupArchiveError.unsupportedSchemaVersion(schemaVersion)
        }
        var seenGroups = Set<UUID>()
        for group in bookmarkGroups where !seenGroups.insert(group.id).inserted {
            throw OBABackupArchiveError.duplicateGroupIdentifier(group.id)
        }
        var seenBookmarks = Set<UUID>()
        for bookmark in bookmarks where !seenBookmarks.insert(bookmark.id).inserted {
            throw OBABackupArchiveError.duplicateBookmarkIdentifier(bookmark.id)
        }
    }

    /// Restores bookmarks, groups, and saved routes from the archive into `userDataStore` and returns
    /// the custom regions decoded from the archive.
    @discardableResult
    public func restore(
        into userDataStore: UserDataStore,
        mode: OBABackupRestoreMode
    ) throws -> [Region] {
        try validate()

        if mode == .replace {
            for existing in userDataStore.bookmarks {
                userDataStore.delete(bookmark: existing)
            }
            userDataStore.replaceBookmarkGroups(with: bookmarkGroups)
        } else {
            for group in bookmarkGroups where userDataStore.findGroup(id: group.id) == nil {
                userDataStore.upsert(bookmarkGroup: group)
            }
        }

        let groupsByID = Dictionary(uniqueKeysWithValues: userDataStore.bookmarkGroups.map { ($0.id, $0) })
        for bookmark in bookmarks.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            let isDuplicate = userDataStore.findBookmark(id: bookmark.id) != nil
                || userDataStore.checkForDuplicates(bookmark: bookmark)
            if mode == .merge, isDuplicate {
                continue
            }
            let targetGroup = bookmark.groupID.flatMap { groupsByID[$0] }
            userDataStore.add(bookmark, to: targetGroup)
        }

        if let savedRoutes {
            restore(savedRoutes, into: userDataStore, mode: mode)
        }

        return customRegions
    }

    private func restore(_ archived: [SavedRoute], into userDataStore: UserDataStore, mode: OBABackupRestoreMode) {
        if mode == .replace {
            for existing in userDataStore.savedRoutes {
                userDataStore.delete(savedRoute: existing)
            }
        }
        // What's left was here before the archive, and its copy may be newer.
        let existingIDs = Set(userDataStore.savedRoutes.map(\.id))
        for savedRoute in archived where !existingIDs.contains(savedRoute.id) {
            userDataStore.add(savedRoute: savedRoute)
        }
    }
}
