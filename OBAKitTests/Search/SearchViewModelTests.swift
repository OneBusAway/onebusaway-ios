//
//  SearchViewModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import Foundation
import Observation
import os
import Testing
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_try

@Suite(.serialized)
final class SearchViewModelTests: OBATestCase {

    // MARK: - Helpers

    let vehicleID = "1_4351"
    lazy var vehicleURLString = "https://www.example.com/api/where/vehicle/\(vehicleID).json"

    func makeSearchResponse(
        searchType: SearchType,
        query: String = "test",
        results: [Any] = []
    ) -> SearchResponse {
        SearchResponse(request: SearchRequest(query: query, type: searchType), results: results, boundingRegion: nil, error: nil)
    }

    func makeSuccessLoader() -> MockDataLoader {
        let loader = MockDataLoader(testName: name)
        loader.mock(URLString: vehicleURLString, with: Fixtures.loadData(file: "api_where_vehicle_1_4351.json"))
        return loader
    }

    func makeNetworkErrorLoader() -> MockDataLoader {
        let loader = MockDataLoader(testName: name)
        let error = NSError(domain: "SearchViewModelTests", code: 500, userInfo: nil)
        loader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: error) { _ in true })
        return loader
    }

    func makeKeyNotFoundLoader() -> MockDataLoader {
        // Returns a valid VehicleStatus envelope but with `tripId` omitted from `entry`,
        // one way a server reports a vehicle that isn't on any trip. This is the specific
        // keyNotFound case SearchViewModel maps to `noTripsAvailable`. Other missing
        // keys (envelope, tripStatus, etc.) deliberately do *not* map to that error.
        let loader = MockDataLoader(testName: name)
        let json = #"""
        {"code":200,"currentTime":1588888802143,"data":{"entry":{"lastUpdateTime":1588888744000,"lastLocationUpdateTime":1588888744000,"phase":"in_progress","status":"SCHEDULED","tripStatus":{"activeTripId":"","blockTripSequence":0,"closestStop":"","closestStopTimeOffset":0,"distanceAlongTrip":0,"lastKnownDistanceAlongTrip":0,"lastLocationUpdateTime":0,"lastUpdateTime":0,"nextStop":"","nextStopTimeOffset":0,"orientation":0,"phase":"","position":{"lat":0,"lon":0},"predicted":false,"scheduleDeviation":0,"scheduledDistanceAlongTrip":0,"serviceDate":0,"situationIds":[],"status":"","totalDistanceAlongTrip":0,"vehicleId":""},"vehicleId":"1_4351"},"references":{"agencies":[],"routes":[],"situations":[],"stops":[],"trips":[]}},"text":"OK","version":2}
        """#
        loader.mock(URLString: vehicleURLString, with: Data(json.utf8))
        return loader
    }

    // MARK: - Subtitle

    @Test @MainActor
    func `Subtitle address is query verbatim`() {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .address, query: "Seattle, WA"), apiService: nil)
        #expect(vm.subtitle == "Seattle, WA")
    }

    @Test @MainActor
    func `Subtitle route prefixed with route`() {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .route, query: "44"), apiService: nil)
        #expect(vm.subtitle == "Route 44")
    }

    @Test @MainActor
    func `Subtitle stop number prefixed with stop number`() {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .stopNumber, query: "1234"), apiService: nil)
        #expect(vm.subtitle == "Stop number 1234")
    }

    @Test @MainActor
    func `Subtitle vehicle ID prefixed with vehicle ID`() {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .vehicleID, query: "XYZ"), apiService: nil)
        #expect(vm.subtitle == "Vehicle ID XYZ")
    }

    // MARK: - results

    @Test @MainActor
    func `Results matches search response results`() throws {
        let stop = try Fixtures.loadSomeStops().first!
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .stopNumber, results: [stop]), apiService: nil)
        #expect(vm.results.count == 1)
        #expect((vm.results.first as? Stop) === stop)
    }

    // MARK: - response(substituting:)

    @Test @MainActor
    func `Response substituting single result is substitute`() throws {
        let stops = try Fixtures.loadSomeStops()
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .stopNumber, results: [stops[0]]), apiService: nil)

        let substituted = vm.response(substituting: stops[1])

        #expect(substituted.results.count == 1)
        #expect((substituted.results.first as? Stop) === stops[1])
    }

    @Test @MainActor
    func `Response substituting preserves original request`() throws {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .route, query: "44"), apiService: nil)
        let substituted = vm.response(substituting: "anything")
        #expect(substituted.request.query == "44")
        #expect(substituted.request.searchType == .route)
    }

    @Test @MainActor
    func `Response substituting preserves bounding region`() {
        let region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3),
            span: MKCoordinateSpan(latitudeDelta: 0.1, longitudeDelta: 0.1)
        )
        let searchResponse = SearchResponse(request: SearchRequest(query: "test", type: .address), results: [], boundingRegion: region, error: nil)
        let vm = SearchViewModel(searchResponse: searchResponse, apiService: nil)

        let substituted = vm.response(substituting: "anything")

        #expect(substituted.boundingRegion != nil)
        #expect(substituted.boundingRegion?.center.latitude == 47.6)
        #expect(substituted.boundingRegion?.center.longitude == -122.3)
    }

    @Test @MainActor
    func `Response substituting preserves error`() {
        let searchResponse = SearchResponse(request: SearchRequest(query: "test", type: .address), results: [], boundingRegion: nil, error: SearchError.noTripsAvailable)
        let vm = SearchViewModel(searchResponse: searchResponse, apiService: nil)

        let substituted = vm.response(substituting: "anything")

        #expect((substituted.error as? SearchError) == .noTripsAvailable)
    }

    // MARK: - Initial State

    @Test @MainActor
    func `Init vehicle search response is nil`() {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .address), apiService: nil)
        #expect(vm.vehicleSearchResponse == nil)
    }

    @Test @MainActor
    func `Init vehicle error is nil`() {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .address), apiService: nil)
        #expect(vm.vehicleError == nil)
    }

    // MARK: - selectVehicle / nil apiService

    @Test @MainActor
    func `Select vehicle nil api service vehicle search response remains nil`() async {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .vehicleID), apiService: nil)
        await vm.selectVehicle(vehicleID: vehicleID)
        #expect(vm.vehicleSearchResponse == nil)
    }

    @Test @MainActor
    func `Select vehicle nil api service sets vehicle error`() async {
        // Without an API service, the call would otherwise silently no-op. Surface the
        // misconfiguration through `vehicleError` so the vehicle's retry row can show it.
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .vehicleID), apiService: nil)
        await vm.selectVehicle(vehicleID: vehicleID)
        #expect(vm.vehicleError != nil)
    }

    // MARK: - selectVehicle / success

    @Test @MainActor
    func `Select vehicle success vehicle search response is set`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: makeSuccessLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.vehicleSearchResponse != nil)
        #expect(vm.vehicleError == nil)
    }

    @Test @MainActor
    func `Select vehicle success response contains single vehicle status result`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: makeSuccessLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.vehicleSearchResponse?.results.count == 1)
        #expect((vm.vehicleSearchResponse?.results.first as? VehicleStatus) != nil)
    }

    @Test @MainActor
    func `Select vehicle success preserves original request`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: makeSuccessLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.vehicleSearchResponse?.request.query == vehicleID)
        #expect(vm.vehicleSearchResponse?.request.searchType == .vehicleID)
    }

    // MARK: - selectVehicle / network error

    @Test @MainActor
    func `Select vehicle network error sets vehicle error`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID),
            apiService: buildRESTService(dataLoader: makeNetworkErrorLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.vehicleError != nil)
        #expect(vm.vehicleSearchResponse == nil)
    }

    // MARK: - selectVehicle / keyNotFound → noTripsAvailable

    @Test @MainActor
    func `Select vehicle key not found decoding sets no trips available error`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID),
            apiService: buildRESTService(dataLoader: makeKeyNotFoundLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect((vm.vehicleError as? SearchError) == .noTripsAvailable)
        #expect(vm.vehicleSearchResponse == nil)
    }

    /// The live server sends a vehicle that isn't on a trip with a blank `tripId`
    /// and no `tripStatus`.
    @Test @MainActor
    func `Select vehicle the live server sends without a trip sets no trips available error`() async {
        let loader = MockDataLoader(testName: name)
        loader.mock(
            URLString: "https://www.example.com/api/where/vehicle/1_7195.json",
            with: Fixtures.loadData(file: "api_where_vehicle_1_7195_not_on_trip.json")
        )
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID),
            apiService: buildRESTService(dataLoader: loader)
        )

        await vm.selectVehicle(vehicleID: "1_7195")

        #expect((vm.vehicleError as? SearchError) == .noTripsAvailable)
        #expect(vm.vehicleSearchResponse == nil)
    }

    // MARK: - selectVehicle / concurrent-call guard

    /// The first request is held open, so the second call is sure to arrive while the
    /// first is still in flight. Only the first request is gated: if the guard ever
    /// lets a second one through, it passes straight to the mock and the count shows
    /// it, instead of the test hanging on a gate nobody releases.
    @Test @MainActor
    func `Select vehicle guard prevents concurrent calls`() async {
        let requestCount = OSAllocatedUnfairLock(initialState: 0)
        let loader = GatedDataLoader(makeSuccessLoader(), gating: { _ in
            requestCount.withLock { count in
                count += 1
                return count == 1
            }
        })
        let config = APIServiceConfiguration(baseURL: baseURL, apiKey: apiKey, uuid: uuid, appVersion: appVersion, regionIdentifier: pugetSoundRegionIdentifier, surveyBaseURL: surveyBaseURL)
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: RESTAPIService(config, dataLoader: loader)
        )

        let first = Task { await vm.selectVehicle(vehicleID: vehicleID) }
        await loader.waitForRequest()

        await vm.selectVehicle(vehicleID: vehicleID)
        #expect(requestCount.withLock { $0 } == 1)

        loader.releaseRequest()
        await first.value

        #expect(requestCount.withLock { $0 } == 1)
        #expect(vm.vehicleSearchResponse != nil)
    }

    // MARK: - selectVehicle / state transitions

    @Test @MainActor
    func `Select vehicle error then success vehicle error is cleared`() async {
        let loader = makeNetworkErrorLoader()
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: loader)
        )

        await vm.selectVehicle(vehicleID: vehicleID)
        #expect(vm.vehicleError != nil)

        loader.removeMappedResponses()
        loader.mock(URLString: vehicleURLString, with: Fixtures.loadData(file: "api_where_vehicle_1_4351.json"))

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.vehicleError == nil)
        #expect(vm.vehicleSearchResponse != nil)
    }

    // MARK: - Row-level loading state

    @Test @MainActor
    func `Loading vehicle id is nil before any request`() {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .vehicleID), apiService: nil)
        #expect(vm.loadingVehicleID == nil)
    }

    /// The results sheet shows progress on the tapped row, so the id has to be
    /// observable while the request is in flight and cleared afterwards.
    @Test @MainActor
    func `Loading vehicle id is cleared once the request finishes`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: makeSuccessLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.loadingVehicleID == nil)
        #expect(vm.vehicleSearchResponse != nil)
    }

    @Test @MainActor
    func `Loading vehicle id is cleared after a failure`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: makeNetworkErrorLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.loadingVehicleID == nil)
        #expect(vm.vehicleError != nil)
    }

    /// `loadingVehicleID` is the only thing driving the in-row progress indicator, so
    /// asserting it's nil afterwards isn't enough — a version that never set it at all
    /// would pass that. Observed while the request is held open.
    @Test @MainActor
    func `Loading vehicle id names the vehicle being fetched while the request is in flight`() async {
        let loader = GatedDataLoader(makeSuccessLoader())
        let config = APIServiceConfiguration(baseURL: baseURL, apiKey: apiKey, uuid: uuid, appVersion: appVersion, regionIdentifier: pugetSoundRegionIdentifier, surveyBaseURL: surveyBaseURL)
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: RESTAPIService(config, dataLoader: loader)
        )

        let lookup = Task { await vm.selectVehicle(vehicleID: vehicleID) }
        await loader.waitForRequest()

        #expect(vm.loadingVehicleID == vehicleID)

        loader.releaseRequest()
        await lookup.value

        #expect(vm.loadingVehicleID == nil)
        #expect(vm.vehicleSearchResponse != nil)
    }

    // MARK: - Vehicle retry affordance

    @Test @MainActor
    func `Failed vehicle id is nil before any request`() {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .vehicleID), apiService: nil)
        #expect(vm.failedVehicleID == nil)
    }

    /// `failedVehicleID` is the user's only escape from a failed lookup: it's what
    /// lets the vehicle's row offer a retry rather than dead-ending them.
    @Test @MainActor
    func `Failed vehicle id names the vehicle whose lookup failed`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: makeNetworkErrorLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.failedVehicleID == vehicleID)
        #expect(vm.vehicleError != nil)
    }

    @Test @MainActor
    func `Failed vehicle id is set when the vehicle is not on any trip`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: makeKeyNotFoundLoader())
        )

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.failedVehicleID == vehicleID)
        #expect((vm.vehicleError as? SearchError) == .noTripsAvailable)
    }

    /// The misconfiguration path bails before `loadingVehicleID` is ever set, so it
    /// has to name the vehicle on its own or the row loses its retry.
    @Test @MainActor
    func `Failed vehicle id is set when there is no api service`() async {
        let vm = SearchViewModel(searchResponse: makeSearchResponse(searchType: .vehicleID), apiService: nil)

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.failedVehicleID == vehicleID)
    }

    /// A retry that succeeds has to clear it, or the row outlives the error.
    @Test @MainActor
    func `Failed vehicle id is cleared by a successful retry`() async {
        let loader = makeNetworkErrorLoader()
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: loader)
        )

        await vm.selectVehicle(vehicleID: vehicleID)
        #expect(vm.failedVehicleID == vehicleID)

        loader.removeMappedResponses()
        loader.mock(URLString: vehicleURLString, with: Fixtures.loadData(file: "api_where_vehicle_1_4351.json"))

        await vm.selectVehicle(vehicleID: vehicleID)

        #expect(vm.failedVehicleID == nil)
        #expect(vm.vehicleSearchResponse != nil)
    }

    // MARK: - selectVehicle / cancellation

    private func makeRESTService(dataLoader: any URLDataLoader) -> RESTAPIService {
        let config = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: pugetSoundRegionIdentifier,
            surveyBaseURL: surveyBaseURL
        )
        return RESTAPIService(config, dataLoader: dataLoader, onDemandSupport: OnDemandSupport(), retryPolicy: .disabled)
    }

    @Test @MainActor
    func `Cancelling selectVehicle discards late response and resets loading state`() async {
        let loader = GatedDataLoader(makeSuccessLoader(), holdsAfterResponse: true)
        defer { loader.releaseRequest() }
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: makeRESTService(dataLoader: loader)
        )

        let lookup = Task { await vm.selectVehicle(vehicleID: vehicleID) }
        await loader.waitForRequest()
        #expect(vm.loadingVehicleID == vehicleID)

        lookup.cancel()
        loader.releaseRequest()
        await lookup.value

        #expect(vm.loadingVehicleID == nil)
        #expect(vm.vehicleSearchResponse == nil)
        #expect(vm.vehicleError == nil)
        #expect(vm.failedVehicleID == nil)
    }

    @Test @MainActor
    func `Cancelling selectVehicle suppresses failure error and failedVehicleID`() async {
        let loader = GatedDataLoader(makeNetworkErrorLoader(), holdsAfterResponse: true)
        defer { loader.releaseRequest() }
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: makeRESTService(dataLoader: loader)
        )

        let lookup = Task { await vm.selectVehicle(vehicleID: vehicleID) }
        await loader.waitForRequest()

        lookup.cancel()
        loader.releaseRequest()
        await lookup.value

        #expect(vm.loadingVehicleID == nil)
        #expect(vm.vehicleSearchResponse == nil)
        #expect(vm.vehicleError == nil)
        #expect(vm.failedVehicleID == nil)
    }

    @Test @MainActor
    func `cancelVehicleLookup invalidates in-flight response without clobbering state`() async {
        let loader = GatedDataLoader(makeSuccessLoader(), holdsAfterResponse: true)
        defer { loader.releaseRequest() }
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: makeRESTService(dataLoader: loader)
        )

        let lookup = Task { await vm.selectVehicle(vehicleID: vehicleID) }
        await loader.waitForRequest()
        #expect(vm.loadingVehicleID == vehicleID)

        vm.cancelVehicleLookup()
        #expect(vm.loadingVehicleID == nil)

        loader.releaseRequest()
        await lookup.value

        #expect(vm.loadingVehicleID == nil)
        #expect(vm.vehicleSearchResponse == nil)
        #expect(vm.vehicleError == nil)
        #expect(vm.failedVehicleID == nil)
    }

    // MARK: - Observation

    /// Whether `change` told an observer that had run `read` before it. Each test
    /// reads one property, so the property it names is the one being checked.
    private func notifies(reading read: () -> Void, during change: () async -> Void) async -> Bool {
        let changed = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking(read) {
            changed.withLock { $0 = true }
        }
        await change()
        return changed.withLock { $0 }
    }

    /// The tapped row shows a spinner while its vehicle loads and drops it after.
    @Test @MainActor
    func `Starting and finishing a lookup reach observers of the vehicle being fetched`() async {
        let loader = GatedDataLoader(makeSuccessLoader())
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: makeRESTService(dataLoader: loader)
        )

        var lookup: Task<Void, Never>?
        let started = await notifies(reading: { _ = vm.loadingVehicleID }, during: {
            lookup = Task { await vm.selectVehicle(vehicleID: vehicleID) }
            await loader.waitForRequest()
        })
        let finished = await notifies(reading: { _ = vm.loadingVehicleID }, during: {
            loader.releaseRequest()
            await lookup?.value
        })

        #expect(started)
        #expect(finished)
    }

    /// The panel's sheet and the classic list both close when the vehicle arrives.
    @Test @MainActor
    func `A found vehicle reaches observers of the search response`() async {
        let vm = SearchViewModel(
            searchResponse: makeSearchResponse(searchType: .vehicleID, query: vehicleID),
            apiService: buildRESTService(dataLoader: makeSuccessLoader())
        )

        let notified = await notifies(reading: { _ = vm.vehicleSearchResponse }, during: {
            await vm.selectVehicle(vehicleID: vehicleID)
        })

        #expect(notified)
    }

    /// Without a service no property is reset first, so each observer below can
    /// only have been told about the failure itself.
    @Test @MainActor
    func `A failed lookup reaches observers of the failed row and of its error`() async {
        let forRow = SearchViewModel(searchResponse: makeSearchResponse(searchType: .vehicleID), apiService: nil)
        let forError = SearchViewModel(searchResponse: makeSearchResponse(searchType: .vehicleID), apiService: nil)

        let rowNotified = await notifies(reading: { _ = forRow.failedVehicleID }, during: {
            await forRow.selectVehicle(vehicleID: vehicleID)
        })
        let errorNotified = await notifies(reading: { _ = forError.vehicleError }, during: {
            await forError.selectVehicle(vehicleID: vehicleID)
        })

        #expect(rowNotified)
        #expect(errorNotified)
    }
}
