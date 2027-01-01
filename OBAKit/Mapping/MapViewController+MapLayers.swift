//
//  MapViewController+MapLayers.swift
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

// MARK: - Map Layers

extension MapViewController {

    /// Registers the map's toggleable layers. The shared half (stops, rentals)
    /// lives in `MapLayerRegistrar`; the overlay layers stay here because they
    /// draw `MKOverlay`s and carry a region-scoped `ShapeCache`.
    func configureMapLayers() {
        if mapLayerRegistrar == nil {
            mapLayerRegistrar = MapLayerRegistrar(application: application) { [weak self] registrar in
                self?.attachRentalLayerHost(registrar)
            }
        }
        mapLayerRegistrar?.configure()

        configureStopRouteFocusLayer()
        updateMapLayerBadge()
    }

    /// Registers `StopRouteFocusMapLayer`, rebuilding it with a fresh
    /// `ShapeCache` when the current region has actually changed.
    ///
    /// `CoreApplication.refreshRESTAPIService()` replaces `application.apiService`
    /// on region change. The layer's `ShapeCache` closes over that service
    /// `[weak apiService]`, so a cache built for the previous region either
    /// resolves nil (a `CancellationError`, and no route line ever draws again
    /// until relaunch) or keeps fetching from the old region's server. Shape IDs
    /// are also region-scoped, so a cache carried over from the old region would
    /// answer with the wrong region's shapes even if the service reference were
    /// still valid.
    ///
    /// Gated on the region identifier actually changing, NOT on every call —
    /// `configureMapLayers()` also runs from `updatedRegionsList`, which fires
    /// routinely without the current region changing at all, and would
    /// otherwise tear this layer down (dropping any open presentation) on every
    /// such refresh.
    private func configureStopRouteFocusLayer() {
        let currentRegionIdentifier = application.currentRegionIdentifier
        let isRegisteredForCurrentRegion = mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) != nil
            && stopRouteFocusLayerRegionIdentifier == currentRegionIdentifier
        guard !isRegisteredForCurrentRegion else { return }

        if let stale = mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer {
            stale.invalidateShapeCache()
            mapRegionManager.removeMapLayer(id: StopRouteFocusMapLayer.layerID)
        }

        let apiService = application.apiService
        let shapeCache = ShapeCache { [weak apiService] shapeID in
            guard let apiService else { throw CancellationError() }
            return try await apiService.getShape(id: shapeID).entry.points
        }
        mapRegionManager.registerMapLayer(
            StopRouteFocusMapLayer(
                mapView: mapRegionManager.mapView,
                shapeCache: shapeCache,
                formatters: application.formatters,
                vehicleEstimation: StopVehicleEstimation(
                    userDefaults: application.userDefaults,
                    shapeCache: shapeCache,
                    apiService: { [weak apiService] in apiService }
                )
            )
        )

        // Registered alongside, and torn down on the same region change: the trip
        // layer draws shapes fetched for this region too, and a shape ID from the
        // old region resolves to the wrong line in the new one.
        mapRegionManager.removeMapLayer(id: TripFocusMapLayer.layerID)
        mapRegionManager.registerMapLayer(TripFocusMapLayer(mapView: mapRegionManager.mapView))

        stopRouteFocusLayerRegionIdentifier = currentRegionIdentifier
    }

    /// Re-points everything hanging off the freshly-built rental layers: the
    /// detail-sheet action delegate, and the `MKMapView` syncer that replaced
    /// the coordinator's own map-view writes. Updates the badge after the registrar
    /// finishes rebuilding, ensuring the count reflects the current layers regardless
    /// of RegionsService delegate fan-out order.
    ///
    /// This is also where the first-run tip gets its second chance. The registrar
    /// is the `RegionsServiceDelegate` that rebuilds the rental layers now, so its
    /// `onDidConfigure` callback is the only host-side hook a region change still
    /// reaches — `configureMapLayers()` runs from `viewDidLoad` alone. On a cold
    /// launch the region resolves *after* `viewDidLoad`, so the coordinator that
    /// gates the tip doesn't exist yet when that first attempt runs; retrying here,
    /// once the layers are actually registered, is what makes the tip show on the
    /// launch that introduces bikeshare — the launch it exists for.
    private func attachRentalLayerHost(_ registrar: MapLayerRegistrar) {
        // Overlay layers draw straight onto the MKMapView; the registrar builds
        // the layer without one because the SwiftUI panel has none to give.
        registrar.onDemandLayer?.mapView = mapRegionManager.mapView
        registrar.onDemandLayer?.setHighlightedService(onDemandProbeController.highlightedServiceID)
        syncOnDemandLayerEnabled()

        rentalAnnotationSyncer?.removeAll()

        guard let coordinator = registrar.rentalCoordinator else {
            rentalAnnotationSyncer = nil
            updateMapLayerBadge()
            return
        }

        let syncer = RentalAnnotationSyncer(coordinator: coordinator, mapView: mapRegionManager.mapView)
        rentalAnnotationSyncer = syncer

        for layer in registrar.rentalLayers {
            layer.actionsDelegate = self
            layer.annotationSyncer = syncer
        }

        updateMapLayerBadge()
        showMapLayersTipIfNeeded()
    }

    /// Presents a layer-owned detail sheet (vehicle detail or cluster list) for
    /// an annotation, when some registered layer claims it.
    /// - Returns: true when a layer presented a detail surface.
    func presentLayerDetail(for annotation: MKAnnotation, in mapView: MKMapView) -> Bool {
        if let zone = annotation as? OnDemandZoneAnnotation {
            // The pin carries the current probe result when its service is a match (spec 3.6 item 3).
            let check = onDemandProbeController.locationCheck(forServiceID: zone.service.id)
            presentOnDemandServicePage(makeOnDemandServicePage(zone.service, check: check))
            mapView.deselectAnnotation(annotation, animated: true)
            return true
        }
        for layer in mapRegionManager.mapLayers {
            guard let controller = layer.detailViewController(for: annotation) else { continue }

            presentMediumSheet(controller)
            mapView.deselectAnnotation(annotation, animated: true)

            if annotation is RentalAnnotation || annotation is MKClusterAnnotation {
                application.analytics?.reportEvent(
                    pageURL: "app://localhost/bikeshare",
                    label: AnalyticsLabels.rentalVehicleSelected,
                    value: annotation is MKClusterAnnotation ? "cluster" : "vehicle"
                )
            }
            return true
        }
        return false
    }

    // MARK: - Rentals Deep Link

    @objc func rentalsDeepLinkPending(_ note: NSNotification) {
        showPendingRentalsIfNeeded()
    }

    /// Content that something outside the map asked it to show once it appears:
    /// the configured launch route, and an `onebusaway://rentals` link.
    func showExternallyRequestedContent() {
        showLaunchRouteIfNeeded()
        showPendingRentalsIfNeeded()
        #if DEBUG
        showScreenshotStopIfNeeded()
        #endif
    }

    /// Applies an `onebusaway://rentals` link: `Application` has already switched
    /// the rental layers on, so this only moves the camera to where they draw.
    ///
    /// Waits for the map to be on screen — `viewDidAppear` calls this too, which
    /// is what applies a link that arrived on a cold launch or during onboarding.
    func showPendingRentalsIfNeeded() {
        guard viewIfLoaded?.window != nil,
              let coordinate = application.claimPendingRentalsFocus() else {
            return
        }

        initialMapChangeMade = true
        mapRegionManager.mapView.setRegion(RentalMapLayer.focusRegion(around: coordinate), animated: true)
    }

    @objc func mapLayerStateDidChange(_ note: NSNotification) {
        updateMapLayerBadge()
        // Toggling Bikes on while zoomed out has to raise the rental hint now,
        // not at the next camera settle.
        viewModel.updateRentalZoomHint(mapRegionManager.rentalZoomHintStatus)
        syncOnDemandLayerEnabled()
    }

    /// `MapViewController` is the composition root for the rental layers, so it
    /// carries the threshold from the Map sheet's write to the coordinator that
    /// acts on it. `MapRegionManager` stays unaware the coordinator exists.
    @objc func rentalRangeFilterDidChange(_ note: NSNotification) {
        rentalLayerCoordinator?.setRangeFilter(mapRegionManager.rentalRangeFilter)
    }

    /// Refreshes the basemap button's icon and VoiceOver value. Runs on a basemap
    /// change (`bindMapType`) and on a layer change (`updateMapLayerBadge()`),
    /// since the value carries both. Satellite used to share hybrid's globe and
    /// be announced as "hybrid".
    ///
    /// - Parameter mapType: Passed explicitly by `bindMapType`, whose `@Published`
    ///   sink fires before `viewModel.mapType` takes the new value.
    func updateMapTypeButton(mapType: MapBaseType? = nil) {
        toolbarCoordinator.updateMapTypeButton(mapType: mapType)
    }

    func updateMapLayerBadge() {
        toolbarCoordinator.updateMapLayerBadge()
    }

    // MARK: - Map Sheet

    func presentMapSheet() {
        let model = MapSheetModel(mapRegionManager: mapRegionManager, mapViewModel: viewModel) { [weak self] route in
            guard let self else { return }
            dismiss(animated: true)
            showRouteOnMap(route)
        }
        presentMediumSheet(UIHostingController(rootView: MapSheetView(model: model)))
    }

    func presentMediumSheet(_ controller: UIViewController) {
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        topmostPresentedController.present(controller, animated: true)
    }

    // MARK: - First-Run Layer Tip

    /// The one-time tip pointing at the basemap button the first time a region
    /// offers rental layers.
    ///
    /// Gated on the rental coordinator existing rather than on a rule inside the
    /// tip, because the observation `showIfNeeded` starts is long-lived: not
    /// starting it is what keeps the tip off regions without bikeshare. Both
    /// callers are idempotent — the window check drops calls that arrive while
    /// the map is off screen, and `TipPresenter` observes at most once.
    func showMapLayersTipIfNeeded() {
        guard viewIfLoaded?.window != nil, rentalLayerCoordinator != nil else { return }

        mapLayersTipPresenter.showIfNeeded(
            in: self,
            sourceItem: { [weak self] in self?.mapLayersTipSourceItem() }
        )
    }

    /// Returns the currently visible basemap/layers control to anchor `MapLayersTip`,
    /// or `nil` when neither the hover bar nor the navigation controller's toolbar
    /// is showing it.
    func mapLayersTipSourceItem() -> (any UIPopoverPresentationControllerSourceItem)? {
        if presentsBarsVertically {
            guard let navigationController,
                  navigationController.topViewController === self,
                  !navigationController.isToolbarHidden,
                  toolbarItems?.contains(where: { $0 === verticalBarItems.mapLayers }) == true else {
                return nil
            }
            return verticalBarItems.mapLayers
        }

        guard !toolbar.isHidden, !toggleMapTypeButton.isHidden else { return nil }
        return toggleMapTypeButton
    }
}

// MARK: - RegionsServiceDelegate

extension MapViewController: RegionsServiceDelegate {
    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        // The stop the sheet is showing belongs to the region we just left, and
        // the route-focus layer driving it is about to be torn down. Leaving the
        // sheet up would strand it: its arrivals sink would feed a layer no longer
        // on the map, so the lines and vehicles would never come back, and
        // `stopSheetSelection` would stay set — every other marker held down as a
        // gray dot for the rest of the session. Re-attaching the presentation to
        // the rebuilt layer isn't the fix either: shape IDs are region-scoped, so
        // the new region's server would answer this stop's IDs with the wrong lines.
        dismissStopSheetForReplacement()

        configureStopRouteFocusLayer()

        // Switching via a region pin keeps the map onscreen. When it's offscreen,
        // viewDidAppear will refresh the forecast on return.
        if viewIfLoaded?.window != nil {
            Task { [weak viewModel] in await viewModel?.loadWeather() }
        }

        // A first launch has no region when the map appears; the region picker
        // supplies one here. `apiService` was rebuilt in `willUpdateToRegion`.
        showLaunchRouteIfNeeded()
        #if DEBUG
        showScreenshotStopIfNeeded()
        #endif
    }

    public func regionsService(_ service: RegionsService, updatedRegionsList regions: [Region]) {
        // A regions-list refresh can flip the current region's bikeshare fields in
        // place without changing the region identity; re-evaluate the layers.
        configureStopRouteFocusLayer()
    }
}

// MARK: - RentalLayerActionsDelegate

extension MapViewController: RentalLayerActionsDelegate {
    /// The predicate `showTripPlanner` gates on, asked before the sheet draws its
    /// button. Without it the sheet dismissed itself on tap and `showTripPlanner`
    /// then returned silently: a primary action that did nothing at all.
    var rentalLayerOffersTripPlanning: Bool {
        RentalTripPlan.isTripPlanningAvailable(
            region: application.regionsService.currentRegion,
            userDataStore: application.userDataStore
        )
    }

    /// "Plan a trip using this vehicle": the planner starts *at* the vehicle in
    /// bike-rental mode, which is what makes OTP rent it. See `RentalTripPlan`.
    func rentalLayer(planTripUsing rental: VehicleRental) {
        application.analytics?.reportEvent(
            pageURL: "app://localhost/bikeshare",
            label: AnalyticsLabels.rentalPlanTripTapped,
            value: rental.rentalNetwork?.networkId
        )
        dismiss(animated: true) { [weak self] in
            self?.showTripPlanner(
                origin: RentalTripPlan.origin(for: rental),
                preselectedMode: RentalTripPlan.transportMode
            )
        }
    }

    /// Opens a rental deep link; `RentalLinkOpener` owns the analytics and the
    /// fallbacks, shared with the map panel.
    func rentalLayer(open target: RentalDeepLink.Target, networkID: String?) {
        RentalLinkOpener.live(application: application) { [weak self] in self }
            .open(target, networkID: networkID)
    }
}
