//
//  BookmarkSnapshot.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// An immutable, `Sendable` value snapshot of a `Bookmark` for safe cross-actor
/// reads and background loading without touching reference-type model instances.
public struct BookmarkSnapshot: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let groupID: UUID?
    public let name: String
    public let regionIdentifier: Int
    public let stopID: StopID
    public let stopName: String
    public let isFavorite: Bool
    public let isPinned: Bool
    public let sortOrder: Int
    public let dateCreated: Date
    public let routeShortName: String?
    public let tripHeadsign: String?
    public let routeID: RouteID?
    public let destinationStopID: StopID?
    public let destinationStopName: String?

    public init(
        id: UUID = UUID(),
        groupID: UUID? = nil,
        name: String,
        regionIdentifier: Int,
        stopID: StopID,
        stopName: String,
        isFavorite: Bool = false,
        isPinned: Bool = false,
        sortOrder: Int = .max,
        dateCreated: Date = .distantPast,
        routeShortName: String? = nil,
        tripHeadsign: String? = nil,
        routeID: RouteID? = nil,
        destinationStopID: StopID? = nil,
        destinationStopName: String? = nil
    ) {
        self.id = id
        self.groupID = groupID
        self.name = name
        self.regionIdentifier = regionIdentifier
        self.stopID = stopID
        self.stopName = stopName
        self.isFavorite = isFavorite
        self.isPinned = isPinned
        self.sortOrder = sortOrder
        self.dateCreated = dateCreated
        self.routeShortName = routeShortName
        self.tripHeadsign = tripHeadsign
        self.routeID = routeID
        self.destinationStopID = destinationStopID
        self.destinationStopName = destinationStopName
    }

    /// Captures an immutable snapshot of `bookmark` on the caller's actor.
    public init(_ bookmark: Bookmark) {
        self.init(
            id: bookmark.id,
            groupID: bookmark.groupID,
            name: bookmark.name,
            regionIdentifier: bookmark.regionIdentifier,
            stopID: bookmark.stopID,
            stopName: bookmark.stop.name,
            isFavorite: bookmark.isFavorite,
            isPinned: bookmark.isPinned,
            sortOrder: bookmark.sortOrder,
            dateCreated: bookmark.dateCreated,
            routeShortName: bookmark.routeShortName,
            tripHeadsign: bookmark.tripHeadsign,
            routeID: bookmark.routeID,
            destinationStopID: bookmark.destinationStopID,
            destinationStopName: bookmark.destinationStopName
        )
    }

    public var isTripBookmark: Bool {
        routeShortName != nil && routeID != nil && tripHeadsign != nil
    }

    /// `true` for a trip bookmark that also tracks the rider's arrival at a destination stop.
    public var hasDestination: Bool {
        isTripBookmark && destinationStopID != nil
    }

    /// Returns `true` if the receiver's content fields match `other`,
    /// mirroring `Bookmark.isEqualish(_:)`.
    public func isEqualish(_ other: BookmarkSnapshot) -> Bool {
        name == other.name &&
        regionIdentifier == other.regionIdentifier &&
        stopID == other.stopID &&
        routeShortName == other.routeShortName &&
        tripHeadsign == other.tripHeadsign &&
        routeID == other.routeID &&
        destinationStopID == other.destinationStopID
    }
}

/// An immutable, `Sendable` value snapshot of a `BookmarkGroup` for safe
/// cross-actor reads and background resolution.
public struct BookmarkGroupSnapshot: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let name: String
    public let sortOrder: Int

    public init(id: UUID = UUID(), name: String, sortOrder: Int) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
    }

    /// Captures an immutable snapshot of `group` on the caller's actor.
    public init(_ group: BookmarkGroup) {
        self.init(id: group.id, name: group.name, sortOrder: group.sortOrder)
    }
}

public extension Bookmark {
    /// Returns an immutable, `Sendable` value snapshot of this bookmark's current state.
    var snapshot: BookmarkSnapshot {
        BookmarkSnapshot(self)
    }
}

public extension BookmarkGroup {
    /// Returns an immutable, `Sendable` value snapshot of this group's current state.
    var snapshot: BookmarkGroupSnapshot {
        BookmarkGroupSnapshot(self)
    }
}

public extension BookmarksStoreProtocol {
    /// Immutable value snapshots of all stored bookmarks, safe to send across actor boundaries.
    var bookmarkSnapshots: [BookmarkSnapshot] {
        bookmarks.map(BookmarkSnapshot.init)
    }

    /// Immutable value snapshots of all stored bookmark groups, safe to send across actor boundaries.
    var bookmarkGroupSnapshots: [BookmarkGroupSnapshot] {
        bookmarkGroups.map(BookmarkGroupSnapshot.init)
    }
}
