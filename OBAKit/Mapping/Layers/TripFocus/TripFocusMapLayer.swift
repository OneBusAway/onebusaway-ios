//
//  TripFocusMapLayer.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OBAKitCore
import UIKit

/// Draws one trip and nothing else: its shape split into the part already
/// travelled and the part still ahead, a dot for every stop, a marker at the
/// terminal, and the vehicle.
///
/// Presentation-driven like `StopRouteFocusMapLayer` — begun when the trip page
/// is pushed and ended when it goes away — so `viewportDidChange` only lays the
/// direction chevrons out again for the new zoom, and there is no zoom gate. A trip
/// spans far more than a stop-density viewport, and culling it by visible-rect
/// height would hide the line exactly when it is most useful.
@MainActor
final class TripFocusMapLayer: NSObject, MapLayer {

    /// Shared with the map panel's `tripFocusMapContent`, so a trip is drawn the
    /// same on every map.
    enum Style {
        /// The half still ahead: wide enough to carry its direction chevrons, over a
        /// casing of the route color darkened. See `RouteArrowStyle`.
        static let coreWidth: CGFloat = 9
        static let casingExtraWidth = RouteArrowStyle.casingExtraWidth
        /// The travelled half is thinner as well as gray: it is context, not the
        /// thing the rider is tracking. It keeps a white casing, which reads on a
        /// gray line where a darkened gray would not.
        static let spentCoreWidth: CGFloat = 4
        static let spentCasingExtraWidth: CGFloat = 4
        static let spentAlpha: CGFloat = 0.85

        /// Stop dots: the rider's own stop largest, then the terminals, then the rest.
        static let userStopDiameter: CGFloat = 16
        static let terminalStopDiameter: CGFloat = 14
        static let stopDiameter: CGFloat = 10
        static let stopRingWidth: CGFloat = 2.5

        /// The vehicle marker's dot, the size of `PulsingVehicleAnnotationView`'s frame.
        static let vehicleDiameter: CGFloat = 32
    }

    // MARK: - MapLayer

    static let layerID = "tripFocus"

    var id: String { Self.layerID }
    var title: String { Strings.followedTrip }
    let iconName = "point.topleft.down.to.point.bottomright.curvepath"
    var tintColor: UIColor { ThemeColors.shared.brand }
    let group = MapLayerGroup.transit
    let isEnabledByDefault = true
    let availability = MapLayerAvailability.available
    /// No zoom gate — see the type doc.
    let zoomWindow = MapLayerZoomWindow(maxVisibleHeight: .greatestFiniteMagnitude)
    let densityBudget = 128
    let isClusterable = false
    let refreshPolicy = MapLayerRefreshPolicy.static
    let staleAfter: Duration? = nil

    // MARK: - State

    private let mapView: MKMapView

    private var focus: TripMapFocus?
    private var observationTasks: [Task<Void, Never>] = []

    private var shapeOverlays: [TripShapeOverlay] = []
    /// Where the line is cut while an estimate runs, as MapKit's unit distance.
    /// Both halves are then drawn over the whole shape, one stroked up to here and
    /// the other from here, so a tick moves the join without replacing the line.
    /// `nil` when the line is cut by splitting the shape itself.
    private var strokeCut: CGFloat?
    private var stopAnnotations: [TripStopAnnotation] = []
    /// What the direction chevrons on the line ahead keep clear of.
    private let arrowContext = RouteArrowContext()
    private var vehicleAnnotation: VehicleAnnotation?
    /// Debug; see `TripMapFocus.Content.showsReportedPositions`.
    private var reportedPositionAnnotations: [ReportedPositionAnnotation] = []

    /// The trip the camera has already been framed for. Framing happens once per
    /// trip, not once per refresh: the position updates every 30s, and re-framing
    /// on each one would snatch the map back from a rider who had panned away.
    private var framedTripID: String?

    // MARK: - Estimated position

    /// The estimate the marker is following, or `nil` to follow the feed.
    private var estimate: VehicleEstimate?

    init(mapView: MKMapView) {
        self.mapView = mapView
        super.init()

        // Self-registered rather than added to `MapRegionManager.registerAnnotationViews`:
        // this view is meaningless outside this layer, and registering it here
        // keeps the dequeue and the registration in one file.
        mapView.register(
            TripStopAnnotationView.self,
            forAnnotationViewWithReuseIdentifier: TripStopAnnotationView.reuseIdentifier
        )
        mapView.register(
            ReportedPositionAnnotationView.self,
            forAnnotationViewWithReuseIdentifier: ReportedPositionAnnotationView.reuseIdentifier
        )
    }

    isolated deinit {
        observationTasks.forEach { $0.cancel() }
    }

    // MARK: - Presentation lifecycle

    /// Called when the trip page is pushed.
    func begin(focus: TripMapFocus) {
        reset()
        self.focus = focus
        // Read before the first render: a focus already estimating when it is
        // shown places its vehicle at the current estimate, so the estimate and
        // the split apply only their changes.
        estimate = focus.vehicleEstimate

        // Three observations because the three change at different rates: a
        // refresh redraws the trip, an estimate tick only moves the marker and
        // the line's cut.
        observationTasks = [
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
                apply: { [weak self] progress in self?.redrawShape(estimatedProgress: progress) }
            )
        ]
    }

    /// Called when the trip page goes away.
    func end() {
        reset()
    }

    private func reset() {
        observationTasks.forEach { $0.cancel() }
        observationTasks = []
        focus = nil
        framedTripID = nil
        estimate = nil
        removeAllContent()
    }

    // MARK: - Rendering

    private func render(_ content: TripMapFocus.Content?) {
        // Shape and stops are cheap to replace. The vehicle marker is not:
        // removing it dismisses any callout and pops the pin instead of sliding
        // it. See `drawVehicle`.
        removeShapeAndStops()

        guard let content else {
            removeVehicle()
            return
        }

        // Split once: the drawing and the camera have to agree about which half
        // of the shape is still ahead of the bus.
        let split = content.shapeSplit(estimatedProgress: focus?.estimatedSplitProgress)

        drawStops(content)
        // Before the shape, so its first draw already knows where this trip's stops are.
        refreshArrowMarkers()
        drawShape(content, estimatedProgress: focus?.estimatedSplitProgress)
        drawVehicle(content)
        drawReportedPositions(content)
        frameCameraIfNeeded(content, split: split)
    }

    private func drawShape(_ content: TripMapFocus.Content, estimatedProgress: Double?) {
        // Spent first, then ahead, so where the two meet the live half wins the
        // z-order. Casing before core within each, for the same reason.
        if let estimatedProgress {
            strokeCut = TripShapeSplit.unitDistance(coordinates: content.shape, atFraction: estimatedProgress)
            add(coordinates: content.shape, isSpent: true)
            add(coordinates: content.shape, isSpent: false, color: content.aheadColor)
        } else {
            strokeCut = nil
            let split = content.shapeSplit()
            add(coordinates: split.spent, isSpent: true)
            add(coordinates: split.ahead, isSpent: false, color: content.aheadColor)
        }
    }

    /// Strokes `renderer` up to the cut, or from it, per `strokeCut`.
    private func applyStrokeCut(to renderer: MKPolylineRenderer, for overlay: TripShapeOverlay) {
        if overlay.isSpent {
            renderer.strokeEnd = strokeCut ?? 1
        } else {
            renderer.strokeStart = strokeCut ?? 0
        }
    }

    private func add(coordinates: [CLLocationCoordinate2D], isSpent: Bool, color: UIColor? = nil) {
        guard coordinates.count >= 2 else { return }

        // Only the half ahead points the way: behind the bus, there is no way left to go.
        let parts: [RouteLinePart] = isSpent ? [.casing, .core] : [.casing, .core, .arrows]
        let overlays = parts.map { TripShapeOverlay.make(coordinates: coordinates, isSpent: isSpent, part: $0, color: color) }
        shapeOverlays.append(contentsOf: overlays)
        mapView.addOverlays(overlays, level: .aboveRoads)
    }

    /// The stops the line ahead keeps clear of: this trip's dots and whatever stops
    /// the map shows.
    private func refreshArrowMarkers() {
        arrowContext.refresh(from: mapView, redrawing: shapeOverlays)
    }

    private func drawStops(_ content: TripMapFocus.Content) {
        // A stop whose location the feed omits costs one dot, not the trip.
        stopAnnotations = content.stops.compactMap { row in
            row.coordinate.map {
                TripStopAnnotation(row: row, coordinate: $0, routeColor: content.routeColor)
            }
        }
        mapView.addAnnotations(stopAnnotations)
    }

    private func drawVehicle(_ content: TripMapFocus.Content) {
        guard let status = content.vehicle, let coord = content.vehicleCoordinate(estimate: estimate) else {
            removeVehicle()
            return
        }

        if let existing = vehicleAnnotation, Self.isSameVehicle(existing.tripStatus, status) {
            // `tripStatus`'s didSet writes lastKnownLocation onto coordinate
            // immediately. Restore `from` so `VehicleCoordinateUpdate` can
            // interpolate instead of that assignment teleporting the pin.
            let from = existing.coordinate
            existing.tripStatus = status
            existing.coordinate = from
            // An estimate moves the marker itself; the reported fix is older.
            if estimate == nil || estimate?.coordinate.isNullIsland == true {
                VehicleCoordinateUpdate.apply(from: from, to: coord, on: existing)
            }
            if let view = mapView.view(for: existing) as? PulsingVehicleAnnotationView {
                view.realTimeAnnotationColor = content.routeColor
                view.applyTripStatus(status)
                view.applyEstimate(estimate)
            }
            return
        }

        removeVehicle()
        let annotation = VehicleAnnotation(tripStatus: status)
        annotation.coordinate = coord
        vehicleAnnotation = annotation
        mapView.addAnnotation(annotation)
    }

    /// Moves the marker to `estimate`, or back to the reported fix for `nil`.
    private func apply(_ estimate: VehicleEstimate?) {
        let wasEstimating = self.estimate != nil
        self.estimate = estimate

        if let vehicleAnnotation {
            let view = mapView.view(for: vehicleAnnotation) as? PulsingVehicleAnnotationView
            if let estimate, !estimate.coordinate.isNullIsland {
                VehicleCoordinateUpdate.follow(
                    vehicleAnnotation, to: estimate.coordinate, snap: estimate.shouldSnap,
                    duration: VehicleEstimationDriver.glideDuration(for: estimate), in: mapView
                )
                view?.applyEstimate(estimate)
            } else if let content = focus?.content, let coordinate = content.vehicleCoordinate {
                VehicleCoordinateUpdate.apply(from: vehicleAnnotation.coordinate, to: coordinate, on: vehicleAnnotation)
                if let status = content.vehicle { view?.applyTripStatus(status) }
                view?.applyEstimate(nil)
            } else {
                removeVehicle()
            }
        } else if let content = focus?.content, content.vehicleCoordinate(estimate: estimate) != nil {
            drawVehicle(content)
        }

        if (estimate != nil) != wasEstimating { drawReportedPositions(focus?.content) }
    }

    private func drawReportedPositions(_ content: TripMapFocus.Content?) {
        mapView.removeAnnotations(reportedPositionAnnotations)
        reportedPositionAnnotations.removeAll()
        reportedPositionAnnotations = (content?.reportedPositions(isEstimating: estimate != nil) ?? []).map {
            ReportedPositionAnnotation(kind: $0.kind, coordinate: $0.coordinate)
        }
        mapView.addAnnotations(reportedPositionAnnotations)
    }

    /// The line alone, cut where the marker is; the stops and the vehicle stay.
    private func redrawShape(estimatedProgress: Double?) {
        guard let content = focus?.content else { return }
        if let estimatedProgress, strokeCut != nil {
            // Already drawn whole: only the cut moves.
            strokeCut = TripShapeSplit.unitDistance(coordinates: content.shape, atFraction: estimatedProgress)
            for overlay in shapeOverlays {
                guard let renderer = mapView.renderer(for: overlay) as? MKPolylineRenderer else { continue }
                applyStrokeCut(to: renderer, for: overlay)
                renderer.setNeedsDisplay()
            }
            return
        }
        mapView.removeOverlays(shapeOverlays)
        shapeOverlays.removeAll()
        drawShape(content, estimatedProgress: estimatedProgress)
        refreshArrowMarkers()
    }

    /// Same bus, not merely the same trip: a block handoff should replace the
    /// marker rather than interpolate across the depot. Missing vehicle IDs
    /// still count as the same marker — this layer only ever draws one.
    private static func isSameVehicle(_ existing: TripStatus?, _ incoming: TripStatus) -> Bool {
        guard let existing else { return false }
        if let existingID = existing.vehicleID, let incomingID = incoming.vehicleID {
            return existingID == incomingID
        }
        return true
    }

    /// The part of the map this layer may frame into — everything the host isn't
    /// covering with a sheet or a toolbar. Supplied by the host because only the
    /// host knows its own chrome; see `MapViewController.tripCameraInsets()`.
    /// Unset, the framing respects the safe area and nothing else.
    var cameraInsets: (() -> UIEdgeInsets)?

    /// See `TripMapFocus.Content.framingRect(split:userLocation:estimate:)` for what is framed.
    private func frameCameraIfNeeded(_ content: TripMapFocus.Content, split: TripShapeSplit.Result) {
        guard framedTripID != content.tripID,
              let rect = content.framingRect(split: split, userLocation: userCoordinate, estimate: estimate) else { return }

        framedTripID = content.tripID
        mapView.setVisibleMapRect(rect, edgePadding: framingInsets(), animated: true)
    }

    private func framingInsets() -> UIEdgeInsets {
        cameraInsets?() ?? MapCameraInsets.insets(mapSize: mapView.bounds.size, safeArea: mapView.safeAreaInsets)
    }

    /// The blue dot, when there is one. Gated on `showsUserLocation` so a rider
    /// who has location off doesn't get the camera framed around a stale fix.
    private var userCoordinate: CLLocationCoordinate2D? {
        guard mapView.showsUserLocation else { return nil }
        return mapView.userLocation.location?.coordinate
    }

    private func removeAllContent() {
        removeShapeAndStops()
        removeVehicle()
    }

    private func removeShapeAndStops() {
        mapView.removeOverlays(shapeOverlays)
        mapView.removeAnnotations(stopAnnotations)
        shapeOverlays.removeAll()
        stopAnnotations.removeAll()
    }

    private func removeVehicle() {
        if let vehicleAnnotation {
            mapView.removeAnnotation(vehicleAnnotation)
        }
        vehicleAnnotation = nil
        mapView.removeAnnotations(reportedPositionAnnotations)
        reportedPositionAnnotations.removeAll()
    }

    // MARK: - MapLayer conformance

    func renderer(for overlay: MKOverlay, in mapView: MKMapView) -> MKOverlayRenderer? {
        guard let overlay = overlay as? TripShapeOverlay else { return nil }

        let color = overlay.color ?? tintColor
        let renderer: MKPolylineRenderer
        if overlay.isSpent {
            renderer = MKPolylineRenderer(polyline: overlay)
            renderer.lineWidth = overlay.isCasing ? Style.spentCoreWidth + Style.spentCasingExtraWidth : Style.spentCoreWidth
            renderer.strokeColor = overlay.isCasing ? .white : .systemGray3
        } else {
            switch overlay.part {
            case .casing:
                renderer = MKPolylineRenderer(polyline: overlay)
                renderer.lineWidth = Style.coreWidth + Style.casingExtraWidth
                renderer.strokeColor = RouteArrowStyle.casingColor(for: color)
            case .core:
                renderer = MKPolylineRenderer(polyline: overlay)
                renderer.lineWidth = Style.coreWidth
                renderer.strokeColor = color
            case .arrows:
                renderer = RouteArrowRenderer(polyline: overlay, routeColor: color, context: arrowContext)
                renderer.lineWidth = Style.coreWidth
            }
        }
        renderer.lineCap = .round
        renderer.lineJoin = .round
        renderer.alpha = overlay.isSpent ? Style.spentAlpha : 1
        applyStrokeCut(to: renderer, for: overlay)

        return renderer
    }

    func annotationView(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        if annotation is TripStopAnnotation {
            return mapView.dequeueReusableAnnotationView(
                withIdentifier: TripStopAnnotationView.reuseIdentifier,
                for: annotation
            )
        }
        if annotation is ReportedPositionAnnotation {
            return mapView.dequeueReusableAnnotationView(
                withIdentifier: ReportedPositionAnnotationView.reuseIdentifier,
                for: annotation
            )
        }

        // Claimed here rather than left to the map's own handling so the marker
        // picks up this trip's route color; layers get first claim.
        guard annotation === vehicleAnnotation else { return nil }

        let view = mapView.dequeueReusableAnnotationView(
            withIdentifier: MKMapView.reuseIdentifier(for: PulsingVehicleAnnotationView.self),
            for: annotation
        ) as? PulsingVehicleAnnotationView
        view?.realTimeAnnotationColor = focus?.content?.routeColor ?? tintColor
        view?.applyEstimate(estimate)
        return view
    }

    func detailViewController(for annotation: MKAnnotation) -> UIViewController? { nil }

    func activate() { }

    func deactivate() { end() }

    /// Selection-driven, not viewport-driven — see the type doc. A new zoom only
    /// lays the arrows out again: they are sized and spaced in screen points.
    func viewportDidChange(_ mapRect: MKMapRect?) {
        guard focus != nil else { return }
        arrowContext.refreshScale(from: mapView, redrawing: shapeOverlays)
    }

    func stopMarkersDidChange() {
        guard focus != nil else { return }
        refreshArrowMarkers()
    }

    /// The map can be cleared out from under a layer (a region change, a search
    /// reset). Drop the bookkeeping rather than leave it pointing at annotations
    /// the map no longer has, which would make the next `removeAllContent` a
    /// no-op and leak the following trip's markers on top.
    func mapAnnotationsWereCleared() {
        stopAnnotations.removeAll()
        vehicleAnnotation = nil
        reportedPositionAnnotations.removeAll()
    }

    func mapOverlaysWereCleared() {
        shapeOverlays.removeAll()
    }
}
