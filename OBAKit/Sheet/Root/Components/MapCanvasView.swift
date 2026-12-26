//
//  MapCanvasView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OBAKitCore
import OTPKit
import SwiftUI
import UIKit

// MARK: - Map rect padding

/// Applies `UIEdgeInsets` (view points) to an `MKMapRect` (map points) by
/// converting through the map's current scale factor. UIEdgeInsets and MKMapRect
/// use different units; the scale factor is derived from the map's rendered size.
///
/// When `mapSize` is zero (before first geometry report), falls back to expanding
/// the rect by a fraction of its own dimensions — this is unit-safe because both
/// sides are map-rect units — and avoids division by zero.
func paddedMapRect(
    _ rect: MKMapRect,
    edgePadding: UIEdgeInsets,
    mapSize: CGSize
) -> MKMapRect {
    // When the map has reported its size, calculate scale factors to convert from
    // view points (UIEdgeInsets) to map points (MKMapRect). Scale factor =
    // map-point dimension / view-point dimension.
    guard mapSize.width > 0, mapSize.height > 0 else {
        // Before first geometry report: fall back to size-proportional expansion
        // in the shape of `MapSearchDisplayModel.show(stopsForRoute:)`.
        return rect.insetBy(
            dx: -rect.size.width * 0.15,
            dy: -rect.size.height * 0.30
        )
    }

    let scaleX = rect.size.width / mapSize.width
    let scaleY = rect.size.height / mapSize.height

    // Build the padded rect by adjusting origin and size. Unlike `insetBy`, this
    // preserves asymmetric padding: OTPKit pads the bottom harder to clear the
    // sheet, and that matters most.
    var paddedRect = rect
    paddedRect.origin.x -= edgePadding.left * scaleX
    paddedRect.origin.y -= edgePadding.top * scaleY
    paddedRect.size.width += (edgePadding.left + edgePadding.right) * scaleX
    paddedRect.size.height += (edgePadding.top + edgePadding.bottom) * scaleY

    return paddedRect
}

// MARK: - MapCanvasView

/// Full-screen SwiftUI `Map` canvas rendering stops, bookmarks, rentals,
/// on-demand zones, search results, trip planner routes, and live focus overlays.
struct MapCanvasView: View {

    let application: Application
    @ObservedObject var mapViewModel: MapViewModel
    let layersModel: MapPanelLayersModel
    let searchDisplay: MapSearchDisplayModel
    let stopsObserver: MapStopsObserver
    let tripPlannerDisplay: TripPlannerMapDisplayModel
    let tripFocusDisplay: TripFocusMapDisplayModel
    let stopFocusDisplay: StopFocusMapDisplayModel
    @ObservedObject var probeController: OnDemandProbeController
    let headingObserver: MapPanelHeadingObserver
    let viewportRecorder: MapViewportRecorder

    @Binding var cameraPosition: MapCameraPosition
    @Binding var cameraSettle: MapPanelCameraCompensation.Settle?
    @Binding var mapSelection: MapPinSelection?
    @Binding var visibleRegion: MKCoordinateRegion?

    let mapSize: CGSize
    let mapBottomPadding: CGFloat
    let stopTakesMap: Bool
    let onDropPin: (CLLocationCoordinate2D) -> Void
    let onFollowStopVehicle: (StopFocusMapDisplayModel.Vehicle) -> Void
    let onFollowRouteVehicle: (RouteVehicle) -> Void

    /// Whether the map is zoomed in far enough to load and show stops. Mirrors the
    /// UIKit path's `requiredHeightToShowStops` gate so both surfaces suppress
    /// stops (and skip the stops request) at region-level zoom.
    @State private var isZoomedInForStops = false

    /// Whether stop pins show their under-pin label (matches the UIKit
    /// `shouldHideExtraStopAnnotationData` gate).
    @State private var showStopLabels = false

    /// Where each stop's label sits, from `MapStopLabelLayout`. Recomputed when
    /// the camera settles or the stops, selection or text size change; a stop
    /// missing here keeps its label below the pin.
    @State private var stopLabelPlacements: [StopID: MapStopLabelPlacement] = [:]

    /// The settled camera heading, so curbside labels and the rider's heading
    /// cone follow a rotated map.
    @State private var cameraHeading: Double = 0

    /// Height of the last settled visible map rect, in projected points. Kept so
    /// the label gate can be re-evaluated (e.g. on a map-type toggle) without
    /// waiting for the next camera move.
    @State private var visibleMapRectHeight: CGFloat?

    /// Bumped when agency alerts load. The pins read their alerts from
    /// `MapRegionManager`, which SwiftUI doesn't observe; see `hasAlert(_:)`.
    @State private var stopAlertsGeneration = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        MapReader { proxy in
            Map(position: $cameraPosition, selection: $mapSelection) {
                MapPanelUserLocation(
                    userDefaults: application.userDefaults,
                    headingObserver: headingObserver,
                    isReducedAccuracy: headingObserver.isReducedAccuracy,
                    cameraHeading: cameraHeading
                )
                onDemandZoneContent
                // Read once: it walks every route, and each stop below asks.
                let focusedStopID = routeFocusedStopID
                // Bookmark pins render at every zoom level, like the UIKit map.
                ForEach(stopsObserver.bookmarks) { bookmark in
                    if Self.isDeemphasized(bookmark.stop.id, focusedStopID: focusedStopID) {
                        stopDot(for: bookmark.stop, isBookmarked: true)
                    } else {
                        stopAnnotation(
                            for: bookmark.stop,
                            isBookmarked: true,
                            label: .name(bookmark.name),
                            accessibilityLabel: Formatters.formattedAccessibilityLabel(
                                stop: bookmark.stop,
                                bookmarkName: bookmark.name
                            )
                        )
                    }
                }
                // Regular stops show only zoomed in; `renderStops` already excludes
                // bookmarked stops and precomputes labels. Suppress them if a search
                // result, a planned trip or an open trip is drawn, as those take over
                // the map, unless a stop sheet has taken it back (see
                // `StopFocusMapDisplayModel.hidesAmbientStops`).
                if showsAmbientStops {
                    ForEach(stopsObserver.renderStops) { renderStop in
                        if Self.isDeemphasized(renderStop.id, focusedStopID: focusedStopID) {
                            stopDot(for: renderStop.stop, isBookmarked: false)
                        } else {
                            stopAnnotation(
                                for: renderStop.stop,
                                isBookmarked: false,
                                label: .routes(renderStop.routeLabel),
                                accessibilityLabel: renderStop.accessibilityLabel
                            )
                        }
                    }
                }

                // The open stop always gets a pin while its sheet has the map, even
                // when no layer above draws it: the stops layer is off, the map is
                // zoomed out, or its stop hasn't loaded around the camera yet.
                if let openStop = undrawnOpenStop {
                    stopAnnotation(
                        for: openStop,
                        isBookmarked: false,
                        label: .routes(nil),
                        accessibilityLabel: Formatters.formattedAccessibilityLabel(stop: openStop)
                    )
                }

                // Bikes and scooters step aside too while a stop's routes are drawn.
                if focusedStopID == nil {
                    rentalAnnotations
                }

                searchResultMapContent(
                    for: drawnSearchDisplay,
                    showsRouteStops: searchDisplay.showsRouteStops,
                    vehicles: searchDisplay.drawnRouteVehicles,
                    onSelectVehicle: onFollowRouteVehicle
                ) { stop in
                    application.stopIconFactory.buildSquircleIcon(
                        for: stop,
                        isBookmarked: false,
                        traits: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
                    )
                }
                tripPlannerMapContent(for: tripPlannerDisplay)
                if stopTakesMap {
                    stopFocusMapContent(for: stopFocusDisplay.display, onSelectVehicle: onFollowStopVehicle)
                } else {
                    tripFocusMapContent(
                        for: tripFocusDisplay.display,
                        vehicle: tripFocusDisplay.vehicle,
                        reportedPositions: tripFocusDisplay.reportedPositions
                    )
                }
            }
            // Long-press drops a pin, as on the UIKit map: a place to plan a trip
            // to, or find stops near. Simultaneous, so panning still works.
            .simultaneousGesture(DroppedPin.gesture { point in
                guard let coordinate = proxy.convert(point, from: .local) else { return }
                onDropPin(coordinate)
            })
            // Inside the `MapReader`, unlike the modifiers after it, because label
            // placement needs `proxy` to find each stop on screen.
            .onMapCameraChange(frequency: .onEnd) { context in
                handleCameraEnd(context, using: proxy)
            }
            // Stops arrive after the camera settles, and selection and text size
            // change without it moving: lay labels out again for each.
            .modifier(StopLabelLayoutTriggers(inputs: .init(
                stopsVersion: stopsObserver.renderVersion,
                tripAnnotationIDs: tripPlannerDisplay.annotations.map(\.id),
                selection: mapSelection,
                showsLabels: showStopLabels,
                showsAmbientStops: showsAmbientStops,
                routeFocusedStopID: routeFocusedStopID,
                undrawnOpenStopID: undrawnOpenStop?.id,
                undrawnOpenStopPosition: undrawnOpenStop.map { [$0.coordinate.latitude, $0.coordinate.longitude] },
                dynamicTypeSize: dynamicTypeSize
            )) {
                layoutStopLabels(using: proxy)
            })
        }
        // Switching Bikes on while zoomed out must raise the rental hint now, not
        // at the next camera settle. Every layer toggle moves the enabled-layer count.
        .onChange(of: layersModel.enabledLayerCount) { _, _ in
            guard let visibleMapRectHeight else { return }
            updateRentalZoomHint(visibleMapRectHeight: visibleMapRectHeight)
        }
        // Rentals hide while a stop's routes are drawn, and their hint with them.
        .onChange(of: routeFocusedStopID) { _, _ in
            guard let visibleMapRectHeight else { return }
            updateRentalZoomHint(visibleMapRectHeight: visibleMapRectHeight)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mapStopAlertsDidChange, object: application.mapRegionManager)) { _ in
            stopAlertsGeneration &+= 1
        }
        // A trip over the stop draws instead, and estimates its own vehicle.
        .onChange(of: stopTakesMap, initial: true) { _, takesMap in
            stopFocusDisplay.setSuppressed(!takesMap)
        }
        .modifier(MapPanelMapSettings(
            style: mapViewModel.mapType.styleDescriptor(showingPointsOfInterest: layersModel.showsPointsOfInterest),
            userDefaults: application.userDefaults
        ))
        // Not animated: animating a safe-area change resizes MapKit's view every
        // frame, which drew blank grid tiles and a white band under the map as
        // the sheet settled. A sheet settling on its own leaves the map where it
        // was; see `keepMapStill(paddingDelta:)`.
        .safeAreaPadding(.bottom, mapBottomPadding)
        .onChange(of: mapBottomPadding) { oldValue, newValue in
            keepMapStill(paddingDelta: newValue - oldValue)
        }
    }

    // MARK: - Camera settle & hints

    private func handleCameraEnd(_ context: MapCameraUpdateContext, using proxy: MapProxy) {
        // Without a size there's no scale, and nothing to compensate with
        // until the next settle.
        cameraSettle = mapSize.width > 0 ? MapPanelCameraCompensation.Settle(
            camera: context.camera,
            mapPointsPerScreenPoint: context.rect.width / mapSize.width,
            position: cameraPosition
        ) : nil
        viewportRecorder.record(context.rect)
        visibleRegion = context.region
        visibleMapRectHeight = context.rect.height
        cameraHeading = context.camera.heading
        // Feed the visible region to the trip planner display model so it can
        // frame results and answer region queries.
        tripPlannerDisplay.updateVisibleRegion(context.region)
        layersModel.viewportDidChange(context.rect)
        layersModel.updateViewport(mapRect: context.rect, mapSize: mapSize)
        if context.rect.width > 0 {
            stopFocusDisplay.updateScreenScale(mapSize.width / context.rect.width)
        }
        probeController.mapDidSettle(
            center: context.region.center,
            zoomLevel: OnDemandZoomLevel.level(forVisibleHeight: context.rect.height)
        )
        // Keep the "Zoom in for stops" pill in sync with the stop-loading
        // threshold by updating it before the stop-loading early return, so it
        // also works when the map is zoomed out.
        mapViewModel.updateZoomWarning(
            MapRegionManager.shouldShowZoomInWarning(forVisibleMapRectHeight: context.rect.height)
        )
        updateRentalZoomHint(visibleMapRectHeight: context.rect.height)

        // Same stop-loading zoom gate as the UIKit region-change path.
        isZoomedInForStops = context.rect.height <= MapRegionManager.requiredHeightToShowStops
        searchDisplay.updateZoom(visibleMapRectHeight: context.rect.height)
        guard isZoomedInForStops else {
            // Zoomed out: clear stops, drop labels (so bookmark pins don't
            // keep theirs painted over the map), and cancel any pending
            // request.
            showStopLabels = false
            application.mapRegionManager.cancelScheduledStopsRequest()
            stopsObserver.reset()
            return
        }
        recomputeStopLabels()
        layoutStopLabels(using: proxy)
        // Both keep running with the stops layer off, like the UIKit map:
        // its `isStopsLayerEnabled` guard still arms the request timer,
        // because the nearby stops list reads `mapRegionManager.stops`
        // directly — and `updateViewport` is the observer's prune step.
        // Only rendering is gated, in the `ForEach` above.
        stopsObserver.updateViewport(context.region)
        guard !overlayHidesAmbientStops else { return }
        application.mapRegionManager.scheduleStopsRequest(in: context.region)
    }

    /// A sheet settled at another detent and changed the map's padding: unless the
    /// app framed something since the camera settled, keep the map where it is
    /// rather than let MapKit fit the old position into the new visible area.
    private func keepMapStill(paddingDelta: CGFloat) {
        guard let cameraSettle,
              let position = MapPanelCameraCompensation.compensatedPosition(
                for: cameraPosition, settle: cameraSettle, paddingDelta: paddingDelta
              )
        else { return }

        // Never animated: the padding it answers isn't, and a glide would be the
        // jump this prevents, only slower.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            cameraPosition = position
        }
        // Ours, not a framing: a later settle may compensate again.
        if let shifted = position.camera {
            self.cameraSettle = MapPanelCameraCompensation.Settle(
                camera: shifted,
                mapPointsPerScreenPoint: cameraSettle.mapPointsPerScreenPoint,
                position: position
            )
        }
    }

    /// Same rule as the UIKit map's `MapRegionManager.rentalZoomHintStatus`, fed
    /// from this map's own camera rather than the unhosted `MKMapView`.
    private func updateRentalZoomHint(visibleMapRectHeight height: Double) {
        mapViewModel.updateRentalZoomHint(MapRegionManager.shouldShowRentalZoomHint(
            forVisibleMapRectHeight: height,
            rentalLayerEnabled: application.mapRegionManager.isAnyRentalLayerShowing && routeFocusedStopID == nil
        ))
    }

    // MARK: - Stops & annotations

    /// What a stop pin shows next to it.
    enum StopPinLabel {
        /// A bookmark's name, in outlined text below the pin.
        case name(String?)
        /// A stop's routes, in a fused pill placed by `MapStopLabelLayout`.
        case routes(MapRouteLabel?)
    }

    /// Whether `stop` has an alert. Reads `stopAlertsGeneration`, so the pins
    /// are drawn again when alerts load after them.
    private func hasAlert(_ stop: Stop) -> Bool {
        _ = stopAlertsGeneration
        return application.mapRegionManager.hasAlert(for: stop)
    }

    /// A stop pin with an optional label. The empty `Annotation` title
    /// suppresses MapKit's callout; VoiceOver reads `accessibilityLabel` on the
    /// icon, which already includes the stop's full route list, so the visible
    /// labels are hidden from it.
    @MapContentBuilder
    private func stopAnnotation(
        for stop: Stop,
        isBookmarked: Bool,
        label: StopPinLabel,
        accessibilityLabel: String
    ) -> some MapContent {
        // Out here, where the map's body reads it, so an alert update redraws the pin.
        let alertState = StopAnnotationView.alertState(hasAlert: hasAlert(stop))
        Annotation("", coordinate: stop.coordinate) {
            let pin = Image(uiImage: application.stopIconFactory.buildSquircleIcon(
                for: stop,
                isBookmarked: isBookmarked,
                traits: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
            ))

            pin.mapPinLabel(
                placement: stopLabelPlacements[stop.id] ?? .below,
                contentLayoutDirection: layoutDirection
            ) {
                switch label {
                case .name(let name):
                    stopLabel(name)
                case .routes(let routeLabel):
                    if showStopLabels, let routeLabel {
                        MapRoutePill(label: routeLabel)
                            .allowsHitTesting(false)
                    }
                }
            }
            // One element per stop: inside a map annotation the labels' own
            // `accessibilityHidden` didn't keep their text out of VoiceOver.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            // "Service alert", as the UIKit pin says.
            .accessibilityValue(Text(alertState ?? ""))
            // Selecting the pin opens the stop, as the rental markers say.
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(StopAnnotationView.accessibilityHint)
        }
        .tag(MapPinSelection.stop(stop.id))
    }

    /// A stop other than the open one while its routes are drawn: a small dot
    /// rather than a pin, so the routes read first. No label, no selection tag
    /// and no hit testing, so it can't be tapped, and hidden from VoiceOver,
    /// which reaches stops through the open stop's sheet meanwhile. Bookmarks
    /// keep the brand colour, so they still stand apart.
    @MapContentBuilder
    private func stopDot(for stop: Stop, isBookmarked: Bool) -> some MapContent {
        Annotation("", coordinate: stop.coordinate, anchor: .center) {
            Circle()
                .fill(isBookmarked ? Color(uiColor: ThemeColors.shared.brand) : Color(uiColor: .systemGray))
                .frame(width: Self.stopDotDiameter, height: Self.stopDotDiameter)
                .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1.5))
                .opacity(0.8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private static let stopDotDiameter: CGFloat = 9

    /// The stop whose routes are drawn on the map, when they are. Every other
    /// stop is then a dot (`stopDot(for:isBookmarked:)`), and bikes and
    /// scooters hide, with their zoom hint.
    private var routeFocusedStopID: StopID? {
        guard stopTakesMap,
              let display = stopFocusDisplay.display, !display.routes.isEmpty,
              case .stopDetails(let stopID, _) = stopFocusDisplay.owner
        else { return nil }
        return stopID
    }

    /// Whether `stopID` draws as a dot while `focusedStopID`'s routes are
    /// drawn; see `stopDot(for:isBookmarked:)` and `routeFocusedStopID`.
    private static func isDeemphasized(_ stopID: StopID, focusedStopID: StopID?) -> Bool {
        guard let focusedStopID else { return false }
        return stopID != focusedStopID
    }

    /// Whether ambient (non-bookmarked) stops draw. Hidden while a search
    /// result, a planned trip or an open trip takes over the map, except for a
    /// stop sheet that has taken the map over a route or a trip.
    private var showsAmbientStops: Bool {
        isZoomedInForStops
            && layersModel.isStopsLayerEnabled
            && !overlayHidesAmbientStops
    }

    /// See `StopFocusMapDisplayModel.hidesAmbientStops(stopTakesMap:showsRoute:showsTrip:showsPlannedTrip:)`.
    private var overlayHidesAmbientStops: Bool {
        StopFocusMapDisplayModel.hidesAmbientStops(
            stopTakesMap: stopTakesMap,
            showsRoute: searchDisplay.suppressesAmbientStops,
            showsTrip: tripFocusDisplay.isShowingTrip,
            showsPlannedTrip: tripPlannerDisplay.isShowingTrip
        )
    }

    /// The search display to draw. A stop sheet opened over a drawn route takes
    /// the map, as it does over a trip, and draws its own routes in place of it.
    /// The open stop keeps a pin either way; see `undrawnOpenStop`.
    private var drawnSearchDisplay: MapSearchDisplayModel.Display {
        if stopTakesMap, case .route = searchDisplay.display { return .none }
        return searchDisplay.display
    }

    /// The open stop, when its sheet has the map and neither the bookmarks nor
    /// the ambient stops already draw it.
    private var undrawnOpenStop: Stop? {
        guard stopTakesMap, let stop = stopFocusDisplay.openStop else { return nil }
        if stopsObserver.bookmarks.contains(where: { $0.stop.id == stop.id }) { return nil }
        if showsAmbientStops, stopsObserver.renderStops.contains(where: { $0.id == stop.id }) { return nil }
        return stop
    }

    // MARK: - Stop label layout

    /// Finds each on-screen stop with `proxy` and decides where its label goes,
    /// so labels stay below their pins unless that would overlap something.
    private func layoutStopLabels(using proxy: MapProxy) {
        guard showStopLabels, mapSize.width > 0, mapSize.height > 0 else {
            if !stopLabelPlacements.isEmpty { stopLabelPlacements = [:] }
            return
        }
        // A margin as wide as the widest label (3.5 pins, the spec's cap), so a
        // label reaching in from a pin just off screen still blocks one on it.
        let margin = -MapStopLabelLayout().pinSize * 3.5
        let bounds = CGRect(origin: .zero, size: mapSize).insetBy(dx: margin, dy: margin)

        var candidates: [MapStopLabelLayout.Candidate] = []
        var unlabeledPins: [CGPoint] = []
        for pin in collectLabeledPins() {
            guard let point = proxy.convert(pin.stop.coordinate, to: .local), bounds.contains(point) else { continue }
            guard let labelSize = pin.labelSize else {
                unlabeledPins.append(point)
                continue
            }
            candidates.append(.init(
                id: pin.stop.id,
                center: point,
                labelSize: labelSize,
                direction: pin.direction,
                isRequired: pin.isRequired
            ))
        }

        // The trip planner's cards hang above their coordinates; route pills
        // stay off them as they stay off pins (#1753).
        let tripCards: [CGRect] = tripPlannerDisplay.annotations.compactMap { annotation in
            guard let point = proxy.convert(annotation.coordinate, to: .local) else { return nil }
            return TripPlannerCardMetrics.rect(size: annotation.cardSize, at: point)
        }

        let placements = MapStopLabelLayout().layout(
            candidates,
            obstaclePins: unlabeledPins,
            obstacleRects: tripCards,
            viewportCenter: CGPoint(x: mapSize.width / 2, y: mapSize.height / 2),
            heading: cameraHeading,
            previous: stopLabelPlacements
        )
        if placements != stopLabelPlacements {
            stopLabelPlacements = placements
        }
    }

    private func collectLabeledPins() -> [LabeledPin] {
        var selectedStopID: StopID?
        if case .stop(let id) = mapSelection { selectedStopID = id }

        // Bookmarks always keep their name below the pin (no direction, so no
        // curbside move); they take part so route pills avoid them. The
        // selected stop's pill is required too.
        var pins: [LabeledPin] = stopsObserver.bookmarks.map { bookmark in
            LabeledPin(
                stop: bookmark.stop,
                labelSize: bookmark.name.isEmpty ? nil : Self.bookmarkLabelSize(bookmark.name),
                direction: .unknown,
                isRequired: true
            )
        }
        // Its pin has no label, but a route pill still stays off it.
        pins += undrawnOpenStop.map {
            [LabeledPin(stop: $0, labelSize: nil, direction: $0.direction, isRequired: false)]
        } ?? []
        if showsAmbientStops {
            pins += stopsObserver.renderStops.map { renderStop in
                let size = renderStop.routeLabel.map {
                    MapRoutePill.estimatedSize(for: $0, dynamicTypeSize: dynamicTypeSize)
                }
                return LabeledPin(
                    stop: renderStop.stop,
                    labelSize: size,
                    direction: renderStop.stop.direction,
                    isRequired: renderStop.id == selectedStopID
                )
            }
        }

        // A dot has no label, and is too small to keep one off it.
        if let focusedStopID = routeFocusedStopID {
            pins.removeAll { Self.isDeemphasized($0.stop.id, focusedStopID: focusedStopID) }
        }
        return pins
    }

    /// A pin on screen and its label, before projection: the input to
    /// `layoutStopLabels`. `labelSize` is `nil` for a pin with no label.
    private struct LabeledPin {
        let stop: Stop
        let labelSize: CGSize?
        let direction: Direction
        let isRequired: Bool
    }

    /// The bookmark name label's font and outline, shared by `stopLabel` and
    /// `bookmarkLabelSize` so drawing and measuring can't drift apart.
    private static let bookmarkLabelFont = UIFont.systemFont(ofSize: 11, weight: .bold)
    private static let bookmarkLabelOutlineWidth: CGFloat = 1

    /// The size of a bookmark's name label (`stopLabel`). Measured on one line:
    /// `fixedSize()` gives the label its ideal, unwrapped width.
    private static func bookmarkLabelSize(_ name: String) -> CGSize {
        let size = (name as NSString).size(withAttributes: [.font: bookmarkLabelFont])
        let ring = bookmarkLabelOutlineWidth * 2
        return CGSize(width: ceil(size.width) + ring, height: ceil(bookmarkLabelFont.lineHeight) + ring)
    }

    private func tag(for item: RentalMapItem) -> MapPinSelection {
        switch item {
        case .single(let rental): return .rental(rental.id)
        case .cluster(let id, _, _): return .rentalCluster(id)
        }
    }

    @MapContentBuilder
    private var rentalAnnotations: some MapContent {
        // Out here, where the map's body reads it, so crossing the zoom redraws the markers.
        let showsFuelLabels = layersModel.showsFuelLabels
        ForEach(layersModel.rentalItems) { item in
            Annotation("", coordinate: item.coordinate) {
                switch item {
                case .single(let rental):
                    RentalMapMarker(rental: rental, showsFuelLabel: showsFuelLabels)
                case .cluster(_, _, let members):
                    RentalClusterMapMarker(count: members.count)
                }
            }
            .tag(tag(for: item))
        }
    }

    /// Zones under everything else, as on the UIKit map. Halos come first in
    /// `onDemandZones`, so they draw beneath the strokes; markers are empty at
    /// street level.
    @MapContentBuilder
    private var onDemandZoneContent: some MapContent {
        ForEach(layersModel.onDemandZones) { zone in
            MapPolygon(zone.polygon)
                .foregroundStyle(Color(uiColor: zone.color).opacity(zone.style.fillAlpha))
                .stroke(Color(uiColor: zone.color).opacity(zone.style.strokeAlpha), lineWidth: zone.style.lineWidth)
                .mapOverlayLevel(level: .aboveRoads)
        }
        ForEach(layersModel.onDemandMarkers) { marker in
            Marker(marker.title ?? "", systemImage: "car.fill", coordinate: marker.coordinate)
                .tint(Color(uiColor: marker.color))
                .tag(MapPinSelection.onDemandZone(marker.id))
        }
    }

    /// Re-evaluates `showStopLabels` from the last settled viewport height and
    /// the labels default. Called from the camera-change handler. Zoomed-out
    /// viewports keep labels off (bookmark pins shouldn't carry labels over the
    /// whole-region map).
    private func recomputeStopLabels() {
        guard isZoomedInForStops, let rectHeight = visibleMapRectHeight else {
            showStopLabels = false
            return
        }
        // Same zoom threshold and Settings toggle as the classic map, but no
        // standard-map-type check: the opaque route pill (and the outlined
        // bookmark names) stay legible on satellite imagery, where the classic
        // map's stroked text doesn't.
        showStopLabels = MapRegionManager.shouldShowExtraStopData(forVisibleMapRectHeight: rectHeight)
            && application.userDefaults.bool(forKey: MapRegionManager.mapViewShowsStopAnnotationLabelsDefaultsKey)
    }

    /// The under-pin label, bold with a `systemBackground` outline so it reads
    /// over the muted map (approximates the UIKit stroked label).
    @ViewBuilder
    private func stopLabel(_ label: String?) -> some View {
        if showStopLabels, let label, !label.isEmpty {
            // `Text` can't render a glyph stroke, so approximate the UIKit map's
            // stroked label with a `systemBackground` outline ring.
            MapLabelOutline(color: Color(uiColor: .systemBackground), width: Self.bookmarkLabelOutlineWidth) {
                Text(label)
                    .font(Font(Self.bookmarkLabelFont))
                    .foregroundStyle(Color(uiColor: .label))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize()
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Stop label layout triggers

/// Calls `relayout` when anything other than the camera changes where stop
/// labels go. Its own modifier so `MapCanvasView.body` stays inside the
/// type checker's budget.
private struct StopLabelLayoutTriggers: ViewModifier {
    struct Inputs: Equatable {
        /// Moves with the stops, their routes and the bookmarks; see
        /// `MapStopsObserver.renderVersion`.
        let stopsVersion: Int
        /// Trip planner cards are obstacles for route pills.
        let tripAnnotationIDs: [String]
        let selection: MapPinSelection?
        let showsLabels: Bool
        let showsAmbientStops: Bool
        /// Its routes drawn, every other stop is a dot, with no label.
        let routeFocusedStopID: StopID?
        /// The pin the panel draws itself; see `undrawnOpenStop`.
        let undrawnOpenStopID: StopID?
        /// The response can move the same stop, so its coordinate counts too.
        let undrawnOpenStopPosition: [Double]?
        let dynamicTypeSize: DynamicTypeSize
    }

    let inputs: Inputs
    let relayout: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: inputs) { _, _ in relayout() }
    }
}
