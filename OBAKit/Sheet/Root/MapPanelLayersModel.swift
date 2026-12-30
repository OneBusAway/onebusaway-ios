//
//  MapPanelLayersModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import CoreLocation
import MapKit
import OBAKitCore
import Observation
import OTPKit

/// The SwiftUI panel's window onto the map layer system.
///
/// `MapSheetView` writes through `MapRegionManager`, which owns the persistence
/// and posts notifications. This model turns those notifications into observed
/// state so the panel's `Map` re-renders — the UIKit surface gets the same
/// effect from `MKMapView` delegate callbacks it has no counterpart to here.
///
/// Retains the registrar because `RegionsService` holds delegates weakly.
@MainActor @Observable final class MapPanelLayersModel {

    private(set) var isStopsLayerEnabled = true
    private(set) var showsPointsOfInterest = true

    /// The on-demand zones layer's toggle, for the dock's layer-off rule.
    private(set) var isOnDemandLayerEnabled = true

    /// Drives the badge on the map-type button — the panel's only at-a-glance
    /// readout of layer state.
    private(set) var enabledLayerCount = 0

    /// Pure visibility state driving layer decisions and toolbar indicators.
    private(set) var visibilityState = MapLayerVisibilityState()

    /// Clustered rental markers for the current viewport.
    private(set) var rentalItems: [RentalMapItem] = []

    /// Whether the current zoom is tight enough to show fuel figures.
    private(set) var showsFuelLabels = false

    /// On-demand zone polygons the panel's `Map` draws as `MapPolygon`s.
    private(set) var onDemandZones: [OnDemandZoneShape] = []

    /// The zones' tappable markers.
    private(set) var onDemandMarkers: [OnDemandZoneAnnotation] = []

    /// The layer whose `onMapContentDidChange` points here. `MapLayerRegistrar`
    /// builds a fresh one per region, so `refresh()` rebinds on a change.
    @ObservationIgnored private weak var boundOnDemandLayer: OnDemandMapLayer?

    /// Every rental currently visible, before clustering. Backs id resolution
    /// for the rental sheet routes. Observed, like the two stores below that
    /// `rental(withID:)` also reads, so an open sheet follows its vehicle.
    private var visibleRentals: [VehicleRental] = []

    /// Zero until the first camera settle. `RentalClustering` treats a
    /// degenerate rect as "no viewport yet" and emits one item per rental, which
    /// is the honest fallback before the map has reported where it is looking.
    @ObservationIgnored private var lastMapRect = MKMapRect(x: 0, y: 0, width: 0, height: 0)
    @ObservationIgnored private var lastMapSize: CGSize = .zero
    @ObservationIgnored private var rentalCancellables = Set<AnyCancellable>()

    /// The coordinator `rentalCancellables` is currently subscribed to.
    ///
    /// Held strongly on purpose: comparing identity against a `weak` reference
    /// would be unsound, because a zeroed reference cannot be told apart from a
    /// fresh coordinator that happened to be allocated at the same address. The
    /// retention lasts only until the next `refresh()` swaps it out.
    @ObservationIgnored private var boundRentalCoordinator: RentalLayerCoordinator?

    private let application: Application

    /// The panel's route to whatever lives on the live layers rather than in
    /// observed state: the range filter in `refresh()`, and `rentalFetchedAt` /
    /// `rentalStaleAfter` / `rentalUserLocation` behind the rental sheets. Also
    /// how the tests push snapshots through the coordinator.
    @ObservationIgnored private(set) var registrar: MapLayerRegistrar!
    @ObservationIgnored private var cancellables = Set<AnyCancellable>()

    /// Tracks the region whose per-region layer preset is currently applied.
    @ObservationIgnored private var currentRegionID: Int?
    /// Guards against re-persisting presets while restoring a newly selected region's state.
    @ObservationIgnored private var isApplyingRegionPreset = false

    init(application: Application) {
        self.application = application

        registrar = MapLayerRegistrar(application: application) { [weak self] _ in
            self?.refresh()
        }
        registrar.configure()

        let center = NotificationCenter.default
        center.publisher(for: .mapLayerEnabledStateDidChange)
            .sink { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if !self.isApplyingRegionPreset,
                       let layerID = notification.object as? String,
                       let regionID = self.currentRegionID ?? self.application.regionsService.currentRegion?.regionIdentifier {
                        let isEnabled = self.mapRegionManager.isMapLayerEnabled(id: layerID)
                        Self.saveLayerPreset(
                            enabled: isEnabled,
                            layerID: layerID,
                            regionID: regionID,
                            userDefaults: self.application.userDefaults
                        )
                    }
                    self.refresh()
                }
            }
            .store(in: &cancellables)

        for name in [
            Notification.Name.mapLayerAvailabilityDidChange,
            .mapPointsOfInterestVisibilityDidChange,
            .rentalRangeFilterDidChange
        ] {
            center.publisher(for: name)
                .sink { [weak self] _ in
                    // Every one of these notifications is posted from @MainActor code
                    // (MapRegionManager's setters, RentalLayerCoordinator's availability
                    // updates). Asserting that here keeps delivery synchronous — so the
                    // panel's observed state is correct in the same turn the sheet
                    // writes it — while trapping loudly if a future writer ever posts
                    // from a background thread.
                    MainActor.assumeIsolated { self?.refresh() }
                }
                .store(in: &cancellables)
        }

        refresh()
    }

    /// Detaches the layer registrar and cancels active subscriptions so a stale
    /// model outliving `MapPanelRootController` cannot write presets for a prior region.
    func stopObserving() {
        registrar.stopObserving()
        cancellables.removeAll()
        rentalCancellables.removeAll()
        boundOnDemandLayer?.onMapContentDidChange = nil
        boundOnDemandLayer = nil
    }

    /// Persists the current enabled toggle for `layerID` under `regionID` without losing
    /// other regions' saved capabilities when the user switches transit systems.
    static func saveLayerPreset(
        enabled: Bool,
        layerID: String,
        regionID: Int,
        userDefaults: UserDefaults
    ) {
        userDefaults.set(enabled, forKey: MapLayerVisibilityState.scopedPresetKey(layerID: layerID, regionID: regionID))
    }

    /// Reads the saved preset for `layerID` in `regionID`, returning `nil` if never customized.
    static func savedLayerPreset(
        layerID: String,
        regionID: Int,
        userDefaults: UserDefaults
    ) -> Bool? {
        let key = MapLayerVisibilityState.scopedPresetKey(layerID: layerID, regionID: regionID)
        guard userDefaults.object(forKey: key) != nil else { return nil }
        return userDefaults.bool(forKey: key)
    }

    private var mapRegionManager: MapRegionManager { application.mapRegionManager }

    func refresh() {
        applyRegionPresetIfNeeded()
        mapRegionManager.synchronizeLayerAvailability()
        visibilityState = mapRegionManager.visibilityState
        let supportedIDs = Set(mapRegionManager.mapLayers.map(\.id))
        for layer in mapRegionManager.mapLayers {
            visibilityState.updateAvailability(layer.availability, id: layer.id)
        }

        isStopsLayerEnabled = mapRegionManager.isStopsLayerEnabled
        showsPointsOfInterest = visibilityState.showsPointsOfInterest
        enabledLayerCount = visibilityState.effectiveEnabledLayerIDs(supporting: supportedIDs).count
        isOnDemandLayerEnabled = mapRegionManager.isMapLayerEnabled(id: OnDemandMapLayer.layerID)
        subscribeToRentalCoordinator()
        bindOnDemandLayer()

        // The Map sheet writes the threshold through `MapRegionManager` and
        // posts `.rentalRangeFilterDidChange`; on this surface nothing else
        // carries it to the coordinator, so without this the filter (and the
        // range half of Reset) would persist but never change what is drawn
        // until the next region change or launch. `MapViewController` does the
        // same for the UIKit map. `RentalVisibility.setFilter` no-ops when the
        // value is unchanged, so running it on every refresh is free.
        registrar.rentalCoordinator?.setRangeFilter(mapRegionManager.rentalRangeFilter)
    }

    /// Restores saved per-region layer presets when the active region changes.
    /// Falls back to the global `mapLayer.<id>.enabled` value the first time a
    /// region is seen so existing users keep their settings.
    private func applyRegionPresetIfNeeded() {
        let activeRegionID = application.regionsService.currentRegion?.regionIdentifier
        guard activeRegionID != currentRegionID else { return }
        currentRegionID = activeRegionID
        guard let activeRegionID else { return }

        isApplyingRegionPreset = true
        defer { isApplyingRegionPreset = false }

        let defaults = application.userDefaults
        for layer in mapRegionManager.mapLayers where layer.availability != .unsupported {
            if let preset = Self.savedLayerPreset(layerID: layer.id, regionID: activeRegionID, userDefaults: defaults) {
                mapRegionManager.setMapLayerEnabled(preset, id: layer.id)
            } else {
                let globalKey = MapRegionManager.mapLayerDefaultsKey(id: layer.id)
                let resolved: Bool
                if defaults.object(forKey: globalKey) != nil {
                    resolved = defaults.bool(forKey: globalKey)
                    mapRegionManager.setMapLayerEnabled(resolved, id: layer.id)
                } else {
                    resolved = mapRegionManager.isMapLayerEnabled(id: layer.id)
                }
                Self.saveLayerPreset(
                    enabled: resolved,
                    layerID: layer.id,
                    regionID: activeRegionID,
                    userDefaults: defaults
                )
            }
        }
    }

    /// (Re-)binds to the registrar's current coordinator. `MapLayerRegistrar`
    /// builds a fresh one on every region change, so an old subscription would
    /// keep delivering the previous region's vehicles.
    ///
    /// Rebinding only when the identity changes matters: `@Published` replays
    /// its current value to every new subscriber, so re-subscribing on each
    /// `refresh()` would re-deliver the whole rental list and recluster it every
    /// time an unrelated toggle (points of interest, a layer switch) posted.
    private func subscribeToRentalCoordinator() {
        let coordinator = registrar.rentalCoordinator
        guard coordinator !== boundRentalCoordinator else { return }
        boundRentalCoordinator = coordinator

        rentalCancellables.removeAll()

        // A rebind means a new region's coordinator, so anything held for the old
        // region's sheets is now wrong rather than merely stale.
        pinnedRentals.removeAll()
        pinOrder.removeAll()

        guard let coordinator else {
            visibleRentals = []
            lastReportedRentals = []
            rentalItems = []
            showsFuelLabels = false
            return
        }

        coordinator.$visibleRentals
            .sink { [weak self] rentals in
                guard let self else { return }
                self.visibleRentals = rentals
                if !rentals.isEmpty {
                    self.lastReportedRentals = rentals
                }
                self.recomputeClusters()
            }
            .store(in: &rentalCancellables)

        coordinator.$showsFuelLabels
            .sink { [weak self] shows in self?.showsFuelLabels = shows }
            .store(in: &rentalCancellables)
    }

    private func bindOnDemandLayer() {
        let layer = registrar.onDemandLayer
        guard layer !== boundOnDemandLayer else { return }
        boundOnDemandLayer = layer
        layer?.onMapContentDidChange = { [weak self] in self?.syncOnDemandZones() }
        syncOnDemandZones()
    }

    private func syncOnDemandZones() {
        onDemandZones = boundOnDemandLayer?.zoneShapes ?? []
        onDemandMarkers = boundOnDemandLayer?.annotations ?? []
    }

    /// The on-demand layer's drawn zone colours by service id, so a picker
    /// row's icon matches the zone it highlights. The layer isn't observable, so
    /// this reads `onDemandZones`, which is replaced whenever its content changes.
    var onDemandServiceColors: [String: UIColor] {
        _ = onDemandZones
        return boundOnDemandLayer?.serviceColors ?? [:]
    }

    /// Spec 2.3 Highlight, driven by the dock: the bar page or picker row.
    func setHighlightedService(_ serviceID: String?) {
        boundOnDemandLayer?.setHighlightedService(serviceID)
    }

    /// Records the viewport geometry clustering needs and recomputes.
    func updateViewport(mapRect: MKMapRect, mapSize: CGSize) {
        lastMapRect = mapRect
        lastMapSize = mapSize
        recomputeClusters()
    }

    /// Records the map's reported size on its own and recomputes.
    ///
    /// The panel learns its size from `.onGeometryChange`, which can report the
    /// first non-zero size *after* the camera has already settled. In that
    /// ordering `updateViewport(mapRect:mapSize:)` ran with `.zero`, clustering
    /// took its no-layout fallback of one marker per vehicle, and nothing would
    /// recompute until the rider next moved the map — leaving the first screen
    /// of a dense area completely unclustered.
    func updateMapSize(_ mapSize: CGSize) {
        guard mapSize != lastMapSize else { return }
        lastMapSize = mapSize
        recomputeClusters()
    }

    /// Assigns only on a real change.
    ///
    /// This runs on every camera settle, and the map draws its content again
    /// for each write. Panning within one grid cell, the common case, moves no
    /// marker.
    private func recomputeClusters() {
        let items = RentalClustering.items(
            for: visibleRentals,
            mapRect: lastMapRect,
            mapSize: lastMapSize
        )
        guard items != rentalItems else { return }
        rentalItems = items
    }

    // MARK: - Route resolution

    /// When the rental data arrived — feeds the detail sheet's freshness line.
    var rentalFetchedAt: Date? { registrar.rentalCoordinator?.lastSnapshotAt }

    /// The rental layer's own trust window, read from the layer rather than
    /// restated, so the panel's freshness footer cannot drift from the UIKit
    /// map's. Both rental layers declare the same window, so either answers.
    var rentalStaleAfter: Duration? { registrar.rentalLayers.first?.staleAfter }

    /// The rider's location, for walk-time estimates in detail sheets.
    var rentalUserLocation: CLLocation? { registrar.rentalCoordinator?.userLocation }

    /// The last non-empty vehicle list the feed produced, retained for id resolution.
    ///
    /// Never drawn — `rentalItems` is computed from `visibleRentals` alone, so nothing
    /// stale reaches the map. This exists only so an open sheet can still name the vehicle
    /// it was opened for while the feed has nothing to say. See `resolutionSource`.
    private var lastReportedRentals: [VehicleRental] = []

    /// Vehicles an open sheet is about, held until the coordinator is rebuilt.
    ///
    /// `lastReportedRentals` covers the feed going silent *wholesale*. It cannot cover the
    /// other half: the feed still reporting, from a viewport that no longer contains this
    /// vehicle. Framing a planned trip re-fetches for the itinerary's bounding box, and
    /// every bike outside it arrives back as a removal — indistinguishable, in the
    /// snapshot, from one a rider just rode away. So a sheet two layers down watched its
    /// own vehicle vanish and flipped to "Not available right now".
    ///
    /// Pinning happens where the sheet is opened — a map tap or a cluster row — which is
    /// the one moment the vehicle is unambiguously live. A pin is trusted only while its
    /// coordinate is outside the current fetched viewport; inside it, the live feed wins.
    private var pinnedRentals: [VehicleRental.ID: VehicleRental] = [:]

    /// Insertion order for `pinnedRentals`, so the cap below evicts oldest-first.
    @ObservationIgnored private var pinOrder: [VehicleRental.ID] = []

    /// Pins are only released wholesale, on a region change, so this bounds a long
    /// session. A rider opening more than this many rental sheets without changing region
    /// has long since stopped looking at the first one.
    private static let pinnedRentalLimit = 64

    /// Holds onto the vehicles a sheet is being opened for. Call from the push site.
    func pinForOpenSheet(_ rentals: [VehicleRental]) {
        for rental in rentals where pinnedRentals.updateValue(rental, forKey: rental.id) == nil {
            pinOrder.append(rental.id)
        }

        while pinOrder.count > Self.pinnedRentalLimit {
            pinnedRentals.removeValue(forKey: pinOrder.removeFirst())
        }
    }

    /// What `rental(withID:)` and `rentals(withIDs:)` resolve against.
    ///
    /// `visibleRentals` is viewport-scoped and zoom-gated: pan away or zoom out past the
    /// layer's window and `MapRegionManager.forwardViewport(to:)` hands the coordinator a
    /// nil viewport, emptying it. That is the feed falling silent, not every vehicle
    /// disappearing — but a sheet resolving against it reads the two identically and flips
    /// to its "not available" state. Framing a planned trip zooms out far enough to do
    /// this every time, which is how ending a trip left two dead rental sheets underneath
    /// the planner; a rider pinching out with a rental sheet open hit the same thing.
    ///
    /// The fallback is deliberately narrow: only when the feed is *not* reporting and has
    /// therefore emptied the list wholesale. While it is reporting, the live list is the
    /// only truth — a vehicle missing from it really is gone, and saying so is the point of
    /// resolving by id rather than carrying the model in the route. An area that genuinely
    /// holds no vehicles still reads as empty.
    private var resolutionSource: [VehicleRental] {
        let isReporting = registrar.rentalCoordinator?.isReportingVehicles ?? false
        guard !isReporting, visibleRentals.isEmpty else { return visibleRentals }
        return lastReportedRentals
    }

    /// Resolves a route's id back to a model: the live list first, then an off-viewport
    /// pin or the last report the feed made while reporting is suspended.
    ///
    /// Resolving live-first is what keeps an open sheet current — a vehicle's range and
    /// position update under it as the feed refreshes. Nil still means nil for a vehicle
    /// removed from a fetch that covered its coordinate.
    func rental(withID id: VehicleRental.ID) -> VehicleRental? {
        resolutionSource.first { $0.id == id } ?? offViewportPin(withID: id)
    }

    func rentals(withIDs ids: [VehicleRental.ID]) -> [VehicleRental] {
        let live = resolutionSource.filter { ids.contains($0.id) }
        let liveIDs = Set(live.map(\.id))
        // Order follows `ids` for the members the live list did not answer, so a cluster
        // list does not reshuffle as vehicles drop in and out of the viewport.
        return live + ids.compactMap { liveIDs.contains($0) ? nil : offViewportPin(withID: $0) }
    }

    private func offViewportPin(withID id: VehicleRental.ID) -> VehicleRental? {
        guard let rental = pinnedRentals[id] else { return nil }
        return registrar.rentalCoordinator?.isReportingVehicle(at: rental.coordinate) == true ? nil : rental
    }

    /// Resolves a tapped marker's selection tag back to its annotation.
    func onDemandMarker(withID id: OnDemandZoneAnnotation.ID) -> OnDemandZoneAnnotation? {
        onDemandMarkers.first { $0.id == id }
    }

    /// The sheet route for a tapped zone marker's service page; nil once the
    /// marker has left the map. `locationCheck` supplies the probe result for
    /// the marker's service id when it has one (spec 3.6 item 3).
    func onDemandServiceRoute(
        forMarkerID id: OnDemandZoneAnnotation.ID,
        locationCheck: (String) -> OnDemandLocationCheck? = { _ in nil }
    ) -> AppSheetRoute? {
        onDemandMarker(withID: id).map { .onDemandService($0.service, locationCheck: locationCheck($0.service.id)) }
    }

    /// Feeds the panel's camera into the layer pipeline. The `MKMapView` this
    /// manager owns is never laid out in panel mode, so nothing else would.
    func viewportDidChange(_ rect: MKMapRect) {
        mapRegionManager.mapLayersViewportDidChange(rect)
    }
}
