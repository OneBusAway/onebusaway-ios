//
//  ReferencesTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_try

@Suite(.serialized)
final class ReferencesTests: OBATestCase {
    var references: References!

    let tampaRegionIdentifier = 0

    override init() async throws {
        try await super.init()

        let data = Fixtures.loadData(file: "references.json")
        references = try! JSONDecoder.RESTDecoder(regionIdentifier: tampaRegionIdentifier).decode(References.self, from: data)
    }

    // MARK: - Agencies

    @Test func `Agencies success`() {
        let agencies = references.agencies

        #expect(agencies.count == 1)

        let agency = agencies.first!
        #expect(agency.disclaimer == nil)
        #expect(agency.id == "Hillsborough Area Regional Transit")
        #expect(agency.language == "en")
        #expect(agency.name == "Hillsborough Area Regional Transit")
        #expect(agency.phone == "813-254-4278")
        #expect(!agency.isPrivateService)
        #expect(agency.timeZone == "America/New_York")
        #expect(agency.agencyURL == URL(string: "http://www.gohart.org")!)
    }

    // MARK: - Routes

    @Test func `Routes success`() {
        // Make sure routes are being sorted by their IDs for binary searching.
        let expectedRoutes = ["Hillsborough Area Regional Transit_1", "Hillsborough Area Regional Transit_12", "Hillsborough Area Regional Transit_14", "Hillsborough Area Regional Transit_16", "Hillsborough Area Regional Transit_18", "Hillsborough Area Regional Transit_2", "Hillsborough Area Regional Transit_21", "Hillsborough Area Regional Transit_33", "Hillsborough Area Regional Transit_39", "Hillsborough Area Regional Transit_400", "Hillsborough Area Regional Transit_41", "Hillsborough Area Regional Transit_45", "Hillsborough Area Regional Transit_5", "Hillsborough Area Regional Transit_57", "Hillsborough Area Regional Transit_6", "Hillsborough Area Regional Transit_9"]

        #expect(self.references.routes.map { $0.id } == expectedRoutes, "Make sure routes are sorted by their IDs for binary searching")

        let route = self.references.routes.first!
        #expect(route.agencyID == "Hillsborough Area Regional Transit")
        #expect(route.agency.name == "Hillsborough Area Regional Transit")
        expectEqualRGB(route.color, UIColor(red: (9.0 / 255.0), green: (52.0 / 255.0), blue: (109.0 / 255.0), alpha: 1.0))
        #expect(route.routeDescription == nil)
        #expect(route.id == "Hillsborough Area Regional Transit_1")
        #expect(route.longName == "Florida Avenue")
        #expect(route.shortName == "1")
        expectEqualRGB(route.textColor, UIColor.white)
        #expect(route.routeType == .bus)
        #expect(route.routeURL == URL(string: "http://www.gohart.org/routes/hart/01.html")!)
        #expect(route.regionIdentifier == 0)
    }

    // MARK: - Service Alerts

    @Test func `Service alerts success`() {
        let data = Fixtures.loadData(file: "arrival-and-departure-for-stop-MTS_11589.json")
        let response = try! JSONDecoder.RESTDecoder().decode(RESTAPIResponse<ArrivalDeparture>.self, from: data)
        let situations = response.references!.serviceAlerts

        #expect(situations.count == 1)

        let situation = situations.first!

        let activeWindow = situation.activeWindows.first!
        #expect(activeWindow.interval == DateInterval(start: Date(timeIntervalSince1970: 1539781200),
                                                      end: Date(timeIntervalSince1970: 1539826200)))

        let entity = situation.affectedEntities.first!
        #expect(entity.routeID == "MTS_10")

        let consequence = situation.consequences.first!
        #expect(consequence.condition == "detour")
        #expect(consequence.conditionDetails!.diversionPath == "ue}aHt~hiVYxHt@lIxAjD|`@pb@tDbHh@|EHvEU~l@fAfN`C~E|DvDbIvB|NdClMxCbEbA`CxDfB`FLrKsNl]gA{@gPGKjF")
        #expect(consequence.conditionDetails?.stopIDs == ["1_9972", "1_9974"])

        #expect(situation.createdAt == Date.fromComponents(year: 2018, month: 10, day: 13, hour: 02, minute: 26, second: 33))

        let desc = situation.situationDescription
        #expect(desc?.lang == "en")
        #expect(desc?.value == "Due to construction, the Washington St. off ramp from Pacific Highway will be closed Wednesday, October 17, from 6:30am - 6:30pm. Eastbound route 10 will detour, but will not miss any stops.")

        #expect(situation.id == "MTS_RTA:11638227")
        #expect(situation.publicationWindows == [])
        #expect(situation.reason == "CONSTRUCTION")
        #expect(situation.severity == "")
        #expect(situation.summary!.lang == "en")
        #expect(situation.summary!.value == "Washington St. ramp from Pac Hwy Closed")
        #expect(situation.urlString == nil)
    }

    @Test func `A stop response decodes service alert text without a language tag`() throws {
        let data = Data("""
        {
          "code": 200, "version": 2, "currentTime": 1800000000000,
          "data": {
            "list": [{"id": "1_100", "name": "Transit Center", "code": "100", "lat": 47.6, "lon": -122.3, "locationType": 0, "routeIds": []}],
            "references": {"situations": [{
              "id": "1_detour", "creationTime": 1800000000000, "activeWindows": [], "publicationWindows": [],
              "allAffects": [{"stopId": "1_100"}], "consequences": [], "reason": "CONSTRUCTION", "severity": "NORMAL",
              "summary": {"value": "Detour in effect"},
              "description": {"lang": "en", "value": "Use the temporary stop."},
              "url": {"lang": null, "value": "https://transit.example/alerts/1"}
            }]}
          }
        }
        """.utf8)
        let response = try JSONDecoder.RESTDecoder(regionIdentifier: 1).decode(RESTAPIResponse<[Stop]>.self, from: data)
        let alert = try #require(response.references?.serviceAlerts.first)

        #expect(response.list.map(\.id) == ["1_100"])
        #expect(alert.summary?.lang == "")
        #expect(alert.summary?.value == "Detour in effect")
        #expect(alert.situationDescription?.lang == "en")
        #expect(alert.urlString?.lang == "")
        #expect(alert.urlString?.value == "https://transit.example/alerts/1")
    }

    /// `ServiceAlert.loadReferences` inserts `Route`, `Stop`, and `Trip` models into
    /// `Set`s. Those types combine `regionIdentifier` into their `hash`, so `References`
    /// must wire `routes`, `stops`, and `trips` *before* `serviceAlerts`; otherwise
    /// mutating `regionIdentifier` afterwards corrupts the hash buckets (`#2212`).
    @Test func `ServiceAlert affected sets remain lookupable after References decoding with a regionIdentifier`() throws {
        var json = try #require(JSONSerialization.jsonObject(with: Fixtures.loadData(file: "references.json")) as? [String: Any])
        let routeIDs = try #require((json["routes"] as? [[String: Any]])?.compactMap { $0["id"] as? String })
        let stopIDs = try #require((json["stops"] as? [[String: Any]])?.compactMap { $0["id"] as? String })
        let tripIDs = try #require((json["trips"] as? [[String: Any]])?.compactMap { $0["id"] as? String })
        try #require(routeIDs.count >= 10 && stopIDs.count >= 10 && tripIDs.count >= 10)

        let affectedCount = min(routeIDs.count, stopIDs.count, tripIDs.count)
        let affects: [[String: Any]] = (0..<affectedCount).map { index in
            [
                "agencyId": "",
                "applicationId": "",
                "directionId": "",
                "routeId": routeIDs[index],
                "stopId": stopIDs[index],
                "tripId": tripIDs[index]
            ]
        }
        let situation: [String: Any] = [
            "id": "TEST_ALERT_1",
            "creationTime": 1539781200000,
            "activeWindows": [],
            "publicationWindows": [],
            "allAffects": affects,
            "consequences": [],
            "reason": "CONSTRUCTION",
            "severity": "NORMAL"
        ]
        json["situations"] = [situation]

        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder.RESTDecoder(regionIdentifier: 1).decode(References.self, from: data)
        let alert = try #require(decoded.serviceAlerts.first)

        #expect(alert.regionIdentifier == 1)
        #expect(alert.affectedRoutes.count == affectedCount)
        #expect(alert.affectedStops.count == affectedCount)
        #expect(alert.affectedTrips.count == affectedCount)

        for route in alert.affectedRoutes {
            #expect(route.regionIdentifier == 1)
            #expect(alert.affectedRoutes.contains(route), "Route \(route.id) must remain lookupable in affectedRoutes")
        }
        for stop in alert.affectedStops {
            #expect(stop.regionIdentifier == 1)
            #expect(alert.affectedStops.contains(stop), "Stop \(stop.id) must remain lookupable in affectedStops")
        }
        for trip in alert.affectedTrips {
            #expect(trip.regionIdentifier == 1)
            #expect(alert.affectedTrips.contains(trip), "Trip \(trip.id) must remain lookupable in affectedTrips")
        }
    }

    // MARK: - Stops

    @Test func `Stops success`() {
        // Make sure stops are being sorted by their IDs for binary searching.
        let expectedOrder = ["Hillsborough Area Regional Transit_1513", "Hillsborough Area Regional Transit_2601", "Hillsborough Area Regional Transit_2625", "Hillsborough Area Regional Transit_3113", "Hillsborough Area Regional Transit_3114", "Hillsborough Area Regional Transit_3432", "Hillsborough Area Regional Transit_4301", "Hillsborough Area Regional Transit_4493", "Hillsborough Area Regional Transit_454", "Hillsborough Area Regional Transit_4547", "Hillsborough Area Regional Transit_455", "Hillsborough Area Regional Transit_4604", "Hillsborough Area Regional Transit_4677", "Hillsborough Area Regional Transit_6497", "Hillsborough Area Regional Transit_6499", "Hillsborough Area Regional Transit_6528", "Hillsborough Area Regional Transit_6592", "Hillsborough Area Regional Transit_683", "Hillsborough Area Regional Transit_6902", "Hillsborough Area Regional Transit_698", "Hillsborough Area Regional Transit_6990", "Hillsborough Area Regional Transit_7434", "Hillsborough Area Regional Transit_7581", "Hillsborough Area Regional Transit_7703", "Hillsborough Area Regional Transit_7924", "Hillsborough Area Regional Transit_928"]

        #expect(self.references.stops.map { $0.id } == expectedOrder, "Make sure stops are sorted by their IDs for binary searching")

        guard let stop = self.references.stopWithID("Hillsborough Area Regional Transit_6497") else {
            Issue.record("Failed to find stop with stopID: \"Hillsborough Area Regional Transit_6497\"")
            return
        }

        #expect(stop.code == "6497")
        #expect(stop.direction == .unknown)
        #expect(stop.id == "Hillsborough Area Regional Transit_6497")
        expectClose(stop.location.coordinate.latitude, 28.066419, within: 0.01)
        expectClose(stop.location.coordinate.longitude, -82.429872, within: 0.01)
        #expect(stop.locationType == .stop)
        #expect(stop.name == "University Area Transit Center")
        #expect(stop.routeIDs.count == 10)
        #expect(stop.routeIDs.first! == "Hillsborough Area Regional Transit_1")
        #expect(stop.routes.first!.shortName == "1")
        #expect(stop.wheelchairBoarding == .unknown)
    }

    @Test func `Stops with IDs preserves input order`() {
        // Get some stop IDs from the references in a specific order that differs from the internal sorted order
        let stopIDs = references.stops.map { $0.id }

        // The internal stops array is sorted by ID for binary search
        // We'll request stops in reverse order to verify the result preserves our requested order
        let reversedIDs = Array(stopIDs.reversed())

        let result = references.stopsWithIDs(reversedIDs)

        // The returned stops should be in the same order as the requested IDs
        #expect(result.map { $0.id } == reversedIDs,
                "stopsWithIDs should preserve the order of the input IDs array")
    }

    @Test func `Stops with IDs returns empty array for empty input`() {
        let result = references.stopsWithIDs([])
        #expect(result.isEmpty)
    }

    @Test func `Stops with IDs filters out invalid IDs`() {
        let validID = references.stops.first!.id
        let invalidID = "invalid_stop_id_that_does_not_exist"

        let result = references.stopsWithIDs([validID, invalidID])

        // Should only return the valid stop
        #expect(result.count == 1)
        #expect(result.first!.id == validID)
    }

    // MARK: - Trips

    @Test func `Trips success`() throws {
        // Make sure stops are being sorted by their IDs for binary searching.
        let expectedTrips = ["Hillsborough Area Regional Transit_101412", "Hillsborough Area Regional Transit_101445", "Hillsborough Area Regional Transit_102332", "Hillsborough Area Regional Transit_102333", "Hillsborough Area Regional Transit_102381", "Hillsborough Area Regional Transit_102382", "Hillsborough Area Regional Transit_102675", "Hillsborough Area Regional Transit_102676", "Hillsborough Area Regional Transit_102677", "Hillsborough Area Regional Transit_98479", "Hillsborough Area Regional Transit_98522", "Hillsborough Area Regional Transit_98523", "Hillsborough Area Regional Transit_98683", "Hillsborough Area Regional Transit_98684", "Hillsborough Area Regional Transit_98715", "Hillsborough Area Regional Transit_98716", "Hillsborough Area Regional Transit_98870", "Hillsborough Area Regional Transit_98902", "Hillsborough Area Regional Transit_99282", "Hillsborough Area Regional Transit_99283", "Hillsborough Area Regional Transit_99312", "Hillsborough Area Regional Transit_99313", "Hillsborough Area Regional Transit_99494", "Hillsborough Area Regional Transit_99495", "Hillsborough Area Regional Transit_99538", "Hillsborough Area Regional Transit_99539", "Hillsborough Area Regional Transit_99872", "Hillsborough Area Regional Transit_99873", "Hillsborough Area Regional Transit_99904", "Hillsborough Area Regional Transit_99905"]

        #expect(self.references.trips.map { $0.id } == expectedTrips, "Make sure trips are sorted by their IDs for binary searching")

        guard let trip = self.references.tripWithID("Hillsborough Area Regional Transit_99283") else {
            Issue.record("Failed to find trip with tripID: \"Hillsborough Area Regional Transit_99283\"")
            return
        }

        #expect(trip.blockID == "Hillsborough Area Regional Transit_288317")
        #expect(trip.direction == "0")
        #expect(trip.id == "Hillsborough Area Regional Transit_99283")
        #expect(trip.routeID == "Hillsborough Area Regional Transit_9")
        #expect(try #require(trip.route).shortName == "9")
        #expect(trip.routeShortName == nil)
        #expect(trip.shortName == nil)
        #expect(trip.serviceID == "Hillsborough Area Regional Transit_We")
        #expect(trip.timeZone == nil)
        #expect(trip.shapeID == "Hillsborough Area Regional Transit_38042")
        #expect(trip.headsign == "Downtown to UATC via 15th St")
    }

    // MARK: - Finders

    /// Decodes just the `references` block of a REST fixture, without the
    /// entry around it, so a lookup test never depends on the entry decoding.
    private func decodeReferences(fixture fileName: String) throws -> References {
        let json = try JSONSerialization.jsonObject(with: Fixtures.loadData(file: fileName)) as? [String: Any]
        let data = try #require(json?["data"] as? [String: Any])
        let referencesJSON = try #require(data["references"])
        let referencesData = try JSONSerialization.data(withJSONObject: referencesJSON)
        return try JSONDecoder.RESTDecoder().decode(References.self, from: referencesData)
    }

    /// The fixture lists its agencies as 40, 1, 96. `agencyWithID` binary
    /// searches, so this only passes if decoding sorted them and the search
    /// reaches both ends and the middle.
    @Test func `Agency with ID finds every agency in an unsorted payload`() throws {
        let references = try decodeReferences(fixture: "arrivals-and-departures_1_1121.json")
        #expect(references.agencies.count == 3)

        for id in ["40", "1", "96"] {
            #expect(references.agencyWithID(id)?.id == id)
        }
    }

    @Test func `Agency with ID is nil for an unknown or nil ID`() throws {
        let references = try decodeReferences(fixture: "arrivals-and-departures_1_1121.json")

        #expect(references.agencyWithID("3") == nil)
        #expect(references.agencyWithID("") == nil)
        #expect(references.agencyWithID(nil) == nil)
    }

    /// Sixteen routes give the binary search several levels to get wrong, and
    /// their IDs sort as strings ("_12" before "_2"), not as numbers.
    @Test func `Route with ID finds every route`() {
        #expect(references.routes.count == 16)

        for route in references.routes {
            #expect(references.routeWithID(route.id) === route)
        }
    }

    @Test func `Route with ID is nil for an unknown or nil ID`() {
        #expect(references.routeWithID("Hillsborough Area Regional Transit_3") == nil)
        #expect(references.routeWithID("Hillsborough Area Regional Transit_99") == nil)
        #expect(references.routeWithID(nil) == nil)
    }

    /// A stop's `routeIDs` can name routes the response left out of its
    /// references; `Stop.routes` is built from this and must skip them.
    @Test func `Routes with IDs keeps only the IDs it knows`() {
        let found = references.routesWithIDs([
            "Hillsborough Area Regional Transit_9",
            "Unknown_1",
            "Hillsborough Area Regional Transit_1"
        ])

        #expect(Set(found.map(\.id)) == ["Hillsborough Area Regional Transit_1", "Hillsborough Area Regional Transit_9"])
        #expect(references.routesWithIDs([]).isEmpty)
        #expect(references.routesWithIDs(["Unknown_1"]).isEmpty)
    }

    /// Arrivals, trip details and trip status all attach their alerts through
    /// this. The fixture holds seven alerts, unsorted.
    @Test func `Service alerts with IDs keeps only the IDs it knows`() throws {
        let references = try decodeReferences(fixture: "arrivals_and_departures_for_stop_mts_11670_route_alerts.json")
        #expect(references.serviceAlerts.count == 7)

        let found = references.serviceAlertsWithIDs(["MTS_3", "MTS_99", "MTS_38"])

        #expect(Set(found.map(\.id)) == ["MTS_3", "MTS_38"])
        #expect(references.serviceAlertsWithIDs(["MTS_99"]).isEmpty)
    }
}
