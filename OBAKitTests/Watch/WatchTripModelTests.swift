//
//  WatchTripModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// The watch trip screen's model through its public API, with a mocked
/// trip-details response and a `TestClock` driving the cadence.
@Suite(.serialized)
final class WatchTripModelTests: OBATestCase {

    private let tripDetailsPath = "/api/where/trip-details/"

    // MARK: - Helpers

    private func capturedDeparture() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(type: ArrivalDeparture.self, fileName: "arrival-and-departure-for-stop-1_1120.json")
    }

    private func mockTripDetails(_ dataLoader: MockDataLoader, file: String = "trip_details_1_801199401.json") {
        dataLoader.mock(data: Fixtures.loadData(file: file)) { [tripDetailsPath] request in
            request.url?.path.contains(tripDetailsPath) == true
        }
    }

    private func mockTripDetails(_ dataLoader: MockDataLoader, statusCode: Int) {
        dataLoader.mock(data: Data("{}".utf8), statusCode: statusCode) { [tripDetailsPath] request in
            request.url?.path.contains(tripDetailsPath) == true
        }
    }

    private func mockTripDetails(_ dataLoader: MockDataLoader, error: Error) {
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: error, matcher: { [tripDetailsPath] request in
            request.url?.path.contains(tripDetailsPath) == true
        }))
    }

    private func tripDetailsRequests(_ dataLoader: MockDataLoader) -> Int {
        dataLoader.recordedRequestURLs.filter { $0.path.contains(tripDetailsPath) }.count
    }

    private func makeModel(
        service: RESTAPIService?,
        clock: TestClock = TestClock(),
        departure: ArrivalDeparture? = nil
    ) throws -> WatchTripModel {
        WatchTripModel(
            departure: try departure ?? capturedDeparture(),
            apiServiceProvider: { service },
            clock: clock,
            powerStateProvider: { false }
        )
    }

    /// The phase as a word, so a failing `#expect` prints something readable.
    private func phaseName(_ phase: WatchTripModel.Phase) -> String {
        switch phase {
        case .loading: "loading"
        case .offline: "offline"
        case .failed: "failed"
        case .unavailable: "unavailable"
        case .loaded(_, _, let stale): stale ? "loaded-stale" : "loaded"
        }
    }

    private func waitForPhase(_ name: String, of model: WatchTripModel) async {
        await poll(until: { self.phaseName(model.phase) == name }, "expected phase \(name)")
    }

    private func loadedStops(_ model: WatchTripModel) throws -> WatchTripStops {
        guard case .loaded(let stops, _, _) = model.phase else {
            throw TripModelTestError.notLoaded(phaseName(model.phase))
        }
        return stops
    }

    private enum TripModelTestError: Error {
        case notLoaded(String)
    }

    // MARK: - Phases

    @Test func `starts loading`() throws {
        let model = try makeModel(service: buildRESTService())

        #expect(phaseName(model.phase) == "loading")
    }

    @Test(.timeLimit(.minutes(1))) func `first fetch loads the trip`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader))
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)

        let vehicleIndex = try loadedStops(model).stopList.vehicleIndex
        #expect(vehicleIndex == 17)
        let succeeded = model.lastRefreshOutcome?.succeeded
        #expect(succeeded == true)

        // The request names the departure's vehicle and service date.
        let query = try #require(dataLoader.recordedRequestURLs.first?.query)
        #expect(query.contains("vehicleId=1_4388"))
        #expect(query.contains("serviceDate=1797494400000"))
    }

    @Test(.timeLimit(.minutes(1))) func `trip details without a schedule are unavailable`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader, file: "trip_details_1_18196913_no_schedule.json")
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader))
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("unavailable", of: model)
    }

    @Test(.timeLimit(.minutes(1))) func `missing API service fails with no transit region and asks again on the next poll`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let clock = TestClock()
        let provider = ServiceBox()
        let model = WatchTripModel(
            departure: try capturedDeparture(),
            apiServiceProvider: { provider.service },
            clock: clock,
            powerStateProvider: { false }
        )
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("failed", of: model)
        guard case .failed(let message) = model.phase else { return }
        #expect(message == Strings.noTransitRegion)

        provider.service = buildRESTService(dataLoader: dataLoader)
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(30))

        await waitForPhase("loaded", of: model)
    }

    @Test(.timeLimit(.minutes(1))) func `offline error before any data is offline`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader, error: URLError(.notConnectedToInternet))
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader))
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("offline", of: model)
        let succeeded = model.lastRefreshOutcome?.succeeded
        #expect(succeeded == false)
    }

    @Test(.timeLimit(.minutes(1))) func `server error before any data fails`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader, statusCode: 500)
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader))
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("failed", of: model)
    }

    @Test(.timeLimit(.minutes(1))) func `failure after a load keeps the rows and marks them stale`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let clock = TestClock()
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader), clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)

        // Swapped while the model sleeps, so no request is out.
        await clock.waitForSleepers(count: 1)
        dataLoader.removeMappedResponses()
        mockTripDetails(dataLoader, error: URLError(.notConnectedToInternet))
        clock.advance(by: .seconds(30))

        await waitForPhase("loaded-stale", of: model)
        let vehicleIndex = try loadedStops(model).stopList.vehicleIndex
        #expect(vehicleIndex == 17)
        let succeeded = model.lastRefreshOutcome?.succeeded
        #expect(succeeded == false)
    }

    // MARK: - Polling

    @Test(.timeLimit(.minutes(1))) func `polls again after the cadence interval`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let clock = TestClock()
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader), clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)
        await clock.waitForSleepers(count: 1)

        // Still asleep a second short of the interval. `advance` drops due
        // sleepers before it returns, so this holds without waiting, which a
        // request count checked here would not: the woken loop fetches later.
        clock.advance(by: .seconds(29))
        #expect(clock.sleeperCount == 1)
        #expect(tripDetailsRequests(dataLoader) == 1)

        clock.advance(by: .seconds(1))
        await poll(until: { self.tripDetailsRequests(dataLoader) == 2 }, "expected a second fetch at 30 s")
    }

    @Test(.timeLimit(.minutes(1))) func `stopPolling stops further fetches`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let clock = TestClock()
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader), clock: clock)

        model.startPolling()
        await waitForPhase("loaded", of: model)
        await clock.waitForSleepers(count: 1)

        model.stopPolling()
        clock.advance(by: .seconds(120))
        try await Task.sleep(for: .milliseconds(100))

        #expect(tripDetailsRequests(dataLoader) == 1)
    }

    @Test(.timeLimit(.minutes(1))) func `a cancelled request is not reported as a failure`() async throws {
        // URLSession can report a cancellation from below without this task
        // being cancelled. Nobody failed, so nothing is shown or felt.
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader, error: URLError(.cancelled))
        let clock = TestClock()
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader), clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await clock.waitForSleepers(count: 1)

        #expect(tripDetailsRequests(dataLoader) == 1)
        #expect(phaseName(model.phase) == "loading")
        let outcome = model.lastRefreshOutcome
        #expect(outcome == nil)
    }

    @Test(.timeLimit(.minutes(1))) func `an ended trip stops polling`() async throws {
        // The captured departure, rewritten to the trip before the captured
        // one on the same block. Trip-details then reports the vehicle live on
        // block trip 5, after the rider's trip 4: that trip is over.
        let departure = try Fixtures.loadRESTAPIPayload(
            type: ArrivalDeparture.self,
            fileName: "arrival-and-departure-for-stop-1_1120.json"
        ) { entry in
            entry["tripId"] = "1_earlier_trip_of_block"
            entry["blockTripSequence"] = 4
        }
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let clock = TestClock()
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader), clock: clock, departure: departure)
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)
        let progress = try loadedStops(model).progress
        #expect(progress == .ended)

        clock.advance(by: .seconds(120))
        try await Task.sleep(for: .milliseconds(100))

        #expect(tripDetailsRequests(dataLoader) == 1)
        #expect(clock.sleeperCount == 0)

        // A refresh still fetches, but the trip is over: no cadence after it.
        await model.refresh()
        try await Task.sleep(for: .milliseconds(100))
        #expect(tripDetailsRequests(dataLoader) == 2)
        #expect(clock.sleeperCount == 0)
    }

    @Test(.timeLimit(.minutes(1))) func `a refresh while polling keeps the cadence`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let clock = TestClock()
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader), clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)
        await clock.waitForSleepers(count: 1)

        await model.refresh()
        #expect(tripDetailsRequests(dataLoader) == 2)

        await poll(until: { clock.sleeperCount == 1 }, "expected the cadence to be running again")
        clock.advance(by: .seconds(30))
        await poll(until: { self.tripDetailsRequests(dataLoader) == 3 }, "expected a poll 30 s after the refresh")
    }

    @Test(.timeLimit(.minutes(1))) func `a refresh while not polling leaves the cadence stopped`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let clock = TestClock()
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader), clock: clock)

        // Never started.
        await model.refresh()
        try await Task.sleep(for: .milliseconds(100))
        #expect(tripDetailsRequests(dataLoader) == 1)
        #expect(clock.sleeperCount == 0)

        // Started, then stopped.
        model.startPolling()
        await clock.waitForSleepers(count: 1)
        model.stopPolling()
        await model.refresh()
        try await Task.sleep(for: .milliseconds(100))
        #expect(tripDetailsRequests(dataLoader) == 3)
        #expect(clock.sleeperCount == 0)
    }

    /// A polling model whose first fetch failed, on a service that holds the
    /// second request (the first refresh) until it is released.
    private func pollingAfterFailure(_ loader: HeldRequestLoader, clock: TestClock) async throws -> WatchTripModel {
        let service = RESTAPIService(
            APIServiceConfiguration(baseURL: baseURL, apiKey: apiKey, uuid: uuid, appVersion: appVersion, regionIdentifier: pugetSoundRegionIdentifier),
            dataLoader: loader,
            retryPolicy: .disabled
        )
        let model = try makeModel(service: service, clock: clock)
        model.startPolling()
        await waitForPhase("failed", of: model)
        await clock.waitForSleepers(count: 1)
        return model
    }

    @Test(.timeLimit(.minutes(1))) func `a late response from an older fetch is dropped`() async throws {
        let loader = HeldRequestLoader(heldRequest: 2, response: Fixtures.loadData(file: "trip_details_1_801199401.json"))
        let clock = TestClock()
        let model = try await pollingAfterFailure(loader, clock: clock)
        defer { model.stopPolling() }

        // Two refreshes overlap, as when Retry is tapped twice: the first is
        // still out when the second comes back with an error.
        let first = Task { await model.refresh() }
        await poll(until: { loader.requestCount == 2 }, "expected the first refresh to be out")
        await model.refresh()
        #expect(phaseName(model.phase) == "failed")

        loader.releaseHeld()
        await first.value

        #expect(phaseName(model.phase) == "failed")

        // The newest refresh handed the cadence back.
        await poll(until: { clock.sleeperCount == 1 }, "expected polling to resume after the double refresh")
        clock.advance(by: .seconds(600))
        await poll(until: { loader.requestCount == 4 }, "expected a poll after the double refresh")
    }

    @Test(.timeLimit(.minutes(1))) func `stopPolling during a refresh keeps the cadence stopped`() async throws {
        let loader = HeldRequestLoader(heldRequest: 2, response: Fixtures.loadData(file: "trip_details_1_801199401.json"))
        let clock = TestClock()
        let model = try await pollingAfterFailure(loader, clock: clock)

        let refresh = Task { await model.refresh() }
        await poll(until: { loader.requestCount == 2 }, "expected the refresh to be out")
        model.stopPolling()
        loader.releaseHeld()
        await refresh.value

        clock.advance(by: .seconds(600))
        try await Task.sleep(for: .milliseconds(100))
        #expect(clock.sleeperCount == 0)
        #expect(loader.requestCount == 2)
    }

    /// The captured departure as a region's own server would have decoded it.
    private func departure(fromRegion regionIdentifier: Int) throws -> ArrivalDeparture {
        try JSONDecoder.RESTDecoder(regionIdentifier: regionIdentifier)
            .decode(RESTAPIResponse<ArrivalDeparture>.self, from: Fixtures.loadData(file: "arrival-and-departure-for-stop-1_1120.json"))
            .list
    }

    @Test(.timeLimit(.minutes(1))) func `a departure from another region is never fetched`() async throws {
        // A route screen left over from the previous region still offers its
        // departures; the current region's server knows nothing of the trip.
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let clock = TestClock()
        let model = try makeModel(
            service: buildRESTService(dataLoader: dataLoader),
            clock: clock,
            departure: departure(fromRegion: pugetSoundRegionIdentifier + 1)
        )
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("unavailable", of: model)
        #expect(model.isFinished)

        clock.advance(by: .seconds(120))
        try await Task.sleep(for: .milliseconds(100))
        #expect(tripDetailsRequests(dataLoader) == 0)
    }

    @Test(.timeLimit(.minutes(1))) func `a departure from the current region is fetched`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        let model = try makeModel(
            service: buildRESTService(dataLoader: dataLoader),
            departure: departure(fromRegion: pugetSoundRegionIdentifier)
        )
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)
        #expect(tripDetailsRequests(dataLoader) == 1)
    }

    @Test(.timeLimit(.minutes(1))) func `a region change keeps the rows stale and stops fetching`() async throws {
        let tripRegionLoader = MockDataLoader(testName: name)
        mockTripDetails(tripRegionLoader)
        let otherRegionLoader = MockDataLoader(testName: name)
        mockTripDetails(otherRegionLoader)
        let otherRegion = RESTAPIService(
            APIServiceConfiguration(
                baseURL: URL(string: "https://other-region.example.com")!,
                apiKey: apiKey,
                uuid: uuid,
                appVersion: appVersion,
                regionIdentifier: pugetSoundRegionIdentifier + 1
            ),
            dataLoader: otherRegionLoader,
            retryPolicy: .disabled
        )
        let clock = TestClock()
        let provider = ServiceBox()
        provider.service = buildRESTService(dataLoader: tripRegionLoader)
        let model = WatchTripModel(
            departure: try capturedDeparture(),
            apiServiceProvider: { provider.service },
            clock: clock,
            powerStateProvider: { false }
        )
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)

        provider.service = otherRegion
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(30))

        await waitForPhase("loaded-stale", of: model)
        #expect(model.isFinished)

        clock.advance(by: .seconds(120))
        try await Task.sleep(for: .milliseconds(100))
        #expect(tripDetailsRequests(otherRegionLoader) == 0)
        #expect(tripDetailsRequests(tripRegionLoader) == 1)
    }

    // MARK: - Shape

    private let shapePath = "/api/where/shape/1_20049008.json"

    private func mockShape(_ dataLoader: MockDataLoader, statusCode: Int = 200) {
        let data = statusCode == 200 ? Fixtures.loadData(file: "shape_1_20049008.json") : Data("{}".utf8)
        dataLoader.mock(data: data, statusCode: statusCode) { [shapePath] request in
            request.url?.path == shapePath
        }
    }

    private func shapeRequests(_ dataLoader: MockDataLoader) -> Int {
        dataLoader.recordedRequestURLs.filter { $0.path == shapePath }.count
    }

    @Test(.timeLimit(.minutes(1))) func `the trip's shape loads once`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        mockShape(dataLoader)
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader))
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)
        #expect(shapeRequests(dataLoader) == 0)

        await model.loadShapeIfNeeded()
        await model.loadShapeIfNeeded()

        let pointCount = model.shape?.count
        #expect(pointCount == 179)
        #expect(shapeRequests(dataLoader) == 1)
    }

    @Test(.timeLimit(.minutes(1))) func `a trip refresh replaces the map shape after a detour`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        mockShape(dataLoader)
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader))

        await model.refresh()
        await model.loadShapeIfNeeded()
        #expect(model.shape?.count == 179)

        let tripData = Fixtures.loadData(file: "trip_details_1_801199401.json")
        let oldShapeID = "1_20049008"
        let newShapeID = "1_detour"
        let updatedTrip = String(decoding: tripData, as: UTF8.self).replacingOccurrences(of: oldShapeID, with: newShapeID)
        let detourShape = Data(#"{"code":200,"version":2,"data":{"entry":{"length":2,"levels":"","points":"_p~iF~ps|U_ulLnnqC"}}}"#.utf8)
        let detourPath = "/api/where/shape/\(newShapeID).json"

        dataLoader.removeMappedResponses()
        dataLoader.mock(data: Data(updatedTrip.utf8)) { [tripDetailsPath] request in
            request.url?.path.contains(tripDetailsPath) == true
        }
        dataLoader.mock(data: detourShape) { request in request.url?.path == detourPath }

        await model.refresh()
        #expect(try loadedStops(model).shapeID == newShapeID)
        #expect(model.shape == nil)
        await model.loadShapeIfNeeded()
        #expect(model.shape?.count == 2)
        #expect(dataLoader.recordedRequestURLs.filter { $0.path == detourPath }.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func `no shape is asked for before the trip loads`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockShape(dataLoader)
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader))

        await model.loadShapeIfNeeded()

        let hasShape = model.shape != nil
        #expect(!hasShape)
        #expect(shapeRequests(dataLoader) == 0)
    }

    @Test(.timeLimit(.minutes(1))) func `a failed shape request leaves no line and the next call asks again`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(dataLoader)
        mockShape(dataLoader, statusCode: 500)
        let model = try makeModel(service: buildRESTService(dataLoader: dataLoader))
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)
        await model.loadShapeIfNeeded()

        let hasShape = model.shape != nil
        #expect(!hasShape)
        // The trip itself is untouched by the shape's failure.
        #expect(phaseName(model.phase) == "loaded")

        dataLoader.removeMappedResponses()
        mockTripDetails(dataLoader)
        mockShape(dataLoader)
        await model.loadShapeIfNeeded()

        let pointCount = model.shape?.count
        #expect(pointCount == 179)
        #expect(shapeRequests(dataLoader) == 2)
    }

    @Test(.timeLimit(.minutes(1))) func `the shape comes from the trip's region after the watch leaves it`() async throws {
        let tripRegionLoader = MockDataLoader(testName: name)
        mockTripDetails(tripRegionLoader)
        mockShape(tripRegionLoader)
        let otherRegionLoader = MockDataLoader(testName: name)
        mockShape(otherRegionLoader)
        let otherRegion = RESTAPIService(
            APIServiceConfiguration(
                baseURL: URL(string: "https://other-region.example.com")!,
                apiKey: apiKey,
                uuid: uuid,
                appVersion: appVersion,
                regionIdentifier: pugetSoundRegionIdentifier + 1
            ),
            dataLoader: otherRegionLoader,
            retryPolicy: .disabled
        )
        let provider = ServiceBox()
        provider.service = buildRESTService(dataLoader: tripRegionLoader)
        let model = WatchTripModel(
            departure: try capturedDeparture(),
            apiServiceProvider: { provider.service },
            clock: TestClock(),
            powerStateProvider: { false }
        )
        defer { model.stopPolling() }

        model.startPolling()
        await waitForPhase("loaded", of: model)
        provider.service = otherRegion

        await model.loadShapeIfNeeded()

        let pointCount = model.shape?.count
        #expect(pointCount == 179)
        #expect(shapeRequests(tripRegionLoader) == 1)
        #expect(shapeRequests(otherRegionLoader) == 0)
    }
}

/// What the model's `apiServiceProvider` returns, changeable mid-test.
@MainActor
private final class ServiceBox {
    var service: RESTAPIService?
}

/// Holds request number `heldRequest` until `releaseHeld()`, ignoring
/// cancellation the way a response already on the wire does, then answers it
/// with `response`. Every other request gets a server error.
private nonisolated final class HeldRequestLoader: NSObject, URLDataLoader, @unchecked Sendable {
    private let lock = NSLock()
    private let heldRequest: Int
    private let response: Data
    private var count = 0
    private var released = false
    private var held: CheckedContinuation<Void, Never>?

    init(heldRequest: Int, response: Data) {
        self.heldRequest = heldRequest
        self.response = response
    }

    var requestCount: Int {
        lock.withLock { count }
    }

    func releaseHeld() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { held = nil }
            return held
        }
        continuation?.resume()
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let number = lock.withLock { () -> Int in
            count += 1
            return count
        }
        guard let url = request.url else { throw URLError(.badURL) }
        let headers = ["Content-Type": "application/json"]

        guard number == heldRequest else {
            guard let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: headers) else {
                throw URLError(.badServerResponse)
            }
            return (Data("{}".utf8), response)
        }

        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if released { return true }
                held = continuation
                return false
            }
            if resumeNow {
                continuation.resume()
            }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers) else {
            throw URLError(.badServerResponse)
        }
        return (self.response, response)
    }
}
