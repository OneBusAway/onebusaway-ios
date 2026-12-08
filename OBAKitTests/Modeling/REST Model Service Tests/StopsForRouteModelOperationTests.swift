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
}
