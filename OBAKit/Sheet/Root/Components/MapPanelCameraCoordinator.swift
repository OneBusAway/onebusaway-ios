//
//  MapPanelCameraCoordinator.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OBAKitCore
import SwiftUI
import UIKit

// MARK: - MapPanelCameraDriver

/// Stateless camera-target computations and move helpers shared by
/// ``MapPanelRootView``, ``MapOverlayControlsView``, and ``MapPanelCameraCoordinator``.
struct MapPanelCameraDriver {
    let application: Application
    let mapViewModel: MapViewModel
    let viewportRecorder: MapViewportRecorder
    let mapSize: CGSize
    let visibleRegion: MKCoordinateRegion?
    let pillHeight: CGFloat
    let halfScreenHeight: CGFloat
    let reduceMotion: Bool
    @Binding var cameraPosition: MapCameraPosition

    /// Computes the initial camera position for launch: frames the selected
    /// region unless GPS is already inside it (#615).
    static func initialCameraPosition(application: Application) -> MapCameraPosition {
        let fallback: MapCameraPosition = LaunchMapCamera.validServiceRect(for: application.currentRegion)
            .map { .rect($0) } ?? .automatic
        guard let selected = application.currentRegion else {
            return fallback
        }
        switch LaunchMapCamera.target(
            selectedRegion: selected,
            userLocation: application.locationService.currentLocation,
            lastVisibleMapRect: application.mapRegionManager.lastVisibleMapRect
        ) {
        case .userLocation:
            return .userLocation(fallback: fallback)
        case .mapRect(let rect, _):
            return .rect(rect)
        }
    }

    /// Moves the map, flying there unless Reduce Motion is on.
    ///
    /// Every programmatic camera move goes through here. A recentre or a route
    /// fit animates a zoom across the whole screen, which is the kind of motion
    /// Reduce Motion asks to replace with a cut, as the classic map's cluster
    /// zoom already does (`MapViewController+StopCluster.swift`).
    func moveCamera(to position: MapCameraPosition, animated: Bool = true) {
        if animated && !reduceMotion {
            withAnimation { cameraPosition = position }
        } else {
            cameraPosition = position
        }
    }

    @discardableResult
    func centerOnUser() -> Bool {
        guard let location = application.locationService.currentLocation else { return false }
        // `mapSize` is `.zero` until `.onGeometryChange` reports the first
        // layout. Building a region from a zero size yields a zero-span
        // `MKCoordinateSpan` and animates the Map to a degenerate zoom, so skip
        // until we have a real size (the next tap, post-layout, works).
        guard mapSize != .zero else { return false }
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
        return true
    }

    func zoomInForStops() {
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

    func applySearchTarget(_ target: MapSearchDisplayModel.CameraTarget) {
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
    }

    /// Applies the trip planner's requested camera movement to the map.
    ///
    /// For rect targets with edge padding: converts view-point insets to map-point
    /// adjustments using the current map scale factor, because SwiftUI's
    /// MapCameraPosition takes no insets parameter. Preserves asymmetric padding
    /// (bottom padding is larger to clear the sheet). Falls back to fraction-based
    /// expansion before the map's size is known.
    func applyTripPlannerTarget(_ target: TripPlannerMapDisplayModel.CameraTarget) {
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

    /// Frames an open trip in the part of the map its sheet leaves visible.
    ///
    /// The trip sheet opens at `.medium`, which covers about half the map, so the
    /// bottom inset is half the map's height. The rect bounds the bus's and the
    /// rider's coordinates, which are the middles of their markers, so every edge
    /// also leaves a marker's width of room: with the margin alone, a bus on the
    /// edge was drawn half off the screen. `paddedMapRect` turns the insets into
    /// map points against the map's current size.
    func applyTripFocusTarget(_ target: TripFocusMapDisplayModel.CameraTarget) {
        let edge = ThemeMetrics.controllerMargin + TripFocusMapLayer.Style.vehicleDiameter
        let insets = UIEdgeInsets(
            top: edge + pillHeight,
            left: edge,
            bottom: halfScreenHeight + edge,
            right: edge
        )
        moveCamera(to: .rect(paddedMapRect(target.rect, edgePadding: insets, mapSize: mapSize)))
    }
}

// MARK: - MapPanelCameraCoordinator

/// Coordinates camera targets, launch recentering, return-from-background recentering,
/// region-change framing, region-mismatch bulletins, and rentals deep links.
struct MapPanelCameraCoordinator: ViewModifier {

    let application: Application
    let factory: AppSheetViewFactory
    @ObservedObject var coordinator: SheetCoordinator<AppSheetRoute>
    @ObservedObject var mapViewModel: MapViewModel
    @ObservedObject var searchDisplay: MapSearchDisplayModel
    @ObservedObject var stopsObserver: MapStopsObserver
    @ObservedObject var tripPlannerDisplay: TripPlannerMapDisplayModel
    let tripFocusDisplay: TripFocusMapDisplayModel
    @ObservedObject var stopFocusDisplay: StopFocusMapDisplayModel
    let driver: MapPanelCameraDriver

    /// Set when the first location fix arrives; cleared once the map has
    /// actually been recentered. Needed because the fix can precede the Map's
    /// first reported (non-zero) size, in which case the recenter must be
    /// retried when the size lands.
    @State private var needsInitialRecenter: Bool

    /// Set once an `onebusaway://rentals` link has placed the camera, so the
    /// one-shot launch recenter — which a late first GPS fix re-arms — cannot
    /// move it off the vehicles the link asked to show.
    @State private var rentalsLinkHoldsCamera = false
    @State private var regionMismatchBulletin: RegionMismatchBulletin?

    /// When the app last went to the background. See `ReturnRecenter`.
    @State private var backgroundedAt: Date?
    @State private var didPromptRegionMismatch = false
    @StateObject private var mismatchCamera = RegionMismatchCameraActions()

    @Environment(\.scenePhase) private var scenePhase

    init(
        application: Application,
        factory: AppSheetViewFactory,
        coordinator: SheetCoordinator<AppSheetRoute>,
        mapViewModel: MapViewModel,
        searchDisplay: MapSearchDisplayModel,
        stopsObserver: MapStopsObserver,
        tripPlannerDisplay: TripPlannerMapDisplayModel,
        tripFocusDisplay: TripFocusMapDisplayModel,
        stopFocusDisplay: StopFocusMapDisplayModel,
        driver: MapPanelCameraDriver
    ) {
        self.application = application
        self.factory = factory
        _coordinator = ObservedObject(wrappedValue: coordinator)
        _mapViewModel = ObservedObject(wrappedValue: mapViewModel)
        _searchDisplay = ObservedObject(wrappedValue: searchDisplay)
        _stopsObserver = ObservedObject(wrappedValue: stopsObserver)
        _tripPlannerDisplay = ObservedObject(wrappedValue: tripPlannerDisplay)
        self.tripFocusDisplay = tripFocusDisplay
        _stopFocusDisplay = ObservedObject(wrappedValue: stopFocusDisplay)
        self.driver = driver
        // A returning user already has a fix here, so `.onChange(of: didReceiveInitialLocation)`
        // never fires — the flag is already `true` and never transitions. Seed
        // the pending-recenter state so `attemptInitialRecenter()` still runs
        // when the Map reports its first non-zero size.
        _needsInitialRecenter = State(initialValue: application.locationService.currentLocation != nil)
    }

    func body(content: Content) -> some View {
        attachTargetObservers(to: content)
            .onReceive(stopsObserver.regionChanged, perform: showChangedRegion)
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

    private func attachTargetObservers(to content: Content) -> some View {
        content
            .onChange(of: driver.mapSize) { _, newSize in
                guard newSize != .zero else { return }
                attemptInitialRecenter()
            }
            .onChange(of: searchDisplay.cameraTarget) { _, target in
                guard let target else { return }
                driver.applySearchTarget(target)
                searchDisplay.consumeCameraTarget()
            }
            .onChange(of: tripPlannerDisplay.cameraTarget) { _, target in
                guard let target else { return }
                driver.applyTripPlannerTarget(target)
                tripPlannerDisplay.consumeCameraTarget()
            }
            .onChange(of: tripFocusDisplay.cameraTarget) { _, target in
                guard let target else { return }
                driver.applyTripFocusTarget(target)
                tripFocusDisplay.consumeCameraTarget()
            }
            .onChange(of: mismatchCamera.applyLaunch) { _, flag in
                guard flag else { return }
                mismatchCamera.applyLaunch = false
                applyLaunchCamera()
            }
            .onChange(of: mismatchCamera.showSelectedServiceRect) { _, flag in
                guard flag else { return }
                mismatchCamera.showSelectedServiceRect = false
                guard let selected = application.currentRegion,
                      let serviceRect = LaunchMapCamera.validServiceRect(for: selected) else { return }
                driver.cameraPosition = .rect(serviceRect)
                driver.viewportRecorder.record(serviceRect)
            }
    }

    // MARK: - Launch, region & deep-link transitions

    private func attemptInitialRecenter() {
        guard needsInitialRecenter, driver.mapSize != .zero, !rentalsLinkHoldsCamera else { return }
        needsInitialRecenter = false
        applyLaunchCamera()
    }

    private func applyLaunchCamera() {
        guard let selected = application.currentRegion else {
            driver.centerOnUser()
            return
        }
        switch LaunchMapCamera.target(
            selectedRegion: selected,
            userLocation: application.locationService.currentLocation,
            lastVisibleMapRect: application.mapRegionManager.lastVisibleMapRect
        ) {
        case .userLocation:
            driver.centerOnUser()
        case .mapRect(let rect, let showMismatch):
            driver.cameraPosition = .rect(rect)
            driver.viewportRecorder.record(rect)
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
        driver.centerOnUser()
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
            driver.viewportRecorder.record(rect)
            driver.moveCamera(to: .rect(rect))
        } else {
            driver.centerOnUser()
        }
        Task { await mapViewModel.loadWeather() }
        // A first launch has no region when the map appears.
        #if DEBUG
        coordinator.showScreenshotStopIfNeeded(application: application)
        #endif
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
        driver.viewportRecorder.record(MKMapRect(region))
        driver.moveCamera(to: .region(region))
    }
}

/// Holds one-shot camera requests from `RegionMismatchBulletin`. The bulletin
/// cannot write `MapCameraPosition` itself — that lives in SwiftUI `@State` —
/// so buttons flip these flags and the view applies them in `.onChange`.
private final class RegionMismatchCameraActions: ObservableObject {
    @Published var applyLaunch = false
    @Published var showSelectedServiceRect = false
}
