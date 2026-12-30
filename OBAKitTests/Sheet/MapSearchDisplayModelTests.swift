//
//  MapSearchDisplayModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Map-side state for a displayed search result: what to draw and where to point
/// the camera.
@MainActor
@Suite(.serialized)
final class MapSearchDisplayModelTests {

    private func makeMapItem(latitude: Double = 47.6, longitude: Double = -122.3) -> MKMapItem {
        MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)))
    }

    @Test func `Starts with nothing displayed`() {
        let model = MapSearchDisplayModel()

        #expect(model.cameraTarget == nil)
        #expect(model.suppressesAmbientStops == false)
        if case .none = model.display {} else {
            Issue.record("Expected .none, got \(model.display)")
        }
    }

    private func loadStopsForRoute() throws -> StopsForRoute {
        try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
    }

    @Test func `Showing a map item targets its coordinate`() throws {
        let item = makeMapItem()
        let model = MapSearchDisplayModel()
        model.show(mapItem: item, animated: true, owner: .mapItem(item))

        guard case .mapItem = model.display else {
            Issue.record("Expected .mapItem, got \(model.display)")
            return
        }
        guard case .coordinate(let coordinate, let animated) = try #require(model.cameraTarget) else {
            Issue.record("Expected a coordinate target")
            return
        }
        #expect(coordinate.latitude == 47.6)
        #expect(animated == true)
    }

    @Test func `Showing a route targets its bounding rect and suppresses ambient stops`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()

        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        #expect(model.suppressesAmbientStops == true)
        guard case .route(let display) = model.display else {
            Issue.record("Expected .route, got \(model.display)")
            return
        }
        #expect(display.polylines.isEmpty == false)
        guard case .rect = try #require(model.cameraTarget) else {
            Issue.record("Expected a rect target")
            return
        }
    }

    // MARK: - Directions

    /// The padding `show(stopsForRoute:)` puts around a rect it frames.
    private func framed(_ rect: MKMapRect) -> MKMapRect {
        rect.insetBy(dx: -rect.size.width * 0.15, dy: -rect.size.height * 0.30)
    }

    private func isSame(_ lhs: [MKPolyline], _ rhs: [MKPolyline]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0 === $1 }
    }

    /// The stop list opens on the first direction, so that is the one drawn. The
    /// camera still frames the whole route, as it did before directions.
    @Test func `Showing a route draws its first direction and frames the whole route`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let outbound = try #require(stopsForRoute.directions.first)
        let routeRect = stopsForRoute.mapRect

        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        guard case .route(let display) = model.display else {
            Issue.record("Expected .route, got \(model.display)")
            return
        }
        #expect(display.directionID == 0)
        #expect(display.stops.map(\.id) == outbound.stops.map(\.id))
        #expect(isSame(display.polylines, outbound.polylines))
        #expect(model.directionID(of: stopsForRoute) == 0)
        #expect(model.cameraTarget == .rect(framed(routeRect)))
    }

    @Test func `Picking a direction narrows the map to it`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let inbound = try #require(stopsForRoute.directions.last)
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        model.show(direction: inbound, of: stopsForRoute, visibleMapRect: .world)

        guard case .route(let display) = model.display else {
            Issue.record("Expected .route, got \(model.display)")
            return
        }
        #expect(display.directionID == 1)
        #expect(display.stops.map(\.id) == inbound.stops.map(\.id))
        #expect(display.stops.count == 32)
        #expect(isSame(display.polylines, inbound.polylines))
        #expect(model.directionID(of: stopsForRoute) == 1)
        let ownerIsRoute = model.owner == .routeStops(stopsForRoute)
        #expect(ownerIsRoute)
        #expect(model.suppressesAmbientStops == true)
    }

    /// The rider may have zoomed in on a stretch of the route. Flipping the
    /// direction should redraw the line under them, not take the map away.
    @Test func `A direction that is on screen leaves the camera alone`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let inbound = try #require(stopsForRoute.directions.last)
        let firstStop = MKMapPoint(try #require(inbound.stops.first).coordinate)
        let aroundFirstStop = MKMapRect(x: firstStop.x - 500, y: firstStop.y - 500, width: 1000, height: 1000)
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))
        model.consumeCameraTarget()

        model.show(direction: inbound, of: stopsForRoute, visibleMapRect: aroundFirstStop)

        #expect(model.cameraTarget == nil)
    }

    @Test func `A direction that is off screen is framed`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let inbound = try #require(stopsForRoute.directions.last)
        let inboundRect = inbound.mapRect
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))
        model.consumeCameraTarget()

        model.show(direction: inbound, of: stopsForRoute, visibleMapRect: MKMapRect(x: 0, y: 0, width: 1000, height: 1000))

        #expect(model.cameraTarget == .rect(framed(inboundRect)))
    }

    /// The panel map reports its viewport once it settles. Until then there is
    /// nothing to compare a direction with.
    @Test func `Without a visible rect the camera stays where it is`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let inbound = try #require(stopsForRoute.directions.last)
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))
        model.consumeCameraTarget()

        model.show(direction: inbound, of: stopsForRoute, visibleMapRect: nil)

        #expect(model.cameraTarget == nil)
        #expect(model.directionID(of: stopsForRoute) == 1)
    }

    @Test func `A route with no directions draws the whole route`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json") { entry in
            entry["stopGroupings"] = [[String: Any]]()
        }
        let routePolylines = stopsForRoute.polylines

        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        guard case .route(let display) = model.display else {
            Issue.record("Expected .route, got \(model.display)")
            return
        }
        #expect(display.directionID == nil)
        #expect(display.stops.count == 63)
        #expect(routePolylines.count == 4)
        #expect(isSame(display.polylines, routePolylines))
        #expect(model.directionID(of: stopsForRoute) == nil)
    }

    @Test func `A direction with no polylines keeps the route's line on the map`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try Fixtures.loadStopsForRoute { groups in
            groups[1]["polylines"] = [[String: Any]]()
        }
        let inbound = try #require(stopsForRoute.directions.last)
        let routePolylines = stopsForRoute.polylines

        model.show(direction: inbound, of: stopsForRoute, visibleMapRect: .world)

        guard case .route(let display) = model.display else {
            Issue.record("Expected .route, got \(model.display)")
            return
        }
        #expect(isSame(display.polylines, routePolylines))
        #expect(display.stops.map(\.id) == inbound.stops.map(\.id))
    }

    /// The sheet reads its direction back from the map. A route the map is not
    /// drawing has none to report, so its list opens on the first direction.
    @Test func `The map only reports a direction for the route it is drawing`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let otherRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops-for-route-1_100002.json")
        #expect(model.directionID(of: stopsForRoute) == nil)

        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))
        #expect(model.directionID(of: otherRoute) == nil)

        let item = makeMapItem()
        model.show(mapItem: item, animated: false, owner: .mapItem(item))
        #expect(model.directionID(of: stopsForRoute) == nil)
    }

    /// The camera target is one-shot: the view applies it and consumes it, so an
    /// unrelated body evaluation later can't yank the map back.
    @Test func `Consuming the camera target clears it without clearing the display`() {
        let item = makeMapItem()
        let model = MapSearchDisplayModel()
        model.show(mapItem: item, animated: false, owner: .mapItem(item))

        model.consumeCameraTarget()

        #expect(model.cameraTarget == nil)
        if case .mapItem = model.display {} else {
            Issue.record("Consuming the camera target must not clear the display")
        }
    }

    @Test func `Clearing resets display, camera target, and owner`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        model.clear()

        #expect(model.cameraTarget == nil)
        #expect(model.owner == nil)
        #expect(model.suppressesAmbientStops == false)
        if case .none = model.display {} else {
            Issue.record("Expected .none after clear")
        }
    }

    // MARK: - Observation

    /// The panel's map redraws from these reads.
    @Test func `Showing and clearing a result reach the map`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let drawn = ObservedChangeCounter { _ = model.display }
        let hidesStops = ObservedChangeCounter { _ = model.suppressesAmbientStops }
        let camera = ObservedChangeCounter { _ = model.cameraTarget }

        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))
        #expect(drawn.count == 1)
        #expect(hidesStops.count == 1)
        #expect(camera.count == 1)

        // Applying the camera move redraws nothing.
        model.consumeCameraTarget()
        #expect(camera.count == 2)
        #expect(drawn.count == 1)

        model.clear()
        #expect(drawn.count == 2)
        #expect(hidesStops.count == 2)
    }

    /// The map hears once, later, and must then find the second result.
    @Test func `Two results in one turn leave the map on the second`() async throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let place = makeMapItem()
        var drawn: [Bool] = []
        let map = observeTracking(
            track: { model.suppressesAmbientStops },
            apply: { drawn.append($0) }
        )
        defer { map.cancel() }

        model.show(mapItem: place, animated: false, owner: .mapItem(place))
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        await poll(until: { drawn.count == 2 }, "the map never heard of the result")
        #expect(drawn == [false, true])
        #expect(model.owner == .routeStops(stopsForRoute))
    }

    // MARK: - Ownership

    @Test func `Showing a result records the sheet route that owns it`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()

        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        #expect(model.owner == .routeStops(stopsForRoute))
    }

    /// The regression this ownership rule exists for: the route sheet's view can be
    /// torn down and rebuilt by the sheet system without the sheet being dismissed.
    /// Keying the polyline's lifetime to the view's `onDisappear` wiped the route off
    /// the map seconds after it was drawn; keying it to the route stack does not.
    @Test func `The display survives while its owning route is still on the stack`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        model.clearIfOwnerAbsent(from: [.home, .routeStops(stopsForRoute)])

        #expect(model.suppressesAmbientStops == true)
        if case .route = model.display {} else {
            Issue.record("Expected the route to survive, got \(model.display)")
        }
    }

    /// Tapping a stop out of the route's list stacks `.stopDetails` over the route
    /// sheet rather than replacing it, so the polyline has to stay drawn beneath.
    @Test func `Stacking stop details over the route keeps the route drawn`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        let stopID = try #require(stopsForRoute.stops?.first?.id)
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        model.clearIfOwnerAbsent(from: [.home, .routeStops(stopsForRoute), .stopDetails(stopID: stopID)])

        if case .route = model.display {} else {
            Issue.record("Expected the route to survive, got \(model.display)")
        }
    }

    @Test func `The display clears once its owning route leaves the stack`() throws {
        let model = MapSearchDisplayModel()
        let stopsForRoute = try loadStopsForRoute()
        model.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        model.clearIfOwnerAbsent(from: [.home])

        #expect(model.owner == nil)
        #expect(model.suppressesAmbientStops == false)
        if case .none = model.display {} else {
            Issue.record("Expected .none once the owning route was popped")
        }
    }

    @Test func `Checking ownership with nothing displayed is a no-op`() {
        let model = MapSearchDisplayModel()

        model.clearIfOwnerAbsent(from: [])

        #expect(model.owner == nil)
        if case .none = model.display {} else {
            Issue.record("Expected .none")
        }
    }
}
