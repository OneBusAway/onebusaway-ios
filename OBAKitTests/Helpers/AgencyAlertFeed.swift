//
//  AgencyAlertFeed.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
@testable import OBAKitCore

/// Alerts as a OneBusAway server's alerts-for-agency feed sends them for King
/// County Metro (agency 1): every informed entity names the agency, and route
/// and stop IDs come without it, "100447" for route 49.
enum AgencyAlertFeed {
    /// One informed entity. Neither ID makes it a selector for the whole agency.
    struct Target {
        var route: String?
        var stop: String?

        static func route(_ id: String) -> Target { Target(route: id) }
        static func stop(_ id: String) -> Target { Target(stop: id) }
        static func route(_ route: String, at stop: String) -> Target { Target(route: route, stop: stop) }
        static let agency = Target()
    }

    /// `nonisolated` so the mock server's `@Sendable` matchers can read it.
    nonisolated static let agencyID = "1"

    static func entity(
        _ id: String,
        title: String,
        _ targets: [Target],
        from start: Date? = nil,
        until end: Date? = nil
    ) -> TransitRealtime_FeedEntity {
        var alert = TransitRealtime_Alert()
        alert.informedEntity = targets.map { target in
            var entity = TransitRealtime_EntitySelector()
            entity.agencyID = agencyID
            if let route = target.route { entity.routeID = route }
            if let stop = target.stop { entity.stopID = stop }
            return entity
        }
        var header = TransitRealtime_TranslatedString.Translation()
        header.language = "en"
        header.text = title
        alert.headerText.translation = [header]
        if start != nil || end != nil {
            var period = TransitRealtime_TimeRange()
            if let start { period.start = UInt64(start.timeIntervalSince1970) }
            if let end { period.end = UInt64(end.timeIntervalSince1970) }
            alert.activePeriod = [period]
        }
        var entity = TransitRealtime_FeedEntity()
        entity.id = id
        entity.alert = alert
        return entity
    }

    static func data(_ entities: [TransitRealtime_FeedEntity]) throws -> Data {
        var feed = TransitRealtime_FeedMessage()
        feed.header.gtfsRealtimeVersion = "2.0"
        feed.entity = entities
        return try feed.serializedData()
    }

    /// King County Metro, as the agencies fixture has it.
    static func metro() throws -> AgencyWithCoverage {
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        guard let metro = agencies.first(where: { $0.agencyID == agencyID }) else {
            throw CocoaError(.coderValueNotFound)
        }
        return metro
    }

    static func alerts(_ entities: [TransitRealtime_FeedEntity]) throws -> [AgencyAlert] {
        let metro = try metro()
        return try entities.map { try AgencyAlert(feedEntity: $0, agency: metro) }
    }

    /// Serves `entities` as agency 1's feed, and no alerts for the other
    /// agencies or from Obaco. Register before any broader alerts stub.
    static func stub(_ dataLoader: MockDataLoader, _ entities: [TransitRealtime_FeedEntity]) throws {
        let feed = try data(entities)
        let empty = try data([])
        let feedPath = "/api/gtfs_realtime/alerts-for-agency/\(agencyID).pb"
        dataLoader.mock(data: feed) { $0.url?.path.hasSuffix(feedPath) ?? false }
        dataLoader.mock(data: empty) { $0.url?.path.contains("/api/gtfs_realtime/alerts-for-agency/") ?? false }
        dataLoader.mock(data: empty) { $0.url?.absoluteString.contains("alerts.pb") ?? false }
    }
}
