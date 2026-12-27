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
    case conflictingBookmarkRegion(String)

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
        case .conflictingBookmarkRegion(let name):
            return String.localizedStringWithFormat(
                OBALoc(
                    "backup_archive.error.conflicting_bookmark_region",
                    value: "The backup contains bookmarks for %@, but that region ID is already used by a different server.",
                    comment: "Error shown when importing bookmarks would associate them with a different transit server."
                ),
                name
            )
        }
    }
}

/// Strategy used when restoring a backup archive into an existing `UserDataStore`.
public enum OBABackupRestoreMode: String, Sendable {
    /// Preserves existing bookmarks/groups and inserts missing entries from the archive.
    case merge
    /// Replaces bookmarks and groups with the archive's snapshot.
    case replace
}

/// Portable, versioned export/import archive for user bookmarks, bookmark groups,
/// and custom regions.
public struct OBABackupArchive: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let exportedAt: Date
    public let appVersion: String?
    public let bookmarkGroups: [BookmarkGroup]
    public let bookmarks: [Bookmark]
    public let customRegions: [Region]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: Date = Date(),
        appVersion: String? = nil,
        bookmarkGroups: [BookmarkGroup],
        bookmarks: [Bookmark],
        customRegions: [Region]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.bookmarkGroups = bookmarkGroups
        self.bookmarks = bookmarks
        self.customRegions = customRegions
    }

    /// Exports current user bookmarks, groups, and custom regions into a validated archive.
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
            customRegions: customRegions.filter { $0.isCustom == true }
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

    /// Restores bookmarks and groups from the archive into `userDataStore` and returns
    /// the custom regions decoded from the archive.
    @discardableResult
    public func restore(
        into userDataStore: UserDataStore,
        mode: OBABackupRestoreMode,
        existingRegions: [Region] = []
    ) throws -> [Region] {
        try validate()

        let bookmarkRegionIDs = Set(bookmarks.map(\.regionIdentifier))
        for region in customRegions where bookmarkRegionIDs.contains(region.regionIdentifier) {
            // The API path is the same whether the server base URL ends in a slash or not.
            let incomingAPI = region.OBABaseURL.appendingPathComponent("api")
            if existingRegions.contains(where: {
                $0.regionIdentifier == region.regionIdentifier && $0.OBABaseURL.appendingPathComponent("api") != incomingAPI
            }) {
                throw OBABackupArchiveError.conflictingBookmarkRegion(region.name)
            }
        }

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

        return customRegions
    }
}
