//
//  StopTests.swift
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

// swiftlint:disable force_try

@Suite(.serialized)
final class StopTests: OBATestCase {

    @Test func `Roundtripping stops`() {
        let stopOne = try! Fixtures.loadSomeStops().first!
        let data = try! PropertyListEncoder().encode(stopOne)
        let stopTwo = try! PropertyListDecoder().decode(Stop.self, from: data)

        // `routes` is `[Route]!`, populated by reference-reconnection rather than
        // by decoding, so these two are real nil checks -- not the tautologies
        // that the other `!= nil` assertions in this test were.
        #expect(stopTwo.routes != nil)

        #expect(stopOne.routeIDs.count == 12)
        #expect(stopOne.routes != nil)
        #expect(stopOne.routes.count == 12)

        #expect(stopOne == stopTwo)
        #expect(stopOne.routes == stopTwo.routes)
    }

    @Test func `Stop with an on-demand pointer decodes it`() throws {
        let data = Fixtures.loadData(file: "stop_with_ondemand_pointer.json")
        let stop = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<Stop>.self, from: data).entry
        #expect(stop.id == "CC_CC_Ironton_Ferry_West")
        #expect(stop.onDemandServiceIDs == ["CC_CC3"])
    }

    @Test func `Stop without the key decodes an empty pointer list`() throws {
        let flexServerStop = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<Stop>.self, from: Fixtures.loadData(file: "stop_alexandria_4258639.json")).entry
        #expect(flexServerStop.onDemandServiceIDs.isEmpty)

        let legacyStop = try Fixtures.loadSomeStops().first!
        #expect(legacyStop.onDemandServiceIDs.isEmpty)
    }

    @Test func `Pointer round-trips and is omitted when empty`() throws {
        let data = Fixtures.loadData(file: "stop_with_ondemand_pointer.json")
        let stop = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<Stop>.self, from: data).entry
        let copy = try Fixtures.roundtripCodable(type: Stop.self, model: stop)
        #expect(copy.onDemandServiceIDs == ["CC_CC3"])
        #expect(copy == stop)

        let legacy = try Fixtures.loadSomeStops().first!
        let encoded = try JSONEncoder.RESTEncoder().encode(legacy)
        let keys = (try JSONSerialization.jsonObject(with: encoded) as! [String: Any]).keys
        #expect(!keys.contains("onDemandServiceIds"), "cached blobs must stay byte-identical for non-flex stops")
    }

    @Test func `Pointer participates in equality`() throws {
        let withPointer = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<Stop>.self, from: Fixtures.loadData(file: "stop_with_ondemand_pointer.json")).entry
        let json = try JSONSerialization.jsonObject(with: Fixtures.loadData(file: "stop_with_ondemand_pointer.json")) as! [String: Any]
        var dataDict = json["data"] as! [String: Any]
        var entry = dataDict["entry"] as! [String: Any]
        entry.removeValue(forKey: "onDemandServiceIds")
        dataDict["entry"] = entry
        var stripped = json
        stripped["data"] = dataDict
        let withoutPointer = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<Stop>.self, from: JSONSerialization.data(withJSONObject: stripped)).entry
        #expect(withPointer != withoutPointer)
        #expect(withPointer.hash != withoutPointer.hash)
    }

    // MARK: - Direction Parsing & Canonical Abbreviations

    @Test func `Stop direction parsing and canonical abbreviations`() {
        let cases: [(String, Direction, String?)] = [
            ("N", .n, "N"),
            ("NE", .ne, "NE"),
            ("E", .e, "E"),
            ("SE", .se, "SE"),
            ("S", .s, "S"),
            ("SW", .sw, "SW"),
            ("W", .w, "W"),
            ("NW", .nw, "NW"),
            ("n", .n, "N"),
            ("sw", .sw, "SW"),
            ("UNKNOWN", .unknown, nil),
            ("invalid", .unknown, nil)
        ]
        for (raw, expectedDir, expectedAbbr) in cases {
            let stop = Stop(id: "stop_1", name: "Main St", direction: raw)
            #expect(stop.direction == expectedDir)
            #expect(stop.direction.canonicalAbbreviation == expectedAbbr)
        }
    }

    @Test func `Direction nil yields unknown direction`() {
        let stop = Stop(id: "stop_nil", name: "Main St", direction: nil)
        #expect(stop.direction == .unknown)
        #expect(stop.direction.canonicalAbbreviation == nil)
    }

    @Test func `Direction Comparable ordering`() {
        #expect(Direction.n < Direction.s)
        #expect(Direction.e < Direction.w)
        #expect(Direction.nw < Direction.unknown)
    }

    // MARK: - WheelchairBoarding Decoding

    /// The REST API spells the cases in capitals; bookmarks, recent stops, the stop
    /// cache and watch sync hold the case names `Stop.encode(to:)` writes. Both decode.
    @Test func `WheelchairBoarding decodes the server's spelling and the stored one`() throws {
        let cases: [(String, WheelchairBoarding)] = [
            ("ACCESSIBLE", .accessible),
            ("NOT_ACCESSIBLE", .notAccessible),
            ("UNKNOWN", .unknown),
            ("accessible", .accessible),
            ("notAccessible", .notAccessible),
            ("unknown", .unknown),
            ("Accessible", .unknown),
            ("any_unrecognized_value", .unknown)
        ]
        for (raw, expected) in cases {
            let json = "\"\(raw)\""
            let decoded = try JSONDecoder().decode(WheelchairBoarding.self, from: Data(json.utf8))
            #expect(decoded == expected, "\(raw)")
        }
    }

    /// From a recorded San Diego response, so the test can't drift from what the
    /// server really sends.
    @Test func `A server response's stops carry their wheelchair boarding`() throws {
        let data = Fixtures.loadData(file: "arrivals_and_departures_for_stop_mts_13353_route_and_stop_alerts.json")
        let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let references = try #require((payload["data"] as? [String: Any])?["references"] as? [String: Any])
        let stops = try #require(references["stops"] as? [[String: Any]])

        func boarding(_ id: String) throws -> WheelchairBoarding {
            let stop = try #require(stops.first { $0["id"] as? String == id })
            return try Fixtures.dictionaryToModel(type: Stop.self, dictionary: stop).wheelchairBoarding
        }

        #expect(try boarding("MTS_13353") == .accessible)
        #expect(try boarding("MTS_13356") == .notAccessible)
    }

    /// The stored form stays the case name, so a copy saved by this version still
    /// reads in one that only knows the case names, such as an older watch app.
    @Test func `A stop's wheelchair boarding survives being stored and read back`() throws {
        let cases: [(server: String, stored: String, expected: WheelchairBoarding)] = [
            ("ACCESSIBLE", "accessible", .accessible),
            ("NOT_ACCESSIBLE", "notAccessible", .notAccessible),
            ("UNKNOWN", "unknown", .unknown)
        ]
        for (server, storedSpelling, expected) in cases {
            let stop = try Fixtures.dictionaryToModel(type: Stop.self, dictionary: [
                "id": "1_68348", "code": "68348", "name": "116th Ave NE & NE 20th St",
                "lat": 47.6264, "lon": -122.1859, "locationType": 0, "routeIds": [String](),
                "wheelchairBoarding": server
            ])
            let stored = try JSONEncoder().encode(stop)
            let storedValue = try #require(try JSONSerialization.jsonObject(with: stored) as? [String: Any])["wheelchairBoarding"] as? String
            #expect(storedValue == storedSpelling)
            #expect(try JSONDecoder().decode(Stop.self, from: stored).wheelchairBoarding == expected)
        }
    }

    /// Copies saved before the server's spelling was understood hold "unknown",
    /// and still read.
    @Test func `An old stored stop still decodes`() throws {
        let old = Data(#"{"id":"1_75403","code":"75403","name":"E Pine St & 15th Ave","lat":47.6153,"lon":-122.3148,"locationType":0,"routeIds":["1_10"],"wheelchairBoarding":"unknown"}"#.utf8)
        let stop = try JSONDecoder().decode(Stop.self, from: old)
        #expect(stop.id == "1_75403")
        #expect(stop.wheelchairBoarding == .unknown)
    }

    // MARK: - StopLocationType Decoding

    @Test func `StopLocationType decoding fallback`() throws {
        let cases: [(Int, StopLocationType)] = [
            (0, .stop),
            (1, .station),
            (2, .stationEntrance),
            (99, .unknown)
        ]
        for (raw, expected) in cases {
            let json = "\(raw)"
            let decoded = try JSONDecoder().decode(StopLocationType.self, from: Data(json.utf8))
            #expect(decoded == expected)
        }
    }

    // MARK: - Prioritized Route Type For Display

    private func makeRoute(id: String, shortName: String, routeType: Int) throws -> Route {
        try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "agencyId": "1",
            "id": id,
            "shortName": shortName,
            "type": routeType
        ])
    }

    @Test func `Prioritized route type selects ferry over bus`() throws {
        let stop = Stop(id: "stop_multi", name: "Colman Dock")
        let busRoute = try makeRoute(id: "route_bus", shortName: "Bus", routeType: Route.RouteType.bus.rawValue)
        let ferryRoute = try makeRoute(id: "route_ferry", shortName: "Ferry", routeType: Route.RouteType.ferry.rawValue)
        stop.routes = [busRoute, ferryRoute]

        #expect(stop.prioritizedRouteTypeForDisplay == .ferry)
    }

    @Test func `Prioritized route type selects light rail over bus`() throws {
        let stop = Stop(id: "stop_station", name: "Westlake")
        let busRoute = try makeRoute(id: "route_bus", shortName: "Bus", routeType: Route.RouteType.bus.rawValue)
        let lightRailRoute = try makeRoute(id: "route_light_rail", shortName: "1 Line", routeType: Route.RouteType.lightRail.rawValue)
        stop.routes = [busRoute, lightRailRoute]

        #expect(stop.prioritizedRouteTypeForDisplay == .lightRail)
    }

    @Test func `Stop markers recognize trolleybus and monorail services`() throws {
        let stop = Stop(id: "stop_station", name: "Transit Center")
        let trolleybus = try makeRoute(id: "route_trolleybus", shortName: "44", routeType: 11)
        let monorail = try makeRoute(id: "route_monorail", shortName: "M", routeType: 12)
        stop.routes = [trolleybus]
        #expect(stop.prioritizedRouteTypeForDisplay == .trolleybus)

        stop.routes = [trolleybus, monorail]
        #expect(stop.prioritizedRouteTypeForDisplay == .monorail)
    }

    @Test func `Prioritized route type falls back to unknown when no routes match hierarchy`() throws {
        let stop = Stop(id: "stop_empty", name: "Empty Stop")
        stop.routes = []
        #expect(stop.prioritizedRouteTypeForDisplay == .unknown)

        // Cable cars are not in the stop marker priority list.
        let cableCarRoute = try makeRoute(id: "route_cable_car", shortName: "Cable Car", routeType: Route.RouteType.cableCar.rawValue)
        let unlistedStop = Stop(id: "stop_cable_car", name: "California St")
        unlistedStop.routes = [cableCarRoute]
        #expect(unlistedStop.prioritizedRouteTypeForDisplay == .unknown)
    }

    @Test func `Route types default to empty when routes is nil`() throws {
        let stopWithRoutes = try #require(try Fixtures.loadSomeStops().first)
        let encoder = JSONEncoder()
        encoder.userInfo[Stop.omitsRoutesUserInfoKey] = true
        let cachedBlob = try encoder.encode(stopWithRoutes)
        let unhydratedStop = try JSONDecoder().decode(Stop.self, from: cachedBlob)

        #expect(unhydratedStop.routes == nil)
        #expect(unhydratedStop.routeTypes.isEmpty)
        #expect(unhydratedStop.prioritizedRouteTypeForDisplay == .unknown)
    }

    @Test func `Route types update when routes are populated after earlier access`() throws {
        let stop = Stop(id: "stop_late_routes", name: "Colman Dock")
        stop.routes = nil

        #expect(stop.routeTypes.isEmpty)
        #expect(stop.prioritizedRouteTypeForDisplay == .unknown)

        let busRoute = try makeRoute(id: "route_bus", shortName: "Bus", routeType: Route.RouteType.bus.rawValue)
        let ferryRoute = try makeRoute(id: "route_ferry", shortName: "Ferry", routeType: Route.RouteType.ferry.rawValue)
        stop.routes = [busRoute, ferryRoute]

        #expect(stop.routeTypes == [.bus, .ferry])
        #expect(stop.prioritizedRouteTypeForDisplay == .ferry)
    }

    // MARK: - Stop Equality and Hash

    @Test func `Stop equality compares core properties`() {
        let stop1 = Stop(id: "stop_a", name: "Broadway", code: "1001", direction: "N")
        let stop2 = Stop(id: "stop_a", name: "Broadway", code: "1001", direction: "N")
        let stopDiffName = Stop(id: "stop_a", name: "Broadway E", code: "1001", direction: "N")
        let stopDiffCode = Stop(id: "stop_a", name: "Broadway", code: "1002", direction: "N")

        #expect(stop1 == stop2)
        #expect(stop1.hashValue == stop2.hashValue)
        #expect(stop1 != stopDiffName)
        #expect(stop1 != stopDiffCode)
    }

    @Test func `Stop custom debug description includes id and name`() {
        let stop = Stop(id: "stop_debug", name: "Pine & 4th")
        #expect(stop.debugDescription.contains("stop_debug"))
        #expect(stop.debugDescription.contains("Pine & 4th"))
    }
}
