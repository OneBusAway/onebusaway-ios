//
//  MapSearchDisplayModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import SwiftUI
import OBAKitCore

/// What the SwiftUI map should draw for the current search result, and where the
/// camera should point.
///
/// The UIKit equivalent lives inside `MapRegionManager.searchResponse.didSet`, which
/// mutates an `MKMapView` directly. The SwiftUI panel has no such view to mutate, so
/// the same decisions are expressed as state here and rendered by `MapPanelRootView`.
@MainActor
final class MapSearchDisplayModel: ObservableObject {

    /// Everything the map builder needs for a displayed route, resolved once so it
    /// isn't re-derived on every body evaluation. `body` re-runs on unrelated state
    /// changes — including the continuous sheet-height updates while the sheet is
    /// dragged — so decoding polylines there would be costly.
    struct RouteDisplay {
        let polylines: [MKPolyline]
        let stops: [Stop]
        let color: Color
        let mapRect: MKMapRect

        /// The direction the route is narrowed to, or nil when the whole route is
        /// drawn because it has no directions.
        let directionID: StopsForRoute.Direction.ID?
    }

    enum Display {
        case none
        case mapItem(MKMapItem)
        case route(RouteDisplay)
        case stop(Stop)
    }

    /// Where the camera should move next. One-shot: the view applies it and calls
    /// `consumeCameraTarget()`, so a later unrelated body evaluation can't re-move
    /// the map out from under the user.
    enum CameraTarget: Equatable {
        case coordinate(CLLocationCoordinate2D, animated: Bool)
        case rect(MKMapRect)

        static func == (lhs: CameraTarget, rhs: CameraTarget) -> Bool {
            switch (lhs, rhs) {
            case (.coordinate(let l, let la), .coordinate(let r, let ra)):
                return l.latitude == r.latitude && l.longitude == r.longitude && la == ra
            case (.rect(let l), .rect(let r)):
                return l.origin.x == r.origin.x && l.origin.y == r.origin.y
                    && l.size.width == r.size.width && l.size.height == r.size.height
            default:
                return false
            }
        }
    }

    @Published private(set) var display: Display = .none
    @Published private(set) var cameraTarget: CameraTarget?

    /// Whether the camera is in as far as ambient stops need. Published only when
    /// that threshold is crossed, not on every camera settle.
    @Published private(set) var isZoomedInForStops = false

    /// Whether the drawn route's stops are on the map. Only from the zoom ambient
    /// stops appear at: further out, where pins would bury the line and its
    /// vehicles, the route draws just those, as the "Zoom in for stops" pill says.
    /// The list keeps every stop.
    var showsRouteStops: Bool {
        guard case .route = display else { return false }
        return isZoomedInForStops
    }

    /// Called on each camera settle with the visible map rect's height.
    func updateZoom(visibleMapRectHeight: Double) {
        let isZoomedIn = visibleMapRectHeight <= MapRegionManager.requiredHeightToShowStops
        if isZoomedIn != isZoomedInForStops { isZoomedInForStops = isZoomedIn }
    }

    /// The sheet route this display belongs to, and the thing that decides how long
    /// it stays on the map.
    ///
    /// Lifetime is keyed to the route stack rather than to the owning sheet view's
    /// `onDisappear`, which is what this originally used. `onDisappear` reads like a
    /// dismissal signal but isn't one: the floating-sheet system rebuilds a sheet's
    /// content view for reasons that have nothing to do with the user leaving —
    /// stacked layers being re-presented, the base sheet's content swapping
    /// underneath — and each rebuild fired a `clear()` that wiped a route off the map
    /// seconds after it was drawn, while its sheet sat there still visible.
    ///
    /// The route stack is the actual record of what's on screen, so ask it.
    @Published private(set) var owner: AppSheetRoute?

    /// The vehicles of the drawn route, for as long as its line is drawn.
    private var vehiclesModel: RouteVehiclesModel?
    private let makeRouteVehicles: (StopsForRoute) -> RouteVehiclesModel?

    /// - Parameter makeRouteVehicles: Builds the vehicles for a route as it is drawn.
    init(makeRouteVehicles: @escaping (StopsForRoute) -> RouteVehiclesModel? = { _ in nil }) {
        self.makeRouteVehicles = makeRouteVehicles
    }

    /// The vehicles running `stopsForRoute`, while it is the drawn route.
    func routeVehicles(of stopsForRoute: StopsForRoute) -> RouteVehiclesModel? {
        vehiclesModel?.stopsForRoute === stopsForRoute ? vehiclesModel : nil
    }

    /// The vehicles the map draws with the route's line: the drawn direction's,
    /// while the route's page is on top. A page opened over it takes the map, and
    /// a trip opened from a vehicle draws that vehicle itself.
    var drawnRouteVehicles: [RouteVehicle] {
        guard case .route(let route) = display, let vehiclesModel, vehiclesModel.isOnScreen else { return [] }
        return vehiclesModel.vehicles(in: route.directionID)
    }

    /// While a route is drawn, the ambient stop pins are hidden and stop loading is
    /// skipped so the route's own stops are the only ones on the map — the SwiftUI
    /// counterpart of the UIKit path's `removeAllAnnotations()` plus
    /// `searchResponseOverridesStopLoading()`.
    var suppressesAmbientStops: Bool {
        if case .route = display { return true }
        return false
    }

    func show(mapItem: MKMapItem, animated: Bool, owner: AppSheetRoute) {
        replaceRouteVehicles(with: nil)
        self.owner = owner
        display = .mapItem(mapItem)
        cameraTarget = .coordinate(mapItem.placemark.coordinate, animated: animated)
    }

    func show(stop: Stop, owner: AppSheetRoute) {
        replaceRouteVehicles(with: nil)
        self.owner = owner
        display = .stop(stop)
        cameraTarget = .coordinate(stop.coordinate, animated: true)
    }

    /// Draws the route's first direction, which is the one its stop list opens on,
    /// or the whole route when it has no directions. Either way the camera frames
    /// the whole route, so the other direction is in view when the rider picks it.
    func show(stopsForRoute: StopsForRoute, owner: AppSheetRoute) {
        replaceRouteVehicles(with: makeRouteVehicles(stopsForRoute))
        self.owner = owner
        display = .route(Self.routeDisplay(for: stopsForRoute, direction: stopsForRoute.directions.first))
        cameraTarget = .rect(Self.framed(stopsForRoute.mapRect))
    }

    /// Narrows the drawn route to `direction`, the one the rider picked in its stop
    /// list.
    ///
    /// The camera stays where the rider put it while any of the direction's stops
    /// is inside `visibleMapRect`, and frames the direction otherwise. A nil
    /// `visibleMapRect` leaves it alone.
    func show(direction: StopsForRoute.Direction, of stopsForRoute: StopsForRoute, visibleMapRect: MKMapRect?) {
        owner = .routeStops(stopsForRoute)
        display = .route(Self.routeDisplay(for: stopsForRoute, direction: direction))
        if let visibleMapRect, !direction.hasStop(in: visibleMapRect) {
            cameraTarget = .rect(Self.framed(direction.mapRect))
        }
    }

    /// The direction of `stopsForRoute` on the map, or nil when the map is drawing
    /// the whole route or something else.
    func directionID(of stopsForRoute: StopsForRoute) -> StopsForRoute.Direction.ID? {
        guard owner == .routeStops(stopsForRoute), case .route(let route) = display else { return nil }
        return route.directionID
    }

    private static func routeDisplay(for stopsForRoute: StopsForRoute, direction: StopsForRoute.Direction?) -> RouteDisplay {
        let color = stopsForRoute.route.map { Color(uiColor: $0.color ?? ThemeColors.shared.brand) }
            ?? Color(uiColor: ThemeColors.shared.brand)

        return RouteDisplay(
            polylines: direction?.polylines ?? stopsForRoute.polylines,
            stops: direction?.stops ?? stopsForRoute.stops ?? [],
            color: color,
            mapRect: direction?.mapRect ?? stopsForRoute.mapRect,
            directionID: direction?.id
        )
    }

    /// Expands a bounding rect so the route isn't flush against the screen edges,
    /// with extra room at the bottom for the sheet. The SwiftUI equivalent of the
    /// UIKit path's `mapRectThatFits(edgePadding:)`.
    private static func framed(_ mapRect: MKMapRect) -> MKMapRect {
        mapRect.insetBy(dx: -mapRect.size.width * 0.15, dy: -mapRect.size.height * 0.30)
    }

    /// Moves the camera without changing what's displayed — used when the user picks
    /// a stop out of a route's list, so the route is still drawn when they come back.
    /// While the stop's sheet is open, the stop draws in its place.
    func focus(coordinate: CLLocationCoordinate2D) {
        cameraTarget = .coordinate(coordinate, animated: true)
    }

    private func replaceRouteVehicles(with model: RouteVehiclesModel?) {
        vehiclesModel?.stop()
        vehiclesModel = model
    }

    /// Applies-and-forgets the pending camera move. Called by the view once it has
    /// moved the camera.
    func consumeCameraTarget() {
        cameraTarget = nil
    }

    /// Drops the display once the route that owns it is no longer anywhere in the
    /// sheet stack. Called on every change to that stack.
    ///
    /// Deriving the decision from the stack, rather than acting on a dismissal event,
    /// makes this self-correcting: a route that is popped and immediately re-pushed
    /// (what a search does while it resolves a result) is still present when this
    /// runs, so nothing is wiped in the gap.
    ///
    /// - Parameter routes: Every route currently on screen — both sheet layers.
    func clearIfOwnerAbsent(from routes: [AppSheetRoute]) {
        guard let owner else { return }
        guard routes.contains(owner) else {
            clear()
            return
        }
        // Polls only while its page is the one on top.
        vehiclesModel?.isOnScreen = routes.last == owner
    }

    func clear() {
        replaceRouteVehicles(with: nil)
        owner = nil
        display = .none
        cameraTarget = nil
    }
}
