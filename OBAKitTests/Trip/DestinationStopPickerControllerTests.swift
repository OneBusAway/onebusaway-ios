//
//  DestinationStopPickerControllerTests.swift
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

/// Records which `DestinationStopPickerDelegate` callback fired, for asserting
/// on the empty state's share-without-destination path.
private final class PickerDelegateRecorder: DestinationStopPickerDelegate {
    var selectedStopTime: TripStopTime?
    var didSkipDestination = false
    var didCancel = false

    func destinationStopPicker(
        _ controller: DestinationStopPickerController,
        didSelectStop stopTime: TripStopTime
    ) {
        selectedStopTime = stopTime
    }

    func destinationStopPickerDidSkipDestination(_ controller: DestinationStopPickerController) {
        didSkipDestination = true
    }

    func destinationStopPickerDidCancel(_ controller: DestinationStopPickerController) {
        didCancel = true
    }
}

@Suite(.serialized)
final class DestinationStopPickerControllerTests: OBATestCase {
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

    private func makeArrivalDeparture() throws -> ArrivalDeparture {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        return try #require(stopArrivals.arrivalsAndDepartures.first)
    }

    /// Builds a trip stop list that honors the fixture arrival's `stopSequence`
    /// of 3: the controller locates the boarding stop by sequence index, so it
    /// must sit at index 3, preceded by three placeholder stops.
    private func stopIDsWithBoarding(_ boardingStopID: String, forward: [String]) -> [String] {
        ["1_before_1", "1_before_2", "1_before_3", boardingStopID] + forward
    }

    /// Returns a minimal `RESTAPIResponse<TripDetails>` JSON payload.
    /// `stopIDs` maps directly to `schedule.stopTimes`; every stop except those in
    /// `unreferencedStopIDs` is included in `references`.
    private func makeTripDetailsData(
        stopIDs: [String],
        unreferencedStopIDs: Set<String> = [],
        tripID: String = "1_40984902",
        stopNames: [StopID: String] = [:]
    ) throws -> Data {
        let stopTimes: [[String: Any]] = stopIDs.enumerated().map { idx, id in
            ["stopId": id,
             "arrivalTime": 58862 + idx * 120,
             "departureTime": 58862 + idx * 120,
             "distanceAlongTrip": Double(idx) * 300.0,
             "stopHeadsign": ""]
        }
        let stops: [[String: Any]] = stopIDs.filter { !unreferencedStopIDs.contains($0) }.map { id in
            ["id": id, "lat": 47.656, "lon": -122.312, "name": stopNames[id] ?? "Stop \(id)",
             "code": id, "locationType": 0, "routeIds": [] as [String], "direction": "N"]
        }
        let trip: [String: Any] = [
            "id": tripID, "routeId": "1_100447", "routeShortName": "",
            "serviceId": "1_s", "shapeId": "", "timeZone": "",
            "tripHeadsign": "Test Destination", "tripShortName": "",
            "blockId": "1_b", "directionId": "1"
        ]
        let payload: [String: Any] = [
            "currentTime": 1_700_000_000_000, "text": "OK", "code": 200, "version": 2,
            "data": [
                "references": [
                    "agencies": [] as [[String: Any]],
                    "situations": [] as [[String: Any]],
                    "routes": [] as [[String: Any]],
                    "trips": [trip],
                    "stops": stops
                ],
                "entry": [
                    "tripId": tripID,
                    "serviceDate": 1_541_055_600_000,
                    "situationIds": [] as [String],
                    "schedule": [
                        "timeZone": "America/Los_Angeles",
                        "stopTimes": stopTimes
                    ]
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    /// Registers the stubs every test needs regardless of scenario. Kept separate from
    /// `createApplication` so `replaceMappedResponses`-based tests can re-register them
    /// atomically alongside their scenario-specific trip-details mock.
    private func registerBaseStubs(on dataLoader: MockDataLoader) {
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        let emptySurveys = Data(#"{"surveys":[]}"#.utf8)
        dataLoader.mock(data: emptySurveys) { $0.url?.path.contains("/surveys.json") ?? false }
    }

    /// The network-error tests pass `.disabled`: they are about the error state, and
    /// `.standard` retries the failed request with up to a second of backoff first,
    /// which a slow runner can stretch past `poll`'s 2 second timeout.
    private func createApplication(dataLoader: MockDataLoader, retryPolicy: RetryPolicy = .standard) -> Application {
        registerBaseStubs(on: dataLoader)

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
            fixedRegionName: Fixtures.pugetSoundRegion.name,
            retryPolicy: retryPolicy
        )

        return Application(config: config)
    }

    private func makeModel(app: Application, arrivalDeparture: ArrivalDeparture, allowsSkippingDestination: Bool = true) -> DestinationStopPickerModel {
        DestinationStopPickerModel(application: app, arrivalDeparture: arrivalDeparture, allowsSkippingDestination: allowsSkippingDestination)
    }

    private func mockTripDetails(_ data: Data, on dataLoader: MockDataLoader) {
        dataLoader.mock(data: data) { $0.url?.path.contains("/api/where/trip-details") ?? false }
    }

    private func mockOffline(on dataLoader: MockDataLoader) {
        let networkError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet,
                                   userInfo: [NSLocalizedDescriptionKey: "The Internet connection appears to be offline."])
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: networkError) {
            $0.url?.path.contains("/api/where/trip-details") ?? false
        })
    }

    /// The stop IDs on offer, or `nil` outside `.data`.
    private func offeredStopIDs(_ model: DestinationStopPickerModel) -> [StopID]? {
        guard case .data(let stopTimes) = model.state else { return nil }
        return stopTimes.map(\.stopID)
    }

    private func isEmptyState(_ model: DestinationStopPickerModel) -> Bool {
        if case .empty = model.state { return true }
        return false
    }

    /// The error's message, or `nil` outside `.error`.
    private func errorMessage(_ model: DestinationStopPickerModel) -> String? {
        guard case .error(let error) = model.state else { return nil }
        return error.localizedDescription
    }

    // MARK: - Loading

    /// When the trip has stops after the boarding stop, the picker offers
    /// exactly those, in trip order.
    @Test @MainActor
    func `Successful load offers only the stops after the boarding stop`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()  // stopID = "1_10914"

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: ["1_10915", "1_10916"])), on: dataLoader)
        let model = makeModel(app: createApplication(dataLoader: dataLoader), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.offeredStopIDs(model) != nil }, "picker never entered the data state")

        #expect(offeredStopIDs(model) == ["1_10915", "1_10916"])
    }

    @Test @MainActor
    func `Destination search keeps repeated visits and excludes boarding and earlier stops`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()
        let dataLoader = MockDataLoader(testName: name)
        let stopIDs = stopIDsWithBoarding(arrivalDeparture.stopID, forward: ["1_10915", "1_10916", "1_10915"])
        let names = ["1_10915": "Café Square", "1_10916": "Central Library"]
        mockTripDetails(try makeTripDetailsData(stopIDs: stopIDs, stopNames: names), on: dataLoader)
        let controller = DestinationStopPickerController(application: createApplication(dataLoader: dataLoader), arrivalDeparture: arrivalDeparture)
        let recorder = PickerDelegateRecorder()
        controller.delegate = recorder
        controller.loadViewIfNeeded()

        await poll(until: { self.offeredStopIDs(controller.model) != nil }, "picker never entered the data state")
        guard case .data(let stopTimes) = controller.model.state else {
            Issue.record("The trip did not load any destination stops")
            return
        }
        let nameMatches = controller.model.matchingStops(in: stopTimes, query: " cafe ")
        let codeMatches = controller.model.matchingStops(in: stopTimes, query: "#1_10915")
        #expect(nameMatches == codeMatches)
        #expect(nameMatches.map(\.stopID) == ["1_10915", "1_10915"])
        #expect(nameMatches.first?.arrivalDate != nameMatches.last?.arrivalDate)
        #expect(controller.model.matchingStops(in: stopTimes, query: arrivalDeparture.stopID).isEmpty)
        #expect(controller.model.matchingStops(in: stopTimes, query: " ").count == 3)

        let selected = try #require(nameMatches.last)
        controller.model.select(selected)
        #expect(recorder.selectedStopTime === selected)
    }

    /// Picking a stop must reach the delegate with that stop time: the
    /// feature's primary selection path, through the controller that owns the
    /// model.
    @Test @MainActor
    func `Selecting a stop notifies the delegate with that stop time`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()  // stopID = "1_10914"

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: ["1_10915", "1_10916"])), on: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let controller = DestinationStopPickerController(application: app, arrivalDeparture: arrivalDeparture)
        let recorder = PickerDelegateRecorder()
        controller.delegate = recorder
        controller.loadViewIfNeeded()

        await poll(until: { self.offeredStopIDs(controller.model) != nil }, "picker never entered the data state")
        guard case .data(let stopTimes) = controller.model.state else { return }
        controller.model.select(try #require(stopTimes.first))

        #expect(recorder.selectedStopTime?.stopID == "1_10915", "Delegate must receive the picked stop time")
        #expect(!recorder.didSkipDestination)
        #expect(!recorder.didCancel)
    }

    /// When the boarding stop is the last stop on the trip there is nothing to
    /// offer, and the empty state offers a destination-less share instead, so
    /// it isn't a dead end.
    @Test @MainActor
    func `Boarding at the last stop gives the empty state, which offers a destination-less share`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: [])), on: dataLoader)
        let model = makeModel(app: createApplication(dataLoader: dataLoader), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.isEmptyState(model) }, "picker never entered the empty state")

        #expect(model.offersShareFromEmptyState, "Empty state must offer a destination-less share instead of dead-ending")
    }

    /// The empty state's share button must notify the delegate through the
    /// destination-less path, not the stop-selection or cancel paths.
    @Test @MainActor
    func `Empty state share notifies the delegate to share without a destination`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: [])), on: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let controller = DestinationStopPickerController(application: app, arrivalDeparture: arrivalDeparture)
        let recorder = PickerDelegateRecorder()
        controller.delegate = recorder
        controller.loadViewIfNeeded()

        await poll(until: { self.isEmptyState(controller.model) }, "picker never entered the empty state")
        controller.model.skipDestination()

        #expect(recorder.didSkipDestination)
        #expect(recorder.selectedStopTime == nil)
        #expect(!recorder.didCancel)
    }

    /// When the stop at the arrival's `stopSequence` isn't the boarding stop, the
    /// picker must fail to an error — not silently show all stops, which would
    /// let a user generate a link with a behind-them destination.
    @Test @MainActor
    func `Missing boarding stop fails to an error instead of showing all stops`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()  // stopID = "1_10914", stopSequence = 3

        let dataLoader = MockDataLoader(testName: name)
        // Index 3 exists but holds a different stop — the in-bounds mismatch case.
        mockTripDetails(try makeTripDetailsData(stopIDs: ["1_other_a", "1_other_b", "1_other_c", "1_other_d", "1_other_e"]), on: dataLoader)
        let model = makeModel(app: createApplication(dataLoader: dataLoader), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.errorMessage(model) != nil }, "picker never entered the error state")

        #expect(errorMessage(model) == "Couldn't determine your boarding point on this trip.")
    }

    /// A stop list shorter than the arrival's `stopSequence` must fail closed to
    /// an error — the out-of-bounds direction of the boarding-point guard. The
    /// boarding stop's ID is present in the list, so an ID search would have
    /// (wrongly) succeeded here.
    @Test @MainActor
    func `Stop list shorter than the boarding sequence fails to an error`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()  // stopID = "1_10914", stopSequence = 3

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(stopIDs: ["1_x", arrivalDeparture.stopID]), on: dataLoader)
        let model = makeModel(app: createApplication(dataLoader: dataLoader), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.errorMessage(model) != nil }, "picker never entered the error state")

        #expect(errorMessage(model) == "Couldn't determine your boarding point on this trip.")
    }

    /// On a loop trip the boarding stop's ID appears more than once in the stop
    /// list. The picker must anchor on `stopSequence` — matching the first
    /// ID occurrence would offer stops the rider has already passed.
    @Test @MainActor
    func `Loop trip anchors on stopSequence, not the first matching stop ID`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()  // stopID = "1_10914", stopSequence = 3
        let boarding = arrivalDeparture.stopID

        let dataLoader = MockDataLoader(testName: name)
        // The boarding stop ID also appears at index 1; the real boarding point is index 3.
        mockTripDetails(try makeTripDetailsData(stopIDs: ["1_x", boarding, "1_y", boarding, "1_z"]), on: dataLoader)
        let model = makeModel(app: createApplication(dataLoader: dataLoader), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.offeredStopIDs(model) != nil }, "picker never entered the data state")

        #expect(offeredStopIDs(model) == ["1_z"], "Only the stop after the rider's actual boarding point may be offered")
    }

    /// A stop time whose stop isn't in the response's references has no name to
    /// show, so it is left out; a trip whose remaining stops are all like that
    /// is the empty state, not a list of blank rows.
    @Test @MainActor
    func `Stops without a resolved reference are left out`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()  // stopID = "1_10914"

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(
            stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: ["1_10915", "1_gone", "1_10916"]),
            unreferencedStopIDs: ["1_gone"]
        ), on: dataLoader)
        let model = makeModel(app: createApplication(dataLoader: dataLoader), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.offeredStopIDs(model) != nil }, "picker never entered the data state")

        #expect(offeredStopIDs(model) == ["1_10915", "1_10916"])

        let onlyUnresolved = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(
            stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: ["1_gone"]),
            unreferencedStopIDs: ["1_gone"]
        ), on: onlyUnresolved)
        let emptyModel = makeModel(app: createApplication(dataLoader: onlyUnresolved), arrivalDeparture: arrivalDeparture)

        emptyModel.load()
        await poll(until: { self.isEmptyState(emptyModel) }, "picker never entered the empty state")

        #expect(isEmptyState(emptyModel))
    }

    /// A network error moves to `.error`, whose view offers Try Again.
    @Test @MainActor
    func `Network error gives the error state with the classified message`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        mockOffline(on: dataLoader)
        let model = makeModel(app: createApplication(dataLoader: dataLoader, retryPolicy: .disabled), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.errorMessage(model) != nil }, "picker never entered the error state")

        // `ErrorClassifier` maps NSURLErrorNotConnectedToInternet to
        // `APIError.networkFailure`, whose message is the underlying error's
        // localizedDescription when no failing URL is attached.
        #expect(errorMessage(model) == "The Internet connection appears to be offline.")
    }

    /// A request can fail with `URLError.cancelled` though the load's task
    /// wasn't cancelled. That is a failure with Try Again, not a spinner that
    /// never ends.
    @Test @MainActor
    func `A request cancelled below the model gives the error state`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) {
            $0.url?.path.contains("/api/where/trip-details") ?? false
        })
        let model = makeModel(app: createApplication(dataLoader: dataLoader, retryPolicy: .disabled), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.errorMessage(model) != nil }, "picker stayed loading after a stray cancellation")
    }

    /// Try Again must actually reload: after swapping the failing mock for a
    /// good payload, a retry lands the picker in `.data`.
    @Test @MainActor
    func `Retry reloads and recovers once the network succeeds`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()  // stopID = "1_10914"

        let dataLoader = MockDataLoader(testName: name)
        mockOffline(on: dataLoader)
        let model = makeModel(app: createApplication(dataLoader: dataLoader, retryPolicy: .disabled), arrivalDeparture: arrivalDeparture)

        model.load()
        await poll(until: { self.errorMessage(model) != nil }, "picker never entered the error state")

        let successData = try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: ["1_10915"]))
        dataLoader.replaceMappedResponses { loader in
            self.registerBaseStubs(on: loader)
            loader.mock(data: successData) { $0.url?.path.contains("/api/where/trip-details") ?? false }
        }
        model.retry()

        await poll(until: { self.offeredStopIDs(model) != nil }, "retry never reloaded the stop list")
        #expect(offeredStopIDs(model) == ["1_10915"], "Retry should reload and show the forward stops")
    }

    /// A retry cancels the load before it. That load's cancellation must not
    /// land as an error over the newer load's list.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `A load replaced by a retry never reports its cancellation`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(hangs: { $0.url?.path.contains("/api/where/trip-details") ?? false })
        let model = makeModel(app: createApplication(dataLoader: dataLoader, retryPolicy: .disabled), arrivalDeparture: arrivalDeparture)
        var errors: [String] = []
        model.onStateChange = { [weak model] in
            if let model, let message = self.errorMessage(model) { errors.append(message) }
        }

        model.load()
        await poll(
            until: { dataLoader.recordedRequests.contains { $0.url?.path.contains("/api/where/trip-details") ?? false } },
            "the first load never asked for the trip"
        )

        let successData = try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: ["1_10915"]))
        dataLoader.replaceMappedResponses { loader in
            self.registerBaseStubs(on: loader)
            loader.mock(data: successData) { $0.url?.path.contains("/api/where/trip-details") ?? false }
        }
        model.retry()

        await poll(until: { self.offeredStopIDs(model) != nil }, "retry never loaded the stop list")
        // The cancelled load finishes on its own schedule; give it time to land.
        try await Task.sleep(for: .milliseconds(300))

        #expect(errors.isEmpty, "The cancelled load reported: \(errors)")
        #expect(offeredStopIDs(model) == ["1_10915"])
    }

    // MARK: - Error State Share Escape

    /// A failed fetch used to leave only Try Again and Cancel. The destination is
    /// optional, so the error state also offers the destination-less share the
    /// empty state does, from the navigation bar, beside the view's Try Again.
    ///
    /// The bar carries the short title while the empty state's body button keeps
    /// the long one. The bar shares its width with the title and Cancel, where
    /// the full phrase does not fit. The accessibility label still speaks the
    /// full phrase, which is why shortening it is safe.
    @Test @MainActor
    func `Error state offers a share escape without giving up retry`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        mockOffline(on: dataLoader)
        let app = createApplication(dataLoader: dataLoader, retryPolicy: .disabled)

        let controller = DestinationStopPickerController(application: app, arrivalDeparture: arrivalDeparture)
        let recorder = PickerDelegateRecorder()
        controller.delegate = recorder
        controller.loadViewIfNeeded()

        await poll(
            until: { controller.navigationItem.rightBarButtonItem != nil },
            "picker never offered the error state's share escape"
        )

        #expect(errorMessage(controller.model) != nil, "The escape belongs to the error state, whose view keeps Try Again")
        let shareItem = try #require(controller.navigationItem.rightBarButtonItem)
        #expect(shareItem.title == "Share Anyway")
        #expect(shareItem.accessibilityLabel == "Share trip without a destination stop")
        // Voice Control matches the spoken phrase against these, not the label. The
        // visible title and the label deliberately differ, so both have to be here
        // or "Tap Share Anyway" matches nothing.
        #expect(shareItem.accessibilityUserInputLabels == [
            "Share Anyway",
            "Share Without Destination"
        ])

        let target = try #require(shareItem.target as? NSObject)
        let action = try #require(shareItem.action)
        _ = target.perform(action)

        #expect(recorder.didSkipDestination, "The escape shares without a destination")
        #expect(recorder.selectedStopTime == nil)
        #expect(!recorder.didCancel)
    }

    /// The escape belongs to the dead-end state only: while the list is still
    /// coming there is nothing to escape from, and once stops are on screen the
    /// user should be picking one.
    @Test @MainActor
    func `Share escape is absent while loading and once stops are on screen`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: ["1_10915", "1_10916"])), on: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let controller = DestinationStopPickerController(application: app, arrivalDeparture: arrivalDeparture)
        controller.loadViewIfNeeded()

        #expect(controller.navigationItem.rightBarButtonItem == nil, "Nothing to escape from while the list is still loading")

        await poll(until: { self.offeredStopIDs(controller.model) != nil }, "picker never entered the data state")

        #expect(
            controller.navigationItem.rightBarButtonItem == nil,
            "With stops on screen the user should be picking one, not escaping"
        )
    }

    /// `.empty` already offers the destination-less share as its body button, so
    /// it deliberately does not also get the navigation bar escape — the identical
    /// control twice on one screen reads as a bug.
    @Test @MainActor
    func `Empty state keeps one share button and gains no duplicate in the navigation bar`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: [])), on: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let controller = DestinationStopPickerController(application: app, arrivalDeparture: arrivalDeparture)
        controller.loadViewIfNeeded()

        await poll(until: { self.isEmptyState(controller.model) }, "picker never entered the empty state")

        #expect(controller.model.offersShareFromEmptyState)
        #expect(
            controller.navigationItem.rightBarButtonItem == nil,
            "The empty state's body button is the only share escape it needs"
        )
    }

    // MARK: - Bookmark Mode (#1080)

    /// Bookmarking with a destination can't proceed without one, so the picker
    /// must not offer a share-without-destination button when the trip has no
    /// stops left. Cancel remains the way out.
    @Test @MainActor
    func `Without skipping the empty state offers no share button`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        mockTripDetails(try makeTripDetailsData(stopIDs: stopIDsWithBoarding(arrivalDeparture.stopID, forward: [])), on: dataLoader)
        let app = createApplication(dataLoader: dataLoader)

        let controller = DestinationStopPickerController(application: app, arrivalDeparture: arrivalDeparture, allowsSkippingDestination: false)
        controller.loadViewIfNeeded()

        await poll(until: { self.isEmptyState(controller.model) }, "picker never entered the empty state")

        #expect(!controller.model.offersShareFromEmptyState)
        #expect(controller.navigationItem.rightBarButtonItem == nil)
        #expect(controller.navigationItem.leftBarButtonItem != nil, "Cancel stays available")
    }

    @Test @MainActor
    func `Without skipping the error state keeps retry but offers no share escape`() async throws {
        let arrivalDeparture = try makeArrivalDeparture()

        let dataLoader = MockDataLoader(testName: name)
        mockOffline(on: dataLoader)
        let app = createApplication(dataLoader: dataLoader, retryPolicy: .disabled)

        let controller = DestinationStopPickerController(application: app, arrivalDeparture: arrivalDeparture, allowsSkippingDestination: false)
        controller.loadViewIfNeeded()

        await poll(until: { self.errorMessage(controller.model) != nil }, "picker never entered the error state")

        #expect(controller.navigationItem.rightBarButtonItem == nil)
    }
}
