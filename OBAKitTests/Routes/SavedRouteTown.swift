//
//  SavedRouteTown.swift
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

/// A made-up street for the saved route tests, running east and west past the
/// corner of N 45th St and Wallingford Ave N in Seattle. Places on it are meters
/// east of that corner, where the rider starts.
enum SavedRouteTown {

    /// One pole on the street.
    struct Pole {
        let id: StopID
        let east: Double
    }

    struct Way {
        /// The trips' GTFS direction.
        let direction: String
        let name: String
        let poles: [Pole]
    }

    struct Departure {
        var routeID: RouteID = "1_44"
        /// The trip's GTFS direction.
        var direction: String?
        var headsign = "Ballard"
        /// Minutes after `start`.
        let minutes: Double
        var departureEnabled = true
    }

    static func location(east: Double, at date: Date = Date(), accuracy: CLLocationAccuracy = 10) -> CLLocation {
        let corner = CLLocationCoordinate2D(latitude: 47.6613, longitude: -122.3356)
        let coordinate = CLLocationCoordinate2D(
            latitude: corner.latitude,
            longitude: corner.longitude + east / (111_195 * cos(corner.latitude * .pi / 180))
        )
        return CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: date)
    }

    /// Westbound first, as the server lists it. From the corner, the nearest
    /// westbound pole is 300 m away, 4 minutes on foot, and the nearest eastbound
    /// one 250 m, 3 minutes.
    static let route44 = [
        Way(direction: "0", name: "Ballard", poles: [Pole(id: "1_w1", east: 900), Pole(id: "1_w2", east: 300), Pole(id: "1_w3", east: -600), Pole(id: "1_w4", east: -1_500)]),
        Way(direction: "1", name: "Montlake", poles: [Pole(id: "1_e1", east: -1_500), Pole(id: "1_e2", east: -600), Pole(id: "1_e3", east: 250), Pole(id: "1_e4", east: 900)])
    ]

    // MARK: - Server responses

    /// - Parameter isGrouped: `false` for a server that lists the stops without
    ///   saying which direction each is for.
    static func stopsForRoute(_ routeID: RouteID, _ ways: [Way], isGrouped: Bool = true) throws -> Data {
        let poles = ways.flatMap(\.poles)
        return try response(
            entry: [
                "routeId": routeID,
                "polylines": [],
                "stopIds": Array(Set(poles.map(\.id))).sorted(),
                "stopGroupings": !isGrouped ? [] : [[
                    "ordered": true,
                    "type": "direction",
                    "stopGroups": ways.map { way in
                        [
                            "id": way.direction,
                            "name": ["name": way.name, "names": [way.name], "type": "destination"],
                            "polylines": [],
                            "stopIds": way.poles.map(\.id)
                        ] as [String: Any]
                    }
                ] as [String: Any]]
            ],
            routes: [routeID],
            poles: poles
        )
    }

    static func arrivals(at stopID: StopID, _ departures: [Departure], start: Date) throws -> Data {
        let template = try #require((try fixture()["entry"] as? [String: Any])?["arrivalsAndDepartures"] as? [[String: Any]]).first

        let entries = departures.enumerated().map { index, departure in
            var entry = template ?? [:]
            entry["stopId"] = stopID
            entry["routeId"] = departure.routeID
            entry["routeShortName"] = nil
            entry["tripId"] = "\(stopID)_trip\(index)"
            entry["tripHeadsign"] = departure.headsign
            entry["stopSequence"] = index + 1
            entry["departureEnabled"] = departure.departureEnabled
            for key in ["scheduledArrivalTime", "scheduledDepartureTime", "predictedArrivalTime", "predictedDepartureTime"] {
                entry[key] = Int64((start.timeIntervalSince1970 + departure.minutes * 60) * 1_000)
            }
            return entry
        }
        return try response(
            entry: ["stopId": stopID, "arrivalsAndDepartures": entries, "nearbyStopIds": [], "situationIds": []],
            routes: Array(Set(departures.map(\.routeID))).sorted(),
            poles: [Pole(id: stopID, east: 0)],
            trips: departures.enumerated().map { index, departure in
                var trip: [String: Any] = ["id": "\(stopID)_trip\(index)", "routeId": departure.routeID, "tripHeadsign": departure.headsign, "serviceId": "1_s", "shapeId": "1_p", "blockId": "1_b", "routeShortName": "", "timeZone": "", "tripShortName": ""]
                trip["directionId"] = departure.direction
                return trip
            }
        )
    }

    private static func fixture() throws -> [String: Any] {
        let json = try JSONSerialization.jsonObject(with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")) as? [String: Any]
        return try #require(json?["data"] as? [String: Any])
    }

    private static func response(entry: [String: Any], routes: [RouteID], poles: [Pole], trips: [[String: Any]] = []) throws -> Data {
        var references = try #require(try fixture()["references"] as? [String: Any])
        let route = try #require((references["routes"] as? [[String: Any]])?.first)
        let stop = try #require((references["stops"] as? [[String: Any]])?.first)

        references["routes"] = routes.map { id in route.merging(["id": id, "shortName": id]) { $1 } }
        references["trips"] = trips
        references["stops"] = Dictionary(poles.map { ($0.id, $0) }) { first, _ in first }.values.map { pole in
            let coordinate = location(east: pole.east).coordinate
            return stop.merging([
                "id": pole.id, "name": "Pole \(pole.id)", "lat": coordinate.latitude, "lon": coordinate.longitude, "routeIds": routes
            ]) { $1 }
        }
        return try JSONSerialization.data(withJSONObject: [
            "code": 200, "currentTime": 0, "text": "OK", "version": 2, "data": ["entry": entry, "references": references]
        ] as [String: Any])
    }
}

/// Answers for `SavedRouteTown`'s stops and routes, and hands every other
/// request to a `MockDataLoader`. A stop on hold answers only through `answer`,
/// even after the app cancels its request, as a reply already on its way would.
nonisolated final class SavedRouteServer: NSObject, URLDataLoader, @unchecked Sendable {
    private struct Held {
        let request: String
        let continuation: CheckedContinuation<Data, any Error>
    }

    private let rest: MockDataLoader
    private let lock = NSLock()
    private var answers: [String: Result<Data, any Error>] = [:]
    private var seen: [String] = []
    private var heldRequests: Set<String> = []
    private var held: [Held] = []

    init(_ rest: MockDataLoader) { self.rest = rest }

    /// Every request so far, as "route 1_44", "stop 1_w2" or "timetable 1_w2".
    var requests: [String] { lock.withLock { seen } }
    /// Those waiting for `answer`, in the order they came.
    var waiting: [String] { lock.withLock { held.map(\.request) } }

    func forgetRequests() { lock.withLock { seen = [] } }

    func set(_ request: String, _ answer: Result<Data, any Error>) {
        lock.withLock { answers[request] = answer }
    }

    func hold(_ requests: String...) {
        lock.withLock { heldRequests.formUnion(requests) }
    }

    /// Answers everything that waits, and holds nothing more.
    func release() {
        lock.withLock { heldRequests = [] }
        while !waiting.isEmpty { answer() }
    }

    /// Answers the waiting request at `index`, by default with what was set for it.
    func answer(at index: Int = 0, with data: Data? = nil) {
        let (next, answer) = lock.withLock { () -> (Held, Result<Data, any Error>?) in
            let next = held.remove(at: index)
            return (next, data.map { .success($0) } ?? answers[next.request])
        }
        next.continuation.resume(with: answer ?? .failure(URLError(.badServerResponse)))
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let kinds = ["stops-for-route": "route", "arrivals-and-departures-for-stop": "stop", "schedule-for-stop": "timetable"]
        guard let url = request.url, let kind = kinds.first(where: { url.path.contains("/\($0.key)/") }) else {
            await Task.yield()
            return try await rest.data(for: request)
        }
        if Task.isCancelled { throw URLError(.cancelled) }

        let name = "\(kind.value) \(url.deletingPathExtension().lastPathComponent)"
        let (isHeld, answer) = lock.withLock { () -> (Bool, Result<Data, any Error>?) in
            seen.append(name)
            return (heldRequests.contains(name), answers[name])
        }
        let data: Data
        if isHeld {
            data = try await withCheckedThrowingContinuation { continuation in
                lock.withLock { held.append(Held(request: name, continuation: continuation)) }
            }
        } else {
            await Task.yield()
            data = try (answer ?? .failure(URLError(.badServerResponse))).get()
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])
        return (data, response!)
    }
}
