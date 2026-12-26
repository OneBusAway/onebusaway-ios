//
//  NearbyRouteTypeFilterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import OBAKitCore

struct NearbyRouteTypeFilterTests {
    @Test func `Mode filtering preserves the ordering of matching routes`() throws {
        let directions = try [direction("49", .bus), direction("Link", .lightRail), direction("8", .bus), direction("Ferry", .ferry), direction("Unknown", .unknown)]
        let all = NearbyRouteTypeFilter(directions: directions, selectedType: nil)
        let buses = NearbyRouteTypeFilter(directions: directions, selectedType: .bus)

        #expect(all.directions == directions)
        #expect(all.choices == [.lightRail, .bus, .ferry])
        #expect(all.showsPicker)
        #expect(buses.directions.map(\.route.id) == ["49", "8"])
    }

    @Test func `A selected mode can be cleared after its departures disappear`() throws {
        let directions = try [direction("49", .bus)]
        let ferry = NearbyRouteTypeFilter(directions: directions, selectedType: .ferry)
        let all = NearbyRouteTypeFilter(directions: directions, selectedType: nil)

        #expect(ferry.showsPicker)
        #expect(ferry.choices == [.bus, .ferry])
        #expect(ferry.directions.isEmpty)
        #expect(!all.showsPicker)
        #expect(all.directions == directions)
    }

    private func direction(_ routeID: String, _ type: Route.RouteType) throws -> NearbyRouteDirection {
        let data = Data("""
        {"id":"\(routeID)","shortName":"\(routeID)","agencyId":"test","type":\(type.rawValue)}
        """.utf8)
        let route = try JSONDecoder().decode(Route.self, from: data)
        let stop = RouteDirectionStop(stop: Stop(id: "stop", name: "Pine Street"), distance: 50, departures: [])
        return NearbyRouteDirection(key: RouteDirectionKey(routeID: routeID, direction: "0"), route: route, headsign: "Downtown", stops: [stop])
    }
}
