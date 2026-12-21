//
//  ReportProblemModelTests.swift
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

/// Covers `ReportProblemModel` and the `ReportProblemViewController` that
/// hosts it: which sections show, in what order, while loading, after a load,
/// with no departures and after a failure, and what picking the stop or a trip
/// opens.
@Suite(.serialized)
final class ReportProblemModelTests: OBATestCase {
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

    /// An unexpected request fails the load instead of crashing the test process.
    private func makeDataLoader() -> MockDataLoader {
        MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
    }

    private func makeStop() throws -> Stop {
        try #require(Fixtures.loadSomeStops().first)
    }

    private func arrivalsURL(for stop: Stop) -> String {
        "https://api.pugetsound.onebusaway.org/api/where/arrivals-and-departures-for-stop/\(stop.id).json"
    }

    private func makeArrivals(fileName: String) throws -> [ArrivalDeparture] {
        try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: fileName).arrivalsAndDepartures
    }

    /// A presenter with nowhere to draw, so the tests can watch the loading
    /// indicator without putting it on the test host's window.
    private func makeOverlay() -> LoadingOverlayPresenter {
        LoadingOverlayPresenter(containerProvider: { nil }, reduceMotionProvider: { true }, announcer: { _ in })
    }

    private func isFailed(_ model: ReportProblemModel) -> Bool {
        if case .failed = model.state { return true }
        return false
    }

    private nonisolated static func isArrivalsRequest(_ request: URLRequest) -> Bool {
        request.url?.path.contains("arrivals-and-departures-for-stop") ?? false
    }

    // MARK: - Sections

    /// The UIKit list applied nothing until the request finished, under the
    /// loading indicator, and the stop and trips then arrived together.
    @Test @MainActor
    func `Nothing shows while departures load, under the loading indicator`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        dataLoader.mock(URLString: arrivalsURL(for: stop), with: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_10914.json"))
        let overlay = makeOverlay()
        let model = ReportProblemModel(application: app, stop: stop, loadingOverlay: overlay)

        #expect(model.sections.isEmpty, "Nothing shows before the load starts")

        model.load()
        #expect(model.sections.isEmpty)
        #expect(overlay.isPresented)

        await model.loadTask?.value
        #expect(!overlay.isPresented, "The loading indicator goes once the departures arrive")
        #expect(!model.sections.isEmpty)
    }

    @Test @MainActor
    func `Loaded departures put the stop first, then the trips in server order`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let fileName = "arrivals-and-departures_1_29270.json"
        dataLoader.mock(URLString: arrivalsURL(for: stop), with: Fixtures.loadData(file: fileName))
        let expected = try makeArrivals(fileName: fileName)
        try #require(expected.count > 1, "The fixture must have several departures")

        let model = ReportProblemModel(application: app, stop: stop, loadingOverlay: makeOverlay())
        model.load()
        await model.loadTask?.value

        // Compared by ID and bound to locals: a failing #expect that reflects
        // an ArrivalDeparture crashes the test process.
        let shownIDs = model.departures.map(\.id)
        let expectedIDs = expected.map(\.id)
        #expect(model.sections == [.stopProblem, .tripProblem])
        #expect(shownIDs == expectedIDs)
    }

    @Test @MainActor
    func `A stop with no departures shows only the stop section`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        dataLoader.mock(URLString: arrivalsURL(for: stop), with: Fixtures.loadData(file: "arrivals_and_departures_empty.json"))
        let overlay = makeOverlay()

        let model = ReportProblemModel(application: app, stop: stop, loadingOverlay: overlay)
        model.load()
        await model.loadTask?.value

        #expect(model.sections == [.stopProblem])
        let departureCount = model.departures.count
        #expect(departureCount == 0)
        #expect(!overlay.isPresented)
    }

    /// A failed load is not an error screen: the stop can still be reported.
    @Test @MainActor
    func `A failed load still offers the stop`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        let networkError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: networkError) {
            Self.isArrivalsRequest($0)
        })
        let overlay = makeOverlay()

        let model = ReportProblemModel(application: app, stop: stop, loadingOverlay: overlay)
        model.load()
        await model.loadTask?.value

        #expect(isFailed(model))
        #expect(model.sections == [.stopProblem])
        let departureCount = model.departures.count
        #expect(departureCount == 0)
        #expect(!overlay.isPresented, "The loading indicator goes after a failure too")
    }

    /// A request can fail with `URLError.cancelled` though the load's task
    /// wasn't cancelled. That is a failure like any other: without it the
    /// screen stayed blank, with no stop to report.
    @Test @MainActor
    func `A request cancelled below the model fails the load and still offers the stop`() async throws {
        let dataLoader = makeDataLoader()
        let app = createApplication(dataLoader: dataLoader)
        let stop = try makeStop()
        dataLoader.mock(response: MockDataResponse(data: nil, urlResponse: nil, error: URLError(.cancelled)) {
            Self.isArrivalsRequest($0)
        })
        let overlay = makeOverlay()

        let model = ReportProblemModel(application: app, stop: stop, loadingOverlay: overlay)
        model.load()
        await model.loadTask?.value

        #expect(isFailed(model))
        #expect(model.sections == [.stopProblem])
        #expect(!overlay.isPresented)
    }

    @Test @MainActor
    func `The stop row names the stop`() throws {
        let app = createApplication(dataLoader: makeDataLoader())
        let stop = try makeStop()

        let model = ReportProblemModel(application: app, stop: stop, loadingOverlay: makeOverlay())

        #expect(model.stopRowTitle == "Report a problem with the stop at \(stop.name)")
    }

    // MARK: - Picks

    @Test @MainActor
    func `A trip pick hands over the departure that was picked`() throws {
        let app = createApplication(dataLoader: makeDataLoader())
        let model = ReportProblemModel(application: app, stop: try makeStop(), loadingOverlay: makeOverlay())
        let departures = try makeArrivals(fileName: "arrivals-and-departures_1_29270.json")
        try #require(departures.count > 1, "The fixture must have several departures")
        let picked = try #require(departures.last)
        var handedOver: [ArrivalDeparture] = []
        var stopPicks = 0
        model.onSelectDeparture = { handedOver.append($0) }
        model.onSelectStop = { stopPicks += 1 }

        model.select(picked)

        let handedOverIDs = handedOver.map(\.id)
        let pickedID = picked.id
        #expect(handedOverIDs == [pickedID])
        #expect(stopPicks == 0)
    }

    @Test @MainActor
    func `Picking the stop opens the stop problem form`() throws {
        let app = createApplication(dataLoader: makeDataLoader())
        let analytics = try #require(app.analytics as? AnalyticsMock)
        let vc = ReportProblemViewController(application: app, stop: try makeStop())
        let nav = UINavigationController(rootViewController: vc)

        vc.model.selectStop()

        let top = try #require(nav.topViewController)
        #expect(nav.viewControllers.count == 2)
        #expect(String(describing: type(of: top)).contains("StopProblemView"))
        #expect(top.title == "Report a Problem")
        let reportEvents = analytics.reportedEvents.filter { $0.label == AnalyticsLabels.reportProblem }
        #expect(reportEvents.map(\.pageURL) == ["app://localhost/stop-problem"])
        #expect(reportEvents.first?.value as? String == "feedback_stop_problem")
    }

    @Test @MainActor
    func `Picking a trip opens the trip problem form`() throws {
        let app = createApplication(dataLoader: makeDataLoader())
        let analytics = try #require(app.analytics as? AnalyticsMock)
        let vc = ReportProblemViewController(application: app, stop: try makeStop())
        let nav = UINavigationController(rootViewController: vc)
        let departure = try #require(makeArrivals(fileName: "arrivals-and-departures-for-stop-1_10914.json").first)

        vc.model.select(departure)

        let top = try #require(nav.topViewController)
        #expect(nav.viewControllers.count == 2)
        #expect(String(describing: type(of: top)).contains("VehicleProblemView"))
        #expect(top.title == "Report a Problem")
        let reportEvents = analytics.reportedEvents.filter { $0.label == AnalyticsLabels.reportProblem }
        #expect(reportEvents.map(\.pageURL) == ["app://localhost/vehicle-problem"])
        #expect(reportEvents.first?.value as? String == "feedback_trip_problem")
    }
}
