//
//  RegionWideAgencyAlertTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Regression coverage for region-wide agency alerts.
///
/// Obaco (sidecar.onebusaway.org) marks alerts that apply to the whole region —
/// rather than to one specific agency — with an *empty* `agency_id` in the GTFS-RT
/// `informed_entity`. `AgencyAlert` used to reject those alerts with
/// `AlertError.unknownAgency` because no agency in the region has an empty ID, and
/// `ObacoAPIService.getAlerts` silently dropped them via `try?`. The result was that
/// high-severity region-wide alerts never reached `AgencyAlertsStore`, so the modal
/// `AgencyAlertBulletin` never appeared.
@Suite(.serialized)
final class RegionWideAgencyAlertTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private let enUSLocale = Locale(identifier: "en_US")

    // MARK: - Helpers

    private func loadAgencies() throws -> [AgencyWithCoverage] {
        try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
    }

    private func translatedString(_ text: String) -> TransitRealtime_TranslatedString {
        var translation = TransitRealtime_TranslatedString.Translation()
        translation.text = text
        translation.language = "en"

        var translated = TransitRealtime_TranslatedString()
        translated.translation = [translation]
        return translated
    }

    /// Builds a feed entity mirroring the live Obaco regional alerts payload:
    /// a WARNING-severity alert whose `informed_entity` carries an empty `agency_id`.
    private func makeRegionWideFeedEntity(startDate: Date = Date()) -> TransitRealtime_FeedEntity {
        var period = TransitRealtime_TimeRange()
        period.start = UInt64(startDate.timeIntervalSince1970)
        period.end = UInt64(startDate.timeIntervalSince1970 + 28_800)

        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = ""

        var alert = TransitRealtime_Alert()
        alert.severityLevel = .warning
        alert.activePeriod = [period]
        alert.informedEntity = [entitySelector]
        alert.headerText = translatedString("Get Ready for World Cup")
        alert.descriptionText = translatedString("Transit agencies are preparing for record ridership.")
        alert.url = translatedString("https://www.example.com/worldcup")

        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = "Alert_1"
        feedEntity.alert = alert
        return feedEntity
    }

    private func makeFeedData(entities: [TransitRealtime_FeedEntity]) throws -> Data {
        var message = TransitRealtime_FeedMessage()
        message.header.gtfsRealtimeVersion = "1.0"
        message.entity = entities
        return try message.serializedData()
    }

    // MARK: - Model Parsing

    @Test func `Empty agency ID parses as region wide alert`() throws {
        let agencies = try loadAgencies()
        let feedEntity = makeRegionWideFeedEntity()

        let alert = try AgencyAlert(feedEntity: feedEntity, agencies: agencies)

        #expect(alert.agency == nil, "A region-wide alert is not affiliated with any single agency")
        #expect(alert.agencyID == "")
        #expect(alert.isHighSeverity)
        #expect(alert.title(forLocale: enUSLocale) == "Get Ready for World Cup")
        #expect(alert.url(forLocale: enUSLocale)?.absoluteString == "https://www.example.com/worldcup")
    }

    @Test func `Unknown non empty agency ID still throws`() throws {
        let agencies = try loadAgencies()

        var feedEntity = makeRegionWideFeedEntity()
        var entitySelector = TransitRealtime_EntitySelector()
        entitySelector.agencyID = "not-a-real-agency"
        feedEntity.alert.informedEntity = [entitySelector]

        #expect(throws: AgencyAlert.AlertError.unknownAgency) {
            try AgencyAlert(feedEntity: feedEntity, agencies: agencies)
        }
    }

    @Test func `Missing agency ID throws invalid alert`() throws {
        let agencies = try loadAgencies()

        // An `informed_entity` whose `agency_id` was never set (presence bit false),
        // as distinct from one explicitly set to the empty string. This is not a
        // region-wide alert; it's malformed and must be rejected.
        var feedEntity = makeRegionWideFeedEntity()
        feedEntity.alert.informedEntity = [TransitRealtime_EntitySelector()]

        #expect(throws: AgencyAlert.AlertError.invalidAlert) {
            try AgencyAlert(feedEntity: feedEntity, agencies: agencies)
        }
    }

    // MARK: - Obaco Service

    @Test func `Obaco get alerts includes region wide alerts`() async throws {
        let dataLoader = (obacoService.dataLoader as! MockDataLoader) // swiftlint:disable:this force_cast
        let feedData = try makeFeedData(entities: [makeRegionWideFeedEntity()])
        dataLoader.mock(data: feedData) { request in
            request.url!.absoluteString.contains("alerts.pb")
        }

        let agencies = try loadAgencies()
        let alerts = try await obacoService.getAlerts(agencies: agencies)

        #expect(alerts.count == 1, "The region-wide alert must not be dropped during parsing")

        let alert = try #require(alerts.first)
        #expect(alert.agency == nil)
        #expect(alert.isHighSeverity)
        #expect(alert.title(forLocale: enUSLocale) == "Get Ready for World Cup")
    }

    @Test func `Obaco get alerts one bad entity does not drop the rest`() async throws {
        let dataLoader = (obacoService.dataLoader as! MockDataLoader) // swiftlint:disable:this force_cast

        // A feed carrying one valid region-wide alert and one malformed entity (an
        // unknown, non-empty agency ID). The bad entity must be dropped without
        // taking the valid alert down with it — the resilience the per-entity
        // `do/catch` in `getAlerts` exists to provide.
        var badEntity = makeRegionWideFeedEntity()
        badEntity.id = "Alert_Bad"
        var badSelector = TransitRealtime_EntitySelector()
        badSelector.agencyID = "not-a-real-agency"
        badEntity.alert.informedEntity = [badSelector]

        let feedData = try makeFeedData(entities: [makeRegionWideFeedEntity(), badEntity])
        dataLoader.mock(data: feedData) { request in
            request.url!.absoluteString.contains("alerts.pb")
        }

        let agencies = try loadAgencies()
        let alerts = try await obacoService.getAlerts(agencies: agencies)

        #expect(alerts.count == 1, "The valid alert must survive even when a sibling entity fails to parse")
        #expect(try #require(alerts.first).title(forLocale: enUSLocale) == "Get Ready for World Cup")
    }

    // MARK: - Bulletin Presentation Pipeline

    /// Drives the real pipeline used at app launch — `AgencyAlertsStore.update()` through
    /// the API services — and asserts that a fresh region-wide WARNING alert lands in
    /// `recentUnreadHighSeverityAlerts`, the exact predicate `Application.agencyAlertsUpdated()`
    /// uses to decide whether to present the modal `AgencyAlertBulletin`.
    @Test @MainActor
    func `Region wide alert is surfaced for bulletin presentation`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let feedData = try makeFeedData(entities: [makeRegionWideFeedEntity()])
        dataLoader.mock(data: feedData) { request in
            let url = request.url!.absoluteString
            return url.contains("/api/gtfs_realtime/alerts-for-agency") || url.contains("alerts.pb")
        }

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )
        let app = Application(config: config)
        let store = app.alertsStore

        try await store.update()

        let alert = try #require(store.recentUnreadHighSeverityAlerts.first, "A fresh region-wide WARNING alert must qualify for bulletin presentation")
        #expect(alert.agency == nil)

        let bulletin = AgencyAlertBulletin(agencyAlert: alert, locale: enUSLocale)
        #expect(bulletin != nil, "The bulletin must be constructible from a region-wide alert")
    }

    // MARK: - Narrow Entity Selector Qualification

    @Test func `Selectors narrowed to a route, stop, trip, routeType, or directionID remain valid alerts`() throws {
        let agencies = try loadAgencies()
        let firstAgency = try #require(agencies.first)

        var routeSelector = TransitRealtime_EntitySelector()
        routeSelector.agencyID = firstAgency.agencyID
        routeSelector.routeID = "\(firstAgency.agencyID)_R1"

        var stopSelector = TransitRealtime_EntitySelector()
        stopSelector.agencyID = firstAgency.agencyID
        stopSelector.stopID = "\(firstAgency.agencyID)_S1"

        var tripSelector = TransitRealtime_EntitySelector()
        tripSelector.agencyID = firstAgency.agencyID
        tripSelector.trip.tripID = "trip_1"

        var routeTypeSelector = TransitRealtime_EntitySelector()
        routeTypeSelector.agencyID = firstAgency.agencyID
        routeTypeSelector.routeType = 3

        var directionSelector = TransitRealtime_EntitySelector()
        directionSelector.agencyID = firstAgency.agencyID
        directionSelector.directionID = 0

        var regionRouteSelector = TransitRealtime_EntitySelector()
        regionRouteSelector.agencyID = ""
        regionRouteSelector.routeID = "\(firstAgency.agencyID)_R1"

        let selectors = [
            routeSelector,
            stopSelector,
            tripSelector,
            routeTypeSelector,
            directionSelector,
            regionRouteSelector
        ]
        for selector in selectors {
            var entity = makeRegionWideFeedEntity()
            entity.alert.informedEntity = [selector]

            #expect(AgencyAlert.isAgencyWideAlert(alert: entity.alert))
            let parsed = try AgencyAlert(feedEntity: entity, agencies: agencies)
            #expect(parsed.agencyID == selector.agencyID)
        }
    }

    @Test func `Mixed selectors pick the unrestricted agency-wide selector`() throws {
        let agencies = try loadAgencies()
        let targetAgency = try #require(agencies.first)

        var routeScopedOtherAgency = TransitRealtime_EntitySelector()
        routeScopedOtherAgency.agencyID = "unrelated-other-agency"
        routeScopedOtherAgency.routeID = "other_route"

        var agencyWideTarget = TransitRealtime_EntitySelector()
        agencyWideTarget.agencyID = targetAgency.agencyID

        var entity = makeRegionWideFeedEntity()
        entity.alert.informedEntity = [routeScopedOtherAgency, agencyWideTarget]

        #expect(AgencyAlert.isAgencyWideAlert(alert: entity.alert))
        let parsed = try AgencyAlert(feedEntity: entity, agencies: agencies)
        #expect(parsed.agencyID == targetAgency.agencyID)
    }

    @Test func `Narrowed selectors match stops using GTFS-RT AND semantics`() throws {
        let agencies = try loadAgencies()
        let agency = try #require(agencies.first { $0.agencyID == "1" } ?? agencies.first)
        let stops = try Fixtures.loadSomeStops()

        let targetRouteID = "1_100223"
        let stopOnTargetRoute = try #require(stops.first { stop in
            (stop.routes ?? []).contains { $0.id == targetRouteID }
        })
        let stopOnlyOtherRoutes = try #require(stops.first { stop in
            let routes = stop.routes ?? []
            return routes.contains { $0.agencyID == agency.agencyID } && !routes.contains { $0.id == targetRouteID }
        })

        var routeSelector = TransitRealtime_EntitySelector()
        routeSelector.agencyID = agency.agencyID
        routeSelector.routeID = targetRouteID
        var routeEntity = makeRegionWideFeedEntity()
        routeEntity.alert.informedEntity = [routeSelector]
        let routeAlert = try AgencyAlert(feedEntity: routeEntity, agencies: agencies)
        #expect(routeAlert.applies(to: stopOnTargetRoute))
        #expect(!routeAlert.applies(to: stopOnlyOtherRoutes))

        var stopSelector = TransitRealtime_EntitySelector()
        stopSelector.agencyID = agency.agencyID
        stopSelector.stopID = stopOnTargetRoute.id
        var stopEntity = makeRegionWideFeedEntity()
        stopEntity.alert.informedEntity = [stopSelector]
        let stopAlert = try AgencyAlert(feedEntity: stopEntity, agencies: agencies)
        #expect(stopAlert.applies(to: stopOnTargetRoute))
        #expect(!stopAlert.applies(to: stopOnlyOtherRoutes))

        var combinedSelector = TransitRealtime_EntitySelector()
        combinedSelector.agencyID = agency.agencyID
        combinedSelector.stopID = stopOnlyOtherRoutes.id
        combinedSelector.routeID = targetRouteID
        var combinedEntity = makeRegionWideFeedEntity()
        combinedEntity.alert.informedEntity = [combinedSelector]
        let combinedAlert = try AgencyAlert(feedEntity: combinedEntity, agencies: agencies)
        #expect(!combinedAlert.applies(to: stopOnTargetRoute))
        #expect(!combinedAlert.applies(to: stopOnlyOtherRoutes))

        var ferrySelector = TransitRealtime_EntitySelector()
        ferrySelector.agencyID = agency.agencyID
        ferrySelector.routeType = Int32(Route.RouteType.ferry.rawValue)
        var ferryEntity = makeRegionWideFeedEntity()
        ferryEntity.alert.informedEntity = [ferrySelector]
        let ferryAlert = try AgencyAlert(feedEntity: ferryEntity, agencies: agencies)
        #expect(!ferryAlert.applies(to: stopOnlyOtherRoutes))

        var busSelector = TransitRealtime_EntitySelector()
        busSelector.agencyID = agency.agencyID
        busSelector.routeType = Int32(Route.RouteType.bus.rawValue)
        var busEntity = makeRegionWideFeedEntity()
        busEntity.alert.informedEntity = [busSelector]
        let busAlert = try AgencyAlert(feedEntity: busEntity, agencies: agencies)
        #expect(busAlert.applies(to: stopOnTargetRoute))

        var tripSelector = TransitRealtime_EntitySelector()
        tripSelector.agencyID = agency.agencyID
        tripSelector.trip.tripID = "trip_1"
        var tripEntity = makeRegionWideFeedEntity()
        tripEntity.alert.informedEntity = [tripSelector]
        let tripAlert = try AgencyAlert(feedEntity: tripEntity, agencies: agencies)
        #expect(!tripAlert.applies(to: stopOnTargetRoute))

        var directionSelector = TransitRealtime_EntitySelector()
        directionSelector.agencyID = agency.agencyID
        directionSelector.directionID = 0
        var directionEntity = makeRegionWideFeedEntity()
        directionEntity.alert.informedEntity = [directionSelector]
        let directionAlert = try AgencyAlert(feedEntity: directionEntity, agencies: agencies)
        #expect(!directionAlert.applies(to: stopOnTargetRoute))
    }

    @Test @MainActor
    func `Route-scoped severe alert stays in agencyAlerts without flagging an unrelated route stop`() async throws {
        let agencies = try loadAgencies()
        let agency = try #require(agencies.first { $0.agencyID == "1" } ?? agencies.first)

        let dataLoader = MockDataLoader(testName: name)
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)

        let targetRouteID = "1_100223"
        var routeSelector = TransitRealtime_EntitySelector()
        routeSelector.agencyID = agency.agencyID
        routeSelector.routeID = targetRouteID

        var routeAlertEntity = makeRegionWideFeedEntity()
        routeAlertEntity.id = "Route_Only_Alert"
        routeAlertEntity.alert.severityLevel = .severe
        routeAlertEntity.alert.informedEntity = [routeSelector]

        let feedData = try makeFeedData(entities: [routeAlertEntity])
        dataLoader.mock(data: feedData) { request in
            let url = request.url!.absoluteString
            return url.contains("/api/gtfs_realtime/alerts-for-agency") || url.contains("alerts.pb")
        }

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )
        let app = Application(config: config)
        let store = app.alertsStore

        try await store.update()

        let stops = try Fixtures.loadSomeStops()
        let stopServedByTargetRoute = try #require(stops.first { stop in
            (stop.routes ?? []).contains { $0.id == targetRouteID }
        })
        let stopServedOnlyByOtherRoutes = try #require(stops.first { stop in
            let routes = stop.routes ?? []
            return routes.contains { $0.agencyID == agency.agencyID } && !routes.contains { $0.id == targetRouteID }
        })

        #expect(store.agencyAlerts.contains { $0.id == "Route_Only_Alert" })
        #expect(!store.recentHighSeverityAlerts.contains { $0.applies(to: stopServedOnlyByOtherRoutes) })
        #expect(store.recentHighSeverityAlerts.contains { $0.applies(to: stopServedByTargetRoute) })
    }

    @Test func `Unprefixed server route and stop IDs match stops accurately`() throws {
        let agencies = try loadAgencies()
        let agency = try #require(agencies.first { $0.agencyID == "1" } ?? agencies.first)
        let stops = try Fixtures.loadSomeStops()

        let prefixedRouteID = "1_100223"
        let unprefixedRouteID = "100223"
        let stopOnTargetRoute = try #require(stops.first { stop in
            (stop.routes ?? []).contains { $0.id == prefixedRouteID }
        })
        let stopOnlyOtherRoutes = try #require(stops.first { stop in
            let routes = stop.routes ?? []
            return routes.contains { $0.agencyID == agency.agencyID } && !routes.contains { $0.id == prefixedRouteID }
        })

        let unprefixedStopID: String = {
            if let idx = stopOnTargetRoute.id.firstIndex(of: "_") {
                return String(stopOnTargetRoute.id[stopOnTargetRoute.id.index(after: idx)...])
            }
            return stopOnTargetRoute.id
        }()

        // Server-style route selector with agency_id + unprefixed route_id
        var unprefixedRouteSel = TransitRealtime_EntitySelector()
        unprefixedRouteSel.agencyID = agency.agencyID
        unprefixedRouteSel.routeID = unprefixedRouteID
        var routeEntity = makeRegionWideFeedEntity()
        routeEntity.alert.informedEntity = [unprefixedRouteSel]
        let routeAlert = try AgencyAlert(feedEntity: routeEntity, agencies: agencies)
        #expect(routeAlert.applies(to: stopOnTargetRoute))
        #expect(!routeAlert.applies(to: stopOnlyOtherRoutes))

        // Server-style stop selector with agency_id + unprefixed stop_id
        var unprefixedStopSel = TransitRealtime_EntitySelector()
        unprefixedStopSel.agencyID = agency.agencyID
        unprefixedStopSel.stopID = unprefixedStopID
        var stopEntity = makeRegionWideFeedEntity()
        stopEntity.alert.informedEntity = [unprefixedStopSel]
        let stopAlert = try AgencyAlert(feedEntity: stopEntity, agencies: agencies)
        #expect(stopAlert.applies(to: stopOnTargetRoute))
        #expect(!stopAlert.applies(to: stopOnlyOtherRoutes))

        // Selector without agency_id (empty agencyID) + unprefixed route_id
        var regionRouteSel = TransitRealtime_EntitySelector()
        regionRouteSel.agencyID = ""
        regionRouteSel.routeID = unprefixedRouteID
        var regionRouteEntity = makeRegionWideFeedEntity()
        regionRouteEntity.alert.informedEntity = [regionRouteSel]
        let regionRouteAlert = try AgencyAlert(feedEntity: regionRouteEntity, agencies: agencies)
        #expect(regionRouteAlert.applies(to: stopOnTargetRoute))
        #expect(!regionRouteAlert.applies(to: stopOnlyOtherRoutes))
    }

    @Test func `Partial stop routes still fall back to stop routeIDs for route matching`() throws {
        let agencies = try loadAgencies()
        let agency = try #require(agencies.first { $0.agencyID == "1" } ?? agencies.first)
        let stops = try Fixtures.loadSomeStops()
        let sampleRoute = try #require(stops.compactMap(\.routes).flatMap { $0 }.first {
            $0.id != "1_999999" && $0.agencyID == agency.agencyID
        })

        let partialStop = Stop(
            id: "1_partial_stop",
            name: "Partial Routes Stop",
            routeIDs: [sampleRoute.id, "1_999999"]
        )
        partialStop.routes = [sampleRoute]

        var selector = TransitRealtime_EntitySelector()
        selector.agencyID = agency.agencyID
        selector.routeID = "999999"

        var entity = makeRegionWideFeedEntity()
        entity.alert.informedEntity = [selector]
        let alert = try AgencyAlert(feedEntity: entity, agencies: agencies)

        #expect(alert.applies(to: partialStop))
    }

    @Test func `Mixed selectors resolve compatible agency for per-agency feed`() throws {
        let agencies = try loadAgencies()
        let agency = try #require(agencies.first { $0.agencyID == "1" } ?? agencies.first)

        var scopedForTarget = TransitRealtime_EntitySelector()
        scopedForTarget.agencyID = agency.agencyID
        scopedForTarget.routeID = "100223"

        var unrestrictedOther = TransitRealtime_EntitySelector()
        unrestrictedOther.agencyID = "999_other_agency"

        var entity = makeRegionWideFeedEntity()
        entity.alert.informedEntity = [scopedForTarget, unrestrictedOther]

        let perAgencyAlert = try AgencyAlert(feedEntity: entity, agency: agency)
        #expect(perAgencyAlert.agencyID == agency.agencyID)

        let subsetAlert = try AgencyAlert(feedEntity: entity, agencies: [agency])
        #expect(subsetAlert.agencyID == agency.agencyID)
    }

    @Test func `Loaded non-matching routes prevent stop ID prefix fallback from matching agency-wide alerts`() throws {
        let agencies = try loadAgencies()
        let metroAgency = try #require(agencies.first { $0.agencyID == "1" } ?? agencies.first)

        let soundTransitRoute = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "id": "40_100479",
            "agencyId": "40",
            "shortName": "550",
            "type": 3
        ])
        let soundTransitOnlyStop = Stop(
            id: "1_99604",
            name: "Bellevue TC",
            routeIDs: ["40_100479"]
        )
        soundTransitOnlyStop.routes = [soundTransitRoute]

        var metroSelector = TransitRealtime_EntitySelector()
        metroSelector.agencyID = metroAgency.agencyID
        var entity = makeRegionWideFeedEntity()
        entity.alert.informedEntity = [metroSelector]

        let metroAlert = try AgencyAlert(feedEntity: entity, agencies: agencies)
        #expect(!metroAlert.applies(to: soundTransitOnlyStop))

        let unloadedStop = Stop(
            id: "1_unloaded",
            name: "Unloaded Stop",
            routeIDs: []
        )
        unloadedStop.routes = nil
        #expect(metroAlert.applies(to: unloadedStop))
    }
}
