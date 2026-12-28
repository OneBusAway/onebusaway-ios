//
//  StationSiblingsTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// The stop page's "Also at this station" card: the stop's `parent`, the search
/// for the station's other stops, the card, and opening one of them.
///
/// `stops_for_location_westlake_station.json` is live Puget Sound data: both
/// Westlake platforms (`40_C03`), a Symphony platform (`40_C05`) and three bus
/// stops outside any station.
@MainActor
@Suite(.serialized)
final class StationSiblingsTests: OBATestCase {

    private static let fixture = "stops_for_location_westlake_station.json"
    private static let arrivalsFixture = "arrivals_and_departures_for_stop_1_10020.json"
    private static let arrivalsStopID = "1_10020"

    private var queue: OperationQueue!
    private var window: UIWindow?

    override init() async throws {
        try await super.init()
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
        window?.isHidden = true
    }

    // MARK: - Helpers

    nonisolated private static func isStopsSearch(_ request: URLRequest) -> Bool {
        request.url?.path.hasSuffix("/api/where/stops-for-location.json") ?? false
    }

    private func stubSearch(_ dataLoader: MockDataLoader) {
        dataLoader.mock(data: Fixtures.loadData(file: Self.fixture)) { Self.isStopsSearch($0) }
    }

    private func searchCount(_ dataLoader: MockDataLoader) -> Int {
        dataLoader.recordedRequestURLs.filter { $0.path.hasSuffix("/api/where/stops-for-location.json") }.count
    }

    /// The fixture's stops, decoded the way the loader receives them, routes included.
    private func fixtureStops() async throws -> [Stop] {
        let dataLoader = MockDataLoader(testName: name)
        stubSearch(dataLoader)
        let service = buildRESTService(dataLoader: dataLoader)
        return try await service.getStops(region: StationPlatforms.searchRegion(around: Stop(id: "x", name: "x"))).list
    }

    private func fixtureStop(_ id: StopID) async throws -> Stop {
        let stops = try await fixtureStops()
        return try #require(stops.first { $0.id == id })
    }

    private func makeLoader() -> (StopStationSiblingsLoader, SendableBox<[[StopID]]>) {
        let reports = SendableBox<[[StopID]]>([])
        let loader = StopStationSiblingsLoader { stops in
            reports.value.append(stops.map(\.id))
        }
        return (loader, reports)
    }

    private func stop(_ id: StopID, name: String, direction: String? = nil, parent: StopID?, type: StopLocationType = .stop) -> Stop {
        Stop(id: id, name: name, direction: direction, locationType: type, parentStationID: parent)
    }

    // MARK: - The stop's station

    @Test func `A platform decodes its station, and a blank parent decodes as no station`() async throws {
        let stops = try await fixtureStops()
        #expect(stops.first { $0.id == "40_1108" }?.parentStationID == "40_C03")
        #expect(stops.first { $0.id == "40_565" }?.parentStationID == "40_C05")
        #expect(stops.first { $0.id == "1_1040" }?.parentStationID == nil)
    }

    @Test func `A saved stop keeps its station, and one outside a station saves no parent`() async throws {
        let platform = try await fixtureStop("40_1108")
        let decoded = try JSONDecoder().decode(Stop.self, from: JSONEncoder().encode(platform))
        #expect(decoded.parentStationID == "40_C03")
        let roundTripped = decoded == platform
        #expect(roundTripped)

        let busStop = try await fixtureStop("1_1040")
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(busStop)) as? [String: Any])
        #expect(json["parent"] == nil)
    }

    @Test func `Two stops that differ only in their station are not equal`() {
        let bay = stop("a", name: "Bay", parent: "P")
        let otherStation = bay == stop("a", name: "Bay", parent: "Q")
        let noStation = bay == stop("a", name: "Bay", parent: nil)
        let sameStation = bay == stop("a", name: "Bay", parent: "P")
        let sameHash = bay.hash == stop("a", name: "Bay", parent: "P").hash
        #expect(!otherStation)
        #expect(!noStation)
        #expect(sameStation)
        #expect(sameHash)
    }

    // MARK: - Which stops are siblings

    @Test func `Siblings are the other stops of the station, not other stations or plain stops`() async throws {
        let stops = try await fixtureStops()
        let southbound = try #require(stops.first { $0.id == "40_1108" })
        #expect(StationPlatforms.matching(stops, around: southbound).map(\.id) == ["40_1121"])

        let busStop = try #require(stops.first { $0.id == "1_1040" })
        #expect(StationPlatforms.matching(stops, around: busStop).isEmpty)
    }

    @Test func `Platform lookup queries once for a platform and skips a standalone stop`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubSearch(dataLoader)
        let service = buildRESTService(dataLoader: dataLoader)
        let platform = try await fixtureStop("40_1108")
        let standalone = try await fixtureStop("1_1040")

        #expect(try await StationPlatforms.load(around: standalone, using: service).isEmpty)
        #expect(searchCount(dataLoader) == 0)
        #expect(try await StationPlatforms.load(around: platform, using: service).map(\.id) == ["40_1121"])
        #expect(searchCount(dataLoader) == 1)
    }

    @Test func `Entrances and repeats are left out, and siblings sort by name and then direction`() {
        let me = stop("me", name: "Bay 1", parent: "P")
        let stops = [
            stop("bay10", name: "Bay 10", direction: "S", parent: "P"),
            stop("bay2s", name: "Bay 2", direction: "S", parent: "P"),
            stop("entrance", name: "Bay 2", parent: "P", type: .stationEntrance),
            me,
            stop("bay2n", name: "Bay 2", direction: "N", parent: "P"),
            stop("bay2n", name: "Bay 2", direction: "N", parent: "P")
        ]
        #expect(StationPlatforms.matching(stops, around: me).map(\.id) == ["bay2n", "bay2s", "bay10"])
    }

    @Test func `The search reaches 400 m out from the stop`() async throws {
        let platform = try await fixtureStop("40_1108")
        let region = StationPlatforms.searchRegion(around: platform)
        #expect(region.center.latitude == platform.location.coordinate.latitude)
        #expect(region.center.longitude == platform.location.coordinate.longitude)
        let north = CLLocation(latitude: region.center.latitude + region.span.latitudeDelta / 2, longitude: region.center.longitude)
        let east = CLLocation(latitude: region.center.latitude, longitude: region.center.longitude + region.span.longitudeDelta / 2)
        #expect(abs(north.distance(from: platform.location) - 400) < 5)
        #expect(abs(east.distance(from: platform.location) - 400) < 5)
    }

    // MARK: - Loading

    @Test func `A stop outside any station reports no siblings without a search`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let (loader, reports) = makeLoader()

        loader.refresh(for: try await fixtureStop("1_1040"), apiService: buildRESTService(dataLoader: dataLoader))

        #expect(reports.value == [[]])
        #expect(loader.task == nil)
        #expect(searchCount(dataLoader) == 0)
    }

    @Test func `A parent station page loads its own platforms without a parent ID`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubSearch(dataLoader)
        let service = buildRESTService(dataLoader: dataLoader)
        let (loader, reports) = makeLoader()
        let westlake = stop("40_C03", name: "Westlake Station", parent: nil, type: .station)

        loader.refresh(for: westlake, apiService: service)
        await loader.task?.value
        loader.refresh(for: westlake, apiService: service)
        await loader.task?.value

        let platformIDs = Set(reports.value.first ?? [])
        #expect(platformIDs == ["40_1108", "40_1121"])
        #expect(reports.value.count == 1)
        #expect(searchCount(dataLoader) == 1)
    }

    @Test func `A platform searches once and keeps its siblings across refreshes`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubSearch(dataLoader)
        let service = buildRESTService(dataLoader: dataLoader)
        let (loader, reports) = makeLoader()
        let platform = try await fixtureStop("40_1108")

        loader.refresh(for: platform, apiService: service)
        await loader.task?.value
        loader.refresh(for: platform, apiService: service)
        await loader.task?.value

        #expect(reports.value == [["40_1121"]])
        #expect(searchCount(dataLoader) == 1)
        let query = dataLoader.recordedRequestURLs.last.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        #expect(Set(query.map(\.name)).isSuperset(of: ["lat", "lon", "latSpan", "lonSpan"]))
    }

    @Test func `A failed search reports no siblings and the next refresh tries again`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let fails = SendableBox(true)
        dataLoader.mock(data: Data(), statusCode: 500) { fails.value && Self.isStopsSearch($0) }
        stubSearch(dataLoader)
        let service = buildRESTService(dataLoader: dataLoader)
        let (loader, reports) = makeLoader()
        let platform = try await fixtureStop("40_1108")

        loader.refresh(for: platform, apiService: service)
        await loader.task?.value
        #expect(reports.value == [[]])

        fails.value = false
        loader.refresh(for: platform, apiService: service)
        await loader.task?.value
        #expect(reports.value == [[], ["40_1121"]])
        #expect(searchCount(dataLoader) == 2)
    }

    @Test func `Without an API service it reports none, and a later refresh with one searches`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubSearch(dataLoader)
        let (loader, reports) = makeLoader()
        let platform = try await fixtureStop("40_1108")

        loader.refresh(for: platform, apiService: nil)
        #expect(reports.value == [[]])
        #expect(loader.task == nil)

        loader.refresh(for: platform, apiService: buildRESTService(dataLoader: dataLoader))
        await loader.task?.value
        #expect(reports.value == [[], ["40_1121"]])
    }

    @Test func `Clearing drops the siblings, and the next refresh searches again`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubSearch(dataLoader)
        let service = buildRESTService(dataLoader: dataLoader)
        let (loader, reports) = makeLoader()
        let platform = try await fixtureStop("40_1121")

        loader.refresh(for: platform, apiService: service)
        await loader.task?.value
        loader.clear()
        loader.refresh(for: platform, apiService: service)
        await loader.task?.value

        #expect(reports.value == [["40_1108"], [], ["40_1108"]])
        #expect(searchCount(dataLoader) == 2)
    }

    // MARK: - The stop page

    /// Builds an `Application` over `dataLoader` with the surveys and agency
    /// alerts every stop fetch brings along already stubbed.
    private func makeApplication(dataLoader: MockDataLoader) -> Application {
        let emptySurveys = Data(#"{"surveys":[],"region":{"id":1,"name":"Puget Sound"}}"#.utf8)
        dataLoader.mock(data: emptySurveys) { $0.url?.path.contains("/surveys.json") ?? false }
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        return buildApplication(queue: queue, dataLoader: dataLoader)
    }

    /// The arrivals fixture with its stop placed in Westlake station.
    private func arrivalsAtWestlake() throws -> Data {
        var json = try #require(try JSONSerialization.jsonObject(with: Fixtures.loadData(file: Self.arrivalsFixture)) as? [String: Any])
        var data = try #require(json["data"] as? [String: Any])
        var references = try #require(data["references"] as? [String: Any])
        let stops = try #require(references["stops"] as? [[String: Any]])
        references["stops"] = stops.map { stop in
            var stop = stop
            if stop["id"] as? String == Self.arrivalsStopID { stop["parent"] = "40_C03" }
            return stop
        }
        data["references"] = references
        json["data"] = data
        return try JSONSerialization.data(withJSONObject: json)
    }

    @Test func `The stop page lists the station's other stops after it loads`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: try arrivalsAtWestlake()) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        stubSearch(dataLoader)
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.arrivalsStopID)

        await viewModel.refresh()
        await viewModel.stationSiblingsLoader.task?.value

        #expect(viewModel.stop?.parentStationID == "40_C03")
        // Same name, so by direction: NE before SW.
        #expect(viewModel.stationSiblings.map(\.id) == ["40_1121", "40_1108"])
        #expect(searchCount(dataLoader) == 1)
    }

    /// A stop the server no longer has takes the card with it, like the
    /// on-demand card; if the stop comes back, the card loads again.
    @Test func `A stop that goes missing drops the card`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let phase = SendableBox(0)
        let westlake = try arrivalsAtWestlake()
        dataLoader.mock(data: westlake) { phase.value == 0 && ($0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false) }
        dataLoader.mock(data: Data(), statusCode: 404) { phase.value == 1 && ($0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false) }
        dataLoader.mock(data: westlake) { phase.value == 2 && ($0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false) }
        stubSearch(dataLoader)
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.arrivalsStopID)

        await viewModel.refresh()
        await viewModel.stationSiblingsLoader.task?.value
        #expect(viewModel.stationSiblings.count == 2)

        phase.value = 1
        await viewModel.refresh()
        #expect(viewModel.stopIsMissing, "fixture premise: the 404 reads as a missing stop")
        #expect(viewModel.stationSiblings.isEmpty)

        phase.value = 2
        await viewModel.refresh()
        await viewModel.stationSiblingsLoader.task?.value
        #expect(viewModel.stationSiblings.count == 2)
        #expect(searchCount(dataLoader) == 2)
    }

    @Test func `A stop page outside any station shows no card and searches nothing`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: Self.arrivalsFixture)) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        let viewModel = StopViewModel(application: makeApplication(dataLoader: dataLoader), stopID: Self.arrivalsStopID)

        await viewModel.refresh()

        #expect(viewModel.stop?.parentStationID == nil)
        #expect(viewModel.stationSiblings.isEmpty)
        #expect(viewModel.stationSiblingsLoader.task == nil)
        #expect(searchCount(dataLoader) == 0)
    }

    @Test func `The card shows each stop's name, direction, code and routes, and opens the tapped one`() async throws {
        let siblings = [try await fixtureStop("40_1121")]
        var opened: [StopID] = []
        let section = StationSiblingsSection(stops: siblings, onSelect: { opened.append($0.id) })

        #expect(section.rows.map(\.id) == ["40_1121"])
        #expect(section.rows[0].title == "Westlake (NE)")
        #expect(section.rows[0].subtitle.hasPrefix("#1121 · "))
        #expect(section.rows[0].subtitle.contains("1 Line"))
        #expect(section.rows[0].accessibilityLabel.contains("Westlake"))

        section.select(section.rows[0])
        #expect(opened == ["40_1121"])
    }

    // MARK: - Opening a sibling

    private func makePresenter(host: UIViewController) -> StopPageActionPresenter {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(data: Fixtures.loadData(file: Self.arrivalsFixture)) { $0.url?.path.contains("/api/where/arrivals-and-departures-for-stop") ?? false }
        let application = makeApplication(dataLoader: dataLoader)
        return StopPageActionPresenter(application: application, presentingController: { host })
    }

    private func showInWindow(_ controller: UIViewController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
    }

    @Test func `A sibling opens in the sheet when the host offers one`() async throws {
        let host = UIViewController()
        showInWindow(host)
        let presenter = makePresenter(host: host)
        var opened: [StopID] = []
        presenter.onShowStopInSheet = { opened.append($0.id) }
        let viewModel = StopViewModel(application: presenter.application, stopID: "40_1108")

        presenter.makeNavigationHandler(viewModel: viewModel).showStop(try await fixtureStop("40_1121"))

        #expect(opened == ["40_1121"])
        #expect(host.presentedViewController == nil)
    }

    @Test func `Without a sheet a sibling's page is pushed`() async throws {
        let host = UIViewController()
        let navigation = UINavigationController(rootViewController: host)
        showInWindow(navigation)
        let presenter = makePresenter(host: host)

        presenter.showStop(try await fixtureStop("40_1121"))

        let pushed = try #require(navigation.viewControllers.last as? StopPageViewController)
        #expect(pushed.viewModel.stopID == "40_1121")
    }

    /// On the map panel the stop page is a sheet with no navigation stack, so
    /// the other platform opens as a Stop sheet on top, and Back returns to the
    /// platform the rider was on.
    @Test func `On the map panel a sibling opens as a Stop sheet on top, and Back returns`() async throws {
        let application = makeApplication(dataLoader: MockDataLoader(testName: name))
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let southbound = AppSheetRoute.stopDetails(stopID: "40_1108")
        coordinator.push(southbound)
        let factory = AppSheetViewFactory(
            application: application,
            mapViewModel: MapViewModel(application: application),
            layersModel: MapPanelLayersModel(application: application),
            onPresentTrip: { _ in },
            onPresentVehicleTrip: { _ in },
            presentingController: { nil },
            coordinator: coordinator,
            searchDisplayModel: MapSearchDisplayModel(),
            stopsObserver: MapStopsObserver(application: application),
            tripPlannerMapDisplayModel: TripPlannerMapDisplayModel(),
            tripFocusMapDisplayModel: TripFocusMapDisplayModel(userLocation: { nil }),
            stopFocusMapDisplayModel: StopFocusMapDisplayModel(shapeCache: ShapeCache { _ in "" }, formatters: application.formatters),
            onDemandProbeController: OnDemandProbeController.make(application: application),
            tripSuggestions: TripSuggestionController(locationService: application.locationService, userDefaults: application.userDefaults, dataSource: { nil })
        )

        let presenter = factory.stopDetailView(stopID: "40_1108").makePresenter()
        presenter.showStop(try await fixtureStop("40_1121"))

        #expect(coordinator.stackedRoutes.map(\.id) == ["stopDetails-40_1108", "stopDetails-40_1121"])
        coordinator.pop()
        #expect(coordinator.stackedRoutes.map(\.id) == ["stopDetails-40_1108"])
    }
}
