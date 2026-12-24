//
//  RouteVehicleTests.swift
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

/// Route 40 in Puget Sound, captured 2026-12-23 at 06:00 Seattle time and trimmed.
/// Its stops-for-route lists direction 1 (Downtown Seattle Ballard) first. The trips
/// are three buses on route 40 and two trips of other routes that share their blocks,
/// one of them a placeholder without a GPS fix.
@MainActor
@Suite(.serialized)
struct RouteVehicleTests {

    typealias Response = RESTAPIResponse<[TripDetails]>

    static let downtown: StopsForRoute.Direction.ID = 0
    static let northgate: StopsForRoute.Direction.ID = 1

    private func route40(rewriting rewrite: ((inout [String: Any]) -> Void)? = nil) throws -> StopsForRoute {
        guard let rewrite else {
            return try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_102574.json")
        }
        return try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_102574.json", rewritingEntry: rewrite)
    }

    /// The captured response, with `rewrite` applied to each entry of its list.
    static func response(rewriting rewrite: (inout [String: Any]) -> Void = { _ in }) throws -> Response {
        var json = try #require(JSONSerialization.jsonObject(with: Fixtures.loadData(file: "trips_for_route_1_102574.json")) as? [String: Any])
        var data = try #require(json["data"] as? [String: Any])
        var list = try #require(data["list"] as? [[String: Any]])
        for index in list.indices { rewrite(&list[index]) }
        data["list"] = list
        json["data"] = data
        return try JSONDecoder.RESTDecoder().decode(Response.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// Rewrites only the entry for `tripID`'s status.
    static func status(of tripID: String, _ rewrite: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
        { entry in
            guard entry["tripId"] as? String == tripID, var status = entry["status"] as? [String: Any] else { return }
            rewrite(&status)
            entry["status"] = status
        }
    }

    private func vehicles(_ response: Response, on route: StopsForRoute, serverTime: Date? = nil) -> [RouteVehicle] {
        let time = serverTime ?? Date(timeIntervalSince1970: TimeInterval(response.currentTime ?? 0) / 1000)
        return RouteVehicle.vehicles(from: response.list, on: route, serverTime: time)
    }

    // MARK: - Request and decoding

    @Test func `trips-for-route asks for statuses and no schedules`() throws {
        let builder = RESTAPIURLBuilder(baseURL: try #require(URL(string: "https://api.example.com")), defaultQueryItems: [])
        let url = builder.getTripsForRoute(routeID: "1_102574")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "/api/where/trips-for-route/1_102574.json")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
        #expect(query["includeStatus"] == "true")
        #expect(query["includeSchedule"] == "false")
    }

    @Test func `entries without a schedule decode with their status and trip`() throws {
        let response = try Self.response()
        #expect(response.list.count == 5)
        let bus = try #require(response.list.first { $0.tripID == "1_811901721" })
        #expect(bus.stopTimes.isEmpty)
        #expect(bus.trip?.direction == "1")
        #expect(bus.status?.nextStopID == "1_40035")

        // An older server sends `"schedule": null` instead of leaving it out.
        let hart = try Fixtures.loadRESTAPIPayload(type: [TripDetails].self, fileName: "trips_for_route_hart_5.json")
        #expect(hart.count == 38)
        #expect(hart.allSatisfy { $0.stopTimes.isEmpty })
    }

    // MARK: - Which entries are vehicles

    @Test func `only this route's live vehicles are kept, once each`() throws {
        let vehicles = vehicles(try Self.response(), on: try route40())
        // 1_692495421 runs route 1_100202 and 1_871818451 route 1_102744, in the
        // same blocks; the second has no GPS fix either.
        #expect(Set(vehicles.map(\.id)) == ["1_8221", "1_8298", "1_8231"])
        #expect(vehicles.map(\.trip.tripID).contains("1_692495421") == false)
    }

    @Test func `an entry for a trip its vehicle isn't running yet is dropped`() throws {
        let response = try Self.response(rewriting: Self.status(of: "1_811901721") { $0["activeTripId"] = "1_811901999" })
        #expect(vehicles(response, on: try route40()).map(\.id).contains("1_8231") == false)
    }

    @Test func `scheduled-only, canceled, unlocated and stale vehicles are dropped`() throws {
        let route = try route40()
        let scheduled = try Self.response(rewriting: Self.status(of: "1_811901721") { $0["predicted"] = false })
        #expect(vehicles(scheduled, on: route).map(\.id).contains("1_8231") == false)

        let canceled = try Self.response(rewriting: Self.status(of: "1_811901721") { $0["status"] = "CANCELED" })
        #expect(vehicles(canceled, on: route).map(\.id).contains("1_8231") == false)

        let unlocated = try Self.response(rewriting: Self.status(of: "1_811901721") { $0["lastKnownLocation"] = NSNull() })
        #expect(vehicles(unlocated, on: route).map(\.id).contains("1_8231") == false)

        let response = try Self.response()
        let now = Date(timeIntervalSince1970: TimeInterval(response.currentTime ?? 0) / 1000)
        let later = vehicles(response, on: route, serverTime: now.addingTimeInterval(RouteVehicle.staleFixAge + 60))
        #expect(later.isEmpty)
    }

    @Test func `an empty response has no vehicles`() throws {
        let response = try Self.response()
        #expect(RouteVehicle.vehicles(from: [], on: try route40(), serverTime: Date(timeIntervalSince1970: TimeInterval(response.currentTime ?? 0) / 1000)).isEmpty)
    }

    // MARK: - Direction

    /// The list's first direction is the server's direction 1.
    @Test func `each vehicle is in the direction its trip runs, not the one at the same index`() throws {
        let vehicles = vehicles(try Self.response(), on: try route40())
        let byID = Dictionary(uniqueKeysWithValues: vehicles.map { ($0.id, $0.directionID) })
        #expect(byID["1_8231"] == Self.downtown)
        #expect(byID["1_8298"] == Self.downtown)
        #expect(byID["1_8221"] == Self.northgate)
    }

    @Test func `without direction groups the next stop decides, and a stop in both decides nothing`() throws {
        let ungrouped = try route40 { entry in
            var groupings = entry["stopGroupings"] as? [[String: Any]] ?? []
            groupings[0]["type"] = "destination"
            entry["stopGroupings"] = groupings
        }
        let byNextStop = vehicles(try Self.response(), on: ungrouped)
        #expect(byNextStop.first { $0.id == "1_8231" }?.directionID == Self.downtown)

        // 1_8231's next stop listed in both directions too.
        let ambiguous = try route40 { entry in
            var groupings = entry["stopGroupings"] as? [[String: Any]] ?? []
            groupings[0]["type"] = "destination"
            var groups = groupings[0]["stopGroups"] as? [[String: Any]] ?? []
            groups[1]["stopIds"] = (groups[1]["stopIds"] as? [String] ?? []) + ["1_40035"]
            groupings[0]["stopGroups"] = groups
            entry["stopGroupings"] = groupings
        }
        #expect(vehicles(try Self.response(), on: ambiguous).map(\.id).contains("1_8231") == false)
    }

    @Test func `a route without directions keeps every vehicle, with no place in the list`() throws {
        let flat = try route40 { $0["stopGroupings"] = [] }
        let vehicles = vehicles(try Self.response(), on: flat)
        #expect(vehicles.count == 3)
        #expect(vehicles.allSatisfy { $0.directionID == nil && $0.place == nil })
    }

    // MARK: - Place and lateness

    @Test func `vehicles are placed by stop ID, at a stop or approaching one`() throws {
        let vehicles = vehicles(try Self.response(), on: try route40())
        let byID = Dictionary(uniqueKeysWithValues: vehicles.map { ($0.id, $0) })
        // Next stop 1_40035, closest the one before.
        #expect(byID["1_8231"]?.place == .approaching("1_40035"))
        // Next and closest 1_26510, 20 s away.
        #expect(byID["1_8298"]?.place == .at("1_26510"))
        // Next 1_18440, 63 s away.
        #expect(byID["1_8221"]?.place == .approaching("1_18440"))
        #expect(byID["1_8221"]?.placeDescription == "Approaching Blanchard St & 6th Ave")
    }

    @Test func `a vehicle bound for the first stop is waiting there`() throws {
        let response = try Self.response(rewriting: Self.status(of: "1_811901721") {
            $0["nextStop"] = "1_35318"
            $0["closestStop"] = "1_35318"
            $0["nextStopTimeOffset"] = 600
        })
        #expect(vehicles(response, on: try route40()).first { $0.id == "1_8231" }?.place == .at("1_35318"))
    }

    @Test func `a loop's revisited stop can't be placed, so only the map shows the vehicle`() throws {
        let loop = try route40 { entry in
            var groupings = entry["stopGroupings"] as? [[String: Any]] ?? []
            var groups = groupings[0]["stopGroups"] as? [[String: Any]] ?? []
            groups[0]["stopIds"] = (groups[0]["stopIds"] as? [String] ?? []) + ["1_40035"]
            groupings[0]["stopGroups"] = groups
            entry["stopGroupings"] = groupings
        }
        let vehicle = try #require(vehicles(try Self.response(), on: loop).first { $0.id == "1_8231" })
        #expect(vehicle.directionID == Self.downtown)
        #expect(vehicle.place == nil)
        #expect(RouteStopsRow.items(rows: RouteStopsRow.rows(from: loop, directionID: Self.downtown), vehicles: [vehicle])
            .allSatisfy { if case .stop = $0 { true } else { false } })
    }

    @Test func `lateness reads in the stop page's words`() throws {
        let vehicles = vehicles(try Self.response(), on: try route40())
        let byID = Dictionary(uniqueKeysWithValues: vehicles.map { ($0.id, $0) })
        // 316 s and 208 s late, and on time.
        #expect(byID["1_8221"]?.status.label == "5 min late")
        #expect(byID["1_8298"]?.status.label == "3 min late")
        #expect(byID["1_8231"]?.status.label == "on time")
        #expect(byID["1_8221"]?.accessibilityLabel == "Bus, Approaching Blanchard St & 6th Ave, 5 min late")
    }

    // MARK: - The list

    @Test func `the list puts a vehicle before the stop it approaches and after the one it is at`() throws {
        let route = try route40()
        let vehicles = vehicles(try Self.response(), on: route).filter { $0.directionID == Self.downtown }
        let items = RouteStopsRow.items(rows: RouteStopsRow.rows(from: route, directionID: Self.downtown), vehicles: vehicles)
        let ids = items.map(\.id)
        let approaching = try #require(ids.firstIndex(of: "vehicle-1_8231"))
        #expect(ids[approaching + 1] == "stop-1_40035")
        let arrived = try #require(ids.firstIndex(of: "vehicle-1_8298"))
        #expect(ids[arrived - 1] == "stop-1_26510")
        #expect(items.count == RouteStopsRow.rows(from: route, directionID: Self.downtown).count + 2)
    }

    @Test func `with no vehicles the list is the stops alone`() throws {
        let route = try route40()
        let rows = RouteStopsRow.rows(from: route, directionID: Self.northgate)
        #expect(RouteStopsRow.items(rows: rows, vehicles: []).map(\.id) == rows.map { "stop-\($0.stopID)" })
    }
}
