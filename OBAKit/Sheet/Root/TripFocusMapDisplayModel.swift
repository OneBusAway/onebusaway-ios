//
//  TripFocusMapDisplayModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import Observation
import SwiftUI
import OBAKitCore

/// What the panel's map draws for an open trip sheet, and where the camera goes
/// when that trip first draws.
///
/// The panel's counterpart of `TripFocusMapLayer`, which draws on an `MKMapView`
/// the panel doesn't have. Both read the trip page's `TripMapFocus`, and both take
/// the split, the vehicle's position and the framing from `TripMapFocus.Content`.
@MainActor
@Observable
final class TripFocusMapDisplayModel {

    /// Everything the map builder needs, resolved once per update rather than in
    /// `body`, which re-runs on every sheet-height change while a sheet is dragged.
    /// Same reason as `MapSearchDisplayModel.RouteDisplay`.
    struct Display {
        let aheadColor: Color
        let routeColor: Color
        /// Under the line ahead; see `RouteArrowStyle.casingColor(for:)`.
        let casingColor: Color
        let arrowColor: Color
        /// Behind the vehicle. `nil` when less than two points of the shape are.
        let spent: ShapeLine?
        /// Ahead of the vehicle. `nil` when less than two points of the shape are.
        let ahead: ShapeLine?
        /// Along the part still ahead, spaced in meters. `TripFocusMapLayer` places
        /// its own in screen points with `RouteArrowLayout`, which this map can't.
        let arrows: [PolylineArrowPlacement]
        let stops: [TripStop]

        fileprivate var isEmpty: Bool {
            spent == nil && ahead == nil && stops.isEmpty
        }
    }

    /// One half of the shape, as the casing and the colored core drawn over
    /// it. Two polylines rather than one stroked twice, matching the separate
    /// overlays `TripFocusMapLayer` adds for each.
    struct ShapeLine {
        let casing: MKPolyline
        let core: MKPolyline
    }

    struct TripStop: Identifiable {
        let id: String
        let name: String
        let coordinate: CLLocationCoordinate2D
        let isPassed: Bool
        let isUserStop: Bool
        let isTerminal: Bool
    }

    struct TripVehicle {
        let coordinate: CLLocationCoordinate2D
        let routeType: Route.RouteType
        let isRealTime: Bool
        /// In degrees, as OBA reports it.
        let orientation: CLLocationDirection
        let staleness: VehicleMarkerStaleness
    }

    /// Where the camera should move. One-shot, like `MapSearchDisplayModel.cameraTarget`:
    /// the view applies it and calls `consumeCameraTarget()`.
    ///
    /// The rect carries no insets: room for the sheet depends on the map's size,
    /// which only the view knows, so the view pads it when it applies it.
    struct CameraTarget: Equatable {
        let rect: MKMapRect

        static func == (lhs: CameraTarget, rhs: CameraTarget) -> Bool {
            lhs.rect.origin.x == rhs.rect.origin.x && lhs.rect.origin.y == rhs.rect.origin.y
                && lhs.rect.size.width == rhs.rect.size.width && lhs.rect.size.height == rhs.rect.size.height
        }
    }

    private(set) var display: Display?
    /// Apart from `display`: an estimate moves it once a second, and `display`
    /// rebuilds every polyline.
    private(set) var vehicle: TripVehicle?
    /// Debug; see `TripMapFocus.Content.showsReportedPositions`.
    private(set) var reportedPositions: [ReportedPosition] = []
    private(set) var cameraTarget: CameraTarget?

    /// The estimate the vehicle follows; `nil` to follow the feed.
    @ObservationIgnored private var estimate: VehicleEstimate?
    /// Where the line is cut while an estimate runs; see `TripFocusMapLayer`.
    /// The focus's `estimatedSplitProgress` as last applied, which a refresh
    /// of the trip keeps.
    @ObservationIgnored private var estimatedSplitProgress: Double?
    @ObservationIgnored private var drawnContent: TripMapFocus.Content?

    /// While a trip is drawn the ambient stop pins stand down, as they do for a
    /// planned trip or a searched route: the trip's own stops are drawn instead.
    var isShowingTrip: Bool { display != nil }

    /// The trip sheet whose trip is drawn.
    var owner: AppSheetRoute? { entries.last?.owner }

    /// One entry per open trip sheet, newest last, and the newest is the one drawn.
    ///
    /// A stack, not a single slot, because a trip opened from a Stop sheet goes on
    /// top of the sheets already open, so a rider can reach a second trip through
    /// one of the first trip's stops. A covered sheet never appears again to hand
    /// its focus back when the one above it closes. Lifetime is the route stack's,
    /// for the reason `MapSearchDisplayModel.owner` gives; see
    /// `clearIfOwnerAbsent(from:)`.
    private var entries: [Entry] = []

    /// The focus is weak because the trip page owns it.
    private struct Entry {
        let owner: AppSheetRoute
        weak var focus: TripMapFocus?
    }

    /// The observations of the focus being drawn; see `draw(_:)`.
    @ObservationIgnored private var focusTasks: [Task<Void, Never>] = []

    /// The trip the camera was last framed for. Framing happens once per trip, as
    /// in `TripFocusMapLayer`: the position updates every 30s, and re-framing on
    /// each one would snatch the map back from a rider who had panned.
    @ObservationIgnored private var framedTripID: String?

    /// The rider's location for framing, or `nil` when the app may not use it.
    @ObservationIgnored private let userLocation: () -> CLLocationCoordinate2D?

    init(userLocation: @escaping () -> CLLocationCoordinate2D?) {
        self.userLocation = userLocation
    }

    isolated deinit {
        focusTasks.forEach { $0.cancel() }
    }

    /// Draws the trip `focus` describes while `owner` is on the sheet stack. A trip
    /// sheet opened over it takes the map until that one closes.
    func show(focus: TripMapFocus, owner: AppSheetRoute) {
        // The page reports its focus every time it appears, including on the way
        // back from a sheet it presented over itself. Starting over then would
        // re-frame a camera the rider may have moved.
        guard focus !== entries.last?.focus else { return }

        entries.removeAll { $0.owner == owner }
        entries.append(Entry(owner: owner, focus: focus))
        draw(focus)
    }

    /// Drops every trip whose sheet is no longer on the stack, and goes back to
    /// drawing the newest one left. Called on every change to that stack, so a
    /// drag-down, a Back tap and a `popToRoot` all end a drawing the same way.
    ///
    /// The trip page isn't asked instead. It sends a `nil` focus from
    /// `viewWillDisappear` only when `isMovingFromParent`, a navigation-stack signal
    /// that says nothing reliable about a page hosted in a SwiftUI sheet.
    ///
    /// - Parameter routes: Every route on screen, on both sheet layers; see
    ///   `SheetCoordinator.allRoutes`.
    func clearIfOwnerAbsent(from routes: [AppSheetRoute]) {
        let drawnOwner = owner
        entries.removeAll { !routes.contains($0.owner) || $0.focus == nil }
        guard owner != drawnOwner else { return }

        if let focus = entries.last?.focus {
            draw(focus)
        } else {
            clear()
        }
    }

    func clear() {
        entries.removeAll()
        cancelFocusTasks()
        framedTripID = nil
        display = nil
        vehicle = nil
        reportedPositions = []
        cameraTarget = nil
        resetEstimate()
    }

    private func resetEstimate() {
        estimate = nil
        estimatedSplitProgress = nil
        drawnContent = nil
    }

    func consumeCameraTarget() {
        cameraTarget = nil
    }

    private func cancelFocusTasks() {
        focusTasks.forEach { $0.cancel() }
        focusTasks = []
    }

    // MARK: - Rendering

    private func draw(_ focus: TripMapFocus) {
        cancelFocusTasks()
        resetEstimate()
        // Read before the first render: a focus already estimating when it is
        // shown starts split and places its vehicle at the current estimate, so
        // the estimate and the split apply only their changes.
        estimate = focus.vehicleEstimate
        estimatedSplitProgress = focus.estimatedSplitProgress
        focusTasks = [
            observeTracking(
                track: { [weak focus] in focus?.content },
                apply: { [weak self] content in self?.render(content) }
            ),
            observeTracking(
                appliesInitial: false,
                track: { [weak focus] in focus?.vehicleEstimate },
                apply: { [weak self] estimate in self?.apply(estimate) }
            ),
            observeTracking(
                appliesInitial: false,
                track: { [weak focus] in focus?.estimatedSplitProgress },
                apply: { [weak self] progress in
                    guard let self else { return }
                    estimatedSplitProgress = progress
                    render(drawnContent)
                }
            )
        ]
    }

    private func apply(_ estimate: VehicleEstimate?) {
        let wasEstimating = self.estimate != nil
        self.estimate = estimate
        guard let content = drawnContent else { return }

        let vehicle = Self.vehicle(content, estimate: estimate)
        if (estimate != nil) != wasEstimating { reportedPositions = content.reportedPositions(isEstimating: estimate != nil) }
        VehicleEstimationDriver.withGlide(to: estimate) { self.vehicle = vehicle }
    }

    private func render(_ content: TripMapFocus.Content?) {
        drawnContent = content
        guard let content else {
            display = nil
            vehicle = nil
            reportedPositions = []
            return
        }
        reportedPositions = content.reportedPositions(isEstimating: estimate != nil)

        let split = content.shapeSplit(estimatedProgress: estimatedSplitProgress)
        let aheadColor = content.aheadColor
        let display = Display(
            aheadColor: Color(uiColor: aheadColor),
            routeColor: Color(uiColor: content.routeColor),
            casingColor: Color(uiColor: RouteArrowStyle.casingColor(for: aheadColor)),
            arrowColor: Color(uiColor: RouteArrowStyle.chevronColor(on: aheadColor)),
            spent: Self.shapeLine(split.spent),
            ahead: Self.shapeLine(split.ahead),
            arrows: PolylineDirectionArrows.placements(along: split.ahead),
            // A stop whose location the feed omits costs one dot, not the trip.
            stops: content.stops.compactMap { row in
                row.coordinate.map {
                    TripStop(
                        id: row.id,
                        name: row.name,
                        coordinate: $0,
                        // As `TripStopAnnotation` draws it: the stop the bus is at
                        // isn't behind it yet.
                        isPassed: row.isPassed && !row.isVehicleHere,
                        isUserStop: row.isUserStop,
                        isTerminal: row.isTerminal
                    )
                }
            }
        )
        let vehicle = Self.vehicle(content, estimate: estimate)

        // The page publishes its focus before the trip has loaded, with nothing in
        // it to draw. Counting that as a drawn trip would hide the ambient stops
        // for nothing, and for good if the trip never loads.
        self.display = display.isEmpty && vehicle == nil ? nil : display
        self.vehicle = vehicle

        guard framedTripID != content.tripID,
              let rect = content.framingRect(split: split, userLocation: userLocation(), estimate: estimate) else { return }

        framedTripID = content.tripID
        cameraTarget = CameraTarget(rect: rect)
    }

    /// One point is not a line, and drawing it would add polylines that render as
    /// nothing.
    private static func shapeLine(_ coordinates: [CLLocationCoordinate2D]) -> ShapeLine? {
        guard coordinates.count >= 2 else { return nil }
        return ShapeLine(
            casing: MKPolyline(coordinates: coordinates, count: coordinates.count),
            core: MKPolyline(coordinates: coordinates, count: coordinates.count)
        )
    }

    /// Where the estimate puts the vehicle, or where the feed does without one.
    private static func vehicle(_ content: TripMapFocus.Content, estimate: VehicleEstimate?) -> TripVehicle? {
        guard let status = content.vehicle, let coordinate = content.vehicleCoordinate(estimate: estimate) else { return nil }
        return TripVehicle(
            coordinate: coordinate,
            routeType: content.routeType,
            isRealTime: status.isRealTime,
            orientation: estimate?.obaOrientation ?? status.orientation,
            staleness: VehicleMarkerStaleness(estimate: estimate)
        )
    }
}
