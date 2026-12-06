//
//  ServerClockSampleTests.swift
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

// swiftlint:disable force_cast

/// A REST response says what time the server thought it was. Vehicle position
/// estimation compares that with the device clock to correct for skew, so a cached
/// response must count the time it spent in the cache (`Age`).
@Suite(.serialized)
final class ServerClockSampleTests: OBATestCase {
    let tripID = "1_18196913"
    lazy var tripDetailsURL = URL(string: "https://www.example.com/api/where/trip-details/\(tripID).json")!

    /// `currentTime` in `trip_details_1_18196913.json`.
    let fixtureServerTime = Date(timeIntervalSince1970: 1343587067.230)

    var dataLoader: MockDataLoader { restService.dataLoader as! MockDataLoader }

    @Test func `A fresh response samples the envelope's current time`() async throws {
        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"))
        let before = Date()

        let response = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        let sample = try #require(response.serverClock)
        #expect(abs(sample.serverTime.timeIntervalSince(fixtureServerTime)) < 0.001)
        #expect(sample.receivedAt >= before)
        #expect(sample.receivedAt <= Date())
    }

    @Test func `A cached response's server time is advanced by its Age`() async throws {
        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"), headers: ["Age": "12"])

        let response = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        let sample = try #require(response.serverClock)
        #expect(abs(sample.serverTime.timeIntervalSince(fixtureServerTime) - 12) < 0.001)
    }

    @Test func `A malformed Age is ignored`() async throws {
        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"), headers: ["Age": "soon"])

        let response = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        let sample = try #require(response.serverClock)
        #expect(abs(sample.serverTime.timeIntervalSince(fixtureServerTime)) < 0.001)
    }

    @Test func `Requests use the protocol cache policy unless told otherwise`() async throws {
        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"))

        _ = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)
        _ = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil, cachePolicy: .reloadIgnoringLocalCacheData)

        let policies = dataLoader.recordedRequests.filter { $0.url?.path == tripDetailsURL.path }.map(\.cachePolicy)
        #expect(policies == [.useProtocolCachePolicy, .reloadIgnoringLocalCacheData])
    }

    @Test func `CoreRESTAPIResponse withServerClock stamps immutably`() throws {
        let data = Fixtures.loadData(file: "current_time.json")
        let original = try JSONDecoder.RESTDecoder().decode(CoreRESTAPIResponse.self, from: data)
        #expect(original.serverClock == nil)

        let sample = ServerClockSample(serverTime: fixtureServerTime, receivedAt: fixtureServerTime.addingTimeInterval(2))
        let stamped = original.withServerClock(sample)

        #expect(original.serverClock == nil)
        #expect(stamped.serverClock == sample)
        #expect(stamped.code == original.code)
        #expect(stamped.currentTime == original.currentTime)
        #expect(stamped.text == original.text)
        #expect(stamped.version == original.version)

        let cleared = stamped.withServerClock(nil)
        #expect(stamped.serverClock == sample)
        #expect(cleared.serverClock == nil)
    }

    @Test func `RESTAPIResponse withServerClock stamps immutably without mutating original`() throws {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let original = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: data)
        #expect(original.serverClock == nil)

        let sample = ServerClockSample(serverTime: fixtureServerTime, receivedAt: fixtureServerTime.addingTimeInterval(5))
        let stamped = original.withServerClock(sample)

        #expect(original.serverClock == nil)
        #expect(stamped.serverClock == sample)
        #expect(stamped.code == original.code)
        #expect(stamped.currentTime == original.currentTime)
        #expect(stamped.text == original.text)
        #expect(stamped.version == original.version)
        #expect(stamped.limitExceeded == original.limitExceeded)
        #expect(stamped.outOfRange == original.outOfRange)
        #expect(stamped.references === original.references)
        #expect(stamped.entry.tripID == original.entry.tripID)
        #expect(stamped.list.tripID == original.list.tripID)
    }

    @Test func `CoreRESTAPIResponse and RESTAPIResponse support concurrent cross-actor reads`() async throws {
        let coreData = Fixtures.loadData(file: "current_time.json")
        let coreResponse = try JSONDecoder.RESTDecoder().decode(CoreRESTAPIResponse.self, from: coreData)
            .withServerClock(ServerClockSample(serverTime: fixtureServerTime, receivedAt: fixtureServerTime.addingTimeInterval(1)))

        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"), headers: ["Age": "4"])
        let tripResponse = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        let reader = CrossActorResponseReader()
        let results = await withTaskGroup(of: ConcurrentReadResult.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    let coreSnapshot = await reader.readCore(coreResponse)
                    let tripSnapshot = await reader.readPayload(tripResponse)
                    return ConcurrentReadResult(
                        code: coreSnapshot.code,
                        currentTime: coreSnapshot.currentTime,
                        serverTime: tripSnapshot.serverTime?.timeIntervalSince1970,
                        tripID: tripSnapshot.payload.tripID
                    )
                }
            }

            var collected: [ConcurrentReadResult] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        #expect(results.count == 16)
        for result in results {
            #expect(result.code == 200)
            #expect(result.currentTime == 1343587068277)
            #expect(abs((result.serverTime ?? 0) - (fixtureServerTime.timeIntervalSince1970 + 4)) < 0.001)
            #expect(result.tripID == tripID)
        }
    }

    @Test func `Generic RESTAPIResponse preserves Sendable conformance across payload types`() async throws {
        let stopsData = Fixtures.loadData(file: "stops_for_location_seattle.json")
        let stopsResponse = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[Stop]>.self, from: stopsData)

        let shapeData = Fixtures.loadData(file: "shape_1_20010002.json")
        let shapeResponse = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<PolylineEntity>.self, from: shapeData)

        let stopsForRouteData = Fixtures.loadData(file: "stops-for-route-1_100002.json")
        let stopsForRouteResponse = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<StopsForRoute>.self, from: stopsForRouteData)

        let reader = CrossActorResponseReader()
        let stops = await reader.readPayload(stopsResponse).payload
        let shape = await reader.readPayload(shapeResponse).payload
        let stopsForRoute = await reader.readPayload(stopsForRouteResponse).payload

        #expect(stops.count == 26)
        #expect(!shape.points.isEmpty)
        #expect(stopsForRoute.routeID == "1_100002")
    }
}

private struct CoreSnapshot: Sendable {
    let code: Int
    let currentTime: Int64?
    let serverTime: Date?
}

private struct PayloadSnapshot<T: Sendable>: Sendable {
    let payload: T
    let serverTime: Date?
}

private struct ConcurrentReadResult: Sendable {
    let code: Int
    let currentTime: Int64?
    let serverTime: TimeInterval?
    let tripID: String
}

private actor CrossActorResponseReader {
    func readCore(_ response: CoreRESTAPIResponse) -> CoreSnapshot {
        CoreSnapshot(code: response.code, currentTime: response.currentTime, serverTime: response.serverClock?.serverTime)
    }

    func readPayload<T: Decodable & Sendable>(_ response: RESTAPIResponse<T>) -> PayloadSnapshot<T> {
        PayloadSnapshot(payload: response.entry, serverTime: response.serverClock?.serverTime)
    }
}
