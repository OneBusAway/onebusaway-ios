//
//  WatchServiceAlertsSyncTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class WatchServiceAlertsSyncTests: OBATestCase {

    private final class FakeWatchSyncBridge: BookmarkWatchSyncBridge {
        var canSendToWatch = false
        var lastSentPayload: WatchSyncPayload?
        var lastSentRevision: String? { lastSentPayload?.revision }
        func activate() {}
        func send(payload: WatchSyncPayload) throws {
            lastSentPayload = payload
        }
    }

    private func makeBookmark(
        id: UUID = UUID(),
        stopID: StopID = "1_100",
        routeID: RouteID? = "1_40"
    ) -> WatchBookmark {
        WatchBookmark(
            id: id,
            name: "Downtown",
            regionIdentifier: 1,
            stopID: stopID,
            stopName: "3rd & Pike",
            latitude: 47.6097,
            longitude: -122.3378,
            isFavorite: true,
            routeID: routeID,
            routeShortName: routeID == nil ? nil : "40",
            tripHeadsign: routeID == nil ? nil : "Downtown"
        )
    }

    private func makeAgencyAlert(
        id: String,
        agencyID: String = "",
        agency: AgencyWithCoverage? = nil,
        routeIDs: [String] = [],
        stopIDs: [String] = [],
        severity: TransitRealtime_Alert.SeverityLevel = .warning,
        title: String,
        body: String? = nil,
        start: Date? = nil,
        end: Date? = nil,
        periods: [(start: Date?, end: Date?)] = []
    ) throws -> AgencyAlert {
        var entitySelectors: [TransitRealtime_EntitySelector] = []
        if routeIDs.isEmpty && stopIDs.isEmpty {
            var sel = TransitRealtime_EntitySelector()
            sel.agencyID = agencyID
            entitySelectors.append(sel)
        } else {
            for routeID in routeIDs {
                var sel = TransitRealtime_EntitySelector()
                sel.agencyID = agencyID
                sel.routeID = routeID
                entitySelectors.append(sel)
            }
            for stopID in stopIDs {
                var sel = TransitRealtime_EntitySelector()
                sel.agencyID = agencyID
                sel.stopID = stopID
                entitySelectors.append(sel)
            }
        }

        var header = TransitRealtime_TranslatedString.Translation()
        header.language = "en"
        header.text = title

        var alert = TransitRealtime_Alert()
        alert.severityLevel = severity
        alert.informedEntity = entitySelectors
        alert.headerText.translation = [header]

        if let body {
            var desc = TransitRealtime_TranslatedString.Translation()
            desc.language = "en"
            desc.text = body
            alert.descriptionText.translation = [desc]
        }

        let resolvedPeriods: [(start: Date?, end: Date?)] = if !periods.isEmpty {
            periods
        } else if start != nil || end != nil {
            [(start, end)]
        } else {
            []
        }

        if !resolvedPeriods.isEmpty {
            alert.activePeriod = resolvedPeriods.map { entry in
                var period = TransitRealtime_TimeRange()
                if let entryStart = entry.start {
                    period.start = UInt64(max(0, entryStart.timeIntervalSince1970))
                }
                if let entryEnd = entry.end {
                    period.end = UInt64(max(0, entryEnd.timeIntervalSince1970))
                }
                return period
            }
        }

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = id
        feedEntity.alert = alert

        return try AgencyAlert(feedEntity: feedEntity, agency: agency)
    }

    @Test func `Compact summaries filter to matching active alerts and sort by severity`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")

        let matchingInfo = try makeAgencyAlert(
            id: "info-1",
            routeIDs: ["1_40", "1_999"],
            severity: .info,
            title: "<p>Minor delay on Route 40</p>",
            body: "Expect 5 min delays."
        )
        let matchingSevere = try makeAgencyAlert(
            id: "severe-1",
            stopIDs: ["1_100"],
            severity: .severe,
            title: "Stop closed",
            body: "Use stop 1_101 instead."
        )
        let unrelatedAlert = try makeAgencyAlert(
            id: "unrelated-1",
            routeIDs: ["1_550"],
            severity: .severe,
            title: "Unrelated route"
        )
        let expiredAlert = try makeAgencyAlert(
            id: "expired-1",
            routeIDs: ["1_40"],
            severity: .severe,
            title: "Expired detour",
            start: now.addingTimeInterval(-7_200),
            end: now.addingTimeInterval(-3_600)
        )

        let summaries = WatchServiceAlert.compactSummaries(
            from: [matchingInfo, unrelatedAlert, expiredAlert, matchingSevere],
            matching: [bookmark],
            now: now
        )

        #expect(summaries.map(\.id) == ["severe-1", "info-1"])
        #expect(summaries[0].severity == .severe)
        #expect(summaries[1].severity == .info)
        #expect(summaries[1].title == "Minor delay on Route 40")
        #expect(summaries[1].affectedRouteIDs == ["1_40"])
    }

    @Test func `Payload byte budget caps alerts well below WatchConnectivity limit`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")

        let hugeBody = String(repeating: "Detour via 4th Ave due to construction. ", count: 40)
        let alerts = try (0..<30).map { index in
            try makeAgencyAlert(
                id: "alert-\(index)",
                routeIDs: ["1_40"],
                severity: index % 2 == 0 ? .severe : .warning,
                title: "Service Disruption #\(index): " + String(repeating: "A", count: 200),
                body: hugeBody
            )
        }

        let compact = WatchServiceAlert.compactSummaries(from: alerts, matching: [bookmark], now: now)
        #expect(compact.count <= WatchServiceAlert.maxAlertsPerPayload)
        #expect(compact.allSatisfy { $0.title.count <= WatchServiceAlert.maxTitleLength })
        #expect(compact.allSatisfy { ($0.body?.count ?? 0) <= WatchServiceAlert.maxBodyLength })

        let payload = try WatchSyncPayload(
            bookmarks: [bookmark],
            groups: [],
            region: Fixtures.pugetSoundRegion,
            alerts: compact
        )
        let data = try payload.encodeToBinaryPlist()
        // WatchConnectivity applicationContext limit is ~65 KB; verify generous headroom.
        #expect(data.count < 32_768)
    }

    @Test func `Binary plist round-trips alerts and preserves backward compatibility with legacy payloads`() throws {
        let alert = WatchServiceAlert(
            id: "a1",
            title: "Route 40 reroute",
            body: "Detouring around Fremont Bridge.",
            severity: .warning,
            affectedRouteIDs: ["1_40"],
            affectedStopIDs: ["1_100"],
            startDate: Date(timeIntervalSince1970: 1_700_000_000),
            endDate: Date(timeIntervalSince1970: 1_700_003_600)
        )
        let bookmark = makeBookmark()

        let payload = try WatchSyncPayload(
            schemaVersion: 1,
            sequenceNumber: 7,
            bookmarks: [bookmark],
            groups: [],
            region: nil,
            alerts: [alert]
        )
        let data = try payload.encodeToBinaryPlist()
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: data)

        #expect(decoded.alerts == [alert])

        // Legacy payload missing the "alerts" key decodes cleanly to [].
        let legacyDict: [String: Any] = [
            "schemaVersion": 1,
            "revision": "legacy_rev_alerts",
            "sequenceNumber": 3,
            "bookmarks": [],
            "groups": []
        ]
        let legacyData = try PropertyListSerialization.data(fromPropertyList: legacyDict, format: .binary, options: 0)
        let legacyDecoded = try WatchSyncPayload.decode(fromBinaryPlist: legacyData)

        #expect(legacyDecoded.alerts.isEmpty)
        #expect(legacyDecoded.sequenceNumber == 3)

        let activeAt = Date(timeIntervalSince1970: 1_700_001_000)

        // Store matching helpers filter cleanly per bookmark and stop while active.
        let store = WatchBookmarkStore(userDefaults: userDefaults)
        #expect(store.update(payload: decoded))
        #expect(store.alerts(for: bookmark, at: activeAt) == [alert])

        let matchingStop = Stop(id: "1_100", name: "3rd & Pike", location: CLLocation(latitude: 47.6, longitude: -122.3))
        let nonMatchingStop = Stop(id: "1_999", name: "Other Stop", location: CLLocation(latitude: 47.6, longitude: -122.3))
        #expect(store.alerts(for: matchingStop, at: activeAt) == [alert])
        #expect(store.alerts(for: nonMatchingStop, at: activeAt).isEmpty)
    }

    @Test func `BookmarkWatchSyncSender includes matching agency alerts and bumps revision when alerts change`() async throws {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        defer { queue.cancelAllOperations() }

        let dataLoader = MockDataLoader(testName: name)
        let application = buildApplication(queue: queue, dataLoader: dataLoader)
        let epochDir = temporaryDirectory.appendingPathComponent("epoch", isDirectory: true)
        let bridge = FakeWatchSyncBridge()

        let stop = try #require(Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "My Stop", regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, stop: stop)
        application.userDataStore.add(bookmark, to: nil)

        let sender = BookmarkWatchSyncSender(
            userDataStore: application.userDataStore,
            regionsService: application.regionsService,
            alertsStore: application.alertsStore,
            bridge: bridge,
            userDefaults: userDefaults,
            epochDirectory: epochDir,
            debounceInterval: .milliseconds(20)
        )

        let initialPayload = try #require(sender.buildPayload())
        #expect(initialPayload.alerts.isEmpty)

        let activeAlert = try makeAgencyAlert(
            id: "sync-alert-1",
            stopIDs: [stop.id],
            severity: .severe,
            title: "Major disruption at stop"
        )
        application.alertsStore.insertAlerts([activeAlert])

        let updatedPayload = try #require(sender.buildPayload())
        #expect(updatedPayload.alerts.count == 1)
        #expect(updatedPayload.alerts.first?.id == "sync-alert-1")
        #expect(updatedPayload.revision != initialPayload.revision)
        #expect(updatedPayload.sequenceNumber > initialPayload.sequenceNumber)
    }

    @Test func `Watch alert badge and detail strings exist across all 13 locales`() throws {
        let locales = ["ar", "en", "es", "fil", "fr", "it", "ko", "pl", "pt-BR", "ru", "vi", "zh-Hans", "zh-Hant"]
        let requiredKeys = [
            "alerts.severity.severe",
            "alerts.severity.warning",
            "alerts.severity.info",
            "alerts.banner_count_fmt",
            "alerts.detail.empty"
        ]
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        for locale in locales {
            let path = repoRoot
                .appendingPathComponent("OBAKitWatch/Strings/\(locale).lproj/Localizable.strings")
            let dict = try #require(NSDictionary(contentsOf: path) as? [String: String])
            for key in requiredKeys {
                let value = dict[key]
                #expect(value != nil && !(value?.isEmpty ?? true), "Missing \(key) in \(locale)")
            }

            let stringsdictPath = repoRoot
                .appendingPathComponent("OBAKitWatch/Strings/\(locale).lproj/Localizable.stringsdict")
            let stringsdict = try #require(NSDictionary(contentsOf: stringsdictPath) as? [String: Any])
            let pluralEntry = try #require(stringsdict["alerts.banner_count_fmt"] as? [String: Any])
            let countRule = try #require(pluralEntry["count"] as? [String: Any])
            #expect((countRule["other"] as? String)?.isEmpty == false, "Missing 'other' plural form in \(locale)")
            if ["ru", "pl", "ar"].contains(locale) {
                #expect((countRule["one"] as? String)?.isEmpty == false)
                #expect((countRule["few"] as? String)?.isEmpty == false)
                #expect((countRule["many"] as? String)?.isEmpty == false)
            }
            if locale == "ar" {
                #expect((countRule["zero"] as? String)?.isEmpty == false)
                #expect((countRule["two"] as? String)?.isEmpty == false)
            }
        }
    }

    @Test func `Agency-wide alert stays scoped to its own agency across bookmarks and stops`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let agencyOne = try #require(agencies.first { $0.agencyID == "1" })

        let agencyWideAlert = try makeAgencyAlert(
            id: "agency-1-wide",
            agencyID: agencyOne.agencyID,
            agency: agencyOne,
            severity: .warning,
            title: "Metro agency-wide notice"
        )
        let regionWideAlert = try makeAgencyAlert(
            id: "region-wide",
            agencyID: "",
            agency: nil,
            severity: .info,
            title: "Region-wide rider notice"
        )

        let metroBookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let soundTransitBookmark = makeBookmark(stopID: "40_500", routeID: "40_550")

        let summaries = WatchServiceAlert.compactSummaries(
            from: [agencyWideAlert, regionWideAlert],
            matching: [metroBookmark, soundTransitBookmark],
            now: now
        )
        let agencySummary = try #require(summaries.first { $0.id == "agency-1-wide" })
        let regionSummary = try #require(summaries.first { $0.id == "region-wide" })

        #expect(agencySummary.agencyID == "1")
        #expect(!agencySummary.isRegionWide)
        #expect(agencySummary.matches(bookmark: metroBookmark))
        #expect(!agencySummary.matches(bookmark: soundTransitBookmark))

        let metroStop = Stop(id: "1_100", name: "Metro Stop", location: CLLocation(latitude: 47.6, longitude: -122.3))
        let soundTransitStop = Stop(id: "40_500", name: "ST Stop", location: CLLocation(latitude: 47.6, longitude: -122.3))
        #expect(agencySummary.matches(stop: metroStop))
        #expect(!agencySummary.matches(stop: soundTransitStop))

        #expect(regionSummary.agencyID == nil)
        #expect(regionSummary.isRegionWide)
        #expect(regionSummary.matches(bookmark: metroBookmark))
        #expect(regionSummary.matches(bookmark: soundTransitBookmark))
        #expect(regionSummary.matches(stop: soundTransitStop))
    }

    @Test func `WatchBookmarkStore filters expired and future alerts when read on the watch`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let stop = Stop(id: "1_100", name: "3rd & Pike", location: CLLocation(latitude: 47.6, longitude: -122.3))

        let activeAlert = WatchServiceAlert(
            id: "active",
            title: "Active detour",
            severity: .warning,
            affectedStopIDs: ["1_100"],
            startDate: now.addingTimeInterval(-600),
            endDate: now.addingTimeInterval(600)
        )
        let expiredAlert = WatchServiceAlert(
            id: "expired",
            title: "Ended detour",
            severity: .severe,
            affectedStopIDs: ["1_100"],
            startDate: now.addingTimeInterval(-3_600),
            endDate: now
        )
        let futureAlert = WatchServiceAlert(
            id: "future",
            title: "Tomorrow detour",
            severity: .info,
            affectedStopIDs: ["1_100"],
            startDate: now.addingTimeInterval(600),
            endDate: now.addingTimeInterval(7_200)
        )

        let payload = try WatchSyncPayload(
            bookmarks: [bookmark],
            groups: [],
            region: Fixtures.pugetSoundRegion,
            alerts: [activeAlert, expiredAlert, futureAlert]
        )

        let store = WatchBookmarkStore(userDefaults: userDefaults)
        #expect(store.update(payload: payload))

        #expect(store.alerts(at: now).map(\.id) == ["active"])
        #expect(store.alerts(for: bookmark, at: now).map(\.id) == ["active"])
        #expect(store.alerts(for: stop, at: now).map(\.id) == ["active"])

        // When watch switches away from the synced region, synced alerts for Puget Sound are excluded.
        #expect(store.alerts(forRegionIdentifier: Fixtures.tampaRegion.regionIdentifier, at: now).isEmpty)
        #expect(store.alerts(for: bookmark, currentRegionIdentifier: Fixtures.tampaRegion.regionIdentifier, at: now).isEmpty)
        #expect(store.alerts(forRegionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier, at: now).map(\.id) == ["active"])
    }

    @Test func `Unknown alert severity raw value falls back to info without losing payload`() throws {
        let bookmark = makeBookmark()
        let alert = WatchServiceAlert(
            id: "future-severity",
            title: "Future alert",
            severity: .severe,
            affectedStopIDs: ["1_100"]
        )
        let payload = try WatchSyncPayload(
            bookmarks: [bookmark],
            groups: [],
            region: nil,
            alerts: [alert]
        )
        let encodedData = try payload.encodeToBinaryPlist()
        var rawPlist = try #require(
            try PropertyListSerialization.propertyList(from: encodedData, options: [.mutableContainersAndLeaves], format: nil) as? [String: Any]
        )
        var rawAlerts = try #require(rawPlist["alerts"] as? [[String: Any]])
        rawAlerts[0]["severity"] = "critical_future_value"
        rawPlist["alerts"] = rawAlerts

        let modifiedData = try PropertyListSerialization.data(fromPropertyList: rawPlist, format: .binary, options: 0)
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: modifiedData)

        #expect(decoded.bookmarks == [bookmark])
        #expect(decoded.alerts.count == 1)
        #expect(decoded.alerts.first?.severity == .info)
    }

    @Test func `Multi-period AgencyAlert remains active during its second period`() throws {
        let day1Start = Date(timeIntervalSince1970: 1_700_000_000)
        let day1End = day1Start.addingTimeInterval(8 * 3_600)
        let between = day1End.addingTimeInterval(3_600)
        let day2Start = day1Start.addingTimeInterval(24 * 3_600)
        let day2Now = day2Start.addingTimeInterval(3_600)
        let day2End = day2Start.addingTimeInterval(8 * 3_600)

        let bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let multiPeriodAlert = try makeAgencyAlert(
            id: "recurring-closure",
            routeIDs: ["1_40"],
            severity: .warning,
            title: "Daytime detour",
            periods: [(day1Start, day1End), (day2Start, day2End)]
        )

        // Synced during the second period: active immediately and exposes second window.
        let syncedDuringDay2 = try #require(
            WatchServiceAlert.compactSummaries(from: [multiPeriodAlert], matching: [bookmark], now: day2Now).first
        )
        #expect(syncedDuringDay2.isActive(at: day2Now))
        #expect(syncedDuringDay2.startDate == day2Start)
        #expect(syncedDuringDay2.endDate == day2End)
        #expect(!syncedDuringDay2.isActive(at: between))

        // Synced during the first period and read later during the second period on the watch.
        let syncedDuringDay1 = try #require(
            WatchServiceAlert.compactSummaries(from: [multiPeriodAlert], matching: [bookmark], now: day1Start.addingTimeInterval(600)).first
        )
        let store = WatchBookmarkStore(userDefaults: userDefaults)
        #expect(try store.update(payload: WatchSyncPayload(
            bookmarks: [bookmark],
            groups: [],
            region: Fixtures.pugetSoundRegion,
            alerts: [syncedDuringDay1]
        )))
        #expect(store.alerts(at: day2Now).map(\.id) == ["recurring-closure"])
        #expect(store.alerts(at: between).isEmpty)
        #expect(syncedDuringDay1.activePeriod(at: day2Now) == WatchServiceAlertPeriod(startDate: day2Start, endDate: day2End))
    }

    @Test func `Multi-window ServiceAlert remains active during its second window and normalizes zero to`() throws {
        let day1Start = Int64(1_700_000_000)
        let day1End = day1Start + 8 * 3_600
        let day2Start = day1Start + 24 * 3_600
        let day2End = day2Start + 8 * 3_600
        let day2Now = Date(timeIntervalSince1970: TimeInterval(day2Start + 3_600))
        let between = Date(timeIntervalSince1970: TimeInterval(day1End + 3_600))

        let multiWindowJSON: [String: Any] = [
            "id": "situation-multi",
            "creationTime": day1Start * 1_000,
            "activeWindows": [
                ["from": day1Start * 1_000, "to": day1End * 1_000],
                ["from": day2Start * 1_000, "to": day2End * 1_000]
            ],
            "publicationWindows": [],
            "allAffects": [["agencyId": "1", "routeId": "1_40"]],
            "consequences": [],
            "reason": "CONSTRUCTION",
            "severity": "WARNING",
            "summary": ["lang": "en", "value": "Recurring detour"]
        ]
        let multiData = try JSONSerialization.data(withJSONObject: multiWindowJSON)
        let multiServiceAlert = try JSONDecoder.RESTDecoder().decode(ServiceAlert.self, from: multiData)
        let watchMulti = try #require(WatchServiceAlert(serviceAlert: multiServiceAlert, now: day2Now))
        #expect(watchMulti.isActive(at: day2Now))
        #expect(!watchMulti.isActive(at: between))
        #expect(watchMulti.startDate == Date(timeIntervalSince1970: TimeInterval(day2Start)))
        #expect(watchMulti.endDate == Date(timeIntervalSince1970: TimeInterval(day2End)))

        let openEndedJSON: [String: Any] = [
            "id": "situation-open-ended",
            "creationTime": day1Start * 1_000,
            "activeWindows": [
                ["from": day1Start * 1_000, "to": 0]
            ],
            "publicationWindows": [],
            "allAffects": [["agencyId": "1", "stopId": "1_100"]],
            "consequences": [],
            "reason": "MAINTENANCE",
            "severity": "INFO",
            "summary": ["lang": "en", "value": "Open-ended alert"]
        ]
        let openData = try JSONSerialization.data(withJSONObject: openEndedJSON)
        let openServiceAlert = try JSONDecoder.RESTDecoder().decode(ServiceAlert.self, from: openData)
        let watchOpen = try #require(WatchServiceAlert(serviceAlert: openServiceAlert, now: day2Now))
        #expect(watchOpen.endDate == nil)
        #expect(watchOpen.isActive(at: day2Now))
    }

    @Test func `Sanitization decodes HTML entities after stripping tags`() {
        let alert = WatchServiceAlert(
            id: "entities",
            title: "<p>Route 40 &amp; 44&nbsp;&#8212;&nbsp;Detour</p>",
            body: "Stop &quot;A&quot; &amp; B&#39;s bay &lt;East&gt; &#x2014; closed&hellip;"
        )
        #expect(alert.title == "Route 40 & 44 — Detour")
        #expect(alert.body == "Stop \"A\" & B's bay <East> — closed…")
    }

    @Test func `Raw feed IDs without agency prefix match bookmarks using selector or alert agencyID`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let metroAgency = try #require(agencies.first { $0.agencyID == "1" })

        // Raw route ID "40" with selector agencyID "1" matches bookmark routeID "1_40".
        let metroAlert = try makeAgencyAlert(
            id: "metro-raw-route",
            agencyID: "1",
            agency: metroAgency,
            routeIDs: ["40"],
            severity: .warning,
            title: "Route 40 detour"
        )
        let metroBookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let otherRouteBookmark = makeBookmark(stopID: "1_100", routeID: "1_99")

        let metroSummaries = WatchServiceAlert.compactSummaries(
            from: [metroAlert],
            matching: [metroBookmark, otherRouteBookmark],
            now: now
        )
        let metroSummary = try #require(metroSummaries.first)
        #expect(metroSummary.affectedRouteIDs == ["1_40"])
        #expect(metroSummary.matches(bookmark: metroBookmark))
        #expect(!metroSummary.matches(bookmark: otherRouteBookmark))

        // Sound Transit-style raw ID containing an underscore must still be prefixed (no underscore heuristic).
        var stSelector = TransitRealtime_EntitySelector()
        stSelector.agencyID = "40"
        stSelector.routeID = "S_KE_NB"
        var stHeader = TransitRealtime_TranslatedString.Translation()
        stHeader.language = "en"
        stHeader.text = "ST detour"
        var stAlertProto = TransitRealtime_Alert()
        stAlertProto.informedEntity = [stSelector]
        stAlertProto.headerText.translation = [stHeader]
        var stFeedEntity = TransitRealtime_FeedEntity()
        stFeedEntity.id = "st-raw-underscore"
        stFeedEntity.alert = stAlertProto
        let stAgency = try #require(agencies.first { $0.agencyID == "40" })
        let stAlert = try AgencyAlert(feedEntity: stFeedEntity, agency: stAgency)

        let stBookmark = WatchBookmark(
            id: UUID(),
            name: "ST Commute",
            regionIdentifier: 1,
            stopID: "40_1234",
            stopName: "Station",
            latitude: 47.6,
            longitude: -122.3,
            isFavorite: true,
            routeID: "40_S_KE_NB"
        )
        let stSummary = try #require(WatchServiceAlert(agencyAlert: stAlert, matching: [stBookmark], now: now))
        #expect(stSummary.affectedRouteIDs == ["40_S_KE_NB"])
        #expect(stSummary.matches(bookmark: stBookmark))
    }

    @Test func `Selector with both route and stop requires both to match`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let metroAgency = try #require(agencies.first { $0.agencyID == "1" })

        var selector = TransitRealtime_EntitySelector()
        selector.agencyID = "1"
        selector.routeID = "40"
        selector.stopID = "100"

        var header = TransitRealtime_TranslatedString.Translation()
        header.language = "en"
        header.text = "Route 40 stop 100 moved"
        var alertProto = TransitRealtime_Alert()
        alertProto.informedEntity = [selector]
        alertProto.headerText.translation = [header]
        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = "route-and-stop"
        feedEntity.alert = alertProto

        let agencyAlert = try AgencyAlert(feedEntity: feedEntity, agency: metroAgency)

        let exactMatch = makeBookmark(stopID: "1_100", routeID: "1_40")
        let wrongStop = makeBookmark(stopID: "1_999", routeID: "1_40")
        let wrongRoute = makeBookmark(stopID: "1_100", routeID: "1_99")
        let stopOnly = makeBookmark(stopID: "1_100", routeID: nil)
        let wrongStopOnly = makeBookmark(stopID: "1_999", routeID: nil)

        let summary = try #require(WatchServiceAlert(
            agencyAlert: agencyAlert,
            matching: [exactMatch, wrongStop, wrongRoute, stopOnly, wrongStopOnly],
            now: now
        ))

        #expect(summary.matches(bookmark: exactMatch))
        #expect(!summary.matches(bookmark: wrongStop))
        #expect(!summary.matches(bookmark: wrongRoute))
        #expect(summary.matches(bookmark: stopOnly))
        #expect(!summary.matches(bookmark: wrongStopOnly))
        #expect(WatchServiceAlert(agencyAlert: agencyAlert, matching: [stopOnly], now: now) != nil)
        #expect(WatchServiceAlert(agencyAlert: agencyAlert, matching: [wrongStop], now: now) == nil)
        #expect(WatchServiceAlert(agencyAlert: agencyAlert, matching: [wrongRoute], now: now) == nil)
    }

    @Test func `Ended active periods are dropped before capping to maxActivePeriods`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var periods: [(start: Date?, end: Date?)] = (0..<35).map { index in
            let end = now.addingTimeInterval(-TimeInterval((index + 1) * 3_600))
            return (start: end.addingTimeInterval(-1_800), end: end)
        }
        periods.append((start: now.addingTimeInterval(-600), end: now.addingTimeInterval(3_600)))

        let bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let alert = try makeAgencyAlert(
            id: "many-periods",
            routeIDs: ["1_40"],
            severity: .warning,
            title: "Long recurring alert",
            periods: periods
        )

        let summary = try #require(WatchServiceAlert(agencyAlert: alert, matching: [bookmark], now: now))
        #expect(summary.activePeriods.count == 1)
        #expect(summary.isActive(at: now))
    }

    @Test func reviewMixedAgencyAndRouteScopes() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let metroAgency = try #require(agencies.first { $0.agencyID == "1" })

        var agencyWideSelector = TransitRealtime_EntitySelector()
        agencyWideSelector.agencyID = "1"

        var routeSelector = TransitRealtime_EntitySelector()
        routeSelector.agencyID = "1"
        routeSelector.routeID = "40"

        var header = TransitRealtime_TranslatedString.Translation()
        header.language = "en"
        header.text = "Metro network and Route 40 notice"
        var proto = TransitRealtime_Alert()
        proto.severityLevel = .warning
        proto.informedEntity = [agencyWideSelector, routeSelector]
        proto.headerText.translation = [header]

        var entity = TransitRealtime_FeedEntity()
        entity.id = "mixed-agency-and-route"
        entity.alert = proto

        let alert = try AgencyAlert(feedEntity: entity, agency: metroAgency)
        let route40Bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let route99Bookmark = makeBookmark(stopID: "1_200", routeID: "1_99")
        let soundTransitBookmark = makeBookmark(stopID: "40_500", routeID: "40_550")

        let route99Only = try #require(WatchServiceAlert(agencyAlert: alert, matching: [route99Bookmark], now: now))
        #expect(route99Only.affectedAgencyIDs == ["1"])
        #expect(route99Only.matches(bookmark: route99Bookmark))
        #expect(!route99Only.matches(bookmark: soundTransitBookmark))

        let combined = try #require(WatchServiceAlert(
            agencyAlert: alert,
            matching: [route40Bookmark, route99Bookmark, soundTransitBookmark],
            now: now
        ))
        #expect(combined.affectedAgencyIDs == ["1"])
        #expect(combined.matches(bookmark: route40Bookmark))
        #expect(combined.matches(bookmark: route99Bookmark))
        #expect(!combined.matches(bookmark: soundTransitBookmark))
    }

    @Test func reviewSeparateAgencySelectors() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let metroAgency = try #require(agencies.first { $0.agencyID == "1" })
        let stAgency = try #require(agencies.first { $0.agencyID == "40" })

        var metroSelector = TransitRealtime_EntitySelector()
        metroSelector.agencyID = "1"
        var stSelector = TransitRealtime_EntitySelector()
        stSelector.agencyID = "40"

        func buildAlert(selectors: [TransitRealtime_EntitySelector], agency: AgencyWithCoverage) throws -> AgencyAlert {
            var header = TransitRealtime_TranslatedString.Translation()
            header.language = "en"
            header.text = "Regional multi-agency notice"
            var proto = TransitRealtime_Alert()
            proto.severityLevel = .warning
            proto.informedEntity = selectors
            proto.headerText.translation = [header]

            var entity = TransitRealtime_FeedEntity()
            entity.id = "multi-agency-alert"
            entity.alert = proto
            return try AgencyAlert(feedEntity: entity, agency: agency)
        }

        // Constructed with agency 1 first, synced with only a 40_100 / 40_99 bookmark.
        let metroFirstAlert = try buildAlert(selectors: [metroSelector, stSelector], agency: metroAgency)
        let stFirstAlert = try buildAlert(selectors: [stSelector, metroSelector], agency: stAgency)

        let stBookmark = makeBookmark(stopID: "40_100", routeID: "40_99")
        let metroBookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let otherAgencyBookmark = makeBookmark(stopID: "99_1", routeID: "99_1")

        for alert in [metroFirstAlert, stFirstAlert] {
            let stOnlySummary = try #require(WatchServiceAlert(agencyAlert: alert, matching: [stBookmark], now: now))
            #expect(stOnlySummary.affectedAgencyIDs == ["40"])
            #expect(stOnlySummary.matches(bookmark: stBookmark))
            #expect(!stOnlySummary.matches(bookmark: otherAgencyBookmark))

            let stStop = Stop(id: "40_100", name: "ST Stop", location: CLLocation(latitude: 47.6, longitude: -122.3))
            #expect(stOnlySummary.matches(stop: stStop))

            let bothAgencies = try #require(WatchServiceAlert(
                agencyAlert: alert,
                matching: [metroBookmark, stBookmark, otherAgencyBookmark],
                now: now
            ))
            #expect(bothAgencies.affectedAgencyIDs == ["1", "40"])
            #expect(bothAgencies.matches(bookmark: metroBookmark))
            #expect(bothAgencies.matches(bookmark: stBookmark))
            #expect(!bothAgencies.matches(bookmark: otherAgencyBookmark))
        }
    }

    @Test func `Narrowed trip, direction, and routeType selectors never widen into agency-wide or undirected Watch alerts`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let metroAgency = try #require(agencies.first { $0.agencyID == "1" })

        let route40Bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let route99Bookmark = makeBookmark(stopID: "1_200", routeID: "1_99")

        func alertWithSelectors(_ selectors: [TransitRealtime_EntitySelector], id: String) throws -> AgencyAlert {
            var header = TransitRealtime_TranslatedString.Translation()
            header.language = "en"
            header.text = "Qualified alert \(id)"
            var proto = TransitRealtime_Alert()
            proto.severityLevel = .warning
            proto.informedEntity = selectors
            proto.headerText.translation = [header]

            var entity = TransitRealtime_FeedEntity()
            entity.id = id
            entity.alert = proto
            return try AgencyAlert(feedEntity: entity, agency: metroAgency)
        }

        // Trip-specific selector with agency_id only (no route/stop): must not become agency-wide on Watch.
        var tripSelector = TransitRealtime_EntitySelector()
        tripSelector.agencyID = "1"
        tripSelector.trip.tripID = "trip_T"
        let tripAlert = try alertWithSelectors([tripSelector], id: "trip-only")
        #expect(WatchServiceAlert(agencyAlert: tripAlert, matching: [route40Bookmark, route99Bookmark], now: now) == nil)
        #expect(WatchServiceAlert.compactSummaries(from: [tripAlert], matching: [route40Bookmark], now: now).isEmpty)

        // Direction-qualified route selector: Watch bookmarks lack direction_id so do not broaden to both directions.
        var directionRouteSelector = TransitRealtime_EntitySelector()
        directionRouteSelector.agencyID = "1"
        directionRouteSelector.routeID = "40"
        directionRouteSelector.directionID = 0
        let directionAlert = try alertWithSelectors([directionRouteSelector], id: "direction-qualified")
        #expect(WatchServiceAlert(agencyAlert: directionAlert, matching: [route40Bookmark], now: now) == nil)

        // Route-type-qualified selector without verifiable route/stop match must not widen to whole agency.
        var routeTypeSelector = TransitRealtime_EntitySelector()
        routeTypeSelector.agencyID = "1"
        routeTypeSelector.routeType = Int32(Route.RouteType.bus.rawValue)
        let routeTypeAlert = try alertWithSelectors([routeTypeSelector], id: "route-type-only")
        #expect(WatchServiceAlert(agencyAlert: routeTypeAlert, matching: [route40Bookmark], now: now) == nil)

        // Mixed [trip] + [route 40]: only route 40 matches; unrelated agency routes do not.
        var route40Selector = TransitRealtime_EntitySelector()
        route40Selector.agencyID = "1"
        route40Selector.routeID = "40"
        let mixedAlert = try alertWithSelectors([tripSelector, route40Selector], id: "mixed-trip-route")
        let summary = try #require(WatchServiceAlert(
            agencyAlert: mixedAlert,
            matching: [route40Bookmark, route99Bookmark],
            now: now
        ))
        #expect(summary.matches(bookmark: route40Bookmark))
        #expect(!summary.matches(bookmark: route99Bookmark))
    }

    @Test func `Multi-agency WatchServiceAlert round-trips and legacy payload without affectedAgencyIDs stays compatible`() throws {
        let multiAgency = WatchServiceAlert(
            id: "multi-1",
            title: "Multi-agency advisory",
            severity: .info,
            affectedAgencyIDs: ["1", "40"]
        )
        let payload = try WatchSyncPayload(bookmarks: [], groups: [], region: nil, alerts: [multiAgency])
        let decoded = try WatchSyncPayload.decode(fromBinaryPlist: try payload.encodeToBinaryPlist())
        #expect(decoded.alerts == [multiAgency])
        #expect(decoded.alerts.first?.matches(bookmark: makeBookmark(stopID: "40_100", routeID: "40_99")) == true)

        // Legacy payload encoding only `agencyID` (without `affectedAgencyIDs`) keeps agency matching.
        let legacyPlist: [String: Any] = [
            "schemaVersion": 1,
            "revision": "legacy_rev",
            "sequenceNumber": 1,
            "bookmarks": [],
            "groups": [],
            "alerts": [[
                "id": "legacy-agency",
                "title": "Metro advisory",
                "severity": "warning",
                "agencyID": "1",
                "affectedRouteIDs": [],
                "affectedStopIDs": [],
                "isRegionWide": false
            ]]
        ]
        let legacyData = try PropertyListSerialization.data(fromPropertyList: legacyPlist, format: .binary, options: 0)
        let legacyDecoded = try WatchSyncPayload.decode(fromBinaryPlist: legacyData)
        let legacyAlert = try #require(legacyDecoded.alerts.first)
        #expect(legacyAlert.affectedAgencyIDs.isEmpty)
        #expect(legacyAlert.matches(bookmark: makeBookmark(stopID: "1_100", routeID: "1_40")))
        #expect(!legacyAlert.matches(bookmark: makeBookmark(stopID: "40_100", routeID: "40_99")))
    }

    @Test func `Sanitization preserves plain-text comparison operators while stripping HTML tags`() {
        let alert = WatchServiceAlert(
            id: "comparisons",
            title: "Wait < 5 min and distance > 2 km",
            body: "<p>Headways &lt; 5 min, walk <5 min (>2 buses/hr)</p><br/><a href=\"https://example.com\">Info</a>"
        )
        #expect(alert.title == "Wait < 5 min and distance > 2 km")
        #expect(alert.body == "Headways < 5 min, walk <5 min (>2 buses/hr) Info")
    }

    @Test func reviewActivePeriodBeyondLimit() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmark = makeBookmark()

        let farFuturePeriods: [(start: Date?, end: Date?)] = (0..<(WatchServiceAlert.maxActivePeriods + 1)).map { index in
            let start = now.addingTimeInterval(TimeInterval(360_000 + index * 3_600))
            return (start: start, end: start.addingTimeInterval(1_800))
        }
        let nearFutureStart = now.addingTimeInterval(7_200)
        let nearFutureEnd = now.addingTimeInterval(10_800)
        let currentStart = now.addingTimeInterval(-600)
        let currentEnd = now.addingTimeInterval(3_600)

        let alert = try makeAgencyAlert(
            id: "active-after-32-future",
            routeIDs: ["1_40"],
            title: "Active window after 32 future windows",
            periods: farFuturePeriods + [
                (start: nearFutureStart, end: nearFutureEnd),
                (start: currentStart, end: currentEnd)
            ]
        )

        let summary = try #require(WatchServiceAlert(agencyAlert: alert, matching: [bookmark], now: now))
        let expectedActive = WatchServiceAlertPeriod(startDate: currentStart, endDate: currentEnd)
        let expectedNearFuture = WatchServiceAlertPeriod(startDate: nearFutureStart, endDate: nearFutureEnd)

        #expect(summary.activePeriods.count == WatchServiceAlert.maxActivePeriods)
        #expect(summary.isActive(at: now))
        #expect(summary.activePeriod(at: now) == expectedActive)
        #expect(summary.startDate == currentStart)
        #expect(summary.endDate == currentEnd)
        #expect(summary.activePeriods.first == expectedActive)
        #expect(summary.activePeriods.dropFirst().first == expectedNearFuture)

        let compact = WatchServiceAlert.compactSummaries(from: [alert], matching: [bookmark], now: now)
        #expect(compact.count == 1)
        #expect(compact.first?.isActive(at: now) == true)
    }

    @Test func `Nearest future periods survive maxActivePeriods cap ahead of distant windows`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmark = makeBookmark()

        let farFuturePeriods: [(start: Date?, end: Date?)] = (0..<(WatchServiceAlert.maxActivePeriods + 2)).map { index in
            let start = now.addingTimeInterval(TimeInterval(360_000 + index * 3_600))
            return (start: start, end: start.addingTimeInterval(1_800))
        }
        let currentStart = now.addingTimeInterval(-300)
        let currentEnd = now.addingTimeInterval(1_200)
        let nearestStart = now.addingTimeInterval(3_600)
        let nearestEnd = now.addingTimeInterval(5_400)

        let alert = try makeAgencyAlert(
            id: "nearest-future-after-distant",
            routeIDs: ["1_40"],
            title: "Upcoming weekend detour",
            periods: farFuturePeriods + [
                (start: currentStart, end: currentEnd),
                (start: nearestStart, end: nearestEnd)
            ]
        )

        let summary = try #require(WatchServiceAlert(agencyAlert: alert, matching: [bookmark], now: now))
        let expectedCurrent = WatchServiceAlertPeriod(startDate: currentStart, endDate: currentEnd)
        let expectedNearest = WatchServiceAlertPeriod(startDate: nearestStart, endDate: nearestEnd)
        let lastFarFuture = try #require(farFuturePeriods.last)
        let droppedPeriod = WatchServiceAlertPeriod(startDate: lastFarFuture.start, endDate: lastFarFuture.end)

        #expect(summary.activePeriods.count == WatchServiceAlert.maxActivePeriods)
        #expect(summary.isActive(at: now))
        #expect(summary.isActive(at: nearestStart.addingTimeInterval(60)))
        #expect(summary.activePeriods.first == expectedCurrent)
        #expect(summary.activePeriods.dropFirst().first == expectedNearest)
        #expect(!summary.activePeriods.contains(droppedPeriod))
    }

    @Test func `ServiceAlert prioritizes nearest future window before maxActivePeriods cap`() throws {
        let baseSec = Int64(1_700_000_000)
        let now = Date(timeIntervalSince1970: TimeInterval(baseSec))

        var windows: [[String: Int64]] = (0..<(WatchServiceAlert.maxActivePeriods + 1)).map { index in
            let start = baseSec + 360_000 + Int64(index * 3_600)
            return ["from": start * 1_000, "to": (start + 1_800) * 1_000]
        }
        let nearestStartSec = baseSec + 3_600
        let nearestEndSec = baseSec + 5_400
        windows.append(["from": nearestStartSec * 1_000, "to": nearestEndSec * 1_000])

        let json: [String: Any] = [
            "id": "situation-future-cap",
            "creationTime": baseSec * 1_000,
            "activeWindows": windows,
            "publicationWindows": [],
            "allAffects": [["agencyId": "1", "routeId": "1_40"]],
            "consequences": [],
            "reason": "CONSTRUCTION",
            "severity": "WARNING",
            "summary": ["lang": "en", "value": "Scheduled weekend detour"]
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let serviceAlert = try JSONDecoder.RESTDecoder().decode(ServiceAlert.self, from: data)
        let summary = try #require(WatchServiceAlert(serviceAlert: serviceAlert, now: now))

        let nearestStart = Date(timeIntervalSince1970: TimeInterval(nearestStartSec))
        let nearestEnd = Date(timeIntervalSince1970: TimeInterval(nearestEndSec))
        let expectedNearest = WatchServiceAlertPeriod(startDate: nearestStart, endDate: nearestEnd)

        #expect(summary.activePeriods.count == WatchServiceAlert.maxActivePeriods)
        #expect(!summary.isActive(at: now))
        #expect(summary.isActive(at: nearestStart.addingTimeInterval(60)))
        #expect(summary.activePeriods.first == expectedNearest)
        #expect(summary.startDate == nearestStart)
        #expect(summary.endDate == nearestEnd)
    }

    @Test func `Sanitized body matching sanitized title is omitted across formatting differences`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let window = (start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600))
        let bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")

        let markupDuplicate = try makeAgencyAlert(
            id: "markup-dup",
            routeIDs: ["1_40"],
            severity: .warning,
            title: "<b>Detour</b>",
            body: "Detour",
            periods: [window]
        )
        let agencySummary = try #require(WatchServiceAlert(agencyAlert: markupDuplicate, matching: [bookmark], now: now))
        #expect(agencySummary.title == "Detour")
        #expect(agencySummary.body == nil)

        let nowSec = Int64(now.timeIntervalSince1970)
        let serviceJSON: [String: Any] = [
            "id": "service-dup",
            "creationTime": nowSec * 1_000,
            "activeWindows": [["from": (nowSec - 600) * 1_000, "to": (nowSec + 600) * 1_000]],
            "publicationWindows": [],
            "allAffects": [["agencyId": "1", "stopId": "1_100"]],
            "consequences": [],
            "reason": "CONSTRUCTION",
            "severity": "WARNING",
            "summary": ["lang": "en", "value": "Detour &amp; delay"],
            "description": ["lang": "en", "value": "Detour   &  delay"]
        ]
        let serviceData = try JSONSerialization.data(withJSONObject: serviceJSON)
        let serviceAlert = try JSONDecoder.RESTDecoder().decode(ServiceAlert.self, from: serviceData)
        let serviceSummary = try #require(WatchServiceAlert(serviceAlert: serviceAlert, now: now))
        #expect(serviceSummary.title == "Detour & delay")
        #expect(serviceSummary.body == nil)

        let distinctBody = WatchServiceAlert(
            id: "distinct",
            title: "<b>Detour</b>",
            body: "Detour via 3rd Ave"
        )
        #expect(distinctBody.title == "Detour")
        #expect(distinctBody.body == "Detour via 3rd Ave")
    }

    @Test func `HTML-only header falls back to body or default service alert title`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let window = (start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600))
        let bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")

        let headerOnlyWithBody = try makeAgencyAlert(
            id: "html-header-with-body",
            routeIDs: ["1_40"],
            severity: .warning,
            title: "<br>",
            body: "<p>Shuttle buses running</p>",
            periods: [window]
        )
        let summaryWithBody = try #require(WatchServiceAlert(agencyAlert: headerOnlyWithBody, matching: [bookmark], now: now))
        #expect(summaryWithBody.title == "Shuttle buses running")
        #expect(summaryWithBody.body == nil)

        let headerOnlyWithoutBody = try makeAgencyAlert(
            id: "html-header-no-body",
            routeIDs: ["1_40"],
            severity: .info,
            title: "  <br/> &nbsp; ",
            body: "<!-- empty -->",
            periods: [window]
        )
        let summaryFallback = try #require(WatchServiceAlert(agencyAlert: headerOnlyWithoutBody, matching: [bookmark], now: now))
        #expect(summaryFallback.title == Strings.serviceAlert)
        #expect(summaryFallback.body == nil)

        let nowSec = Int64(now.timeIntervalSince1970)
        let serviceJSON: [String: Any] = [
            "id": "service-html-header",
            "creationTime": nowSec * 1_000,
            "activeWindows": [["from": (nowSec - 600) * 1_000, "to": (nowSec + 600) * 1_000]],
            "publicationWindows": [],
            "allAffects": [["agencyId": "1", "stopId": "1_100"]],
            "consequences": [],
            "reason": "CONSTRUCTION",
            "severity": "WARNING",
            "summary": ["lang": "en", "value": "<br>&nbsp;"],
            "description": ["lang": "en", "value": "Detour on 3rd Ave"]
        ]
        let serviceData = try JSONSerialization.data(withJSONObject: serviceJSON)
        let serviceAlert = try JSONDecoder.RESTDecoder().decode(ServiceAlert.self, from: serviceData)
        let serviceSummary = try #require(WatchServiceAlert(serviceAlert: serviceAlert, now: now))
        #expect(serviceSummary.title == "Detour on 3rd Ave")
        #expect(serviceSummary.body == nil)
    }

    @Test func `Duplicate alert IDs keep highest severity regardless of feed order`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let window = (start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600))
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let agency1 = try #require(agencies.first { $0.agencyID == "1" })
        let agency40 = try #require(agencies.first { $0.agencyID == "40" })
        let agency1Bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let agency40Bookmark = makeBookmark(stopID: "40_200", routeID: "40_550")

        let infoAlert = try makeAgencyAlert(
            id: "42",
            agencyID: "1",
            agency: agency1,
            routeIDs: ["40"],
            severity: .info,
            title: "Minor elevator notice",
            periods: [window]
        )
        let severeAlert = try makeAgencyAlert(
            id: "42",
            agencyID: "40",
            agency: agency40,
            routeIDs: ["550"],
            severity: .severe,
            title: "Major corridor closure",
            periods: [window]
        )

        let infoFirst = WatchServiceAlert.compactSummaries(
            from: [infoAlert, severeAlert],
            matching: [agency1Bookmark, agency40Bookmark],
            now: now
        )
        let severeFirst = WatchServiceAlert.compactSummaries(
            from: [severeAlert, infoAlert],
            matching: [agency1Bookmark, agency40Bookmark],
            now: now
        )

        #expect(infoFirst.count == 1)
        #expect(infoFirst.first?.severity == .severe)
        #expect(infoFirst.first?.title == "Major corridor closure")
        #expect(severeFirst == infoFirst)
    }

    @Test func `Open-ended primary period preserves nil bounds when a future bounded window precedes it`() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bookmark = makeBookmark(stopID: "1_100", routeID: "1_40")
        let futureStart = now.addingTimeInterval(3_600)
        let futureEnd = now.addingTimeInterval(7_200)
        let openStart = now.addingTimeInterval(-3_600)
        let soonEnd = now.addingTimeInterval(1_800)

        let openEndAlert = try makeAgencyAlert(
            id: "open-end",
            routeIDs: ["1_40"],
            severity: .warning,
            title: "Ongoing detour",
            periods: [(futureStart, futureEnd), (openStart, nil)]
        )
        let openEndSummary = try #require(WatchServiceAlert(agencyAlert: openEndAlert, matching: [bookmark], now: now))
        #expect(openEndSummary.startDate == openStart)
        #expect(openEndSummary.endDate == nil)
        #expect(openEndSummary.isActive(at: now))

        let openStartAlert = try makeAgencyAlert(
            id: "open-start",
            routeIDs: ["1_40"],
            severity: .warning,
            title: "Ending soon",
            periods: [(futureStart, futureEnd), (nil, soonEnd)]
        )
        let openStartSummary = try #require(WatchServiceAlert(agencyAlert: openStartAlert, matching: [bookmark], now: now))
        #expect(openStartSummary.startDate == nil)
        #expect(openStartSummary.endDate == soonEnd)

        let fullyUnboundedAlert = try makeAgencyAlert(
            id: "fully-unbounded",
            routeIDs: ["1_40"],
            severity: .info,
            title: "Ongoing advisory",
            periods: [(futureStart, futureEnd), (nil, nil)]
        )
        let unboundedSummary = try #require(WatchServiceAlert(agencyAlert: fullyUnboundedAlert, matching: [bookmark], now: now))
        #expect(unboundedSummary.startDate == nil)
        #expect(unboundedSummary.endDate == nil)
        #expect(unboundedSummary.isActive(at: now))

        let directAlert = WatchServiceAlert(
            id: "direct-open-end",
            title: "Open end",
            startDate: openStart,
            endDate: nil,
            activePeriods: [WatchServiceAlertPeriod(startDate: futureStart, endDate: futureEnd)]
        )
        #expect(directAlert.startDate == openStart)
        #expect(directAlert.endDate == nil)

        let nowSec = Int64(now.timeIntervalSince1970)
        let serviceJSON: [String: Any] = [
            "id": "service-open-primary",
            "creationTime": nowSec * 1_000,
            "activeWindows": [
                ["from": (nowSec + 3_600) * 1_000, "to": (nowSec + 7_200) * 1_000],
                ["from": (nowSec - 3_600) * 1_000, "to": 0]
            ],
            "publicationWindows": [],
            "allAffects": [["agencyId": "1", "stopId": "1_100"]],
            "consequences": [],
            "reason": "MAINTENANCE",
            "severity": "INFO",
            "summary": ["lang": "en", "value": "Open-ended alert"]
        ]
        let serviceData = try JSONSerialization.data(withJSONObject: serviceJSON)
        let serviceAlert = try JSONDecoder.RESTDecoder().decode(ServiceAlert.self, from: serviceData)
        let serviceSummary = try #require(WatchServiceAlert(serviceAlert: serviceAlert, now: now))
        #expect(serviceSummary.endDate == nil)
        #expect(serviceSummary.isActive(at: now))
    }
}
