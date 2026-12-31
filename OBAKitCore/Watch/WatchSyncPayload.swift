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

/// `Hashable` so a trip bookmark can be a `NavigationLink` value.
public struct WatchBookmark: Codable, Sendable, Identifiable, Hashable {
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

/// One active time window (`[startDate, endDate)`) for a `WatchServiceAlert`.
public struct WatchServiceAlertPeriod: Codable, Sendable, Equatable, Hashable {
    public let startDate: Date?
    public let endDate: Date?

    public init(startDate: Date? = nil, endDate: Date? = nil) {
        self.startDate = startDate
        self.endDate = endDate
    }

    /// Half-open `[startDate, endDate)` check matching GTFS-RT semantics.
    public func contains(_ date: Date) -> Bool {
        if let startDate, date < startDate {
            return false
        }
        if let endDate, date >= endDate {
            return false
        }
        return true
    }
}

/// One informed-entity selector scoped to a route, a stop, or both.
///
/// When both `routeID` and `stopID` are present, trip bookmarks (`routeID != nil`)
/// require both to match so a route+stop alert doesn't badge the same route at a
/// different stop or a different route at the same stop. Stop bookmarks (`routeID == nil`)
/// cover every route at that stop, so matching `stopID` suffices.
public struct WatchServiceAlertSelector: Codable, Sendable, Equatable, Hashable {
    public let routeID: RouteID?
    public let stopID: StopID?

    public init(routeID: RouteID? = nil, stopID: StopID? = nil) {
        self.routeID = routeID.flatMap { $0.isEmpty ? nil : $0 }
        self.stopID = stopID.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func matches(bookmark: WatchBookmark) -> Bool {
        if let routeID, let stopID {
            guard bookmark.stopID == stopID else { return false }
            if let bookmarkRouteID = bookmark.routeID {
                return bookmarkRouteID == routeID
            }
            return true
        }
        if let stopID {
            return bookmark.stopID == stopID
        }
        if let routeID {
            return bookmark.routeID == routeID
        }
        return false
    }

    public func matches(stop: Stop, arrivals: [ArrivalDeparture] = []) -> Bool {
        if let routeID, let stopID {
            guard stop.id == stopID else { return false }
            return stop.routeIDs.contains(routeID) || arrivals.contains { $0.routeID == routeID }
        }
        if let stopID {
            return stop.id == stopID
        }
        if let routeID {
            return stop.routeIDs.contains(routeID) || arrivals.contains { $0.routeID == routeID }
        }
        return false
    }
}

/// Compact, size-bounded service alert summary synced to Apple Watch and presented
/// on bookmark rows, stop arrivals, and `WatchAlertDetailView`.
public struct WatchServiceAlert: Codable, Sendable, Identifiable, Equatable, Hashable {
    public nonisolated static let maxTitleLength = 140
    public nonisolated static let maxBodyLength = 500
    public nonisolated static let maxAffectedIDs = 16
    public nonisolated static let maxActivePeriods = 32
    public nonisolated static let maxAlertsPerPayload = 12
    public nonisolated static let maxAlertPayloadBytes = 16_384

    public let id: String
    public let title: String
    public let body: String?
    public let severity: WatchServiceAlertSeverity
    public let agencyID: String?
    public let affectedRouteIDs: [RouteID]
    public let affectedStopIDs: [StopID]
    public let affectedSelectors: [WatchServiceAlertSelector]
    public let affectedAgencyIDs: [String]
    public let startDate: Date?
    public let endDate: Date?
    public let activePeriods: [WatchServiceAlertPeriod]
    public let isRegionWide: Bool

    private enum CodingKeys: String, CodingKey {
        case id, title, body, severity, agencyID, affectedRouteIDs, affectedStopIDs
        case affectedSelectors, affectedAgencyIDs, startDate, endDate, activePeriods, isRegionWide
    }

    public init(
        id: String,
        title: String,
        body: String? = nil,
        severity: WatchServiceAlertSeverity = .info,
        agencyID: String? = nil,
        affectedRouteIDs: [RouteID] = [],
        affectedStopIDs: [StopID] = [],
        affectedSelectors: [WatchServiceAlertSelector] = [],
        affectedAgencyIDs: [String] = [],
        startDate: Date? = nil,
        endDate: Date? = nil,
        activePeriods: [WatchServiceAlertPeriod] = [],
        isRegionWide: Bool = false
    ) {
        self.id = id
        self.title = Self.sanitize(title, maxLength: Self.maxTitleLength)
        let sanitizedBody = body.map { Self.sanitize($0, maxLength: Self.maxBodyLength) }
        self.body = (sanitizedBody?.isEmpty == false && sanitizedBody != self.title) ? sanitizedBody : nil
        self.severity = severity
        self.agencyID = agencyID.flatMap { $0.isEmpty ? nil : $0 }
        self.affectedRouteIDs = Array(affectedRouteIDs.prefix(Self.maxAffectedIDs))
        self.affectedStopIDs = Array(affectedStopIDs.prefix(Self.maxAffectedIDs))
        self.affectedSelectors = Array(affectedSelectors.prefix(Self.maxAffectedIDs))
        self.affectedAgencyIDs = Array(affectedAgencyIDs.prefix(Self.maxAffectedIDs))
        let boundedPeriods = Array(activePeriods.prefix(Self.maxActivePeriods))
        self.activePeriods = boundedPeriods
        self.startDate = startDate ?? boundedPeriods.first?.startDate
        self.endDate = endDate ?? boundedPeriods.first?.endDate
        self.isRegionWide = isRegionWide
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        severity = try container.decode(WatchServiceAlertSeverity.self, forKey: .severity)
        agencyID = try container.decodeIfPresent(String.self, forKey: .agencyID)
        affectedRouteIDs = try container.decode([RouteID].self, forKey: .affectedRouteIDs)
        affectedStopIDs = try container.decode([StopID].self, forKey: .affectedStopIDs)
        affectedSelectors = try container.decodeIfPresent([WatchServiceAlertSelector].self, forKey: .affectedSelectors) ?? []
        affectedAgencyIDs = try container.decodeIfPresent([String].self, forKey: .affectedAgencyIDs) ?? []
        startDate = try container.decodeIfPresent(Date.self, forKey: .startDate)
        endDate = try container.decodeIfPresent(Date.self, forKey: .endDate)
        activePeriods = try container.decodeIfPresent([WatchServiceAlertPeriod].self, forKey: .activePeriods) ?? []
        isRegionWide = try container.decode(Bool.self, forKey: .isRegionWide)
    }

    public init?(
        agencyAlert: AgencyAlert,
        matching bookmarks: [WatchBookmark],
        now: Date = Date()
    ) {
        guard agencyAlert.isActive(at: now) else { return nil }

        let scope = agencyAlert.watchEntityScope
        let matchedSelectors = scope.selectors.filter { selector in
            bookmarks.contains { selector.matches(bookmark: $0) }
        }
        let matchedAgencyIDs = scope.agencyIDs.filter { agencyID in
            bookmarks.contains { Self.bookmark($0, belongsToAgencyID: agencyID) }
        }
        let matchesByRegion = scope.isRegionWide && !bookmarks.isEmpty

        guard !matchedSelectors.isEmpty || !matchedAgencyIDs.isEmpty || matchesByRegion else { return nil }

        let matchedRoutes = Array(Set(matchedSelectors.compactMap(\.routeID))).sorted()
        let matchedStops = Array(Set(matchedSelectors.compactMap(\.stopID))).sorted()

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

        let resolvedAgencyID: String? = if matchedAgencyIDs.count == 1 && matchedSelectors.isEmpty && !scope.isRegionWide {
            matchedAgencyIDs.first
        } else if matchedAgencyIDs.isEmpty && !matchedSelectors.isEmpty && !agencyAlert.agencyID.isEmpty {
            agencyAlert.agencyID
        } else {
            nil
        }
        let periods = Self.prioritizedPeriods(
            agencyAlert.normalizedActivePeriods
                .map { WatchServiceAlertPeriod(startDate: $0.start, endDate: $0.end) }
                .filter { period in period.endDate.map { $0 > now } ?? true },
            at: now
        )
        let primary = Self.primaryPeriod(from: periods, at: now)

        self.init(
            id: agencyAlert.id,
            title: resolvedTitle,
            body: rawBody == resolvedTitle ? nil : rawBody,
            severity: agencyAlert.watchSeverity,
            agencyID: resolvedAgencyID,
            affectedRouteIDs: matchedRoutes,
            affectedStopIDs: matchedStops,
            affectedSelectors: matchedSelectors,
            affectedAgencyIDs: matchedAgencyIDs,
            startDate: primary?.startDate,
            endDate: primary?.endDate,
            activePeriods: periods,
            isRegionWide: scope.isRegionWide
        )
    }

    public init?(serviceAlert: ServiceAlert, now: Date = Date()) {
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
        var seenSelectors = Set<WatchServiceAlertSelector>()
        var selectors: [WatchServiceAlertSelector] = []
        for entity in serviceAlert.affectedEntities {
            guard entity.routeID != nil || entity.stopID != nil else { continue }
            let selector = WatchServiceAlertSelector(routeID: entity.routeID, stopID: entity.stopID)
            if seenSelectors.insert(selector).inserted {
                selectors.append(selector)
            }
        }
        let routeIDs = Array(Set(selectors.compactMap(\.routeID))).sorted()
        let stopIDs = Array(Set(selectors.compactMap(\.stopID))).sorted()
        let periods = Self.prioritizedPeriods(
            serviceAlert.activeWindows
                .sorted()
                .compactMap { window in
                    let start: Date? = window.from.timeIntervalSince1970 > 0 ? window.from : nil
                    let end: Date? = (window.to.timeIntervalSince1970 > 0 && window.to != .distantFuture) ? window.to : nil
                    if let start, let end, start > end {
                        return nil
                    }
                    return WatchServiceAlertPeriod(startDate: start, endDate: end)
                }
                .filter { period in period.endDate.map { $0 > now } ?? true },
            at: now
        )
        let primary = Self.primaryPeriod(from: periods, at: now)

        self.init(
            id: serviceAlert.id,
            title: resolvedTitle,
            body: rawBody == resolvedTitle ? nil : rawBody,
            severity: severity,
            agencyID: resolvedAgencyID,
            affectedRouteIDs: routeIDs,
            affectedStopIDs: stopIDs,
            affectedSelectors: selectors,
            startDate: primary?.startDate,
            endDate: primary?.endDate,
            activePeriods: periods,
            isRegionWide: routeIDs.isEmpty && stopIDs.isEmpty && resolvedAgencyID == nil
        )
    }

    private static func prioritizedPeriods(
        _ periods: [WatchServiceAlertPeriod],
        at date: Date
    ) -> [WatchServiceAlertPeriod] {
        let activeNow = periods.filter { $0.contains(date) }
        let upcoming = periods
            .enumerated()
            .filter { !$0.element.contains(date) }
            .sorted { lhs, rhs in
                let lhsStart = lhs.element.startDate ?? .distantFuture
                let rhsStart = rhs.element.startDate ?? .distantFuture
                if lhsStart != rhsStart {
                    return lhsStart < rhsStart
                }
                let lhsEnd = lhs.element.endDate ?? .distantFuture
                let rhsEnd = rhs.element.endDate ?? .distantFuture
                if lhsEnd != rhsEnd {
                    return lhsEnd < rhsEnd
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        return activeNow + upcoming
    }

    /// Follows GTFS-RT half-open `[startDate, endDate)` semantics across all
    /// synced active periods so multi-period alerts stay visible on the watch
    /// during later periods and expired alerts stop showing without a phone sync.
    public func isActive(at date: Date = Date()) -> Bool {
        if !activePeriods.isEmpty {
            return activePeriods.contains { $0.contains(date) }
        }
        return WatchServiceAlertPeriod(startDate: startDate, endDate: endDate).contains(date)
    }

    /// Returns the period covering `date`, falling back to the next upcoming
    /// period or the stored `startDate`/`endDate` summary.
    public func activePeriod(at date: Date = Date()) -> WatchServiceAlertPeriod? {
        if !activePeriods.isEmpty {
            return Self.primaryPeriod(from: activePeriods, at: date)
        }
        guard startDate != nil || endDate != nil else { return nil }
        return WatchServiceAlertPeriod(startDate: startDate, endDate: endDate)
    }

    private static func primaryPeriod(from periods: [WatchServiceAlertPeriod], at date: Date) -> WatchServiceAlertPeriod? {
        if let active = periods.first(where: { $0.contains(date) }) {
            return active
        }
        if let upcoming = periods
            .filter({ ($0.startDate ?? .distantPast) >= date })
            .min(by: { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) }) {
            return upcoming
        }
        return periods.first
    }

    public func matches(bookmark: WatchBookmark) -> Bool {
        if isRegionWide {
            return true
        }
        if affectedAgencyIDs.contains(where: { Self.bookmark(bookmark, belongsToAgencyID: $0) }) {
            return true
        }
        if !affectedSelectors.isEmpty {
            return affectedSelectors.contains { $0.matches(bookmark: bookmark) }
        }
        if !affectedStopIDs.isEmpty || !affectedRouteIDs.isEmpty {
            if affectedStopIDs.contains(bookmark.stopID) {
                return true
            }
            if let routeID = bookmark.routeID, affectedRouteIDs.contains(routeID) {
                return true
            }
            return false
        }
        if affectedAgencyIDs.isEmpty, let agencyID, !agencyID.isEmpty {
            return Self.bookmark(bookmark, belongsToAgencyID: agencyID)
        }
        return false
    }

    public func matches(stop: Stop, arrivals: [ArrivalDeparture] = []) -> Bool {
        if isRegionWide {
            return true
        }
        if affectedAgencyIDs.contains(where: { Self.stop(stop, arrivals: arrivals, belongsToAgencyID: $0) }) {
            return true
        }
        if !affectedSelectors.isEmpty {
            return affectedSelectors.contains { $0.matches(stop: stop, arrivals: arrivals) }
        }
        if !affectedStopIDs.isEmpty || !affectedRouteIDs.isEmpty {
            if affectedStopIDs.contains(stop.id) {
                return true
            }
            let routeIDs = Set(stop.routeIDs + arrivals.map(\.routeID))
            return !routeIDs.isDisjoint(with: affectedRouteIDs)
        }
        if affectedAgencyIDs.isEmpty, let agencyID, !agencyID.isEmpty {
            return Self.stop(stop, arrivals: arrivals, belongsToAgencyID: agencyID)
        }
        return false
    }

    private nonisolated static func bookmark(_ bookmark: WatchBookmark, belongsToAgencyID agencyID: String) -> Bool {
        let prefix = "\(agencyID)_"
        return bookmark.stopID.hasPrefix(prefix) || bookmark.routeID?.hasPrefix(prefix) == true
    }

    private static func stop(_ stop: Stop, arrivals: [ArrivalDeparture], belongsToAgencyID agencyID: String) -> Bool {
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
                    affectedSelectors: candidate.affectedSelectors,
                    affectedAgencyIDs: candidate.affectedAgencyIDs,
                    startDate: candidate.startDate,
                    endDate: candidate.endDate,
                    activePeriods: candidate.activePeriods,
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
        let stripped = raw.replacingOccurrences(
            of: "(?s)<!--.*?-->|<!\\[CDATA\\[.*?\\]\\]>|<!DOCTYPE[^>]*>|</?[A-Za-z][A-Za-z0-9:-]*(?:/>|>|\\s(?:\"[^\"]*\"|'[^']*'|[^\"'>])*>)",
            with: " ",
            options: .regularExpression
        )
        let decoded = decodeHTMLEntities(stripped)
        let collapsed = decoded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxLength else { return collapsed }
        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: max(1, maxLength - 1))
        return String(collapsed[..<endIndex]).trimmingCharacters(in: .whitespaces) + "…"
    }

    private nonisolated static func decodeHTMLEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }

        let namedEntities: [Substring: String] = [
            "amp": "&",
            "lt": "<",
            "gt": ">",
            "quot": "\"",
            "apos": "'",
            "nbsp": " ",
            "ndash": "–",
            "mdash": "—",
            "hellip": "…",
            "bull": "•",
            "lsquo": "‘",
            "rsquo": "’",
            "ldquo": "“",
            "rdquo": "”"
        ]

        var result = ""
        result.reserveCapacity(text.count)
        var cursor = text.startIndex

        while let ampIndex = text[cursor...].firstIndex(of: "&") {
            result.append(contentsOf: text[cursor..<ampIndex])

            let searchStart = text.index(after: ampIndex)
            let searchEnd = text.index(ampIndex, offsetBy: 12, limitedBy: text.endIndex) ?? text.endIndex
            if let semiIndex = text[searchStart..<searchEnd].firstIndex(of: ";") {
                let entity = text[searchStart..<semiIndex]
                if let replacement = namedEntities[entity] {
                    result.append(replacement)
                    cursor = text.index(after: semiIndex)
                    continue
                }
                if entity.hasPrefix("#") {
                    let digits = entity.dropFirst()
                    let scalarValue: UInt32? = if digits.hasPrefix("x") || digits.hasPrefix("X") {
                        UInt32(digits.dropFirst(), radix: 16)
                    } else {
                        UInt32(digits, radix: 10)
                    }
                    if let scalarValue, scalarValue > 0, let scalar = UnicodeScalar(scalarValue) {
                        result.append(Character(scalar))
                        cursor = text.index(after: semiIndex)
                        continue
                    }
                }
            }

            result.append("&")
            cursor = searchStart
        }

        result.append(contentsOf: text[cursor...])
        return result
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
