//
//  RouteVehiclesModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Answers each load with the next of `results`, repeating the last.
nonisolated final class RouteVehiclesLoaderStub: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<RESTAPIResponse<[TripDetails]>, Error>]
    private var _calls = 0

    init(_ results: [Result<RESTAPIResponse<[TripDetails]>, Error>]) {
        self.results = results
    }

    var calls: Int { lock.withLock { _calls } }

    func load(_ routeID: RouteID) throws -> RESTAPIResponse<[TripDetails]> {
        let result = lock.withLock { () -> Result<RESTAPIResponse<[TripDetails]>, Error> in
            _calls += 1
            return results.count > 1 ? results.removeFirst() : results[0]
        }
        return try result.get()
    }
}

@MainActor
@Suite(.serialized)
struct RouteVehiclesModelTests {

    struct NotFound: Error {}

    let clock = TestClock()
    let notificationCenter = NotificationCenter()

    func makeModel(_ stub: RouteVehiclesLoaderStub) throws -> RouteVehiclesModel {
        RouteVehiclesModel(
            stopsForRoute: try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_102574.json"),
            isAppActive: true,
            notificationCenter: notificationCenter,
            clock: clock
        ) { try stub.load($0) }
    }

    /// Lets a poll that `advance` woke load and go back to sleep. With none due,
    /// the sleeper is still parked and this returns at once.
    func advance(_ seconds: Int) async {
        clock.advance(by: .seconds(seconds))
        await clock.waitForSleepers(count: 1)
    }

    @Test(.timeLimit(.minutes(5))) func `loads once on screen and again every 30 seconds`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let model = try makeModel(stub)
        defer { model.stop() }
        await Task.yield()
        #expect(stub.calls == 0)

        model.isOnScreen = true
        await clock.waitForSleepers(count: 1)
        #expect(stub.calls == 1)
        #expect(model.vehicles.count == 3)

        await advance(29)
        #expect(stub.calls == 1)
        await advance(1)
        #expect(stub.calls == 2)
    }

    @Test(.timeLimit(.minutes(5))) func `changing direction filters what is loaded without another load`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let model = try makeModel(stub)
        defer { model.stop() }
        model.isOnScreen = true
        await clock.waitForSleepers(count: 1)

        #expect(Set(model.vehicles(in: RouteVehicleTests.downtown).map(\.id)) == ["1_8298", "1_8231"])
        #expect(model.vehicles(in: RouteVehicleTests.northgate).map(\.id) == ["1_8221"])
        #expect(stub.calls == 1)
    }

    @Test(.timeLimit(.minutes(5))) func `off screen it stops, and back on it waits out the rest of the period`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let model = try makeModel(stub)
        defer { model.stop() }
        model.isOnScreen = true
        await clock.waitForSleepers(count: 1)

        clock.advance(by: .seconds(10))
        model.isOnScreen = false
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(60))
        #expect(stub.calls == 1)
        // What was loaded stays, to show at once on the way back.
        #expect(model.vehicles.count == 3)

        // 70 s since the load: past the period, so it loads now, and the old
        // positions, past two periods, go first.
        model.isOnScreen = true
        #expect(model.vehicles.isEmpty)
        await clock.waitForSleepers(count: 1)
        #expect(stub.calls == 2)

        clock.advance(by: .seconds(10))
        model.isOnScreen = false
        #expect(clock.sleeperCount == 0)
        model.isOnScreen = true
        await clock.waitForSleepers(count: 1)
        await advance(19)
        #expect(stub.calls == 2)
        await advance(1)
        #expect(stub.calls == 3)
    }

    @Test(.timeLimit(.minutes(5))) func `the app going inactive stops it and coming back starts it`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let model = try makeModel(stub)
        defer { model.stop() }
        model.isOnScreen = true
        await clock.waitForSleepers(count: 1)

        notificationCenter.post(name: UIApplication.willResignActiveNotification, object: nil)
        await clock.waitForSleepers(count: 0)
        clock.advance(by: .seconds(120))
        #expect(stub.calls == 1)

        notificationCenter.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await clock.waitForSleepers(count: 1)
        #expect(stub.calls == 2)
    }

    @Test(.timeLimit(.minutes(5))) func `failures back off, and a second one in a row clears the vehicles`() async throws {
        let response = try RouteVehicleTests.response()
        let stub = RouteVehiclesLoaderStub([.success(response), .failure(NotFound()), .failure(NotFound()), .success(response)])
        let model = try makeModel(stub)
        defer { model.stop() }
        model.isOnScreen = true
        await clock.waitForSleepers(count: 1)

        await advance(30)
        #expect(stub.calls == 2)
        #expect(model.vehicles.count == 3)

        // Twice the period after one failure.
        await advance(59)
        #expect(stub.calls == 2)
        await advance(1)
        #expect(stub.calls == 3)
        #expect(model.vehicles.isEmpty)

        // Four times after two.
        await advance(119)
        #expect(stub.calls == 3)
        await advance(1)
        #expect(stub.calls == 4)
        #expect(model.vehicles.count == 3)
    }

    @Test(.timeLimit(.minutes(5))) func `a route the server doesn't know leaves the list as it was`() async throws {
        let stub = RouteVehiclesLoaderStub([.failure(APIError.requestNotFound(HTTPURLResponse()))])
        let model = try makeModel(stub)
        defer { model.stop() }
        model.isOnScreen = true
        await clock.waitForSleepers(count: 1)
        #expect(stub.calls == 1)
        #expect(model.vehicles.isEmpty)
    }

    @Test(.timeLimit(.minutes(5))) func `stopping drops the vehicles and never loads again`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let model = try makeModel(stub)
        model.isOnScreen = true
        await clock.waitForSleepers(count: 1)

        model.stop()
        #expect(clock.sleeperCount == 0)
        #expect(model.vehicles.isEmpty)
        model.isOnScreen = false
        model.isOnScreen = true
        clock.advance(by: .seconds(300))
        await Task.yield()
        #expect(stub.calls == 1)
        #expect(clock.sleeperCount == 0)
    }
}

/// The vehicles go with the route's line, however the page closes or is replaced,
/// and draw only while the page is on top.
@MainActor
@Suite(.serialized)
final class RouteVehiclesDisplayTests: OBATestCase {

    private let clock = TestClock()
    private let queue = OperationQueue()

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func makeDisplay(_ stub: RouteVehiclesLoaderStub) -> MapSearchDisplayModel {
        MapSearchDisplayModel { [clock] stopsForRoute in
            RouteVehiclesModel(stopsForRoute: stopsForRoute, isAppActive: true, notificationCenter: NotificationCenter(), clock: clock) {
                try stub.load($0)
            }
        }
    }

    private func route40() throws -> StopsForRoute {
        try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_102574.json")
    }

    /// Shows `route` the way `SearchResultRouter` does, then loads its vehicles.
    private func open(_ route: StopsForRoute, in display: MapSearchDisplayModel) async -> AppSheetRoute {
        let owner = AppSheetRoute.routeStops(route)
        display.show(stopsForRoute: route, owner: owner)
        display.clearIfOwnerAbsent(from: [.home, owner])
        await clock.waitForSleepers(count: 1)
        return owner
    }

    @Test(.timeLimit(.minutes(5))) func `the drawn direction's vehicles draw while the page is on top`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let display = makeDisplay(stub)
        let route = try route40()
        let owner = await open(route, in: display)
        defer { display.clear() }

        #expect(Set(display.drawnRouteVehicles.map(\.id)) == ["1_8298", "1_8231"])

        let northgate = try #require(route.directions.first { $0.id == RouteVehicleTests.northgate })
        let model = display.routeVehicles(of: route)
        display.show(direction: northgate, of: route, visibleMapRect: nil)
        #expect(display.routeVehicles(of: route) === model)
        #expect(display.drawnRouteVehicles.map(\.id) == ["1_8221"])
        #expect(stub.calls == 1)

        // A stop, or a vehicle's trip, opened over the page takes the map.
        display.clearIfOwnerAbsent(from: [.home, owner, .stopDetails(stopID: "1_18440")])
        #expect(display.drawnRouteVehicles.isEmpty)
        #expect(clock.sleeperCount == 0)
        display.clearIfOwnerAbsent(from: [.home, owner])
        #expect(display.drawnRouteVehicles.map(\.id) == ["1_8221"])
    }

    @Test(.timeLimit(.minutes(5))) func `closing the page drops the vehicles with the line`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let display = makeDisplay(stub)
        let route = try route40()
        _ = await open(route, in: display)
        let model = try #require(display.routeVehicles(of: route))

        display.clearIfOwnerAbsent(from: [.home])
        #expect(display.drawnRouteVehicles.isEmpty)
        #expect(display.routeVehicles(of: route) == nil)
        #expect(model.vehicles.isEmpty)
        #expect(clock.sleeperCount == 0)
        clock.advance(by: .seconds(60))
        await Task.yield()
        #expect(stub.calls == 1)
    }

    @Test(.timeLimit(.minutes(5))) func `another result in the route's place stops its vehicles`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let display = makeDisplay(stub)
        let route = try route40()
        _ = await open(route, in: display)
        let model = try #require(display.routeVehicles(of: route))

        let place = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        display.show(mapItem: place, animated: false, owner: .mapItem(place))
        #expect(display.drawnRouteVehicles.isEmpty)
        #expect(model.vehicles.isEmpty)
        #expect(clock.sleeperCount == 0)

        // And a second route gets vehicles of its own.
        let next = try route40()
        _ = await open(next, in: display)
        #expect(display.routeVehicles(of: next) !== model)
        #expect(display.routeVehicles(of: route) == nil)
        display.clear()
    }

    /// Pins would bury the line and its vehicles at the zoom a route opens at, so
    /// its stops wait for the zoom ambient stops appear at, vehicles or not.
    @Test func `a drawn route's stops show only from where ambient stops appear`() throws {
        let display = MapSearchDisplayModel()
        let threshold = MapRegionManager.requiredHeightToShowStops
        // No route drawn, so no route stops at any zoom.
        display.updateZoom(visibleMapRectHeight: threshold / 2)
        #expect(!display.showsRouteStops)
        display.updateZoom(visibleMapRectHeight: threshold * 2)
        let route = try route40()
        display.show(stopsForRoute: route, owner: .routeStops(route))
        let changes = ObservedChangeCounter {
            _ = display.display
            _ = display.showsRouteStops
            _ = display.suppressesAmbientStops
            _ = display.cameraTarget
            _ = display.owner
        }

        display.updateZoom(visibleMapRectHeight: threshold * 4)
        display.updateZoom(visibleMapRectHeight: threshold + 1)
        #expect(!display.showsRouteStops)
        #expect(changes.count == 0)
        display.updateZoom(visibleMapRectHeight: threshold)
        #expect(display.showsRouteStops)
        display.updateZoom(visibleMapRectHeight: threshold / 2)
        display.updateZoom(visibleMapRectHeight: threshold * 2)
        #expect(!display.showsRouteStops)
        // Once per crossing, not per camera settle.
        #expect(changes.count == 2)

        display.updateZoom(visibleMapRectHeight: threshold / 2)
        display.clear()
        #expect(!display.showsRouteStops)
    }

    /// Map pins can't be tapped in a test, so this covers what the tap calls.
    @Test(.timeLimit(.minutes(5))) func `tapping a vehicle on the map opens its trip over the route's page`() async throws {
        let stub = RouteVehiclesLoaderStub([.success(try RouteVehicleTests.response())])
        let display = makeDisplay(stub)
        let route = try route40()
        let owner = await open(route, in: display)
        defer { display.clear() }
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        coordinator.push(owner)
        let handler = MapSelectionHandler(
            application: application,
            coordinator: coordinator,
            layersModel: MapPanelLayersModel(application: application),
            probeController: OnDemandProbeController.make(application: application),
            tripPlannerDisplay: TripPlannerMapDisplayModel(),
            searchDisplay: display,
            stopFocusDisplay: StopFocusMapDisplayModel(shapeCache: ShapeCache { _ in "" }, formatters: application.formatters)
        )

        let vehicle = try #require(display.drawnRouteVehicles.first { $0.id == "1_8231" })
        handler.followRouteVehicle(vehicle)

        #expect(coordinator.stackedRoutes.count == 2)
        #expect(coordinator.stackedRoutes.first == owner)
        guard case .tripDetails(let trip, _, _) = coordinator.stackedRoutes.last else {
            Issue.record("Expected the vehicle's trip on top of the route")
            return
        }
        #expect(trip.tripID == "1_811901721")
        #expect(trip.vehicleID == "1_8231")
    }
}
