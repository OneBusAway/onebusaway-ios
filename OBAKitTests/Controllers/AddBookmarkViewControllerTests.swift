//
//  AddBookmarkViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Records the delegate calls `AddBookmarkViewController` makes.
private final class RecordingBookmarkEditorDelegate: NSObject, BookmarkEditorDelegate {
    private(set) var cancelledControllers: [UIViewController] = []

    func bookmarkEditorCancelled(_ viewController: UIViewController) {
        cancelledControllers.append(viewController)
    }

    func bookmarkEditor(_ viewController: UIViewController, editedBookmark bookmark: Bookmark, isNewBookmark: Bool) {}
}

/// Covers `AddBookmarkModel` and the `AddBookmarkViewController` that hosts it:
/// the `preloadedArrivals` short-circuit, the trips on offer, and what a pick
/// pushes. Keeps #2160's fixes pinned: no force unwrap of a trip's departure,
/// and no closure that keeps the controller alive.
@Suite(.serialized)
final class AddBookmarkViewControllerTests: OBATestCase {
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
        stubRegions(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.pugetSoundRegion.OBABaseURL)
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)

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

    /// An unexpected request fails the load instead of crashing the test
    /// process, so a broken short-circuit shows up as a failed expectation.
    private func makeDataLoader() -> MockDataLoader {
        MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
    }

    private func makeStop() throws -> Stop {
        try Fixtures.loadSomeStops().first!
    }

    private func makeArrivalDeparture() throws -> ArrivalDeparture {
        try #require(makeArrivals(fileName: "arrivals-and-departures-for-stop-1_10914.json").first)
    }

    private func makeArrivals(fileName: String) throws -> [ArrivalDeparture] {
        try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fileName).arrivalsAndDepartures
    }

    private nonisolated static func isArrivalsRequest(_ request: URLRequest) -> Bool {
        request.url?.path.contains("arrivals-and-departures-for-stop") ?? false
    }

    /// Returns the count of recorded requests whose path identifies the
    /// `arrivals-and-departures-for-stop` REST endpoint.
    private func arrivalsRequestCount(_ dataLoader: MockDataLoader) -> Int {
        dataLoader.recordedRequestURLs
            .filter { $0.path.contains("arrivals-and-departures-for-stop") }
            .count
    }

    private func isFailed(_ model: AddBookmarkModel) -> Bool {
        if case .failed = model.state { return true }
        return false
    }

    // MARK: - Preloaded short-circuit

    @Test @MainActor
    func `Load with preloaded arrivals offers them without network fetch`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let preloaded = [try makeArrivalDeparture()]

        // Intentionally do NOT stub the arrivals endpoint: a request the
        // short-circuit should have skipped fails the load.
        let model = AddBookmarkModel(application: app, stop: stop, preloadedArrivals: preloaded)

        dataLoader.resetRecordedRequestURLs()
        model.load()
        await model.loadTask?.value

        let choices = try #require(model.tripChoices)
        #expect(choices.map(\.arrivalDeparture.tripID) == preloaded.map(\.tripID))
        #expect(self.arrivalsRequestCount(dataLoader) == 0)
    }

    // MARK: - Fallback to API

    @Test @MainActor
    func `Load without preloaded arrivals fetches from API`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()

        let arrivalsURL = "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/\(stop.id).json"
        dataLoader.mock(
            URLString: arrivalsURL,
            with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json")
        )

        let model = AddBookmarkModel(application: app, stop: stop, preloadedArrivals: nil)

        dataLoader.resetRecordedRequestURLs()
        model.load()
        await model.loadTask?.value

        let choices = try #require(model.tripChoices)
        #expect(!choices.isEmpty)
        #expect(self.arrivalsRequestCount(dataLoader) == 1)
    }

    /// The fetch failing still leaves the stop to bookmark: the trip section
    /// explains why there are no trips, as an empty fetch does, rather than
    /// the screen turning into an error.
    @Test @MainActor
    func `A failed fetch shows the trips unavailable row`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()

        let networkError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: networkError) {
            Self.isArrivalsRequest($0)
        })

        let model = AddBookmarkModel(application: app, stop: stop, preloadedArrivals: nil)
        #expect(model.tripChoices?.count == nil, "Nothing shows until the load finishes")

        model.load()
        await model.loadTask?.value

        #expect(isFailed(model))
        #expect(model.tripChoices?.isEmpty == true)
        #expect(model.showsTripUnavailable)
    }

    /// A request can fail with `URLError.cancelled` though the load's task
    /// wasn't cancelled. That is a failure like any other: the stop can still
    /// be bookmarked, rather than the screen staying blank.
    @Test @MainActor
    func `A request cancelled below the model fails the load and still offers the stop`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) {
            Self.isArrivalsRequest($0)
        })

        let model = AddBookmarkModel(application: app, stop: stop, preloadedArrivals: nil)
        model.load()
        await model.loadTask?.value

        #expect(isFailed(model))
        #expect(model.tripChoices?.isEmpty == true)
        #expect(model.showsTripUnavailable)
    }

    // MARK: - Trip choices

    @Test @MainActor
    func `Trip choices skip missing or empty grouped arrivals without crashing`() throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let arrDep = try makeArrivalDeparture()
        let validKey = TripBookmarkKey(arrivalDeparture: arrDep)
        let missingKey = TripBookmarkKey(stopID: stop.id, routeShortName: "99", routeID: "1_99", tripHeadsign: "Missing")
        let emptyKey = TripBookmarkKey(stopID: stop.id, routeShortName: "88", routeID: "1_88", tripHeadsign: "Empty")

        let grouped: [TripBookmarkKey: [ArrivalDeparture]] = [
            emptyKey: [],
            validKey: [arrDep]
        ]
        let choices = AddBookmarkModel.tripChoices(for: [missingKey, emptyKey, validKey], groupedElements: grouped)

        #expect(choices.count == 1)
        let choice = try #require(choices.first)
        #expect(choice.title == validKey.routeAndHeadsign)

        // Only the unusable keys: nothing to offer, so the unavailable row shows.
        #expect(AddBookmarkModel.tripChoices(for: [missingKey, emptyKey], groupedElements: grouped).isEmpty)

        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [arrDep], delegate: nil)
        let nav = UINavigationController(rootViewController: vc)
        vc.model.select(choice)

        #expect(nav.topViewController is EditBookmarkViewController)
    }

    /// One row per route and headsign, each opening the editor on that trip's
    /// earliest departure. The arrivals go in latest first, so taking the
    /// group's first element unsorted would pick the wrong one.
    @Test @MainActor
    func `Trip choices group departures by route and headsign and keep the earliest`() throws {
        let arrivals = try makeArrivals(fileName: "arrivals-and-departures_1_29270.json")
        let grouped = arrivals.tripKeyGroupedElements
        try #require(grouped.values.contains { $0.count > 1 }, "The fixture must have a route with several departures")

        let choices = AddBookmarkModel.tripChoices(for: Array(arrivals.reversed()))

        #expect(Set(choices.map(\.key)) == Set(grouped.keys))
        #expect(choices.count == grouped.count)
        for choice in choices {
            let earliest = try #require(grouped[choice.key]?.map(\.arrivalDepartureDate).min())
            #expect(choice.arrivalDeparture.arrivalDepartureDate == earliest, "\(choice.title)")
            #expect(TripBookmarkKey(arrivalDeparture: choice.arrivalDeparture) == choice.key)
        }
    }

    @Test @MainActor
    func `Trip section offers a selectable choice from arrivals data`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let arrDep = try makeArrivalDeparture()

        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [arrDep], delegate: nil)
        let nav = UINavigationController(rootViewController: vc)
        vc.loadViewIfNeeded()
        await vc.model.loadTask?.value

        let choices = try #require(vc.model.tripChoices)
        #expect(choices.count == 1)
        #expect(!vc.model.showsTripUnavailable)

        vc.model.select(try #require(choices.first))

        #expect(nav.topViewController is EditBookmarkViewController)
    }

    @Test @MainActor
    func `Trip section shows the unavailable row when arrivals are empty`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [], delegate: nil)

        #expect(vc.model.tripChoices?.count == nil, "Nothing shows before the view loads")
        #expect(!vc.model.showsTripUnavailable)

        dataLoader.resetRecordedRequestURLs()
        vc.loadViewIfNeeded()
        await vc.model.loadTask?.value

        #expect(vc.model.tripChoices?.isEmpty == true)
        #expect(vc.model.showsTripUnavailable)
        #expect(self.arrivalsRequestCount(dataLoader) == 0, "An empty preloaded list still skips the fetch")
    }

    // MARK: - Stop row and Cancel

    @Test @MainActor
    func `Picking the stop pushes the stop bookmark editor`() throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()

        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [], delegate: nil)
        let nav = UINavigationController(rootViewController: vc)

        #expect(vc.title == Strings.addBookmark)
        #expect(vc.model.stopTitle == Formatters.formattedTitle(stop: stop))

        vc.model.selectStop()

        #expect(nav.topViewController is EditBookmarkViewController)
        #expect(nav.viewControllers.count == 2)
    }

    @Test @MainActor
    func `Cancel tells the delegate`() throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let delegate = RecordingBookmarkEditorDelegate()

        let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [], delegate: delegate)
        let cancel = try #require(vc.navigationItem.leftBarButtonItem)
        let action = try #require(cancel.action)
        #expect(UIApplication.shared.sendAction(action, to: cancel.target, from: cancel, for: nil))

        #expect(delegate.cancelledControllers.count == 1)
        #expect(delegate.cancelledControllers.first === vc)
    }

    // MARK: - Lifetimes (#2160)

    @Test @MainActor
    func `Selection closures capture the controller weakly`() throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let arrDep = try makeArrivalDeparture()

        weak var weakVC: AddBookmarkViewController?
        let model: AddBookmarkModel = autoreleasepool {
            let vc = AddBookmarkViewController(application: app, stop: stop, preloadedArrivals: [arrDep], delegate: nil)
            weakVC = vc
            return vc.model
        }

        withExtendedLifetime(model) {
            #expect(model.onSelectStop != nil)
            #expect(model.onSelectTrip != nil)
            #expect(weakVC == nil)
        }

        // With the controller gone, a late pick does nothing rather than crash.
        model.selectStop()
        model.onSelectTrip?(arrDep)
    }

    /// A rider who cancels while the departures are still loading frees the
    /// screen, and the request is cancelled with it.
    @Test(.timeLimit(.minutes(1))) @MainActor
    func `An in-flight fetch does not keep the model alive`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        dataLoader.mock(hangs: { Self.isArrivalsRequest($0) })

        weak var weakModel: AddBookmarkModel?
        var loadTask: Task<Void, Never>?
        do {
            let model = AddBookmarkModel(application: app, stop: stop, preloadedArrivals: nil)
            weakModel = model
            model.load()
            loadTask = model.loadTask
            await poll(until: { self.arrivalsRequestCount(dataLoader) == 1 }, "the fetch never started")
            withExtendedLifetime(model) {}
        }

        #expect(weakModel === nil)
        // Returns only because the model's deinit cancelled the hung request.
        await loadTask?.value
    }
}
