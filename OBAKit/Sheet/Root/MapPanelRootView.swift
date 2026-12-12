//
//  MapPanelRootView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

// swiftlint:disable file_length

import MapKit
import SwiftUI
import OBAKitCore
import OTPKit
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

// MARK: - MapPanelBottomPadding

/// Computes detent-aware bottom safe-area padding for `MapPanelRootView`'s Map,
/// ensuring map annotations, user location, and camera viewports remain visible above
/// the currently active sheet without slipping underneath.
///
/// That holds for the sheet's height when something is framed. Once the camera
/// has settled, a sheet that grows later keeps the map still
/// (`MapPanelCameraCompensation`) rather than refitting it, so an earlier
/// framing can end up partly under the sheet.
struct MapPanelBottomPadding {
    /// Minimum height (in points) of visible map retained at the top of the screen
    /// when the sheet is expanded to `.large` or `largeDetent`, avoiding viewport collapse.
    static let minimumVisibleMapHeight: CGFloat = 120

    /// Minimum bottom padding floor (in points) applied to the map at collapsed sheet detents
    /// to ensure Apple's logo and Legal link remain completely visible and tappable above
    /// floating controls (such as the current-location button).
    static let minimumPaddingFloor: CGFloat = 180

    /// Calculates effective bottom safe area padding for the map given the
    /// height of the tallest sheet and total map height.
    static func effectivePadding(
        sheetHeight: CGFloat,
        totalMapHeight: CGFloat,
        floor: CGFloat = minimumPaddingFloor
    ) -> CGFloat {
        guard totalMapHeight > 0 else {
            return floor
        }
        let maxAllowed = max(floor, totalMapHeight - minimumVisibleMapHeight)
        return min(max(sheetHeight, floor), maxAllowed)
    }

    /// Selects the largest sheet height among all currently visible sheets on screen.
    ///
    /// When sheets are stacked (e.g. `.tripPlanner` or `.stopDetails` opened over `.home` or `.mapItem`),
    /// the base sheet remains visible peeking beneath. If the top sheet is at a small detent
    /// (e.g. 80pt tip), the map's safe area padding must follow the tallest visible sheet so map
    /// annotations and camera framing do not slip under the taller underlying sheet.
    ///
    /// Updates padding when the sheet detent settles rather than on every frame of a drag, preventing
    /// viewport jitter, unnecessary body re-evaluations, and stop reload churn while the sheet is in motion.
    static func tallestVisibleSheetHeight<Route: Hashable>(
        visibleRoutes: [Route],
        detentForRoute: (Route) -> PresentationDetent,
        halfScreenHeight: CGFloat,
        totalMapHeight: CGFloat,
        homeCollapsedHeight: CGFloat,
        defaultHeight: CGFloat = minimumPaddingFloor
    ) -> CGFloat {
        guard !visibleRoutes.isEmpty else {
            return defaultHeight
        }
        let heights = visibleRoutes.map { route in
            estimatedHeight(
                for: detentForRoute(route),
                halfScreenHeight: halfScreenHeight,
                totalMapHeight: totalMapHeight,
                homeCollapsedHeight: homeCollapsedHeight
            )
        }
        return heights.max() ?? defaultHeight
    }

    /// Resolves the height in points for a given `PresentationDetent`.
    ///
    /// - Parameter homeCollapsedHeight: The collapsed home sheet as drawn, from
    ///   `HomeSheetMetrics`, which redraws the map when the search row's measured
    ///   height changes.
    static func estimatedHeight(
        for detent: PresentationDetent,
        halfScreenHeight: CGFloat,
        totalMapHeight: CGFloat,
        homeCollapsedHeight: CGFloat
    ) -> CGFloat {
        if detent == AppSheetRoute.homeCollapsedDetent {
            return homeCollapsedHeight
        } else if detent == AppSheetRoute.stopCollapsedDetent {
            // The collapsed stop sheet (#1751), not half the screen: without this
            // it fell to the default below and padded the map as if at `.medium`.
            let measurements = StopCollapsedDetent.measured.withLock { $0 }
            return StopCollapsedDetent.height(measurements, maxDetentValue: totalMapHeight > 0 ? totalMapHeight : halfScreenHeight * 2)
        } else if detent == .height(AppSheetRoute.tripPlannerTipHeight) {
            return AppSheetRoute.tripPlannerTipHeight
        } else if detent == .medium {
            return halfScreenHeight
        } else if detent == AppSheetRoute.largeDetent || detent == .large {
            return totalMapHeight > 0 ? totalMapHeight * 0.99 : halfScreenHeight * 2
        } else {
            return halfScreenHeight
        }
    }
}

// MARK: - MapPinSelection

/// What the panel map's `selection` can hold. Stops, rentals, trip-planner
/// pins and on-demand zone markers share one Map, so the binding needs one
/// type covering them all.
enum MapPinSelection: Hashable {
    case stop(Stop.ID)
    case rental(VehicleRental.ID)
    case rentalCluster(String)
    case onDemandZone(OnDemandZoneAnnotation.ID)

    /// A pin OTPKit drew for a planned trip, keyed by OTPKit's own opaque
    /// identifier. Passed back verbatim — the panel never interprets it.
    case tripPlannerAnnotation(String)
}

// MARK: - MapPanelRootView

/// A pure-SwiftUI alternative to `MapViewController`: a full-screen SwiftUI
/// `Map` with the persistent floating sheet system layered on top plus the
/// floating map-control overlays (bottom-trailing cluster, top-center pill).
struct MapPanelRootView: View {

    @StateObject private var coordinator: SheetCoordinator<AppSheetRoute>
    @ObservedObject private var searchDisplay: MapSearchDisplayModel
    @StateObject private var mapViewModel: MapViewModel
    @StateObject private var layersModel: MapPanelLayersModel
    @ObservedObject private var stopsObserver: MapStopsObserver
    @ObservedObject private var tripPlannerDisplay: TripPlannerMapDisplayModel
    @ObservedObject private var tripFocusDisplay: TripFocusMapDisplayModel
    @ObservedObject private var stopFocusDisplay: StopFocusMapDisplayModel
    @ObservedObject private var probeController: OnDemandProbeController
    /// In `@State` so a rebuilt view keeps the instance the planner's `onChange`
    /// started, rather than handing it a fresh one that never ran.
    @State private var tripPlanEmptyFallback: TripPlanEmptyFallback

    /// Presentation state only. The popup reads its data from
    /// `mapViewModel.weatherDisplay` so a refresh that finishes while the card
    /// is open updates the displayed forecast in place.
    @State private var isWeatherPopupPresented = false

    /// The pin the user tapped, if any. Bound to the `Map`'s `selection`;
    /// cleared after pushing so re-tapping the same pin pushes again.
    @State private var mapSelection: MapPinSelection?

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

    /// The rider's heading, for the cone on their location.
    @State private var headingObserver: MapPanelHeadingObserver

    /// Set when the first location fix arrives; cleared once the map has
    /// actually been recentered. Needed because the fix can precede the Map's
    /// first reported (non-zero) size, in which case the recenter must be
    /// retried when the size lands.
    @State private var needsInitialRecenter = false
    /// Set once an `onebusaway://rentals` link has placed the camera, so the
    /// one-shot launch recenter — which a late first GPS fix re-arms — cannot
    /// move it off the vehicles the link asked to show.
    @State private var rentalsLinkHoldsCamera = false
    @State private var regionMismatchBulletin: RegionMismatchBulletin?
    /// When the app last went to the background. See `ReturnRecenter`.
    @State private var backgroundedAt: Date?
    @State private var didPromptRegionMismatch = false
    @StateObject private var mismatchCamera = RegionMismatchCameraActions()
    @StateObject private var prompts: MapPanelPrompts

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var cameraPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    /// To keep the map still when a sheet settles; see `MapPanelCameraCompensation`.
    @State private var cameraSettle: MapPanelCameraCompensation.Settle?
    @State private var mapSize: CGSize = .zero
    @State private var visibleRegion: MKCoordinateRegion?

    /// Height of the last settled visible map rect, in projected points. Kept so
    /// the label gate can be re-evaluated (e.g. on a map-type toggle) without
    /// waiting for the next camera move.
    @State private var visibleMapRectHeight: CGFloat?

    // Measured height of the top-center status pill, used to offset the
    // weather button so the two don't overlap when the pill is visible.
    // Zero when the pill isn't rendered (`.hidden` state), which naturally
    // collapses the weather-button padding.
    @State private var pillHeight: CGFloat = 0

    // Location-permission alert presentation state. Owned by the root.
    @State private var isLocationOffAlertPresented = false

    /// Bumped when agency alerts load. The pins read their alerts from
    /// `MapRegionManager`, which SwiftUI doesn't observe; see `hasAlert(_:)`.
    @State private var stopAlertsGeneration = 0

    // Live sheet height, clamped to `[0, halfScreenHeight]`. Seeded to the
    // collapsed detent so overlays render at their resting position on the
    // first frame — before `.onGeometryChange` reports a value.
    @State private var sheetHeight: CGFloat = AppSheetRoute.homeCollapsedHeight
    /// Sheet content ignores the safe area (see `buildSheetContent`), so it's
    /// measured here and handed down; see `EnvironmentValues.screenBottom`.
    @State private var screenBottom = ScreenBottom()
    /// Written by the home sheet; see `HomeSheetMetrics`.
    @State private var homeSheetMetrics = HomeSheetMetrics()
    @State private var toolbarsAnimationDuration: CGFloat = 0
    @State private var toolbarsOpacity: CGFloat = 1
    /// The trip suggestion card's height; zero while it's hidden.
    @State private var tripSuggestionHeight: CGFloat = 0

    @State private var halfScreenHeight: CGFloat = 350

    /// Dynamic un-clamped height of the tallest visible sheet on screen, computed from
    /// the settled detents of all visible sheets. Updates when a sheet snaps or transitions
    /// to a detent rather than on every drag frame, avoiding map viewport jitter.
    private var rawSheetHeight: CGFloat {
        let visible = [coordinator.currentRoute] + coordinator.stackedRoutes
        return MapPanelBottomPadding.tallestVisibleSheetHeight(
            visibleRoutes: visible,
            detentForRoute: { route in
                detent(for: route)
            },
            halfScreenHeight: halfScreenHeight,
            totalMapHeight: mapSize.height,
            homeCollapsedHeight: homeSheetMetrics.collapsedHeight
        )
    }

    /// Dynamic bottom safe area padding for the Map, tracking the tallest visible sheet's height
    /// so map annotations and camera centers remain visible in the top portion above the sheet.
    private var mapBottomPadding: CGFloat {
        MapPanelBottomPadding.effectivePadding(
            sheetHeight: rawSheetHeight,
            totalMapHeight: mapSize.height
        )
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

    private func detent(for route: AppSheetRoute) -> PresentationDetent {
        if route == coordinator.currentRoute {
            return coordinator.currentDetent
        }
        if let entry = coordinator.stackedEntries.first(where: { $0.route == route }) {
            return entry.detent
        }
        return route.detentConfiguration.initialDetent
    }

    /// The on-demand dock's measured height; zero while it shows nothing. The
    /// control stack rides above it (spec 2.4).
    @State private var dockHeight: CGFloat = 0

    /// Points of fade band immediately below the clamp ceiling. Toolbar
    /// opacity ramps from 1 → 0 across this window as the sheet approaches `halfScreenHeight`.
    private let toolbarFadeRange: CGFloat = 50

    private let application: Application
    private let factory: AppSheetViewFactory
    private let viewportRecorder: MapViewportRecorder

    init(
        application: Application,
        mapViewModel: MapViewModel,
        layersModel: MapPanelLayersModel,
        factory: AppSheetViewFactory,
        coordinator: SheetCoordinator<AppSheetRoute>,
        searchDisplayModel: MapSearchDisplayModel,
        stopsObserver: MapStopsObserver,
        tripPlannerMapDisplayModel: TripPlannerMapDisplayModel,
        tripFocusMapDisplayModel: TripFocusMapDisplayModel,
        stopFocusMapDisplayModel: StopFocusMapDisplayModel,
        probeController: OnDemandProbeController
    ) {
        _coordinator = StateObject(wrappedValue: coordinator)
        _searchDisplay = ObservedObject(wrappedValue: searchDisplayModel)
        _stopsObserver = ObservedObject(wrappedValue: stopsObserver)
        _tripPlannerDisplay = ObservedObject(wrappedValue: tripPlannerMapDisplayModel)
        _tripFocusDisplay = ObservedObject(wrappedValue: tripFocusMapDisplayModel)
        _stopFocusDisplay = ObservedObject(wrappedValue: stopFocusMapDisplayModel)
        _probeController = ObservedObject(wrappedValue: probeController)
        _mapViewModel = StateObject(wrappedValue: mapViewModel)
        _layersModel = StateObject(wrappedValue: layersModel)
        self.application = application
        self.factory = factory
        self.viewportRecorder = MapViewportRecorder(application: application)
        _headingObserver = State(initialValue: MapPanelHeadingObserver(locationService: application.locationService))
        _tripPlanEmptyFallback = State(initialValue: MapPanelOnDemandPlanner.makeFallback(
            probeController: probeController,
            notificationCenter: application.notificationCenter,
            coordinator: coordinator
        ))
        _prompts = StateObject(wrappedValue: MapPanelPrompts(
            application: application,
            mapViewModel: mapViewModel,
            presentingController: factory.presentingController
        ))

        // Frame the selected region unless GPS is already inside it.
        // `.userLocation` follows the device, which is what opened Taipei
        // over Puget Sound (#615).
        let fallback: MapCameraPosition = LaunchMapCamera.validServiceRect(for: application.currentRegion).map { .rect($0) } ?? .automatic
        let initialPosition: MapCameraPosition
        if let selected = application.currentRegion {
            switch LaunchMapCamera.target(
                selectedRegion: selected,
                userLocation: application.locationService.currentLocation,
                lastVisibleMapRect: application.mapRegionManager.lastVisibleMapRect
            ) {
            case .userLocation:
                initialPosition = .userLocation(fallback: fallback)
            case .mapRect(let rect, _):
                initialPosition = .rect(rect)
            }
        } else {
            initialPosition = fallback
        }
        _cameraPosition = State(initialValue: initialPosition)

        // A returning user already has a fix here, so the `.onChange` below
        // never fires — the flag is already `true` and never transitions. Seed
        // the pending-recenter state so `attemptInitialRecenter()` still runs
        // when the Map reports its first non-zero size; without this the map
        // opens parked on `fallback` and the user sees no stops until they
        // zoom in by hand.
        _needsInitialRecenter = State(initialValue: application.locationService.currentLocation != nil)
    }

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

            searchResultMapContent(for: drawnSearchDisplay) { stop in
                application.stopIconFactory.buildSquircleIcon(
                    for: stop,
                    isBookmarked: false,
                    traits: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
                )
            }
            tripPlannerMapContent(for: tripPlannerDisplay)
            if stopTakesMap {
                stopFocusMapContent(for: stopFocusDisplay.display, onSelectVehicle: followStopVehicle)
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
            dropPin(at: coordinate)
        })
        // Inside the `MapReader`, unlike the modifiers after it, because label
        // placement needs `proxy` to find each stop on screen.
        .onMapCameraChange(frequency: .onEnd) { context in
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
        // Stops arrive after the camera settles, and selection and text size
        // change without it moving: lay labels out again for each.
        .modifier(StopLabelLayoutTriggers(inputs: .init(
            stopIDs: stopsObserver.renderStops.map(\.id),
            routeLabels: stopsObserver.renderStops.map(\.routeLabel),
            bookmarkIDs: stopsObserver.bookmarks.map(\.stop.id),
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
        .onChange(of: mismatchCamera.applyLaunch) { _, flag in
            guard flag else { return }
            mismatchCamera.applyLaunch = false
            applyLaunchCamera()
        }
        .onReceive(stopsObserver.regionChanged, perform: showChangedRegion)
        .onChange(of: mismatchCamera.showSelectedServiceRect) { _, flag in
            guard flag else { return }
            mismatchCamera.showSelectedServiceRect = false
            guard let selected = application.currentRegion,
                  let serviceRect = LaunchMapCamera.validServiceRect(for: selected) else { return }
            cameraPosition = .rect(serviceRect)
            viewportRecorder.record(serviceRect)
        }
        .onChange(of: mapSelection) {
            guard let selection = mapSelection else { return }
            switch selection {
            case .stop(let stopID):
                coordinator.selectFromMap(.stopDetails(stopID: stopID))
            case .rental(let rentalID):
                // Pin before pushing: the rider just tapped this pin, so it is live now,
                // and the sheet must keep naming it even if the map later moves somewhere
                // the feed no longer reports it from. See `pinForOpenSheet`.
                if let rental = layersModel.rental(withID: rentalID) {
                    layersModel.pinForOpenSheet([rental])
                }
                reportRentalSelected(isCluster: false)
                coordinator.selectFromMap(.rentalDetail(rentalID: rentalID))
            case .rentalCluster(let clusterID):
                let members = layersModel.rentalItems
                    .first { $0.id == clusterID }?
                    .members ?? []
                guard !members.isEmpty else { break }
                layersModel.pinForOpenSheet(members)
                reportRentalSelected(isCluster: true)
                coordinator.selectFromMap(.rentalCluster(memberIDs: members.map(\.id)))
            case .onDemandZone(let markerID):
                guard let route = layersModel.onDemandServiceRoute(forMarkerID: markerID, locationCheck: probeController.locationCheck(forServiceID:)) else { break }
                coordinator.selectFromMap(route)
            case .tripPlannerAnnotation(let identifier):
                // Hand the tap straight back to OTPKit, which owns what a pin on
                // its own route means. No route is pushed: the planner sheet is
                // already on the stack and reacts to this itself.
                tripPlannerDisplay.handleAnnotationSelection(identifier: identifier)
            }
            mapSelection = nil
        }
        // A searched result, a trip plan and an open trip stay drawn for exactly as
        // long as the sheet that owns them is on the stack. Watching the stack —
        // rather than clearing from the owning sheet's `onDisappear` — keeps the
        // drawing alive across the content teardowns the sheet system performs
        // without dismissing anything, and still clears on a real exit, including
        // the drag-down the OS routes through `dismissStackedLayer`.
        .onChange(of: coordinator.stackedRoutes) { _, _ in
            searchDisplay.clearIfOwnerAbsent(from: coordinator.allRoutes)
            // Clear the trip planner when `.tripPlanner` is no longer on the stack.
            // Unlike searchDisplay which uses `.clearIfOwnerAbsent`, the trip planner
            // has no owner concept — it has a plain `clear()`. The check is simple: if
            // the trip planner route isn't on the stack, clear the model.
            let hasActiveTripPlanner = coordinator.allRoutes
                .contains { route in
                    if case .tripPlanner = route {
                        return true
                    }
                    return false
                }
            if !hasActiveTripPlanner {
                tripPlannerDisplay.clear()
            }
            tripFocusDisplay.clearIfOwnerAbsent(from: coordinator.allRoutes)
            stopFocusDisplay.clearIfOwnerAbsent(from: coordinator.allRoutes)
        }
        // A trip over the stop draws instead, and estimates its own vehicle.
        .onChange(of: stopTakesMap, initial: true) { _, takesMap in
            stopFocusDisplay.setSuppressed(!takesMap)
        }
        .onChange(of: searchDisplay.cameraTarget) { _, target in
            guard let target else { return }
            switch target {
            case .coordinate(let coordinate, let animated):
                let region = MKCoordinateRegion(
                    centeredOn: coordinate,
                    zoomLevel: 16,
                    mapSize: mapSize
                )
                moveCamera(to: .region(region), animated: animated)
            case .rect(let rect):
                moveCamera(to: .rect(rect))
            }
            searchDisplay.consumeCameraTarget()
        }
        .onChange(of: tripPlannerDisplay.cameraTarget) { _, target in
            guard let target else { return }
            applyTripPlannerCameraTarget(target)
            tripPlannerDisplay.consumeCameraTarget()
        }
        .onChange(of: tripFocusDisplay.cameraTarget) { _, target in
            guard let target else { return }
            applyTripFocusCameraTarget(target)
            tripFocusDisplay.consumeCameraTarget()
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
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height / 2
        } action: { _, newValue in
            halfScreenHeight = newValue
        }
        .overlay(alignment: .topLeading) {
            weatherButton
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { _, newValue in
            mapSize = newValue
            // Clustering is computed in screen space, so it needs this size. The
            // camera can settle before the first non-zero size is reported, in
            // which case the `.onMapCameraChange` handler above already ran with
            // `.zero` and fell back to one marker per vehicle.
            layersModel.updateMapSize(newValue)
            // On a cold launch a cached location fix can arrive before the Map
            // reports its first non-zero size, in which case the recenter in
            // `.onChange(of: didReceiveInitialLocation)` bails (`centerOnUser`
            // guards against a `.zero` size). That flag latches exactly once,
            // so retry here when a real size arrives.
            attemptInitialRecenter()
        }
        .overlay(alignment: .top) {
            MapStatusPill(
                state: mapViewModel.topPillState,
                onZoomInForStops: zoomInForStops,
                onPermissionTap: handlePermissionTap
            )
            .padding(.top, ThemeMetrics.padding)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { _, newValue in
                // The pill collapses to `EmptyView` for `.hidden`, but the
                // enclosing padding modifier can still report a non-zero
                // height — force to zero here so overlays that offset off
                // `pillHeight` don't get a phantom top gap.
                pillHeight = mapViewModel.topPillState == .hidden ? 0 : newValue
            }
        }
        .overlay(alignment: .bottomTrailing) {
            currentLocationButton
        }
        .overlay(alignment: .topTrailing) {
            // On iPhone, More is a row in the home sheet's Settings and More section.
            if !HomeTabs.showsTabs(horizontalSizeClass: horizontalSizeClass) {
                moreButton
            }
        }
        .overlay(alignment: .bottom) {
            onDemandDock
        }
        .overlay(alignment: .top) {
            tripSuggestionOverlay
        }
        .onChange(of: sheetRoutes.map(\.id)) { _, _ in
            // The focus hides the dock, and leaving the bar drops the highlight;
            // a zone detail page keeps it until the page closes (spec 2.3, ruling F15).
            let heldHighlight = probeController.highlightedServiceID
            probeController.setSurfaceFocus(coordinator.currentRoute != .home || !coordinator.stackedRoutes.isEmpty)
            if isOnDemandDetailShown {
                probeController.highlightedServiceID = heldHighlight
            }
        }
        .onChange(of: isOnDemandDetailShown) { wasShown, isShown in
            guard wasShown, !isShown, !isOnDemandPickerShown else { return }
            probeController.highlightedServiceID = nil
        }
        .onChange(of: isOnDemandPickerShown) { wasShown, _ in
            Self.onDemandPickerStackDidChange(wasShown: wasShown, routes: sheetRoutes, probeController: probeController)
        }
        .onChange(of: plannerEntry?.request, initial: true) { _, request in
            MapPanelOnDemandPlanner.plannerDidChange(
                to: request,
                fallback: tripPlanEmptyFallback,
                currentLocation: application.locationService.currentLocation
            )
        }
        .onChange(of: sheetHeight) { _, newValue in
            probeController.setMapMostlyCovered(newValue >= halfScreenHeight)
        }
        .onChange(of: layersModel.isOnDemandLayerEnabled, initial: true) { _, enabled in
            probeController.setLayerEnabled(enabled)
        }
        .onChange(of: probeController.highlightedServiceID) { _, id in
            layersModel.setHighlightedService(id)
        }
        .modifier(MapPanelVoiceOverModifier(
            application: application,
            coordinator: coordinator,
            presentingController: factory.presentingController
        ))
        .modifier(promptsModifier)
        // Measured on a view that ignores the keyboard, so a keyboard raised from
        // a sheet's search field doesn't read as a home indicator 300 pt tall.
        .background {
            Color.clear
                .ignoresSafeArea(.keyboard)
                .onGeometryChange(for: ScreenBottom.self) { proxy in
                    let inset = proxy.safeAreaInsets.bottom
                    return ScreenBottom(edge: proxy.frame(in: .global).maxY + inset, inset: inset)
                } action: { old, new in
                    screenBottom = new
                    // A new screen, not the first measurement of this one.
                    if old.edge != nil, old != new {
                        HomeCollapsedDetent.forgetSheetExtra()
                    }
                }
        }
        .floatingSheet(coordinator: coordinator) { route in
            buildSheetContent(for: route)
        }
        .onAppear {
            mapViewModel.start()
            applyPendingRentalsFocus()
            #if DEBUG
            coordinator.showScreenshotStopIfNeeded(application: application)
            #endif
        }
        .onReceive(application.notificationCenter.publisher(for: .rentalsDeepLinkPending)) { _ in
            applyPendingRentalsFocus()
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                mapViewModel.onAppBecameActive()
                recenterAfterAbsenceIfNeeded()
            case .background:
                backgroundedAt = Date()
            default:
                break
            }
        }
        .onChange(of: mapViewModel.didReceiveInitialLocation) { _, received in
            // Recenter once on the first fix, so granting permission after
            // launch moves the camera off the last region the user set.
            guard received else { return }
            needsInitialRecenter = true
            attemptInitialRecenter()
        }
    }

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

        var candidates: [MapStopLabelLayout.Candidate] = []
        var unlabeledPins: [CGPoint] = []
        for pin in pins {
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
            return TripPlannerCardMetrics.rect(size: TripPlannerCardMetrics.size(for: annotation), at: point)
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
        ForEach(layersModel.rentalItems) { item in
            Annotation("", coordinate: item.coordinate) {
                switch item {
                case .single(let rental):
                    RentalMapMarker(rental: rental, showsFuelLabel: layersModel.showsFuelLabels)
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

    /// `binding` on the topmost sheet, and a constant `false` on every other
    /// layer, so a presentation shared by all layers has exactly one host and
    /// that host can present. See `TopmostSheetLayerReader`.
    private func topmostBinding(_ binding: Binding<Bool>, isTopmost: Bool) -> Binding<Bool> {
        isTopmost ? binding : .constant(false)
    }

    /// Extracted from the `.floatingSheet` closure to keep `body` under Swift's
    /// type-check budget — inlining causes a "compiler unable to type-check this
    /// expression in reasonable time" error after `.onMapCameraChange` and
    /// `.onChange(of: selectedStopID)` were added.
    @ViewBuilder
    private func buildSheetContent(for route: AppSheetRoute) -> some View {
        TopmostSheetLayerReader { isTopmost in
            layerContent(for: route, isTopmost: isTopmost)
        }
    }

    @ViewBuilder
    private func layerContent(for route: AppSheetRoute, isTopmost: Bool) -> some View {
        factory.view(for: route)
            // Settings writes display preferences (compact mode, reduced colors)
            // to the app's defaults suite; without this, sheet content reading
            // them through `@AppStorage` saw `.standard` and ignored them.
            .defaultAppStorage(application.userDefaults)
            .environment(\.screenBottom, screenBottom)
            .environment(homeSheetMetrics)
            .environment(\.showsHomeTabs, HomeTabs.showsTabs(horizontalSizeClass: horizontalSizeClass))
            // Both presentations bind only on the topmost sheet. The builder runs
            // for every layer, so binding everywhere had several layers present
            // the same cover at once; and a layer with a sheet over it can't
            // present at all, so the alert, bound to the base layer, silently
            // failed whenever a stop or other stacked sheet was open.
            .fullScreenCover(isPresented: topmostBinding($isWeatherPopupPresented, isTopmost: isTopmost)) {
                WeatherDetailPopup(
                    display: mapViewModel.weatherDisplay,
                    isPresented: $isWeatherPopupPresented
                )
                .presentationBackground(.clear)
            }
            .mapPermissionAlert(
                isPresented: topmostBinding($isLocationOffAlertPresented, isTopmost: isTopmost),
                onOpenSettings: openSettings
            )
            .onGeometryChange(for: CGFloat.self) { [halfScreenHeight] proxy in
                // The transform closure is @Sendable; snapshot the @State value
                // instead of reading main-actor view state inside it.
                max(min(proxy.size.height, halfScreenHeight), 0)
            } action: { oldValue, newValue in
                guard !route.prefersStacking else { return }

                sheetHeight = newValue

                // Settled at the collapsed detent, the home sheet's height is the
                // system's doing; see `HomeCollapsedDetent`. Measured here, on the
                // whole sheet: the home view's own frame falls a few points short.
                if route == .home, coordinator.currentDetent == AppSheetRoute.homeCollapsedDetent {
                    HomeCollapsedDetent.learn(sheetHeight: newValue)
                }

                /// Opacity calculation — fade band sits immediately
                /// below `halfScreenHeight`.
                let fadeStart = halfScreenHeight - toolbarFadeRange
                let progress = max(min((newValue - fadeStart) / toolbarFadeRange, 1), 0)
                toolbarsOpacity = 1 - progress

                /// Animation duration
                let diff = abs(newValue - oldValue)
                let duration = max(min(diff / 100, 0.3), 0)
                toolbarsAnimationDuration = duration
            }
            .ignoresSafeArea()
    }

    @ViewBuilder
    private var weatherButton: some View {
        if mapViewModel.isWeatherFeatureAvailable {
            WeatherButton(display: mapViewModel.weatherDisplay) { _ in
                isWeatherPopupPresented = true
            }
            .padding(ThemeMetrics.controllerMargin)
            .padding(.top, pillHeight + tripSuggestionLift)
            .animation(.smooth(duration: 0.3), value: pillHeight)
            .animation(.smooth(duration: 0.3), value: tripSuggestionLift)
        }
    }

}

extension MapPanelRootView {

    // MARK: - Permission Tap

    /// Where iOS can still prompt (`.notDetermined`, `.impreciseLocation`), the
    /// pill's tap raises the system prompt directly. A custom alert in front of
    /// it with a way out ("Keep Location Off") is what App Review rejects under
    /// guideline 5.1.1(iv); the rider declines in the system prompt instead.
    /// `.locationServicesOff` has no re-prompt path on iOS, so it sets
    /// `isLocationOffAlertPresented`, and the alert attached inside the floating sheet
    /// offers Settings. `.hidden` and `.zoomInForStops` are routed elsewhere
    /// by `MapStatusPill` and never reach this handler.
    private func handlePermissionTap(_ state: MapViewModel.TopPillState) {
        switch state {
        case .notDetermined:
            mapViewModel.requestLocationAuthorization()
        case .impreciseLocation:
            mapViewModel.requestTemporaryFullAccuracy(purposeKey: MapStatusView.fullAccuracyPurposeKey)
        case .locationServicesOff:
            isLocationOffAlertPresented = true
        case .hidden, .zoomInForStops, .zoomInForRentals, .locationServicesUnavailable:
            break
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

}

extension MapPanelRootView {

    // MARK: - Actions

    /// Moves the map, flying there unless Reduce Motion is on.
    ///
    /// Every programmatic camera move goes through here. A recentre or a route
    /// fit animates a zoom across the whole screen, which is the kind of motion
    /// Reduce Motion asks to replace with a cut, as the classic map's cluster
    /// zoom already does (`MapViewController+StopCluster.swift`).
    private func moveCamera(to position: MapCameraPosition, animated: Bool = true) {
        if animated && !reduceMotion {
            withAnimation { cameraPosition = position }
        } else {
            cameraPosition = position
        }
    }

    /// Applies the trip planner's requested camera movement to the map.
    ///
    /// For rect targets with edge padding: converts view-point insets to map-point
    /// adjustments using the current map scale factor, because SwiftUI's
    /// MapCameraPosition takes no insets parameter. Preserves asymmetric padding
    /// (bottom padding is larger to clear the sheet). Falls back to fraction-based
    /// expansion before the map's size is known.
    private func applyTripPlannerCameraTarget(_ target: TripPlannerMapDisplayModel.CameraTarget) {
        switch target {
        case .region(let region, let animated):
            moveCamera(to: .region(region), animated: animated)
        case .rect(let rect, let edgePadding, let animated):
            let paddedRect = paddedMapRect(rect, edgePadding: edgePadding, mapSize: mapSize)
            moveCamera(to: .rect(paddedRect), animated: animated)
        case .userLocation(let animated):
            moveCamera(to: .userLocation(fallback: .automatic), animated: animated)
        }
    }

    /// Whether the open stop's routes draw rather than the open trip; see
    /// `StopFocusMapDisplayModel.stopTakesMap(stopOwner:tripOwner:routes:)`.
    private var stopTakesMap: Bool {
        StopFocusMapDisplayModel.stopTakesMap(
            stopOwner: stopFocusDisplay.owner,
            tripOwner: tripFocusDisplay.isShowingTrip ? tripFocusDisplay.owner : nil,
            routes: coordinator.allRoutes
        )
    }

    /// A tapped vehicle opens its trip over the stop, as tapping its departure in
    /// the sheet does, and the trip then takes the map.
    private func followStopVehicle(_ vehicle: StopFocusMapDisplayModel.Vehicle) {
        guard let owner = stopFocusDisplay.owner else { return }
        coordinator.open(.tripDetails(TripConvertible(arrivalDeparture: vehicle.departure)), from: owner)
    }

    /// Frames an open trip in the part of the map its sheet leaves visible.
    ///
    /// The trip sheet opens at `.medium`, which covers about half the map, so the
    /// bottom inset is half the map's height. The rect bounds the bus's and the
    /// rider's coordinates, which are the middles of their markers, so every edge
    /// also leaves a marker's width of room: with the margin alone, a bus on the
    /// edge was drawn half off the screen. `paddedMapRect` turns the insets into
    /// map points against the map's current size.
    private func applyTripFocusCameraTarget(_ target: TripFocusMapDisplayModel.CameraTarget) {
        let edge = ThemeMetrics.controllerMargin + TripFocusMapLayer.Style.vehicleDiameter
        let insets = UIEdgeInsets(
            top: edge + pillHeight,
            left: edge,
            bottom: halfScreenHeight + edge,
            right: edge
        )
        moveCamera(to: .rect(paddedMapRect(target.rect, edgePadding: insets, mapSize: mapSize)))
    }

    /// One-shot launch camera: GPS inside the selected region zooms to the
    /// user (nearby stops); GPS outside frames the region (#615). The locate
    /// button still calls `centerOnUser()`.
    private func attemptInitialRecenter() {
        guard needsInitialRecenter, mapSize != .zero, !rentalsLinkHoldsCamera else { return }
        needsInitialRecenter = false
        applyLaunchCamera()
    }

    private func applyLaunchCamera() {
        guard let selected = application.currentRegion else {
            centerOnUser()
            return
        }
        switch LaunchMapCamera.target(
            selectedRegion: selected,
            userLocation: application.locationService.currentLocation,
            lastVisibleMapRect: application.mapRegionManager.lastVisibleMapRect
        ) {
        case .userLocation:
            centerOnUser()
        case .mapRect(let rect, let showMismatch):
            cameraPosition = .rect(rect)
            viewportRecorder.record(rect)
            if showMismatch {
                presentRegionMismatchIfNeeded()
            }
        }
    }

    private func presentRegionMismatchIfNeeded() {
        guard !didPromptRegionMismatch else { return }
        didPromptRegionMismatch = true
        guard
            let bulletin = RegionMismatchBulletin(
                application: application,
                onChangedPhysicalRegion: { [mismatchCamera] in
                    mismatchCamera.applyLaunch = true
                },
                onShowSelectedRegionOnMap: { [mismatchCamera] in
                    mismatchCamera.showSelectedServiceRect = true
                }
            ),
            let uiApp = application.delegate?.uiApplication
        else { return }
        regionMismatchBulletin = bulletin
        bulletin.show(in: uiApp)
    }

    private func recenterAfterAbsenceIfNeeded() {
        defer { backgroundedAt = nil }
        guard let backgroundedAt, ReturnRecenter.shouldRecenter(
            absence: Date().timeIntervalSince(backgroundedAt),
            region: application.regionsService.currentRegion,
            location: application.locationService.currentLocation,
            isShowingSheet: coordinator.canPop
        ) else { return }
        centerOnUser()
    }

    /// Opens the place sheet for a dropped pin, over home, and marks it on the map.
    private func dropPin(at coordinate: CLLocationCoordinate2D) {
        let mapItem = DroppedPin.mapItem(at: coordinate)
        let route = AppSheetRoute.mapItem(mapItem)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        coordinator.popToRoot()
        searchDisplay.show(mapItem: mapItem, animated: true, owner: route)
        coordinator.push(route)
    }

    /// The rider changed region. Stops, trips and searches belong to a region's
    /// server, so the sheets showing the old one close, and the map moves to the
    /// new one, as the UIKit map does in `MapRegionManager`.
    private func showChangedRegion(_ region: Region) {
        closeSheetsOverHome()
        stopFocusDisplay.invalidateShapeCache()
        application.mapRegionManager.cancelScheduledStopsRequest()
        stopsObserver.reset()
        if let rect = LaunchMapCamera.regionChangeTarget(
            region: region,
            userLocation: application.locationService.currentLocation
        ) {
            viewportRecorder.record(rect)
            moveCamera(to: .rect(rect))
        } else {
            centerOnUser()
        }
        Task { await mapViewModel.loadWeather() }
        // A first launch has no region when the map appears.
        #if DEBUG
        coordinator.showScreenshotStopIfNeeded(application: application)
        #endif
    }

    private var promptsModifier: MapPanelPromptsModifier {
        let stackedRoutes = coordinator.stackedRoutes
        let placement = MapPanelPromptsModifier.cardPlacement(
            sheetHeight: sheetHeight,
            toolbarsOpacity: toolbarsOpacity,
            showsCard: prompts.surveyTitle != nil && stackedRoutes.isEmpty
        )
        return MapPanelPromptsModifier(
            prompts: prompts,
            coordinator: coordinator,
            stackedRoutes: stackedRoutes,
            sheetHeight: placement.sheetHeight,
            toolbarsOpacity: placement.toolbarsOpacity,
            toolbarsAnimationDuration: toolbarsAnimationDuration
        )
    }

    /// Back to home, closing any UIKit modal over the sheets first (the region
    /// picker More presents, Settings): popping the stack under a modal, or
    /// mid-dismissal, leaves the sheets out of step with it.
    private func closeSheetsOverHome() {
        // Looked up from this panel's own controllers, so another window's
        // panel is left alone.
        if let mapPanel = application.viewRouter.mapPanelRootController(from: factory.presentingController()) {
            mapPanel.navigate(to: .home)
        } else {
            coordinator.popToRoot()
        }
    }

    private func centerOnUser() {
        guard let location = application.locationService.currentLocation else { return }
        // `mapSize` is `.zero` until `.onGeometryChange` reports the first
        // layout. Building a region from a zero size yields a zero-span
        // `MKCoordinateSpan` and animates the Map to a degenerate zoom, so skip
        // until we have a real size (the next tap, post-layout, works).
        guard mapSize != .zero else { return }
        let region = MKCoordinateRegion(
            centeredOn: location.coordinate,
            zoomLevel: mapViewModel.zoomLevelForCurrentLocation(),
            mapSize: mapSize
        )
        // Seed the viewport before the camera animates: `.onMapCameraChange` only
        // fires on settle, so a search run between launch and the first settle would
        // otherwise be scoped to a stale rect.
        viewportRecorder.record(MKMapRect(region))
        moveCamera(to: .region(region))
    }

    private func zoomInForStops() {
        // Reuse the currently-visible center by asking for the tracked visible
        // region; if the camera hasn't emitted a region yet (edge case on first
        // frame), fall back to the user location if known.
        let currentCenter: CLLocationCoordinate2D
        if let region = visibleRegion {
            currentCenter = region.center
        } else if let userLocation = application.locationService.currentLocation {
            currentCenter = userLocation.coordinate
        } else {
            return
        }
        let span = MKCoordinateSpan(
            latitudeDelta: MapViewModel.zoomInForStopsSpan,
            longitudeDelta: MapViewModel.zoomInForStopsSpan
        )
        moveCamera(to: .region(MKCoordinateRegion(center: currentCenter, span: span)))
    }

    /// The map buttons stay tappable while their own sheet is up, and a second tap
    /// stacked an identical copy on the first.
    private func pushUnlessOnTop(_ route: AppSheetRoute) {
        let topRoute = coordinator.stackedRoutes.last ?? coordinator.routeStack.last
        guard topRoute != route else { return }
        coordinator.push(route)
    }

    /// Applies an `onebusaway://rentals` link, as `MapViewController.showPendingRentalsIfNeeded()`
    /// does on the UIKit map. `Application` has already switched the rental layers on.
    private func applyPendingRentalsFocus() {
        guard let coordinate = application.claimPendingRentalsFocus() else { return }
        // A sheet left open would cover the vehicles the link asked to show.
        closeSheetsOverHome()
        rentalsLinkHoldsCamera = true
        needsInitialRecenter = false
        let region = RentalMapLayer.focusRegion(around: coordinate)
        // Seeded before the animation for the same reason `centerOnUser` does it.
        viewportRecorder.record(MKMapRect(region))
        moveCamera(to: .region(region))
    }

    /// Same event and values as `MapViewController.presentLayerDetail(for:in:)`, so
    /// rental engagement reads the same whichever map surface a rider is on.
    private func reportRentalSelected(isCluster: Bool) {
        application.analytics?.reportEvent(
            pageURL: "app://localhost/bikeshare",
            label: AnalyticsLabels.rentalVehicleSelected,
            value: isCluster ? "cluster" : "vehicle"
        )
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private var moreButton: some View {
        MoreButton {
            pushUnlessOnTop(.more)
        }
        .padding(ThemeMetrics.controllerMargin)
        .padding(.top, pillHeight)
        .animation(.smooth(duration: 0.3), value: pillHeight)
    }

    private var currentLocationButton: some View {
        CurrentLocationButton(
            isVisible: application.locationService.isLocationUseAuthorized,
            onTap: centerOnUser
        )
        .padding(.trailing, ThemeMetrics.controllerMargin)
        .padding(.bottom, controlsDockOffset)
        .floatingOverSheet(height: sheetHeight, opacity: toolbarsOpacity, duration: toolbarsAnimationDuration)
    }

    // MARK: - Trip suggestion

    /// Moves the weather button down below a showing suggestion card. At regular
    /// width the card is centered and narrow, clear of the leading corner.
    private var tripSuggestionLift: CGFloat {
        guard horizontalSizeClass != .regular, tripSuggestionHeight > 0 else { return 0 }
        return tripSuggestionHeight + ThemeMetrics.padding
    }

    /// Suggestions show only in the foreground, over the home sheet: any other
    /// sheet is the rider doing something else, and a stop or trip page already
    /// covers the map.
    private var isTripSuggestionActive: Bool {
        scenePhase == .active && coordinator.currentRoute == .home && coordinator.stackedRoutes.isEmpty
    }

    private var tripSuggestionOverlay: some View {
        TripSuggestionOverlay(
            controller: factory.tripSuggestions,
            isActive: isTripSuggestionActive,
            onTrack: factory.trackTripSuggestion,
            onChoose: { candidates in
                // Dismissed as it opens: backing out of Choose a Bus is a no.
                factory.tripSuggestions.dismiss()
                coordinator.push(.tripSuggestions(candidates))
            },
            onHeightChange: { tripSuggestionHeight = $0 }
        )
        // At the top, under the status pill: clear of the sheet at every detent,
        // and of a regular-width side panel when centered.
        .frame(maxWidth: horizontalSizeClass == .regular ? OnDemandDockPlacement.floatingMaxWidth : .infinity)
        .padding(.horizontal, ThemeMetrics.controllerMargin)
        .padding(.top, ThemeMetrics.padding + pillHeight)
        .animation(.smooth(duration: 0.3), value: pillHeight)
    }

    private var controlsDockOffset: CGFloat {
        // A planner card rides on the planner sheet, not on the base sheet the
        // controls float over, so it leaves them where they were.
        guard dockPlacement.opacity == nil else { return 0 }
        return dockHeight > 0 ? dockHeight + OnDemandDockPlacement.gap : 0
    }

    // MARK: - On-demand dock

    private var sheetRoutes: [AppSheetRoute] { coordinator.routeStack + coordinator.stackedRoutes }

    private var plannerEntry: (request: TripPlannerRequest, detent: PresentationDetent)? {
        MapPanelOnDemandPlanner.plannerEntry(in: coordinator.stackedEntries)
    }

    private var dockPlacement: (height: CGFloat, opacity: CGFloat?) {
        MapPanelOnDemandPlanner.dockPlacement(
            dockState: probeController.dockState,
            plannerDetent: plannerEntry?.detent,
            sheetHeight: sheetHeight,
            halfScreenHeight: halfScreenHeight,
            totalMapHeight: mapSize.height
        )
    }

    /// Whether a zone detail page is on the sheet stack (spec 2.3 highlight).
    private var isOnDemandDetailShown: Bool { Self.isOnDemandDetailShown(in: sheetRoutes) }

    /// The picker owns the highlight while it is on the stack: popping its
    /// detail back to it keeps the row's highlight, and closing it clears
    /// (ruling F14), as in the classic shell.
    private var isOnDemandPickerShown: Bool { Self.isOnDemandPickerShown(in: sheetRoutes) }

    static func isOnDemandDetailShown(in routes: [AppSheetRoute]) -> Bool {
        routes.contains { route in
            if case .onDemandService = route { return true }
            return false
        }
    }

    static func isOnDemandPickerShown(in routes: [AppSheetRoute]) -> Bool {
        routes.contains { route in
            if case .onDemandPicker = route { return true }
            return false
        }
    }

    /// Ruling F14: the picker leaving the stack by any path, its close
    /// button or a swipe down, clears the highlight unless a zone detail
    /// page is still up to hold it.
    static func onDemandPickerStackDidChange(wasShown: Bool, routes: [AppSheetRoute], probeController: OnDemandProbeController) {
        guard wasShown, !isOnDemandPickerShown(in: routes), !isOnDemandDetailShown(in: routes) else { return }
        probeController.highlightedServiceID = nil
    }

    /// Spec 2.4: above the sheet, 16 pt gutters in compact width, at most
    /// 360 pt bottom-leading in regular width; its height lifts the controls.
    private var onDemandDock: some View {
        let isRegular = horizontalSizeClass == .regular
        let placement = dockPlacement
        return OnDemandDockView(
            controller: probeController,
            actions: onDemandDockActions,
            serviceColors: { [layersModel] in layersModel.onDemandServiceColors }
        )
        .frame(maxWidth: isRegular ? OnDemandDockPlacement.floatingMaxWidth : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: isRegular ? .leading : .center)
        .padding(.horizontal, OnDemandDockPlacement.gutter)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { _, newValue in
            dockHeight = newValue
        }
        .floatingOverSheet(height: placement.height, opacity: placement.opacity ?? toolbarsOpacity, duration: toolbarsAnimationDuration)
        .allowsHitTesting(placement.opacity != 0)
    }

    private var onDemandDockActions: OnDemandDockActions {
        OnDemandDockActions(
            openDetail: { match, check in
                // The dock's check has no locality; resolve it within the 1 s bound.
                Task {
                    let locality = await OnDemandLocalityResolver().locality(for: check.coordinate)
                    coordinator.push(.onDemandService(match.service, locationCheck: check.withLocality(locality)))
                }
            },
            openPicker: { request in
                Task {
                    let locality = await OnDemandLocalityResolver().locality(for: request.coordinate)
                    coordinator.push(.onDemandPicker(OnDemandPickerPayload(request: request, locality: locality)))
                }
            },
            call: { url in application.open(url, options: [:], completionHandler: nil) },
            openURL: { url in application.open(url, options: [:], completionHandler: nil) },
            zoomOut: { matches in
                guard let rect = probeController.zoomOutRect(for: matches, viewportSize: mapSize) else { return }
                moveCamera(to: .rect(rect))
            },
            panTo: { point in
                guard let span = visibleRegion?.span else { return }
                moveCamera(to: .region(MKCoordinateRegion(center: point, span: span)))
            }
        )
    }

}

/// Holds one-shot camera requests from `RegionMismatchBulletin`. The bulletin
/// cannot write `MapCameraPosition` itself — that lives in SwiftUI `@State` —
/// so buttons flip these flags and the view applies them in `.onChange`.
private final class RegionMismatchCameraActions: ObservableObject {
    @Published var applyLaunch = false
    @Published var showSelectedServiceRect = false
}

// MARK: - Topmost sheet layer

/// Hands a sheet layer's content whether it is the topmost layer, the one no
/// other sheet covers. Every layer runs the same builder, so its route can't
/// tell which layer is on top when the same route is stacked twice. The
/// container sets `isCoveredBySheet` from each layer's place in the pile.
private struct TopmostSheetLayerReader<Content: View>: View {
    @Environment(\.isCoveredBySheet) private var isCoveredBySheet
    @ViewBuilder let content: (_ isTopmost: Bool) -> Content

    var body: some View {
        content(!isCoveredBySheet)
    }
}

// MARK: - Stop label layout triggers

/// Calls `relayout` when anything other than the camera changes where stop
/// labels go. Its own modifier so `MapPanelRootView.body` stays inside the
/// type checker's budget.
private struct StopLabelLayoutTriggers: ViewModifier {
    struct Inputs: Equatable {
        let stopIDs: [StopID]
        /// A stop can keep its ID but gain a route, which widens its pill.
        let routeLabels: [MapRouteLabel?]
        let bookmarkIDs: [StopID]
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
