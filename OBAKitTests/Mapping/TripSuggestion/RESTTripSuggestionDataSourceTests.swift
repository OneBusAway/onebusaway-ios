//
//  RESTTripSuggestionDataSourceTests.swift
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

@Suite(.serialized)
final class RESTTripSuggestionDataSourceTests: OBATestCase {

    private let origin = CLLocationCoordinate2D(latitude: 47.656422, longitude: -122.312164)
    private var dataLoader: MockDataLoader!

    override init() async throws {
        try await super.init()
        dataLoader = try #require(restService.dataLoader as? MockDataLoader)
    }

    // MARK: - candidate(from:)

    @Test func `candidate returns populated entry for matching live trip status`() throws {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_75414.json"
        )
        let arrival = try #require(stopArrivals.arrivalsAndDepartures.first)

        let candidate = try #require(RESTTripSuggestionDataSource.candidate(from: arrival))
        #expect(candidate.id == "1_3686")
        #expect(candidate.tripID == "1_39683959")
        #expect(candidate.vehicleID == "1_3686")
        #expect(candidate.arrivalDeparture?.id == arrival.id)
    }

    @Test func `candidate returns nil when activeTripID does not match tripID`() throws {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrival = try #require(stopArrivals.arrivalsAndDepartures.first)

        #expect(RESTTripSuggestionDataSource.candidate(from: arrival) == nil)
    }

    @Test func `candidate returns nil when arrival has no tripStatus`() throws {
        let arrival = try Fixtures.arrivalDeparture(predicted: true, tripID: "trip_without_status")
        #expect(RESTTripSuggestionDataSource.candidate(from: arrival) == nil)
    }

    // MARK: - nearbyVehicles(around:)

    @Test func `nearbyVehicles limits stop count, ignores local cache, and deduplicates vehicles`() async throws {
        let stopsData = Fixtures.loadData(file: "stops_for_location_seattle.json")
        let arrivalsData = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")

        dataLoader.mock(data: stopsData) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") == true
        }
        dataLoader.mock(data: arrivalsData) { request in
            guard let path = request.url?.path else { return false }
            let isAllowedStop = path.contains("/api/where/arrivals-and-departures-for-stop/1_10914.json")
                || path.contains("/api/where/arrivals-and-departures-for-stop/1_29440.json")
            return isAllowedStop && request.cachePolicy == .reloadIgnoringLocalCacheData
        }

        let dataSource = RESTTripSuggestionDataSource(apiService: restService, stopLimit: 2)
        let candidates = try await dataSource.nearbyVehicles(around: origin)

        #expect(candidates.count == 1)
        #expect(candidates.first?.id == "1_3686")
        #expect(candidates.first?.tripID == "1_39683959")
    }

    @Test func `nearbyVehicles tolerates partial stop failures`() async throws {
        let stopsData = Fixtures.loadData(file: "stops_for_location_seattle.json")
        let arrivalsData = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")

        dataLoader.mock(data: stopsData) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") == true
        }
        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop/1_10914.json") == true
        }
        dataLoader.mock(data: arrivalsData) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop/1_29440.json") == true
        }

        let dataSource = RESTTripSuggestionDataSource(apiService: restService, stopLimit: 2)
        let candidates = try await dataSource.nearbyVehicles(around: origin)

        #expect(candidates.count == 1)
        #expect(candidates.first?.id == "1_3686")
    }

    @Test func `nearbyVehicles throws when all queried stops fail`() async throws {
        let stopsData = Fixtures.loadData(file: "stops_for_location_seattle.json")

        dataLoader.mock(data: stopsData) { request in
            request.url?.path.contains("/api/where/stops-for-location.json") == true
        }
        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop/") == true
        }

        let dataSource = RESTTripSuggestionDataSource(apiService: restService, stopLimit: 2)
        do {
            _ = try await dataSource.nearbyVehicles(around: origin)
            Issue.record("Expected APIError.requestFailure when every stop request fails")
        } catch APIError.requestFailure(let response) {
            #expect(response.statusCode == 500)
        }
    }

    // MARK: - currentSighting(of:)

    @Test func `currentSighting returns sighting when trip details include live status`() async throws {
        let tripID = "1_801199401"
        let tripData = Fixtures.loadData(file: "trip_details_1_801199401.json")
        dataLoader.mock(data: tripData) { request in
            request.url?.path.contains("/api/where/trip-details/\(tripID).json") == true
                && request.cachePolicy == .reloadIgnoringLocalCacheData
        }

        let candidate = TripSuggestionCandidate(
            id: tripID,
            tripID: tripID,
            vehicleID: nil,
            routeShortName: "40",
            headsign: nil,
            routeType: .bus,
            agencyName: nil,
            routeColor: nil,
            routeTextColor: nil,
            serviceDate: nil,
            sighting: VehicleSighting(
                coordinate: origin,
                fixTime: Date(timeIntervalSince1970: 1_700_000_000),
                heading: nil
            ),
            arrivalDeparture: nil
        )

        let dataSource = RESTTripSuggestionDataSource(apiService: restService)
        let sighting = try await dataSource.currentSighting(of: candidate)
        let resolved = try #require(sighting)
        #expect(resolved.fixTime == Date(timeIntervalSince1970: 1_797_581_001))
    }

    @Test func `currentSighting returns nil when trip details have no status`() async throws {
        let tripID = "1_18196913"
        let tripData = Fixtures.loadData(file: "trip_details_1_18196913_no_status.json")
        dataLoader.mock(data: tripData) { request in
            request.url?.path.contains("/api/where/trip-details/\(tripID).json") == true
        }

        let candidate = TripSuggestionCandidate(
            id: tripID,
            tripID: tripID,
            vehicleID: nil,
            routeShortName: "44",
            headsign: nil,
            routeType: .bus,
            agencyName: nil,
            routeColor: nil,
            routeTextColor: nil,
            serviceDate: nil,
            sighting: VehicleSighting(
                coordinate: origin,
                fixTime: Date(timeIntervalSince1970: 1_700_000_000),
                heading: nil
            ),
            arrivalDeparture: nil
        )

        let dataSource = RESTTripSuggestionDataSource(apiService: restService)
        let sighting = try await dataSource.currentSighting(of: candidate)
        #expect(sighting == nil)
    }
}
