//
//  MapPanelLayersModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import Testing
import UIKit
import OTPKit
@testable import OBAKit
@testable import OBAKitCore

/// The panel's window onto the layer system. `MapSheetView` writes through
/// `MapRegionManager`, which posts notifications; this model is what turns those
/// into published state the SwiftUI map re-renders from.
@MainActor
@Suite(.serialized)
final class MapPanelLayersModelTests: OBATestCase {

    var application: Application!
    var model: MapPanelLayersModel!

    override init() async throws {
        try await super.init()
        let queue = OperationQueue()
        let dataLoader = MockDataLoader(testName: name)
        // The no-bikeshare case below switches to Tampa, which fetches against
        // that region's base URL.
        Fixtures.stubAllAgencyAlerts(dataLoader: dataLoader)
        stubAgenciesWithCoverage(dataLoader: dataLoader, baseURL: Fixtures.tampaRegion.OBABaseURL)
        Fixtures.stubOnDemandViewportProbe(dataLoader: dataLoader)
        application = buildApplication(queue: queue, dataLoader: dataLoader)
        model = MapPanelLayersModel(application: application)
    }

    @Test func `Registers the stops layer on construction`() {
        #expect(application.mapRegionManager.mapLayer(id: StopsMapLayer.layerID) != nil)
        #expect(model.isStopsLayerEnabled)
    }

    @Test func `Tracks the stops layer being switched off`() {
        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)

        #expect(model.isStopsLayerEnabled == false)
    }

    @Test func `Tracks the stops layer being switched back on`() {
        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)
        application.mapRegionManager.setMapLayerEnabled(true, id: StopsMapLayer.layerID)

        #expect(model.isStopsLayerEnabled)
    }

    @Test func `Points of interest default to on`() {
        #expect(model.showsPointsOfInterest)
    }

    @Test func `Tracks points of interest being switched off`() {
        application.mapRegionManager.mapViewShowsPointsOfInterest = false

        #expect(model.showsPointsOfInterest == false)
    }

    /// The badge is the panel's only at-a-glance readout of layer state, so it
    /// has to move with the toggles.
    @Test func `Badge count follows enabled layers`() {
        let initial = model.enabledLayerCount
        #expect(initial == 2)

        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)
        #expect(model.enabledLayerCount == 1)
    }

    /// Reset restores stops on and points of interest on in one write; the model
    /// must reflect both.
    @Test func `Reflects a reset to defaults`() {
        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)
        application.mapRegionManager.mapViewShowsPointsOfInterest = false

        application.mapRegionManager.resetMapLayersToDefaults()

        #expect(model.isStopsLayerEnabled)
        #expect(model.showsPointsOfInterest)
    }

    // MARK: - Pure Visibility State Decisions

    @Test func `Default layer visibility state reflects descriptors without side effects`() {
        let stops = MapLayerDescriptor(id: "stops", isEnabledByDefault: true)
        let bikes = MapLayerDescriptor(id: "bikes", isEnabledByDefault: true)
        let scooters = MapLayerDescriptor(id: "scooters", isEnabledByDefault: false)

        var state = MapLayerVisibilityState()
        state.register(layer: stops)
        state.register(layer: bikes)
        state.register(layer: scooters)

        #expect(state.isEnabled(id: "stops"))
        #expect(state.isEnabled(id: "bikes"))
        #expect(!state.isEnabled(id: "scooters"))
        #expect(state.isLayerVisible(id: "stops"))
        #expect(state.isLayerVisible(id: "bikes"))
        #expect(!state.isLayerVisible(id: "scooters"))
        #expect(state.enabledLayerCount == 2)
        #expect(!state.differsFromDefaults)
    }

    @Test func `Persisted layer state overrides default selection`() {
        let stops = MapLayerDescriptor(id: "stops", isEnabledByDefault: true)
        let bikes = MapLayerDescriptor(id: "bikes", isEnabledByDefault: true)
        let scooters = MapLayerDescriptor(id: "scooters", isEnabledByDefault: false)

        var state = MapLayerVisibilityState()
        state.register(layer: stops, persistedEnabled: false)
        state.register(layer: bikes, persistedEnabled: false)
        state.register(layer: scooters, persistedEnabled: true)

        #expect(!state.isEnabled(id: "stops"))
        #expect(!state.isEnabled(id: "bikes"))
        #expect(state.isEnabled(id: "scooters"))
        #expect(state.enabledLayerCount == 1)
        #expect(state.differsFromDefaults)
    }

    @Test func `Unavailable and unsupported layer visibility transitions`() {
        let stops = MapLayerDescriptor(id: "stops", isEnabledByDefault: true, availability: .available)
        var bikes = MapLayerDescriptor(id: "bikes", isEnabledByDefault: false, availability: .unavailable(reason: "No bikes available"))
        let flex = MapLayerDescriptor(id: "flex", isEnabledByDefault: true, availability: .unsupported)

        var state = MapLayerVisibilityState()
        state.register(layer: stops)
        state.register(layer: bikes)
        state.register(layer: flex)

        // Unsupported layers never count toward toolbar badge or visible layers
        #expect(!state.isLayerVisible(id: "flex"))
        #expect(!state.canToggle(id: "flex"))
        let setFlex = state.setEnabled(true, id: "flex")
        #expect(!setFlex)
        #expect(state.enabledLayerCount == 1)

        // Unavailable layer cannot be toggled on
        #expect(!state.canToggle(id: "bikes"))

        // If an already-enabled layer becomes unavailable, it can be toggled off
        bikes.availability = .available
        state.register(layer: bikes, persistedEnabled: true)
        #expect(state.isEnabled(id: "bikes"))
        state.updateAvailability(.unavailable(reason: "Feed interrupted"), id: "bikes")

        #expect(state.canToggle(id: "bikes"))
        let turnedOff = state.setEnabled(false, id: "bikes")
        #expect(turnedOff)
        #expect(!state.isEnabled(id: "bikes"))
        // Once off, it cannot be toggled back on while unavailable
        #expect(!state.canToggle(id: "bikes"))
    }

    @Test func `Repeated selection states behave deterministically and idempotently`() {
        let stops = MapLayerDescriptor(id: "stops", isEnabledByDefault: true)
        var state = MapLayerVisibilityState()
        state.register(layer: stops)

        #expect(state.isEnabled(id: "stops"))

        // Repeated selection changes alternate cleanly
        let t1 = state.setEnabled(false, id: "stops")
        #expect(t1)
        #expect(!state.isEnabled(id: "stops"))
        let t2 = state.setEnabled(true, id: "stops")
        #expect(t2)
        #expect(state.isEnabled(id: "stops"))
        let t3 = state.setEnabled(false, id: "stops")
        #expect(t3)
        #expect(!state.isEnabled(id: "stops"))

        // Explicit setEnabled is idempotent
        let setFalseAgain = state.setEnabled(false, id: "stops")
        #expect(!setFalseAgain)
        let setTrue = state.setEnabled(true, id: "stops")
        #expect(setTrue)
        let setTrueAgain = state.setEnabled(true, id: "stops")
        #expect(!setTrueAgain)
        #expect(state.isEnabled(id: "stops"))
    }

    @Test func `One pure state drives toolbar layer count and reset selection`() {
        let stops = MapLayerDescriptor(id: "stops", isEnabledByDefault: true)
        let bikes = MapLayerDescriptor(id: "bikes", isEnabledByDefault: true)
        var state = MapLayerVisibilityState()
        state.register(layer: stops)
        state.register(layer: bikes)

        #expect(state.enabledLayerCount == 2)
        #expect(!state.differsFromDefaults)

        state.setEnabled(false, id: "stops")
        state.showsPointsOfInterest = false
        state.rentalRangeFilter = RentalRangeFilter(minimumRangeMeters: 5000)

        #expect(state.enabledLayerCount == 1)
        #expect(state.differsFromDefaults)

        let didReset = state.resetSelection(id: "stops")
        #expect(didReset)
        state.showsPointsOfInterest = true
        state.rentalRangeFilter = .any

        #expect(state.enabledLayerCount == 2)
        #expect(state.isEnabled(id: "stops"))
        #expect(state.isEnabled(id: "bikes"))
        #expect(state.showsPointsOfInterest)
        #expect(state.rentalRangeFilter == .any)
        #expect(!state.differsFromDefaults)
    }

    @Test func `MapPanelLayersModel publishes pure visibility state synchronized with manager`() {
        #expect(model.enabledLayerCount == 2)
        #expect(model.visibilityState.enabledLayerCount == 2)
        #expect(model.showsPointsOfInterest == true)
        #expect(model.visibilityState.showsPointsOfInterest == true)
        #expect(model.isStopsLayerEnabled == true)
        #expect(model.visibilityState.isEnabled(id: StopsMapLayer.layerID) == true)

        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)

        #expect(model.enabledLayerCount == 1)
        #expect(model.visibilityState.enabledLayerCount == 1)
        #expect(model.isStopsLayerEnabled == false)
        #expect(model.visibilityState.isEnabled(id: StopsMapLayer.layerID) == false)
    }

    @Test func `Removing a layer removes it from enabled layer IDs and visibility`() {
        let stops = MapLayerDescriptor(id: "stops", isEnabledByDefault: true)
        var state = MapLayerVisibilityState()
        state.register(layer: stops)
        #expect(state.isEnabled(id: "stops"))
        #expect(state.enabledLayerIDs.contains("stops"))
        #expect(state.isLayerVisible(id: "stops"))

        state.remove(id: "stops")
        #expect(!state.isEnabled(id: "stops"))
        #expect(!state.enabledLayerIDs.contains("stops"))
        #expect(state.isLayerVisible(id: "stops"))
        #expect(state.enabledLayerCount == 0)

        let bikes = MapLayerDescriptor(id: "bikes", isEnabledByDefault: true)
        state.register(layer: bikes)
        #expect(state.isEnabled(id: "bikes"))
        #expect(state.enabledLayerIDs.contains("bikes"))
        state.remove(id: "bikes")
        #expect(!state.isEnabled(id: "bikes"))
        #expect(!state.enabledLayerIDs.contains("bikes"))
        #expect(!state.isLayerVisible(id: "bikes"))
    }

    @Test func `Unregistered stops layer renders stops by default and agrees with isStopsLayerEnabled`() {
        let state = MapLayerVisibilityState()
        #expect(state.isStopsLayerEnabled)
        #expect(state.isLayerVisible(id: StopsMapLayer.layerID))

        var registered = MapLayerVisibilityState()
        registered.register(layer: MapLayerDescriptor(id: StopsMapLayer.layerID, isEnabledByDefault: true))
        #expect(registered.isStopsLayerEnabled)
        #expect(registered.isLayerVisible(id: StopsMapLayer.layerID))

        registered.setEnabled(false, id: StopsMapLayer.layerID)
        #expect(!registered.isStopsLayerEnabled)
        #expect(!registered.isLayerVisible(id: StopsMapLayer.layerID))
    }

    @Test func `differsFromDefaults ignores rentalRangeFilter when no otherModes layers registered`() {
        var state = MapLayerVisibilityState()
        let transit = MapLayerDescriptor(id: "transit_layer", group: .transit, isEnabledByDefault: true)
        state.register(layer: transit)

        #expect(!state.differsFromDefaults)

        // Non-default range filter when only transit group layers exist does not trigger differsFromDefaults
        state.rentalRangeFilter = RentalRangeFilter(minimumRangeMeters: 3000)
        #expect(!state.differsFromDefaults)

        // Once an otherModes layer is registered, range filter change triggers differsFromDefaults
        let rental = MapLayerDescriptor(id: "rental_bikes", group: .otherModes, isEnabledByDefault: true)
        state.register(layer: rental)
        #expect(state.differsFromDefaults)

        state.rentalRangeFilter = .any
        #expect(!state.differsFromDefaults)
    }

    @Test func `resetSelection on unregistered layer returns false and preserves state`() {
        var state = MapLayerVisibilityState()
        let layer = MapLayerDescriptor(id: "known_layer", isEnabledByDefault: true)
        state.register(layer: layer)

        let didReset = state.resetSelection(id: "unknown_layer")
        #expect(!didReset)
        #expect(state.enabledLayerCount == 1)
        #expect(state.isEnabled(id: "known_layer"))
    }

    @Test func `updateAvailability on unregistered layer is a no-op`() {
        var state = MapLayerVisibilityState()
        state.updateAvailability(.unavailable(reason: "Offline"), id: "unregistered")
        #expect(state.layers["unregistered"] == nil)
        #expect(!state.canToggle(id: "unregistered"))
        #expect(!state.isLayerVisible(id: "unregistered"))
    }

    @Test func `MapRegionManager delegates selection and visibility rules to MapLayerVisibilityState`() {
        let manager = application.mapRegionManager
        #expect(manager.isStopsLayerEnabled == true)
        #expect(manager.visibilityState.isStopsLayerEnabled == true)
        #expect(manager.enabledMapLayerCount == 2)
        #expect(manager.visibilityState.enabledLayerCount == 2)
        #expect(manager.mapLayersDifferFromDefaults == false)
        #expect(manager.visibilityState.differsFromDefaults == false)

        manager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)
        #expect(manager.isStopsLayerEnabled == false)
        #expect(manager.visibilityState.isStopsLayerEnabled == false)
        #expect(manager.enabledMapLayerCount == 1)
        #expect(manager.visibilityState.enabledLayerCount == 1)
        #expect(manager.mapLayersDifferFromDefaults == true)
        #expect(manager.visibilityState.differsFromDefaults == true)

        manager.resetMapLayersToDefaults()
        #expect(manager.isStopsLayerEnabled == true)
        #expect(manager.visibilityState.isStopsLayerEnabled == true)
        #expect(manager.enabledMapLayerCount == 2)
        #expect(manager.visibilityState.enabledLayerCount == 2)
        #expect(manager.mapLayersDifferFromDefaults == false)
        #expect(manager.visibilityState.differsFromDefaults == false)
    }

    @Test func `Reset reports analytics for changed layers`() throws {
        let analytics = try #require(application.analytics as? AnalyticsMock)
        application.mapRegionManager.setMapLayerEnabled(false, id: StopsMapLayer.layerID)
        let countBeforeReset = analytics.reportedEvents.count

        application.mapRegionManager.resetMapLayersToDefaults()

        let resetEvents = analytics.reportedEvents[countBeforeReset...]
        #expect(resetEvents.contains { $0.label == AnalyticsLabels.mapLayerToggled && $0.value as? String == "\(StopsMapLayer.layerID):on" })
    }

    @Test func `Forwards the viewport to the layer pipeline`() {
        let rect = MKMapRect(x: 0, y: 0, width: 10_000, height: 10_000)

        model.viewportDidChange(rect)

        #expect(application.mapRegionManager.currentVisibleMapRect.height == 10_000)
    }

    // MARK: - On-demand zones

    /// A ~100 km viewport over Alexandria, inside the zones layer's zoom window.
    private let alexandriaViewport = MKMapRect(
        origin: MKMapPoint(CLLocationCoordinate2D(latitude: 39.1, longitude: -77.6)),
        size: MKMapSize(width: 100_000, height: 100_000)
    )

    /// The panel has no `MKMapView`, so the zones reach its `Map` only through
    /// the model; without this the layer fetched on every pan and drew nothing.
    @Test func `A viewport fetch publishes the on-demand zones to the panel`() async throws {
        model.viewportDidChange(alexandriaViewport)
        await model.registrar.onDemandLayer?.fetchTask?.value

        #expect(model.onDemandZones.count == 1)
        #expect(model.onDemandMarkers.map(\.service.id) == ["5088_77652"])
        let marker = try #require(model.onDemandMarkers.first)
        #expect(model.onDemandMarker(withID: marker.id) === marker)
    }

    /// A pin whose service is in the probe's match list opens the page with
    /// that probe result (spec 3.6 item 3).
    @Test func `A zone marker's route carries the probe result for its service`() async throws {
        model.viewportDidChange(alexandriaViewport)
        await model.registrar.onDemandLayer?.fetchTask?.value
        let marker = try #require(model.onDemandMarkers.first)
        let check = OnDemandLocationCheck(source: .rider, isInside: true, locality: nil, coordinate: marker.coordinate)

        let checkForMatchedService: (String) -> OnDemandLocationCheck? = { serviceID in
            guard serviceID == marker.service.id else { return nil }
            return check
        }
        let route = try #require(model.onDemandServiceRoute(forMarkerID: marker.id, locationCheck: checkForMatchedService))
        guard case .onDemandService(_, let carried) = route else {
            Issue.record("expected an on-demand service route, got \(route.id)")
            return
        }
        #expect(carried == check)
    }

    /// A zone marker tap pushes the service page through the sheet coordinator,
    /// like every other marker, at medium with a grabber.
    @Test func `A zone marker resolves to the service page's sheet route`() async throws {
        model.viewportDidChange(alexandriaViewport)
        await model.registrar.onDemandLayer?.fetchTask?.value
        let marker = try #require(model.onDemandMarkers.first)

        let route = try #require(model.onDemandServiceRoute(forMarkerID: marker.id))
        guard case .onDemandService(let service, _) = route else {
            Issue.record("expected an on-demand service route, got \(route.id)")
            return
        }
        #expect(service === marker.service)
        #expect(route.id == "onDemandService-5088_77652")
        #expect(route.prefersStacking)
        #expect(route.detentConfiguration.detents == [.medium, .large])
        #expect(route.detentConfiguration.initialDetent == .medium)
        #expect(route.detentConfiguration.dragIndicatorVisibility(interactiveDismissDisabled: false) == .visible)

        model.viewportDidChange(MKMapRect(x: 0, y: 0, width: 5_000_000, height: 5_000_000))
        #expect(model.onDemandServiceRoute(forMarkerID: marker.id) == nil, "a marker that left the map resolves to nothing")
    }

    @Test func `Zooming out clears the panel's on-demand zones`() async {
        model.viewportDidChange(alexandriaViewport)
        await model.registrar.onDemandLayer?.fetchTask?.value
        #expect(!model.onDemandZones.isEmpty)

        model.viewportDidChange(MKMapRect(x: 0, y: 0, width: 5_000_000, height: 5_000_000))

        #expect(model.onDemandZones.isEmpty)
        #expect(model.onDemandMarkers.isEmpty)
    }

    /// The dock and the picker color their rows from the layer, which isn't
    /// observable, so the read has to follow the zones.
    @Test func `Zones coming and going reach readers of their colors`() async {
        let changes = ObservedChangeCounter { [model] in _ = model?.onDemandServiceColors }
        #expect(model.onDemandServiceColors.isEmpty)

        model.viewportDidChange(alexandriaViewport)
        await model.registrar.onDemandLayer?.fetchTask?.value
        #expect(changes.count > 0)
        #expect(!model.onDemandServiceColors.isEmpty)

        let countWithZones = changes.count
        model.viewportDidChange(MKMapRect(x: 0, y: 0, width: 5_000_000, height: 5_000_000))
        #expect(changes.count > countWithZones)
        #expect(model.onDemandServiceColors.isEmpty)
    }

    @Test func `A street-level viewport publishes halo shapes and no markers`() async {
        let street = MKMapRect(
            origin: MKMapPoint(CLLocationCoordinate2D(latitude: 38.83, longitude: -77.05)),
            size: MKMapSize(width: 30_000, height: 30_000)
        )
        model.viewportDidChange(street)
        await model.registrar.onDemandLayer?.fetchTask?.value

        #expect(model.onDemandMarkers.isEmpty)
        #expect(model.onDemandZones.contains { $0.style == .halo })
        #expect(model.onDemandZones.contains { $0.style == .street(emphasis: .normal) })
    }

    @Test func `Highlighting a service reaches the layer`() async {
        let street = MKMapRect(
            origin: MKMapPoint(CLLocationCoordinate2D(latitude: 38.83, longitude: -77.05)),
            size: MKMapSize(width: 30_000, height: 30_000)
        )
        model.viewportDidChange(street)
        await model.registrar.onDemandLayer?.fetchTask?.value

        model.setHighlightedService("5088_77652")
        #expect(model.onDemandZones.contains { $0.style == .street(emphasis: .highlighted) })
        model.setHighlightedService(nil)
        #expect(!model.onDemandZones.contains { $0.style == .street(emphasis: .highlighted) })
    }

    /// Leaving bikeshare must *empty* the panel, or the rider keeps seeing the
    /// old region's vehicles. Pins the whole chain — layer deactivation clears
    /// `visibleRentals` through the still-live subscription, then the coordinator
    /// drops — because no single link does it alone.
    ///
    /// Seeded first on purpose: `rentalItems` is empty at construction in every
    /// scenario, so asserting only the empty state would pass with the feature
    /// deleted.
    @Test func `Leaving a bikeshare region clears the published rentals`() throws {
        _ = try seedRentals()
        #expect(model.rentalItems.isEmpty == false)
        #expect(model.rental(withID: "near") != nil)

        // Tampa is a real list member with bikeshare disabled.
        application.regionsService.currentRegion = Fixtures.tampaRegion

        #expect(model.registrar.rentalCoordinator == nil)
        #expect(model.rentalItems.isEmpty)
        #expect(model.rental(withID: "near") == nil)
    }

    /// The two rental sheet routes carry ids, not model objects, so the model
    /// has to resolve them — and answer nil once a vehicle leaves the feed.
    @Test func `Resolving an unknown rental id returns nil`() {
        #expect(model.rental(withID: "not-in-the-feed") == nil)
    }

    @Test func `Resolving unknown rental ids drops them`() {
        #expect(model.rentals(withIDs: ["a", "b"]).isEmpty)
    }

    // MARK: - Range filter

    /// Puts two bikes on the panel, one either side of the threshold used below.
    private func seedRentals() throws -> RentalLayerCoordinator {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "near", formFactor: "BICYCLE", rangeMeters: 3_000),
            try RentalFixtures.vehicle(id: "far", formFactor: "BICYCLE", rangeMeters: 12_000)
        ]))
        return coordinator
    }

    /// Regression: `MapSheetView` writes the threshold through
    /// `MapRegionManager` and posts `.rentalRangeFilterDidChange`, but the panel
    /// only re-read its own published flags in response. The filter persisted and
    /// did nothing to the map until the next region change or launch.
    @Test func `Raising the range filter hides short range vehicles from the panel`() throws {
        _ = try seedRentals()
        #expect(model.rentals(withIDs: ["near", "far"]).count == 2)

        application.mapRegionManager.rentalRangeFilter = RentalRangeFilter(minimumRangeMeters: 8047)

        #expect(model.rentals(withIDs: ["near", "far"]).map(\.id) == ["far"])
        #expect(model.rental(withID: "near") == nil)
    }

    /// The same gap hit Reset, which sets the filter back to `.any`.
    @Test func `Resetting to defaults restores vehicles the filter had hidden`() throws {
        _ = try seedRentals()
        application.mapRegionManager.rentalRangeFilter = RentalRangeFilter(minimumRangeMeters: 8047)
        #expect(model.rental(withID: "near") == nil)

        application.mapRegionManager.resetMapLayersToDefaults()

        #expect(model.rentals(withIDs: ["near", "far"]).map(\.id) == ["far", "near"])
    }

    // MARK: - Clustering geometry

    /// The panel learns its size from `.onGeometryChange`, which can report a
    /// first non-zero size *after* the camera has settled. Clustering has to
    /// recompute when that happens, or the first screen stays unclustered until
    /// the rider moves the map.
    @Test func `A map size arriving after the camera clusters the rentals`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "a", formFactor: "BICYCLE", lat: 47.60000, lon: -122.30000),
            try RentalFixtures.vehicle(id: "b", formFactor: "BICYCLE", lat: 47.60001, lon: -122.30001)
        ]))

        let mapRect = MKMapRect(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3),
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
        ))

        // Camera settles first, before any layout has been reported.
        model.updateViewport(mapRect: mapRect, mapSize: .zero)
        #expect(model.rentalItems.count == 2)

        model.updateMapSize(CGSize(width: 390, height: 844))

        #expect(model.rentalItems.count == 1)
    }

    /// A camera settle that lands on the same clustering must not republish.
    ///
    /// `recomputeClusters()` runs on every settle, so telling observers about an
    /// identical array would draw the map's content again for a pan that moved no
    /// marker. Panning inside one grid cell is the common case.
    ///
    /// The second half is what keeps this from passing on a model that publishes
    /// nothing at all: a real change still has to come through.
    @Test func `An unchanged recompute publishes nothing`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "a", formFactor: "BICYCLE", lat: 47.60000, lon: -122.30000)
        ]))

        let mapRect = MKMapRect(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3),
            span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
        ))
        let mapSize = CGSize(width: 390, height: 844)
        model.updateViewport(mapRect: mapRect, mapSize: mapSize)

        let changes = ObservedChangeCounter { [model] in _ = model?.rentalItems }

        // Same viewport, same rentals: the computed array is identical.
        model.updateViewport(mapRect: mapRect, mapSize: mapSize)
        #expect(changes.count == 0)

        // A vehicle actually arriving still has to reach the panel.
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "b", formFactor: "BICYCLE", lat: 47.60300, lon: -122.30300)
        ]))
        #expect(changes.count == 1)
        // Asserted through `members` rather than item count, so the test does not
        // depend on whether the two land in the same grid cell.
        #expect(model.rentalItems.flatMap(\.members).map(\.id).sorted() == ["a", "b"])
    }

    // MARK: - Resolution while the feed is silent

    /// Regression: framing a planned trip zooms the map out past the rental layer's
    /// `zoomWindow`, so `MapRegionManager.forwardViewport(to:)` hands the coordinator a nil
    /// viewport and `visibleRentals` empties wholesale. The rental sheets stacked under the
    /// trip planner resolve their ids on every body pass, so they all flipped to their
    /// "not available" state — the rider ended a trip, dismissed the planner, and found two
    /// dead sheets underneath. A rider pinching out with a rental sheet open hit the same
    /// thing without any trip involved.
    @Test func `A closed zoom gate does not make an open sheet's vehicle unresolvable`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "b7", formFactor: "BICYCLE")
        ]))
        #expect(model.rental(withID: "b7") != nil)

        // The gate closing empties the feed: the next fetch reports nothing in view.
        coordinator.viewportDidChange(nil)
        coordinator.apply(RentalFixtures.snapshot(removed: ["b7"]))
        #expect(coordinator.visibleRentals.isEmpty)

        #expect(coordinator.isReportingVehicles == false)
        #expect(model.rental(withID: "b7") != nil)
        #expect(model.rentals(withIDs: ["b7"]).map(\.id) == ["b7"])
    }

    /// The fallback must not reach the map: a vehicle the feed is no longer reporting has
    /// no business being drawn at a viewport it was never fetched for.
    @Test func `The dormant-feed fallback never redraws vehicles on the map`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "b7", formFactor: "BICYCLE")
        ]))
        #expect(model.rentalItems.isEmpty == false)

        coordinator.viewportDidChange(nil)
        coordinator.apply(RentalFixtures.snapshot(removed: ["b7"]))

        #expect(model.rental(withID: "b7") != nil)
        #expect(model.rentalItems.isEmpty)
    }

    /// The narrow half of the rule: while the feed *is* reporting, a vehicle missing from
    /// it really is gone. Saying so is the whole point of resolving by id instead of
    /// carrying the model in the route.
    @Test func `A vehicle that leaves a live feed still resolves to nil`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "b7", formFactor: "BICYCLE"),
            try RentalFixtures.vehicle(id: "b8", formFactor: "BICYCLE")
        ]))
        #expect(model.rental(withID: "b7") != nil)

        coordinator.apply(RentalFixtures.snapshot(removed: ["b7"]))

        #expect(coordinator.isReportingVehicles)
        #expect(model.rental(withID: "b7") == nil)
        #expect(model.rental(withID: "b8") != nil)
    }

    // MARK: - Pinned vehicles

    /// Regression, second half: the feed is still reporting, but from a viewport that no
    /// longer holds this vehicle — which is what framing a planned trip does, since the
    /// re-fetch for the itinerary's bounding box returns every bike outside it as a
    /// removal. `lastReportedRentals` cannot help (the live list is non-empty, just
    /// without this one), so the rental sheets stacked under the planner still died.
    @Test func `A pinned vehicle survives the viewport moving off it`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(
                id: "b7",
                formFactor: "BICYCLE",
                lat: TestData.seattleMapRectCenter.latitude,
                lon: TestData.seattleMapRectCenter.longitude
            )
        ]))

        let opened = try #require(model.rental(withID: "b7"))
        model.pinForOpenSheet([opened])

        // The map moves; the re-fetch reports a different set entirely.
        var movedRect = TestData.seattleMapRect
        movedRect.origin.x += movedRect.width * 2
        coordinator.viewportDidChange(movedRect)
        coordinator.apply(RentalFixtures.snapshot(
            added: [try RentalFixtures.vehicle(id: "elsewhere", formFactor: "BICYCLE")],
            removed: ["b7"]
        ))

        #expect(coordinator.isReportingVehicles)
        #expect(coordinator.visibleRentals.map(\.id) == ["elsewhere"])
        #expect(model.rental(withID: "b7")?.id == "b7")
        #expect(model.rentals(withIDs: ["b7"]).map(\.id) == ["b7"])
    }

    /// A pin only protects a sheet from viewport-driven removals. If the current fetch
    /// still covers the vehicle's coordinate, its absence means the vehicle is gone.
    @Test func `A pinned vehicle removed inside the fetched viewport resolves to nil`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.acceptCurrentCoverage()
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(
                id: "b7",
                formFactor: "BICYCLE",
                lat: TestData.seattleMapRectCenter.latitude,
                lon: TestData.seattleMapRectCenter.longitude
            )
        ], fetchedAt: Date()))
        model.pinForOpenSheet([try #require(model.rental(withID: "b7"))])

        coordinator.apply(RentalFixtures.snapshot(removed: ["b7"], fetchedAt: Date()))

        #expect(model.rental(withID: "b7") == nil)
        #expect(model.rentals(withIDs: ["b7"]).isEmpty)
    }

    /// Moving the camera starts a fetch; it does not make the previous snapshot evidence
    /// about the new viewport. Keep the pin until a successful covering snapshot arrives.
    @Test func `A pending covering fetch does not invalidate a pinned vehicle`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.acceptCurrentCoverage()
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(
                id: "b7",
                formFactor: "BICYCLE",
                lat: TestData.seattleMapRectCenter.latitude,
                lon: TestData.seattleMapRectCenter.longitude
            )
        ], fetchedAt: Date()))
        model.pinForOpenSheet([try #require(model.rental(withID: "b7"))])

        var movedRect = TestData.seattleMapRect
        movedRect.origin.x += movedRect.width * 2
        coordinator.viewportDidChange(movedRect)
        coordinator.acceptCurrentCoverage()
        let movedSnapshotAt = Date()
        coordinator.apply(RentalFixtures.snapshot(removed: ["b7"], fetchedAt: movedSnapshotAt))
        #expect(model.rental(withID: "b7") != nil)

        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.acceptCurrentCoverage()
        coordinator.apply(RentalFixtures.snapshot(fetchedAt: movedSnapshotAt))

        #expect(model.rental(withID: "b7") != nil)
        coordinator.apply(RentalFixtures.snapshot(fetchedAt: Date()))
        #expect(model.rental(withID: "b7") == nil)
    }

    /// Turning every rental layer off emits a reset snapshot, not a successful fetch.
    /// Re-enabling must keep the pin until the next covering fetch actually reports.
    @Test func `A layer reset does not invalidate a pinned vehicle after re-enabling`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.acceptCurrentCoverage()
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(
                id: "b7",
                formFactor: "BICYCLE",
                lat: TestData.seattleMapRectCenter.latitude,
                lon: TestData.seattleMapRectCenter.longitude
            )
        ], fetchedAt: Date()))
        model.pinForOpenSheet([try #require(model.rental(withID: "b7"))])

        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: false, formFactors: [.bicycle])
        coordinator.apply(RentalFixtures.snapshot(removed: ["b7"], fetchedAt: Date()))
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])

        #expect(model.rental(withID: "b7") != nil)
        coordinator.acceptCurrentCoverage()
        coordinator.apply(RentalFixtures.snapshot(fetchedAt: Date()))
        #expect(model.rental(withID: "b7") == nil)
    }

    /// Pinning must not freeze the sheet: the live list still answers first, so range and
    /// position keep updating under an open sheet as the feed refreshes.
    @Test func `A live report still wins over a pin`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "b7", formFactor: "BICYCLE", batteryPercent: 0.2)
        ]))
        model.pinForOpenSheet([try #require(model.rental(withID: "b7"))])

        coordinator.apply(RentalFixtures.snapshot(updated: [
            try RentalFixtures.vehicle(id: "b7", formFactor: "BICYCLE", batteryPercent: 0.9)
        ]))

        #expect(model.rental(withID: "b7")?.batteryPercent == 0.9)
    }

    /// A pin is not a licence to draw: `rentalItems` still comes from the live list alone,
    /// so a pinned vehicle is never painted at a viewport it was not fetched for.
    @Test func `A pinned vehicle is never drawn on the map`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "b7", formFactor: "BICYCLE")
        ]))
        model.pinForOpenSheet([try #require(model.rental(withID: "b7"))])

        coordinator.apply(RentalFixtures.snapshot(removed: ["b7"]))

        #expect(model.rental(withID: "b7") != nil)
        #expect(model.rentalItems.flatMap(\.members).isEmpty)
    }

    /// A vehicle nobody opened a sheet for is still allowed to be gone — pinning widens
    /// the answer only for the sheets that need it.
    @Test func `An unpinned vehicle that leaves a live feed still resolves to nil`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "b7", formFactor: "BICYCLE"),
            try RentalFixtures.vehicle(id: "b8", formFactor: "BICYCLE")
        ]))
        model.pinForOpenSheet([try #require(model.rental(withID: "b7"))])

        coordinator.apply(RentalFixtures.snapshot(removed: ["b7", "b8"]))

        #expect(model.rental(withID: "b7") != nil)
        #expect(model.rental(withID: "b8") == nil)
    }

    /// The cluster list keeps its order as members drop out of the viewport, so rows do
    /// not reshuffle under the rider's finger.
    @Test func `A partially pinned cluster resolves every member in route order`() throws {
        let coordinator = try #require(model.registrar.rentalCoordinator)
        coordinator.setLayer(id: RentalMapLayer.bikesLayerID, enabled: true, formFactors: [.bicycle])
        coordinator.viewportDidChange(TestData.seattleMapRect)
        coordinator.apply(RentalFixtures.snapshot(added: [
            try RentalFixtures.vehicle(id: "a", formFactor: "BICYCLE"),
            try RentalFixtures.vehicle(id: "b", formFactor: "BICYCLE")
        ]))
        model.pinForOpenSheet(model.rentals(withIDs: ["a", "b"]))

        coordinator.apply(RentalFixtures.snapshot(removed: ["a"]))

        #expect(model.rentals(withIDs: ["a", "b"]).map(\.id) == ["b", "a"])
        #expect(model.rentals(withIDs: ["a", "b"]).count == 2)
    }
}
