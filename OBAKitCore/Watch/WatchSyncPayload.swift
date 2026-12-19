//
//  WatchSyncPayload.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import CryptoKit

// MARK: - WatchBookmark

public struct WatchBookmark: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let groupID: UUID?
    public let name: String
    public let regionIdentifier: Int32
    public let stopID: StopID
    public let stopName: String
    public let stopDirection: String?
    public let latitude: Double
    public let longitude: Double
    public let isFavorite: Bool
    public let routeID: RouteID?
    public let routeShortName: String?
    public let tripHeadsign: String?

    public var isTripBookmark: Bool {
        routeID != nil
    }

    public init(
        id: UUID,
        groupID: UUID? = nil,
        name: String,
        regionIdentifier: Int32,
        stopID: StopID,
        stopName: String,
        stopDirection: String? = nil,
        latitude: Double,
        longitude: Double,
        isFavorite: Bool,
        routeID: RouteID? = nil,
        routeShortName: String? = nil,
        tripHeadsign: String? = nil
    ) {
        self.id = id
        self.groupID = groupID
        self.name = name
        self.regionIdentifier = regionIdentifier
        self.stopID = stopID
        self.stopName = stopName
        self.stopDirection = stopDirection
        self.latitude = latitude
        self.longitude = longitude
        self.isFavorite = isFavorite
        self.routeID = routeID
        self.routeShortName = routeShortName
        self.tripHeadsign = tripHeadsign
    }

    public init(bookmark: Bookmark) {
        self.id = bookmark.id
        self.groupID = bookmark.groupID
        self.name = bookmark.name
        self.regionIdentifier = Int32(clamping: bookmark.regionIdentifier)
        self.stopID = bookmark.stopID
        self.stopName = bookmark.stop.name
        self.stopDirection = bookmark.stop.direction.canonicalAbbreviation
        self.latitude = bookmark.stop.location.coordinate.latitude
        self.longitude = bookmark.stop.location.coordinate.longitude
        self.isFavorite = bookmark.isFavorite
        self.routeID = bookmark.routeID
        self.routeShortName = bookmark.routeShortName
        self.tripHeadsign = bookmark.tripHeadsign
    }

    public var stop: Stop {
        Stop(watchBookmark: self)
    }
}

// MARK: - WatchBookmarkGroup

public struct WatchBookmarkGroup: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    public init(group: BookmarkGroup) {
        self.id = group.id
        self.name = group.name
    }
}

// MARK: - WatchServiceAlert

public enum WatchServiceAlertSeverity: String, Codable, Sendable, Equatable, Hashable, Comparable {
    case info
    case warning
    case severe

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = Self(rawValue: rawValue) ?? .info
    }

    private var rank: Int {
        switch self {
        case .info: return 0
        case .warning: return 1
        case .severe: return 2
        }
    }

    public static func < (lhs: WatchServiceAlertSeverity, rhs: WatchServiceAlertSeverity) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// Compact, size-bounded service alert summary synced to Apple Watch and presented
/// on bookmark rows, stop arrivals, and `WatchAlertDetailView`.
public struct WatchServiceAlert: Codable, Sendable, Identifiable, Equatable, Hashable {
    public nonisolated static let maxTitleLength = 140
    public nonisolated static let maxBodyLength = 500
    public nonisolated static let maxAffectedIDs = 16
    public nonisolated static let maxAlertsPerPayload = 12
    public nonisolated static let maxAlertPayloadBytes = 16_384

    public let id: String
    public let title: String
    public let body: String?
    public let severity: WatchServiceAlertSeverity
    public let agencyID: String?
    public let affectedRouteIDs: [RouteID]
    public let affectedStopIDs: [StopID]
    public let startDate: Date?
    public let endDate: Date?
    public let isRegionWide: Bool

    public init(
        id: String,
        title: String,
        body: String? = nil,
        severity: WatchServiceAlertSeverity = .info,
        agencyID: String? = nil,
        affectedRouteIDs: [RouteID] = [],
        affectedStopIDs: [StopID] = [],
        startDate: Date? = nil,
        endDate: Date? = nil,
        isRegionWide: Bool = false
    ) {
        self.id = id
        self.title = Self.sanitize(title, maxLength: Self.maxTitleLength)
        let sanitizedBody = body.map { Self.sanitize($0, maxLength: Self.maxBodyLength) }
        self.body = (sanitizedBody?.isEmpty == false) ? sanitizedBody : nil
        self.severity = severity
        self.agencyID = agencyID.flatMap { $0.isEmpty ? nil : $0 }
        self.affectedRouteIDs = Array(affectedRouteIDs.prefix(Self.maxAffectedIDs))
        self.affectedStopIDs = Array(affectedStopIDs.prefix(Self.maxAffectedIDs))
        self.startDate = startDate
        self.endDate = endDate
        self.isRegionWide = isRegionWide
    }

    public init?(
        agencyAlert: AgencyAlert,
        matching bookmarks: [WatchBookmark],
        now: Date = Date()
    ) {
        guard agencyAlert.isActive(at: now) else { return nil }

        let bookmarkedStopIDs = Set(bookmarks.map(\.stopID))
        let bookmarkedRouteIDs = Set(bookmarks.compactMap(\.routeID))
        let alertStopIDs = agencyAlert.affectedStopIDs
        let alertRouteIDs = agencyAlert.affectedRouteIDs

        let matchedStops = alertStopIDs.filter { bookmarkedStopIDs.contains($0) }
        let matchedRoutes = alertRouteIDs.filter { bookmarkedRouteIDs.contains($0) }

        let matchesByEntity = !matchedStops.isEmpty || !matchedRoutes.isEmpty
        let hasSpecificTargets = !alertStopIDs.isEmpty || !alertRouteIDs.isEmpty

        let matchesByAgencyOrRegion: Bool
        if hasSpecificTargets {
            matchesByAgencyOrRegion = false
        } else if agencyAlert.isRegionWide {
            matchesByAgencyOrRegion = !bookmarks.isEmpty
        } else {
            let prefix = "\(agencyAlert.agencyID)_"
            matchesByAgencyOrRegion = bookmarks.contains {
                $0.stopID.hasPrefix(prefix) || $0.routeID?.hasPrefix(prefix) == true
            }
        }

        guard matchesByEntity || matchesByAgencyOrRegion else { return nil }

        let rawTitle = agencyAlert.title()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBody = agencyAlert.body()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle: String
        if let rawTitle, !rawTitle.isEmpty {
            resolvedTitle = rawTitle
        } else if let rawBody, !rawBody.isEmpty {
            resolvedTitle = rawBody
        } else {
            resolvedTitle = Strings.serviceAlert
        }

        let resolvedAgencyID: String? = agencyAlert.agencyID.isEmpty ? nil : agencyAlert.agencyID
        let normalizedEndDate = agencyAlert.endDate.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }

        self.init(
            id: agencyAlert.id,
            title: resolvedTitle,
            body: rawBody == resolvedTitle ? nil : rawBody,
            severity: agencyAlert.watchSeverity,
            agencyID: resolvedAgencyID,
            affectedRouteIDs: matchedRoutes.isEmpty ? alertRouteIDs : matchedRoutes,
            affectedStopIDs: matchedStops.isEmpty ? alertStopIDs : matchedStops,
            startDate: agencyAlert.startDate,
            endDate: normalizedEndDate,
            isRegionWide: agencyAlert.isRegionWide
        )
    }

    public init?(serviceAlert: ServiceAlert) {
        let rawTitle = serviceAlert.summary?.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBody = serviceAlert.situationDescription?.value.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle: String
        if let rawTitle, !rawTitle.isEmpty {
            resolvedTitle = rawTitle
        } else if let rawBody, !rawBody.isEmpty {
            resolvedTitle = rawBody
        } else {
            resolvedTitle = Strings.serviceAlert
        }

        let lowerSeverity = serviceAlert.severity.lowercased()
        let severity: WatchServiceAlertSeverity
        if lowerSeverity.contains("severe") {
            severity = .severe
        } else if lowerSeverity.contains("warn") {
            severity = .warning
        } else {
            severity = .info
        }

        let agencyIDs = Array(Set(serviceAlert.affectedEntities.compactMap(\.agencyID).filter { !$0.isEmpty })).sorted()
        let resolvedAgencyID = agencyIDs.count == 1 ? agencyIDs.first : nil
        let routeIDs = Array(Set(serviceAlert.affectedEntities.compactMap(\.routeID))).sorted()
        let stopIDs = Array(Set(serviceAlert.affectedEntities.compactMap(\.stopID))).sorted()
        let window = serviceAlert.activeWindows.sorted().first

        self.init(
            id: serviceAlert.id,
            title: resolvedTitle,
            body: rawBody == resolvedTitle ? nil : rawBody,
            severity: severity,
            agencyID: resolvedAgencyID,
            affectedRouteIDs: routeIDs,
            affectedStopIDs: stopIDs,
            startDate: window?.from,
            endDate: window?.to,
            isRegionWide: routeIDs.isEmpty && stopIDs.isEmpty && resolvedAgencyID == nil
        )
    }

    /// Follows GTFS-RT half-open `[startDate, endDate)` semantics so expired
    /// or not-yet-started synced alerts stop showing on the watch even before
    /// the companion iPhone sends a new payload.
    public func isActive(at date: Date = Date()) -> Bool {
        if let startDate, date < startDate {
            return false
        }
        if let endDate, date >= endDate {
            return false
        }
        return true
    }

    public func matches(bookmark: WatchBookmark) -> Bool {
        if !affectedStopIDs.isEmpty || !affectedRouteIDs.isEmpty {
            if affectedStopIDs.contains(bookmark.stopID) {
                return true
            }
            if let routeID = bookmark.routeID, affectedRouteIDs.contains(routeID) {
                return true
            }
            return false
        }
        if isRegionWide {
            return true
        }
        if let agencyID, !agencyID.isEmpty {
            let prefix = "\(agencyID)_"
            return bookmark.stopID.hasPrefix(prefix) || bookmark.routeID?.hasPrefix(prefix) == true
        }
        return false
    }

    public func matches(stop: Stop, arrivals: [ArrivalDeparture] = []) -> Bool {
        if !affectedStopIDs.isEmpty || !affectedRouteIDs.isEmpty {
            if affectedStopIDs.contains(stop.id) {
                return true
            }
            let routeIDs = Set(stop.routeIDs + arrivals.map(\.routeID))
            return !routeIDs.isDisjoint(with: affectedRouteIDs)
        }
        if isRegionWide {
            return true
        }
        if let agencyID, !agencyID.isEmpty {
            let prefix = "\(agencyID)_"
            if stop.id.hasPrefix(prefix) {
                return true
            }
            if let routes = stop.routes, routes.contains(where: { $0.agencyID == agencyID || $0.agency?.id == agencyID }) {
                return true
            }
            let routeIDs = stop.routeIDs + arrivals.map(\.routeID)
            return routeIDs.contains { $0.hasPrefix(prefix) }
        }
        return false
    }

    /// Selects, compacts, deduplicates, and byte-bounds alerts relevant to `bookmarks`.
    public static func compactSummaries(
        from agencyAlerts: [AgencyAlert],
        matching bookmarks: [WatchBookmark],
        maxCount: Int = maxAlertsPerPayload,
        maxTotalBytes: Int = maxAlertPayloadBytes,
        now: Date = Date()
    ) -> [WatchServiceAlert] {
        guard !bookmarks.isEmpty, maxCount > 0, maxTotalBytes > 0 else { return [] }

        var seenIDs = Set<String>()
        let candidates = agencyAlerts
            .compactMap { WatchServiceAlert(agencyAlert: $0, matching: bookmarks, now: now) }
            .filter { seenIDs.insert($0.id).inserted }
            .sorted { lhs, rhs in
                if lhs.severity != rhs.severity {
                    return lhs.severity > rhs.severity
                }
                let lhsDate = lhs.startDate ?? .distantPast
                let rhsDate = rhs.startDate ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return lhs.id < rhs.id
            }

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary

        var selected: [WatchServiceAlert] = []
        for candidate in candidates.prefix(maxCount) {
            let trial = selected + [candidate]
            if let encoded = try? encoder.encode(trial), encoded.count <= maxTotalBytes {
                selected = trial
            } else {
                let bodyless = WatchServiceAlert(
                    id: candidate.id,
                    title: candidate.title,
                    body: nil,
                    severity: candidate.severity,
                    agencyID: candidate.agencyID,
                    affectedRouteIDs: candidate.affectedRouteIDs,
                    affectedStopIDs: candidate.affectedStopIDs,
                    startDate: candidate.startDate,
                    endDate: candidate.endDate,
                    isRegionWide: candidate.isRegionWide
                )
                let fallbackTrial = selected + [bodyless]
                if let encoded = try? encoder.encode(fallbackTrial), encoded.count <= maxTotalBytes {
                    selected = fallbackTrial
                }
            }
        }
        return selected
    }

    private nonisolated static func sanitize(_ raw: String, maxLength: Int) -> String {
        let stripped = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let collapsed = stripped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: max(1, maxLength - 1))
        return String(collapsed[..<endIndex]).trimmingCharacters(in: .whitespaces) + "…"
    }
}

// MARK: - WatchSyncPayload

public struct WatchSyncPayload: Codable, Sendable, Equatable {
    public let schemaVersion: Int32
    public let revision: String
    public let sequenceNumber: Int64
    public let epoch: UUID?
    public let bookmarks: [WatchBookmark]
    public let groups: [WatchBookmarkGroup]
    public let region: Region?
    public let alerts: [WatchServiceAlert]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, revision, sequenceNumber, epoch, bookmarks, groups, region, alerts
    }

    public init(
        schemaVersion: Int32 = 1,
        sequenceNumber: Int64 = 0,
        epoch: UUID? = nil,
        bookmarks: [WatchBookmark],
        groups: [WatchBookmarkGroup],
        region: Region?,
        alerts: [WatchServiceAlert] = []
    ) throws {
        let revision = try Self.computeRevision(
            schemaVersion: schemaVersion,
            bookmarks: bookmarks,
            groups: groups,
            region: region,
            alerts: alerts
        )
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.sequenceNumber = sequenceNumber
        self.epoch = epoch
        self.bookmarks = bookmarks
        self.groups = groups
        self.region = region
        self.alerts = alerts
    }

    public init(
        schemaVersion: Int32,
        revision: String,
        sequenceNumber: Int64 = 0,
        epoch: UUID? = nil,
        bookmarks: [WatchBookmark],
        groups: [WatchBookmarkGroup],
        region: Region?,
        alerts: [WatchServiceAlert] = []
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.sequenceNumber = sequenceNumber
        self.epoch = epoch
        self.bookmarks = bookmarks
        self.groups = groups
        self.region = region
        self.alerts = alerts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(Int32.self, forKey: .schemaVersion)
        self.revision = try container.decode(String.self, forKey: .revision)
        self.sequenceNumber = try container.decodeIfPresent(Int64.self, forKey: .sequenceNumber) ?? 0
        self.epoch = try container.decodeIfPresent(UUID.self, forKey: .epoch)
        self.bookmarks = try container.decode([WatchBookmark].self, forKey: .bookmarks)
        self.groups = try container.decode([WatchBookmarkGroup].self, forKey: .groups)
        self.region = try container.decodeIfPresent(Region.self, forKey: .region)
        self.alerts = try container.decodeIfPresent([WatchServiceAlert].self, forKey: .alerts) ?? []
    }

    public static func computeRevision(
        schemaVersion: Int32,
        bookmarks: [WatchBookmark],
        groups: [WatchBookmarkGroup],
        region: Region?,
        alerts: [WatchServiceAlert] = []
    ) throws -> String {
        let unhashedPayload = WatchSyncPayload(
            schemaVersion: schemaVersion,
            revision: "",
            sequenceNumber: 0,
            epoch: nil,
            bookmarks: bookmarks,
            groups: groups,
            region: region,
            alerts: alerts
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(unhashedPayload)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public func encodeToBinaryPlist() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }

    public static func decode(fromBinaryPlist data: Data) throws -> WatchSyncPayload {
        let decoder = PropertyListDecoder()
        return try decoder.decode(WatchSyncPayload.self, from: data)
    }
}
