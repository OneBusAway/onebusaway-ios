//
//  TripViewModelTests.swift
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

// swiftlint:disable force_cast force_try

/// Tests for `TripViewModel`: cancellation, the shared destination, and loads
/// that fail in part.
@Suite(.serialized)
final class TripViewModelTests: OBATestCase {
    var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    // MARK: - Helpers

    private func createApplication(dataLoader: MockDataLoader) -> Application {
        stubCommonEndpoints(dataLoader: dataLoader)

        let locManager = MockAuthorizedLocationManager(
            updateLocation: TestData.mockSeattleLocation,
            updateHeading: TestData.mockHeading
        )
        let locationService = LocationService(userDefaults: userDefaults, locationManager: locManager)
        locationService.startUpdates()

        let config = makeAppConfig(
            regionsBaseURL: regionsURL,
            apiKey: apiKey,
            appVersion: appVersion,
            userDefaults: userDefaults,
            analytics: AnalyticsMock(),
            queue: queue,
            locationService: locationService,
            bundledRegionsFilePath: bundledRegionsPath,
            regionsAPIPath: regionsAPIPath,
            dataLoader: dataLoader,
            fixedRegionName: Fixtures.pugetSoundRegion.name
        )

        return Application(config: config)
    }

    /// Everything `createApplication` needs answered. Separate so a test can
    /// re-register it inside `MockDataLoader.replaceMappedResponses`.
    private func stubCommonEndpoints(dataLoader: MockDataLoader) {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        stubTripEndpoints(dataLoader: dataLoader)
        stubSurveys(dataLoader: dataLoader)
    }

    /// Broad-match stubs for the three endpoints `TripViewModel.loadData()` may hit.
    /// Even though the test cancels before completion, the mocks must be in place to
    /// avoid `fatalError` on URL mismatch if the task races past the cancel point.
    private func stubTripEndpoints(dataLoader: MockDataLoader) {
        let trip = Fixtures.loadData(file: "trip_details_1_18196913.json")
        dataLoader.mock(data: trip) { request in
            request.url?.path.contains("/api/where/trip-details") ?? false
        }
        // Use the same payload for arrival-and-departure-for-stop calls. The path matcher
        // only checks host+path, not the exact stop id.
        dataLoader.mock(data: trip) { request in
            request.url?.path.contains("/api/where/arrival-and-departure-for-stop") ?? false
        }
        // Empty shape — VM only checks for non-nil; an empty payload is fine.
        // Its `currentTime` is a second before the trip details' (1343587067230).
        // One tracker stamps both and they can land in either order; a later clock
        // landing first would make it drop the details' sample as out of order.
        // Not the same time: an equal one is dropped too when its request started first.
        let emptyShape = #"{"data":{"entry":{"length":0,"points":"","levels":""}},"code":200,"version":2,"text":"OK","currentTime":1343587066230}"#.data(using: .utf8)!
        dataLoader.mock(data: emptyShape) { request in
            request.url?.path.contains("/api/where/shape") ?? false
        }
    }

    private func stubSurveys(dataLoader: MockDataLoader) {
        let emptySurveys = #"{"surveys":[]}"#.data(using: .utf8)!
        dataLoader.mock(data: emptySurveys) { request in
            request.url?.path.contains("/surveys.json") ?? false
        }
    }

    private func makeTripConvertible() throws -> TripConvertible {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: data)
        return TripConvertible(tripDetails: response.entry)
    }

    /// A trip convertible decoded from a payload that omits the trip reference:
    /// the trip itself is unresolved, but its ID is still there, so details can
    /// be fetched by ID.
    private func makeTripConvertibleWithoutTripReference() throws -> TripConvertible {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var payload = try #require(json["data"] as? [String: Any])
        var references = try #require(payload["references"] as? [String: Any])
        references["trips"] = []
        payload["references"] = references
        json["data"] = payload
        let stripped = try JSONSerialization.data(withJSONObject: json)
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: stripped)
        let convertible = TripConvertible(tripDetails: response.entry)
        #expect(convertible.trip == nil)
        return convertible
    }

    // MARK: - Tests

    @Test @MainActor
    func `Map delay uses the latest status and saved cutoffs`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        app.tripDelayThresholds = TripDelayThresholds(yellow: 3, red: 4)
        let trip = try makeTripConvertible()
        let viewModel = TripViewModel(application: app, tripConvertible: trip)
        let earlier = TripStatus(activeTripID: trip.tripID, lastUpdate: .distantPast, isRealTime: true)
        let later = earlier.updating(scheduleDeviation: 240, lastUpdate: .now)

        #expect(viewModel.mapDelay(status: earlier, refreshed: later)?.color == .systemRed)
        #expect(viewModel.mapDelay(status: later, refreshed: earlier)?.color == .systemRed)
        #expect(viewModel.mapDelay(status: earlier, refreshed: later.updating(statusModifier: .canceled)) == nil)
    }

    @Test @MainActor
    func `Map delay ignores a vehicle still serving another trip`() throws {
        let app = createApplication(dataLoader: MockDataLoader(testName: name))
        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures_1_29270.json")
        let arrival = try #require(arrivals.arrivalsAndDepartures.first { $0.tripID == "1_47378446" })
        let viewModel = TripViewModel(application: app, tripConvertible: TripConvertible(arrivalDeparture: arrival))
        let previous = try #require(arrival.tripStatus)
        let matching = TripStatus(activeTripID: arrival.tripID, isRealTime: true)

        #expect(viewModel.mapDelay(status: previous, refreshed: nil) == nil)
        #expect(viewModel.mapDelay(status: previous, refreshed: matching)?.color == .systemGreen)
        #expect(viewModel.mapDelay(status: matching, refreshed: previous)?.color == .systemGreen)
    }

    /// A cancelled `loadData()` task must not surface a user-facing error: its
    /// fetches fail with cancellation, which is not something the rider did.
    @Test @MainActor
    func `Load data does not surface cancellation error`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let tripConvertible = try makeTripConvertible()
        let viewModel = TripViewModel(application: app, tripConvertible: tripConvertible)

        // Spawn the load and immediately cancel it. `deactivate()` calls
        // `loadDataTask?.cancel()` synchronously, before the task body has had a chance
        // to run, so the first `await` inside the task observes the cancellation.
        viewModel.loadData()
        viewModel.deactivate()

        // Yield enough times for the cancelled task to settle.
        for _ in 0..<5 { await Task.yield() }

        #expect(viewModel.operationError == nil)
    }

    // MARK: - Shared destination (#449)

    // The two fixtures do not share a trip. The arrival is on trip 1_40989208,
    // and the details the broad stub serves are trip 1_18196913, so the
    // boarding stop has no row in them. The destination is then found by
    // searching the whole trip, which puts stop 1_29930 at row 10.

    /// Arrivals for a trip opened from a shared link: the boarding stop's, and
    /// the destination's, which can be made to fail. Register these before
    /// `createApplication`'s broad stubs: `MockDataLoader` serves the first
    /// stub that matches.
    private func stubSharedTripArrivals(dataLoader: MockDataLoader, destinationFails: Bool) {
        let boardingPath = "/arrival-and-departure-for-stop/1_11420.json"
        dataLoader.mock(data: Fixtures.loadData(file: "arrival-and-departure-for-stop-1_11420.json")) { request in
            request.url?.path.hasSuffix(boardingPath) ?? false
        }

        let destinationPath = "/arrival-and-departure-for-stop/1_29930.json"
        let destinationData = destinationFails ? Data() : Fixtures.loadData(file: "arrival-and-departure-for-stop-MTS_11589.json")
        dataLoader.mock(data: destinationData, statusCode: destinationFails ? 404 : 200) { request in
            request.url?.path.hasSuffix(destinationPath) ?? false
        }
    }

    private func boardingTrip() throws -> TripConvertible {
        let arrivalDeparture = try Fixtures.loadRESTAPIPayload(
            type: ArrivalDeparture.self,
            fileName: "arrival-and-departure-for-stop-1_11420.json"
        )
        return TripConvertible(arrivalDeparture: arrivalDeparture)
    }

    private func destinationRequests(in dataLoader: MockDataLoader) -> [URL] {
        dataLoader.recordedRequestURLs.filter { $0.path.hasSuffix("/arrival-and-departure-for-stop/1_29930.json") }
    }

    /// A trip opened from a shared link asks for the destination's own arrival,
    /// for the destination's row and on the boarding arrival's trip, and
    /// publishes it.
    @Test @MainActor
    func `A shared destination's arrival is loaded for its row`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubSharedTripArrivals(dataLoader: dataLoader, destinationFails: false)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let trip = try boardingTrip()
        let viewModel = TripViewModel(application: app, tripConvertible: trip, destinationStopID: "1_29930")

        viewModel.loadData()
        await poll(until: { viewModel.destinationArrivalDeparture != nil }, timeout: .seconds(10), "the destination's arrival never loaded")

        // The payload served for the destination, not the boarding stop's.
        #expect(viewModel.destinationArrivalDeparture?.stopID == "MTS_11589")

        let request = try #require(destinationRequests(in: dataLoader).last)
        let query = try #require(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first(where: { $0.name == "stopSequence" })?.value == "10")
        #expect(query.first(where: { $0.name == "tripId" })?.value == "1_40989208")
    }

    /// Every other trip makes the one arrival request it always made, for the
    /// boarding stop.
    @Test @MainActor
    func `Without a shared destination only the boarding arrival is requested`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubSharedTripArrivals(dataLoader: dataLoader, destinationFails: false)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let trip = try boardingTrip()
        let viewModel = TripViewModel(application: app, tripConvertible: trip)

        viewModel.loadData()
        await poll(until: { viewModel.tripDetails != nil && !viewModel.isLoading }, timeout: .seconds(10), "the trip never finished loading")

        let arrivalRequests = dataLoader.recordedRequestURLs.filter { $0.path.contains("/arrival-and-departure-for-stop/") }
        #expect(arrivalRequests.map(\.lastPathComponent) == ["1_11420.json"])
        #expect(viewModel.destinationArrivalDeparture == nil)
    }

    /// A refresh that fails to load the destination's arrival clears the
    /// countdown rather than leave the last prediction on screen, and raises
    /// no error alert: the trip itself still loaded.
    @Test @MainActor
    func `A failed refresh clears the destination's arrival without an error`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubSharedTripArrivals(dataLoader: dataLoader, destinationFails: false)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let trip = try boardingTrip()
        let viewModel = TripViewModel(application: app, tripConvertible: trip, destinationStopID: "1_29930")
        viewModel.loadData()
        await poll(until: { viewModel.destinationArrivalDeparture != nil }, timeout: .seconds(10), "the first load never published the destination's arrival")

        dataLoader.replaceMappedResponses { staging in
            stubSharedTripArrivals(dataLoader: staging, destinationFails: true)
            stubCommonEndpoints(dataLoader: staging)
        }
        dataLoader.resetRecordedRequestURLs()
        viewModel.refresh()
        await poll(
            until: { !destinationRequests(in: dataLoader).isEmpty && !viewModel.isLoading },
            timeout: .seconds(10),
            "the refresh never finished asking for the destination's arrival"
        )

        #expect(viewModel.destinationArrivalDeparture == nil)
        #expect(viewModel.operationError == nil)
        #expect(viewModel.tripDetails != nil)
    }

    /// A load cancelled while the destination's request is in flight, by a
    /// newer refresh or by leaving the screen, publishes nothing, even though
    /// the request still comes back with an arrival.
    @Test @MainActor
    func `A cancelled load does not publish the destination's arrival`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        // Ahead of the shared trip's stubs, so it is the one served. The
        // matcher runs inside the load's own task, after `MockDataLoader`'s
        // cancellation check, so the request is answered normally.
        dataLoader.mock(data: Fixtures.loadData(file: "arrival-and-departure-for-stop-MTS_11589.json")) { request in
            guard request.url?.path.hasSuffix("/arrival-and-departure-for-stop/1_29930.json") ?? false else { return false }
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        }
        stubSharedTripArrivals(dataLoader: dataLoader, destinationFails: false)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let trip = try boardingTrip()
        let viewModel = TripViewModel(application: app, tripConvertible: trip, destinationStopID: "1_29930")

        viewModel.loadData()
        await viewModel.loadDataTask?.value
        #expect(!destinationRequests(in: dataLoader).isEmpty, "the load never asked for the destination's arrival")

        #expect(viewModel.destinationArrivalDeparture == nil)
        #expect(viewModel.operationError == nil)
        // The load got as far as the destination: only the arrival was dropped.
        #expect(viewModel.tripDetails != nil)
    }

    // MARK: - Cancelled loads (#1514)

    /// A load cancelled after its response came back, by a newer refresh or by
    /// leaving the screen, publishes nothing: not the trip it fetched, and not
    /// the end of the spinner, which belongs to the load that replaced it.
    @Test @MainActor
    func `A cancelled load does not publish the trip or clear the spinner`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())
        viewModel.loadData()
        await viewModel.loadDataTask?.value
        let firstServiceDate = try #require(viewModel.tripDetails?.serviceDate)

        // From here a load asks only for the trip's details: the route line is
        // already loaded, and a trip opened without an arrival has none to
        // refresh. They come back for the next day's service, so the first
        // load's trip can be told apart. The matcher runs after
        // `MockDataLoader`'s cancellation check, so the request is answered
        // normally.
        let nextDaysTrip = try #require(String(bytes: Fixtures.loadData(file: "trip_details_1_18196913.json"), encoding: .utf8))
            .replacingOccurrences(of: #""serviceDate": 1343631600000"#, with: #""serviceDate": 1343718000000"#)
        let load = SendableBox<Task<Void, Never>?>(nil)
        dataLoader.replaceMappedResponses { staging in
            staging.mock(data: Data(nextDaysTrip.utf8)) { request in
                guard request.url?.path.contains("/api/where/trip-details") ?? false else { return false }
                load.value?.cancel()
                return true
            }
            stubCommonEndpoints(dataLoader: staging)
        }

        viewModel.refresh()
        // The task's body runs on the main actor, so it cannot reach the
        // matcher before this line hands the task over.
        load.value = viewModel.loadDataTask
        await load.value?.value

        #expect(viewModel.tripDetails?.serviceDate == firstServiceDate)
        #expect(viewModel.isLoading, "Only the load that replaced it may clear the spinner")
        #expect(viewModel.operationError == nil)

        // The load that replaced it publishes as usual.
        viewModel.refresh()
        await viewModel.loadDataTask?.value
        #expect(viewModel.operationError == nil)
        #expect(viewModel.tripDetails?.serviceDate == firstServiceDate.addingTimeInterval(86400))
        #expect(!viewModel.isLoading)
    }

    // MARK: - Partial loads (#1548)

    /// Registered before `createApplication`'s broad stubs, which answer the same
    /// paths: `MockDataLoader` serves the first stub that matches.
    private func failRequests(to path: String, dataLoader: MockDataLoader) {
        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains(path) ?? false
        }
    }

    /// The shape only draws the line on the map. Losing it used to throw away the
    /// trip's details too, and with them the stop list.
    @Test @MainActor
    func `A failed route line still shows the stop list`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        failRequests(to: "/api/where/shape", dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        viewModel.loadData()
        await viewModel.loadDataTask?.value

        #expect(viewModel.tripDetails?.stopTimes.count == 53)
        #expect(viewModel.stopListState == .loaded)
        #expect(viewModel.routePolylineCoordinates == nil)
        #expect(viewModel.operationError != nil)
    }

    /// A stop list that failed to load is not one that doesn't exist: the rider
    /// gets a retry, never "isn't available".
    @Test @MainActor
    func `A failed stop list offers a retry, and the retry shows it`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        failRequests(to: "/api/where/trip-details", dataLoader: dataLoader)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        #expect(viewModel.stopListState == .loading)
        viewModel.loadData()
        await viewModel.loadDataTask?.value

        #expect(viewModel.tripDetails == nil)
        #expect(viewModel.stopListState == .failed)

        dataLoader.replaceMappedResponses { staging in
            stubCommonEndpoints(dataLoader: staging)
        }
        viewModel.refresh()
        await viewModel.loadDataTask?.value

        #expect(viewModel.stopListState == .loaded)
        #expect(viewModel.tripDetails?.stopTimes.count == 53)
    }

    /// A trip whose reference never resolved still loads its stop list: details
    /// are fetched by trip ID, not by the resolved trip.
    @Test @MainActor
    func `A trip with an unresolved reference still loads its stop list`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertibleWithoutTripReference())

        #expect(viewModel.stopListState == .loading)

        viewModel.loadData()
        await viewModel.loadDataTask?.value

        #expect(viewModel.tripDetails?.stopTimes.count == 53)
        #expect(viewModel.stopListState == .loaded)
    }

    // MARK: - Refresh button (#1581)

    /// The page says when it was last updated, so the time must mean the trip's
    /// data arrived, not merely that a request was made.
    @Test @MainActor
    func `The update time is set only once a load brings the trip back`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        #expect(viewModel.lastUpdated == nil)

        let before = Date()
        viewModel.loadData()
        await viewModel.loadDataTask?.value

        let updated = try #require(viewModel.lastUpdated)
        #expect(updated >= before)
        #expect(updated <= Date())
    }

    /// A refresh that fails leaves the old trip on screen, so the page must keep
    /// saying how old it is rather than claim it was just updated.
    @Test @MainActor
    func `A failed refresh keeps the previous update time`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        viewModel.loadData()
        await viewModel.loadDataTask?.value
        let firstUpdate = try #require(viewModel.lastUpdated)

        dataLoader.replaceMappedResponses { staging in
            failRequests(to: "/api/where/trip-details", dataLoader: staging)
            stubCommonEndpoints(dataLoader: staging)
        }
        viewModel.refresh()
        await viewModel.loadDataTask?.value

        #expect(viewModel.operationError != nil)
        #expect(viewModel.lastUpdated == firstUpdate)
    }

    /// The refresh button disables itself off `isLoading`. Set inside the load's
    /// task, it would stay `false` until that task first ran, leaving a window in
    /// which a second tap starts a second load and cancels the first.
    @Test @MainActor
    func `A refresh reports loading as soon as it is asked for`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        try #require(app.apiService != nil)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        #expect(viewModel.isLoading == false)
        viewModel.refresh()
        #expect(viewModel.isLoading)

        await viewModel.loadDataTask?.value
        #expect(viewModel.isLoading == false)
    }

    // MARK: - Estimated vehicle positions

    private func tripDetailsRequests(_ dataLoader: MockDataLoader) -> [URLRequest] {
        dataLoader.recordedRequests.filter { $0.url?.path.contains("/api/where/trip-details") ?? false }
    }

    /// maglev marks trip details `max-age=30`. An estimate measured from a cached
    /// status would think the fix 30 s fresher than it is.
    @Test @MainActor
    func `With estimation on, trip polls bypass the HTTP cache`() async throws {
        userDefaults.set(true, forKey: FeatureFlags.estimatesVehiclePositionsKey)
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        viewModel.loadData()
        await viewModel.loadDataTask?.value

        let policies = tripDetailsRequests(dataLoader).map(\.cachePolicy)
        #expect(!policies.isEmpty)
        #expect(policies.allSatisfy { $0 == .reloadIgnoringLocalCacheData })
    }

    @Test @MainActor
    func `With estimation off, trip polls use the protocol cache policy`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        viewModel.loadData()
        await viewModel.loadDataTask?.value

        let policies = tripDetailsRequests(dataLoader).map(\.cachePolicy)
        #expect(!policies.isEmpty)
        #expect(policies.allSatisfy { $0 == .useProtocolCachePolicy })
    }

    @Test @MainActor
    func `A load publishes the server clocks its responses carried`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        viewModel.loadData()
        await viewModel.loadDataTask?.value

        // `currentTime` in trip_details_1_18196913.json.
        let serverTimes = viewModel.serverClocks.map(\.serverTime.timeIntervalSince1970)
        #expect(serverTimes.contains { abs($0 - 1343587067.230) < 0.001 })
    }

    /// The details and the shape load at the same time through one clock tracker,
    /// so either can land first. Held back until the shape's clock is in, the
    /// details still publish theirs.
    @Test @MainActor
    func `A load publishes the details' server clock when the shape lands first`() async throws {
        let dataLoader = PathGatedMockDataLoader(testName: name, gating: "/api/where/trip-details", gateInitially: true)
        let app = createApplication(dataLoader: dataLoader)
        let tracker = try #require(app.apiService).serverClockTracker
        let viewModel = TripViewModel(application: app, tripConvertible: try makeTripConvertible())

        viewModel.loadData()
        await dataLoader.gate.waitUntilEntered()
        await poll(until: { tracker.lastAcceptedSample != nil }, "the shape's server clock never arrived")
        dataLoader.gate.release()
        await viewModel.loadDataTask?.value

        let serverTimes = viewModel.serverClocks.map(\.serverTime.timeIntervalSince1970)
        #expect(serverTimes.contains { abs($0 - 1343587067.230) < 0.001 })
    }

    @Test @MainActor
    func `TripViewModel threads transferContext into stopList`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        // Registered before createApplication's broad stubs so TripViewModel keeps
        // the initial ArrivalDeparture's stopSequence and schedule cleanly.
        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/arrival-and-departure-for-stop") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)

        let tripData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let details = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: tripData).entry
        let stopIndex = 2
        let stopTime = details.stopTimes[stopIndex]
        let scheduled = try #require(stopTime.arrivalDate)

        let departure = ArrivalDeparture(
            predicted: true,
            predictedArrival: scheduled.addingTimeInterval(300),
            predictedDeparture: scheduled.addingTimeInterval(300),
            routeID: "1_100002",
            scheduledArrival: scheduled,
            scheduledDeparture: scheduled,
            serviceDate: details.serviceDate,
            stopID: stopTime.stopID,
            stopSequence: stopIndex,
            tripID: details.tripID
        )
        let transferContext = TransferContext(
            arrivalTime: scheduled.addingTimeInterval(60),
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: "trip-10"
        )

        let viewModel = TripViewModel(
            application: app,
            tripConvertible: TripConvertible(arrivalDeparture: departure),
            transferContext: transferContext
        )
        viewModel.loadData()
        await viewModel.loadDataTask?.value

        #expect(viewModel.stopList.rows[stopIndex].transferFeasibility == .comfortable(minutes: 4))
        #expect(viewModel.stopList.rows[0].transferFeasibility == nil)
    }

    @Test @MainActor
    func `StopPageActionPresenter forwards StopViewModel transferContext when opening a connecting trip`() throws {
        let dataLoader = MockDataLoader(testName: name)
        let app = createApplication(dataLoader: dataLoader)

        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures_1_29270.json")
        let departure = try #require(arrivals.arrivalsAndDepartures.first)
        let expectedContext = TransferContext(
            arrivalTime: departure.arrivalDepartureDate.addingTimeInterval(-240),
            fromRouteShortName: "44",
            fromTripHeadsign: "Ballard",
            fromTripID: "trip-44"
        )

        let stopVM = StopViewModel(environment: app, stopID: departure.stopID, transferContext: expectedContext)
        let presenter = StopPageActionPresenter(application: app, presentingController: { nil })
        var received: (ArrivalDeparture, TransferContext?)?
        presenter.onShowTripInSheet = { ad, ctx in
            received = (ad, ctx)
        }

        let navigation = presenter.makeNavigationHandler(viewModel: stopVM)
        navigation.showTrip(departure)

        #expect(received?.0.tripID == departure.tripID)
        #expect(received?.1 == expectedContext)
    }

    @Test @MainActor
    func `Opening the inbound trip drops transferContext in StopPageActionPresenter and TripViewModel`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Data(), statusCode: 500) { request in
            request.url?.path.contains("/api/where/arrival-and-departure-for-stop") ?? false
        }
        let app = createApplication(dataLoader: dataLoader)

        let arrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures_1_29270.json")
        let inboundDeparture = try #require(arrivals.arrivalsAndDepartures.first)
        let connectingDeparture = try #require(arrivals.arrivalsAndDepartures.first { $0.tripID != inboundDeparture.tripID })

        let transferContext = TransferContext(
            arrivalTime: inboundDeparture.arrivalDepartureDate,
            fromRouteShortName: inboundDeparture.routeShortName,
            fromTripHeadsign: inboundDeparture.tripHeadsign ?? "",
            fromTripID: inboundDeparture.tripID
        )

        let stopVM = StopViewModel(environment: app, stopID: inboundDeparture.stopID, transferContext: transferContext)
        let presenter = StopPageActionPresenter(application: app, presentingController: { nil })
        var received: [(TripIdentifier, TransferContext?)] = []
        presenter.onShowTripInSheet = { ad, ctx in
            received.append((ad.tripID, ctx))
        }

        let navigation = presenter.makeNavigationHandler(viewModel: stopVM)
        navigation.showTrip(inboundDeparture)
        navigation.showTrip(connectingDeparture)
        // Also verify direct showTripPage callers (e.g. StopPageViewController context menu) drop self-transfer.
        presenter.showTripPage(for: inboundDeparture, originTitle: "Stop", transferContext: transferContext)

        #expect(received.count == 3)
        #expect(received[0].0 == inboundDeparture.tripID)
        #expect(received[0].1 == nil)
        #expect(received[1].0 == connectingDeparture.tripID)
        #expect(received[1].1 == transferContext)
        #expect(received[2].0 == inboundDeparture.tripID)
        #expect(received[2].1 == nil)

        // TripViewModel itself also guards against self-transfer context and produces no badge on stopList.
        let tripData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let details = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: tripData).entry
        let stopIndex = 2
        let stopTime = details.stopTimes[stopIndex]
        let scheduled = try #require(stopTime.arrivalDate)
        let sameTripDeparture = ArrivalDeparture(
            predicted: true,
            predictedArrival: scheduled,
            predictedDeparture: scheduled,
            routeID: "1_100002",
            scheduledArrival: scheduled,
            scheduledDeparture: scheduled,
            serviceDate: details.serviceDate,
            stopID: stopTime.stopID,
            stopSequence: stopIndex,
            tripID: details.tripID
        )
        let selfContext = TransferContext(
            arrivalTime: scheduled,
            fromRouteShortName: "10",
            fromTripHeadsign: "Capitol Hill",
            fromTripID: details.tripID
        )
        let tripVM = TripViewModel(
            application: app,
            tripConvertible: TripConvertible(arrivalDeparture: sameTripDeparture),
            transferContext: selfContext
        )
        tripVM.loadData()
        await tripVM.loadDataTask?.value

        #expect(tripVM.transferContext == nil)
        #expect(tripVM.stopList.rows.allSatisfy { $0.transferFeasibility == nil })
    }
}

