//
//  StopsForRouteModelOperationTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
import CoreLocation
import MapKit
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_cast

@Suite(.serialized)
final class StopsForRouteModelOperationTests: OBATestCase {
    let routeID = "12345"

    @Test func `Loading success`() async throws {
        let dataLoader = (restService.dataLoader as! MockDataLoader)
        dataLoader.mock(
            URLString: "https://www.example.com/api/where/stops-for-route/\(routeID).json",
            with: Fixtures.loadData(file: "stops-for-route-1_100002.json")
        )

        let response = try await restService.getStopsForRoute(routeID: routeID)

        let stopsForRoute = response.entry
        #expect(stopsForRoute.id == "1_100002")
        #expect(stopsForRoute.routeID == "1_100002")
        #expect(stopsForRoute.route.id == "1_100002")
        #expect(stopsForRoute.route.shortName == "10")
        #expect(stopsForRoute.route.agencyID == "1")
        #expect(stopsForRoute.route.routeDescription == "Capitol Hill - Downtown Seattle")
        #expect(stopsForRoute.polylines.count == 14)
        #expect(stopsForRoute.polylines.count == stopsForRoute.rawPolylines.count)
        #expect(stopsForRoute.rawPolylines.first == "afvaHbdpiV^?pIFdKDj@?L?xC@tC?f@?xB?`DBn@@rB?B?b@?t@@lC@^?h@?`DBZ?`DB~BHhB@?~A?z@@bD?~B@`C@bC?bC?vB@hC@bC?bC?jG@rA?n@?bC@nBD~@JlAJr@Lv@Rn@Vv@NVR`@^h@h@r@pAbAtC|BbChBdA?lA?`FBCzA?|BPn@j@nB|A~EzA|En@lBl@lBh@dB")

        #expect(stopsForRoute.stops.count == 35)
        for stop in stopsForRoute.stops {
            #expect(!stop.id.isEmpty)
            #expect(!stop.name.isEmpty)
        }
        #expect(stopsForRoute.stopGroupings.count == 1)
        let stopGrouping = stopsForRoute.stopGroupings.first!

        #expect(stopGrouping.ordered)
        #expect(stopGrouping.groupingType == "direction")
        #expect(stopGrouping.stopGroups.count == 2)

        let group = stopGrouping.stopGroups.first!
        #expect(group.id == "0")
        #expect(group.name == "Capitol Hill Via 15th Ave E")
        #expect(group.groupingType == "destination")
        #expect(group.polylines.count == 2)
        #expect(group.polylines.first! == "uzqaHr{tiVCIm@oBo@mBk@mBo@mBm@oBm@oB{A}EgAeDUw@o@mBQi@Oi@Ws@oAeEc@qAI[o@oBUu@ESC]@}AaF?aFC_@?sB?cCiBuC}BqAcAu@cASYSa@OWWw@So@Mw@Ks@KmAE_AAoB?cCAcC?qA?yD?cCAcCAaG?eB?]AcCAaC?_CAcD?{A?_AiBA_CIaDC[?aB?iBC_@?cECc@?C?cDA_@?aCCaD?i@?kB?yCAy@?i@?{IEe@?kHG?oBe@CuHAI?AnCTOr@M|FB")
        #expect(group.stops.count == 19)
        #expect(group.stops.first!.id == "1_1085")

        let returnGroup = stopGrouping.stopGroups[1]
        #expect(returnGroup.id == "1")
        #expect(returnGroup.name == "Downtown Seattle")
        #expect(returnGroup.groupingType == "destination")
        #expect(returnGroup.stops.count == 19)
        #expect(!returnGroup.polylines.isEmpty)

        let mapRect = stopsForRoute.mapRect
        #expect(!mapRect.isNull)
        #expect(mapRect.size.width > 0)
        #expect(mapRect.size.height > 0)
    }

    // MARK: - References

    @Test func `Region identifier propagates to nested stop groupings and groups`() throws {
        let data = Fixtures.loadData(file: "stops-for-route-1_100002.json")
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<StopsForRoute>.self, from: data)
        let entry = response.entry

        entry.loadReferences(try #require(response.references), regionIdentifier: 99)

        #expect(entry.regionIdentifier == 99)
        for grouping in entry.stopGroupings {
            #expect(grouping.regionIdentifier == 99)
            for group in grouping.stopGroups {
                #expect(group.regionIdentifier == 99)
            }
        }
    }

    /// Decoding `StopsForRoute` directly (as a cache entry or a test fixture) does
    /// not run `HasReferences`. Loading sparse references afterwards must leave the
    /// implicitly-unwrapped `route`/`stops` nil instead of trapping on the missing
    /// route.
    @Test func `Loading references without the route or stops leaves them unresolved`() throws {
        let entry = try Fixtures.dictionaryToModel(
            type: StopsForRoute.self,
            dictionary: [
                "routeId": "missing_route",
                "polylines": [],
                "stopIds": ["missing_stop"],
                "stopGroupings": []
            ]
        )

        #expect(entry.route == nil)
        #expect(entry.stops == nil)

        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        entry.loadReferences(references, regionIdentifier: nil)

        #expect(entry.route == nil)
        #expect(entry.stops?.isEmpty == true)
    }

    /// A route reference can resolve while its agency does not. `Route.agency` is an
    /// implicitly-unwrapped optional, so consumers must treat it as optional.
    @Test func `Loading references without the agency leaves route agency nil`() throws {
        let entry = try Fixtures.dictionaryToModel(
            type: StopsForRoute.self,
            dictionary: [
                "routeId": "route_without_agency",
                "polylines": [],
                "stopIds": [],
                "stopGroupings": []
            ]
        )
        let references = try Fixtures.dictionaryToModel(
            type: References.self,
            dictionary: [
                "routes": [[
                    "agencyId": "missing_agency",
                    "id": "route_without_agency",
                    "shortName": "44",
                    "type": 3
                ]]
            ]
        )

        entry.loadReferences(references, regionIdentifier: nil)

        let route = try #require(entry.route)
        #expect(route.id == "route_without_agency")
        #expect(route.agency == nil)
    }

    // MARK: - Directions

    private func loadRoute(_ fileName: String) throws -> StopsForRoute {
        try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: fileName)
    }

    /// The stop ids of each stop group, as the fixture file lists them.
    private func groupStopIDs(in fileName: String) throws -> [[String]] {
        let json = try JSONSerialization.jsonObject(with: Fixtures.loadData(file: fileName)) as? [String: Any]
        let data = json?["data"] as? [String: Any]
        let entry = data?["entry"] as? [String: Any]
        let groupings = entry?["stopGroupings"] as? [[String: Any]] ?? []
        return groupings.flatMap { grouping in
            (grouping["stopGroups"] as? [[String: Any]] ?? []).map { $0["stopIds"] as? [String] ?? [] }
        }
    }

    @Test(arguments: [
        ("stops_for_route_1_44.json", ["BALLARD WALLINGFORD", "UNIVERSITY OF WASHINGTON MEDICAL CENTER WALLINGFORD"]),
        ("stops_for_route_1_44_noshapes.json", ["BALLARD WALLINGFORD", "UNIVERSITY OF WASHINGTON MEDICAL CENTER WALLINGFORD"]),
        ("stops-for-route-1_100002.json", ["Capitol Hill Via 15th Ave E", "Downtown Seattle"])
    ])
    func `Directions are the stop groups, named and numbered in server order`(fileName: String, names: [String]) throws {
        let directions = try loadRoute(fileName).directions

        #expect(directions.map(\.name) == names)
        #expect(directions.map(\.id) == [0, 1])
    }

    @Test(arguments: ["stops_for_route_1_44.json", "stops_for_route_1_44_noshapes.json", "stops-for-route-1_100002.json"])
    func `A direction lists its stops in travel order`(fileName: String) throws {
        let stopsForRoute = try loadRoute(fileName)
        let listed = stopsForRoute.directions.map { $0.stops.map(\.id) }
        let expected = try groupStopIDs(in: fileName)

        #expect(listed == expected)
    }

    /// The flat list is sorted by stop id, so it starts somewhere in the middle of
    /// the route. Route 44 towards Ballard starts at 1_25751 and ends at 1_18085,
    /// where the return direction begins.
    @Test func `Travel order is not the flat list's order`() throws {
        let stopsForRoute = try loadRoute("stops_for_route_1_44.json")
        let flat = (stopsForRoute.stops ?? []).map(\.id)
        let outbound = try #require(stopsForRoute.directions.first).stops.map(\.id)
        let inbound = try #require(stopsForRoute.directions.last).stops.map(\.id)

        #expect(flat.first == "1_10911")
        #expect(outbound.count == 32)
        #expect(outbound.first == "1_25751")
        #expect(outbound.last == "1_18085")
        #expect(inbound.count == 32)
        #expect(inbound.first == "1_18085")
        #expect(inbound.last == "1_29242")
    }

    @Test(arguments: [
        ("stops_for_route_1_44.json", [2, 1]),
        ("stops-for-route-1_100002.json", [2, 2])
    ])
    func `A direction draws its own polylines`(fileName: String, counts: [Int]) throws {
        let stopsForRoute = try loadRoute(fileName)
        let routePolylines = stopsForRoute.polylines

        #expect(stopsForRoute.directions.map(\.polylines.count) == counts)
        for direction in stopsForRoute.directions {
            let sharesRoutePolyline = direction.polylines.contains { polyline in routePolylines.contains { $0 === polyline } }
            #expect(!sharesRoutePolyline)
        }
    }

    @Test(arguments: ["stops_for_route_1_44.json", "stops_for_route_1_44_noshapes.json", "stops-for-route-1_100002.json"])
    func `A direction's rect bounds its polylines and its stops`(fileName: String) throws {
        for direction in try loadRoute(fileName).directions {
            let rect = direction.mapRect
            #expect(!rect.isNull)
            #expect(rect.size.width > 0)
            #expect(rect.size.height > 0)

            let strayPolylines = direction.polylines.filter { !rect.contains($0.boundingMapRect) }
            #expect(strayPolylines.isEmpty)

            let strayStops = direction.stops.filter { stop in
                let point = MKMapPoint(stop.coordinate)
                return point.x < rect.minX || point.x > rect.maxX || point.y < rect.minY || point.y > rect.maxY
            }
            #expect(strayStops.map(\.id) == [])
        }
    }

    /// The server can send a group without a shape. The route's own line is the
    /// closest thing to draw for it.
    @Test func `A direction with no polylines keeps the route's`() throws {
        let stopsForRoute = try Fixtures.loadStopsForRoute { groups in
            groups[1]["polylines"] = [[String: Any]]()
        }
        let routePolylines = stopsForRoute.polylines
        let outbound = try #require(stopsForRoute.directions.first)
        let inbound = try #require(stopsForRoute.directions.last)

        #expect(routePolylines.count == 4)
        #expect(outbound.polylines.count == 2)
        #expect(inbound.polylines.count == 4)
        let inboundDrawsRoute = zip(inbound.polylines, routePolylines).allSatisfy { $0 === $1 }
        #expect(inboundDrawsRoute)
    }

    @Test func `A route without shapes has directions with no polylines`() throws {
        let stopsForRoute = try loadRoute("stops_for_route_1_44_noshapes.json")

        #expect(stopsForRoute.polylines.isEmpty)
        #expect(stopsForRoute.mapRect.isNull)
        #expect(stopsForRoute.directions.map(\.polylines.count) == [0, 0])
    }

    @Test func `A group with no stops is not a direction`() throws {
        let stopsForRoute = try Fixtures.loadStopsForRoute { groups in
            groups[0]["stopIds"] = [String]()
        }

        #expect(stopsForRoute.directions.map(\.name) == ["UNIVERSITY OF WASHINGTON MEDICAL CENTER WALLINGFORD"])
        #expect(stopsForRoute.directions.map(\.id) == [0])
    }

    /// A group's stops come from the references. One whose stops are all missing
    /// there has nothing to list.
    @Test func `A group whose stops did not resolve is not a direction`() throws {
        let stopsForRoute = try Fixtures.loadStopsForRoute { groups in
            groups[1]["stopIds"] = ["missing_stop_1", "missing_stop_2"]
        }

        #expect(stopsForRoute.directions.map(\.name) == ["BALLARD WALLINGFORD"])
    }

    @Test func `A route with no groupings has no directions`() throws {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json") { entry in
            entry["stopGroupings"] = [[String: Any]]()
        }

        #expect(stopsForRoute.directions.isEmpty)
        #expect(stopsForRoute.stops?.count == 63)
    }

    /// Decoded on its own, a route's groups have stop ids but no stops, and
    /// references that lack those stops leave it that way.
    @Test func `An unresolved route has no directions`() throws {
        let entry = try Fixtures.dictionaryToModel(
            type: StopsForRoute.self,
            dictionary: [
                "routeId": "missing_route",
                "polylines": [],
                "stopIds": ["missing_stop"],
                "stopGroupings": [[
                    "ordered": true,
                    "type": "direction",
                    "stopGroups": [[
                        "id": "0",
                        "name": ["name": "Downtown", "names": ["Downtown"], "type": "destination"],
                        "polylines": [],
                        "stopIds": ["missing_stop"]
                    ]]
                ]]
            ]
        )
        #expect(entry.directions.isEmpty)

        let references = try Fixtures.dictionaryToModel(type: References.self, dictionary: [:])
        entry.loadReferences(references, regionIdentifier: nil)

        #expect(entry.directions.isEmpty)
    }

    /// A loop that ends where it began can list its first stop again as its last.
    /// Lists and maps identify a stop by its id, so it is kept once.
    @Test func `A stop a group repeats is listed once, at its first place`() throws {
        let original = try loadRoute("stops_for_route_1_44.json")
        let expected = try #require(original.directions.first).stops.map(\.id)

        let stopsForRoute = try Fixtures.loadStopsForRoute { groups in
            let ids = groups[0]["stopIds"] as? [String] ?? []
            groups[0]["stopIds"] = ids + [ids[0], ids[5]]
        }
        let listed = try #require(stopsForRoute.directions.first).stops.map(\.id)

        #expect(listed == expected)
    }

    @Test func `A direction is on screen when the map shows one of its stops`() throws {
        let stopsForRoute = try loadRoute("stops_for_route_1_44.json")
        let direction = try #require(stopsForRoute.directions.first)
        let lastStop = MKMapPoint(try #require(direction.stops.last).coordinate)
        let aroundLastStop = MKMapRect(x: lastStop.x - 500, y: lastStop.y - 500, width: 1000, height: 1000)
        let elsewhere = MKMapRect(x: 0, y: 0, width: 1000, height: 1000)

        let showsLastStop = direction.hasStop(in: aroundLastStop)
        let showsTheWorld = direction.hasStop(in: .world)
        let showsElsewhere = direction.hasStop(in: elsewhere)
        #expect(showsLastStop)
        #expect(showsTheWorld)
        #expect(!showsElsewhere)
    }
}
