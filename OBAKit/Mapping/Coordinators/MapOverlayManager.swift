//
//  MapOverlayManager.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import OBAKitCore
import UIKit

/// Coordinates registered `MapLayer` instances, persisted layer enablement,
/// the shared rental range filter, viewport forwarding, and `MKOverlayRenderer` dispatch.
@MainActor
final class MapOverlayManager: NSObject {

    /// The UserDefaults key persisting the shared rental minimum-range threshold.
    static let rentalMinimumRangeDefaultsKey = "mapLayer.rentals.minimumRangeMeters"

    /// The UserDefaults key persisting a layer's on/off state.
    static func mapLayerDefaultsKey(id: String) -> String {
        "mapLayer.\(id).enabled"
    }

    private let application: Application

    /// Supplies the latest viewport rect (read from `MapCameraCoordinator`).
    var currentVisibleMapRect: () -> MKMapRect = { .world }

    /// Pure visibility and selection state for map layers.
    private(set) var visibilityState = MapLayerVisibilityState()

    /// Registered toggleable data layers, in Map sheet order.
    private(set) var mapLayers: [MapLayer] = []

    init(
        application: Application,
        showsPointsOfInterest: Bool
    ) {
        self.application = application
        super.init()

        visibilityState = MapLayerVisibilityState(
            showsPointsOfInterest: showsPointsOfInterest,
            rentalRangeFilter: rentalRangeFilter
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(mapLayerAvailabilityDidChangeNotification(_:)),
            name: .mapLayerAvailabilityDidChange,
            object: nil
        )
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Layer Availability & Registration

    /// Synchronizes live availability from registered map layers into `visibilityState`.
    func synchronizeLayerAvailability(for layerID: String? = nil) {
        if let layerID = layerID, let layer = mapLayer(id: layerID) {
            visibilityState.updateAvailability(layer.availability, id: layerID)
        } else {
            for layer in mapLayers {
                visibilityState.updateAvailability(layer.availability, id: layer.id)
            }
        }
    }

    @objc private func mapLayerAvailabilityDidChangeNotification(_ note: Notification) {
        synchronizeLayerAvailability(for: note.object as? String)
    }

    func updateShowsPointsOfInterest(_ shows: Bool) {
        visibilityState.showsPointsOfInterest = shows
    }

    /// Registers a layer, registers its persistence default, and activates it when
    /// its persisted state says on. Layers appear in the Map sheet in registration
    /// order within their group.
    func registerMapLayer(_ layer: MapLayer) {
        guard !mapLayers.contains(where: { $0.id == layer.id }) else { return }

        application.userDefaults.register(defaults: [
            Self.mapLayerDefaultsKey(id: layer.id): layer.isEnabledByDefault
        ])
        mapLayers.append(layer)

        let persisted = application.userDefaults.bool(forKey: Self.mapLayerDefaultsKey(id: layer.id))
        visibilityState.register(layer: MapLayerDescriptor(layer: layer), persistedEnabled: persisted)

        if isMapLayerEnabled(id: layer.id) {
            layer.activate()
            forwardViewport(to: layer)
        }
    }

    /// Deactivates and removes a layer (e.g. when the region changes to one that
    /// doesn't support it). The persisted preference is kept.
    func removeMapLayer(id: String) {
        guard let index = mapLayers.firstIndex(where: { $0.id == id }) else { return }
        let layer = mapLayers.remove(at: index)
        if isMapLayerEnabled(id: id) {
            layer.deactivate()
        }
        visibilityState.remove(id: id)
    }

    /// Deactivates and removes a specific layer instance.
    /// Ensures the old instance is deactivated even if a replacement with the same ID is registered.
    func removeMapLayer(_ layer: MapLayer) {
        if let index = mapLayers.firstIndex(where: { $0 === layer }) {
            let removed = mapLayers.remove(at: index)
            if isMapLayerEnabled(id: removed.id) {
                removed.deactivate()
            }
            visibilityState.remove(id: removed.id)
        } else {
            layer.deactivate()
        }
    }

    func mapLayer(id: String) -> MapLayer? {
        mapLayers.first { $0.id == id }
    }

    func isMapLayerEnabled(id: String) -> Bool {
        visibilityState.isEnabled(id: id)
    }

    /// Turns a registered layer on or off and saves the choice. A layer that is
    /// unsupported, or already in the requested state, is left as it is.
    ///
    /// Only layers passed to `registerMapLayer(_:)` can change. For any other ID
    /// this does nothing and saves nothing, and `isMapLayerEnabled(id:)` returns
    /// `false` for it, so a preference set before its layer registers is dropped.
    func setMapLayerEnabled(_ enabled: Bool, id: String) {
        synchronizeLayerAvailability(for: id)
        guard visibilityState.setEnabled(enabled, id: id) else { return }
        applyMapLayerEnabled(enabled, id: id, layer: mapLayer(id: id))
    }

    private func applyMapLayerEnabled(_ enabled: Bool, id: String, layer: MapLayer?) {
        application.userDefaults.set(enabled, forKey: Self.mapLayerDefaultsKey(id: id))

        if let layer = layer {
            if enabled {
                layer.activate()
                forwardViewport(to: layer)
            } else {
                layer.deactivate()
            }
        }

        NotificationCenter.default.post(name: .mapLayerEnabledStateDidChange, object: id)
        application.analytics?.reportEvent(
            pageURL: "app://localhost/map",
            label: AnalyticsLabels.mapLayerToggled,
            value: "\(id):\(enabled ? "on" : "off")"
        )
    }

    /// Whether a layer tile or toggle can be tapped by the rider.
    /// Unavailable layers cannot be turned on, but an already-enabled layer can always be turned off.
    func canToggleMapLayer(id: String) -> Bool {
        synchronizeLayerAvailability(for: id)
        return visibilityState.canToggle(id: id)
    }

    // MARK: - Rental Range & Reset

    /// The minimum-range filter shared by the Bikes and Scooters layers.
    var rentalRangeFilter: RentalRangeFilter {
        get {
            RentalRangeFilter(
                minimumRangeMeters: application.userDefaults.integer(forKey: Self.rentalMinimumRangeDefaultsKey)
            )
        }
        set {
            guard rentalRangeFilter != newValue else { return }
            application.userDefaults.set(newValue.minimumRangeMeters, forKey: Self.rentalMinimumRangeDefaultsKey)
            visibilityState.rentalRangeFilter = newValue

            NotificationCenter.default.post(name: .rentalRangeFilterDidChange, object: nil)
            application.analytics?.reportEvent(
                pageURL: "app://localhost/map",
                label: AnalyticsLabels.rentalRangeFilterChanged,
                value: String(newValue.minimumRangeMeters)
            )
        }
    }

    /// The number of enabled, non-hidden layers — the basemap button's badge.
    var enabledMapLayerCount: Int {
        synchronizeLayerAvailability()
        return visibilityState.enabledLayerCount
    }

    func mapLayersDifferFromDefaults(showsPointsOfInterest: Bool) -> Bool {
        visibilityState.showsPointsOfInterest = showsPointsOfInterest
        visibilityState.rentalRangeFilter = rentalRangeFilter
        synchronizeLayerAvailability()
        return visibilityState.differsFromDefaults
    }

    /// Restores every registered layer to its default on/off state, clears the
    /// rental range filter, and restores Points of Interest via `resetPointsOfInterest`.
    func resetMapLayersToDefaults(resetPointsOfInterest: () -> Void) {
        let previousSelections = mapLayers.map { ($0, isMapLayerEnabled(id: $0.id)) }
        rentalRangeFilter = .any
        resetPointsOfInterest()

        for (layer, wasEnabled) in previousSelections {
            guard let current = mapLayer(id: layer.id), current === layer else { continue }
            let targetEnabled = layer.isEnabledByDefault
            guard wasEnabled != targetEnabled else { continue }

            visibilityState.resetSelection(id: layer.id)
            applyMapLayerEnabled(targetEnabled, id: layer.id, layer: layer)
        }
    }

    /// Whether stop annotations should render. True when no stops layer is
    /// registered — the layer row is additive; its absence must not hide stops.
    var isStopsLayerEnabled: Bool {
        visibilityState.isStopsLayerEnabled
    }

    // MARK: - Viewport & Layer Notifications

    /// Feeds the current viewport to a layer, applying its zoom window: outside
    /// the window the layer receives nil and removes its annotations.
    func forwardViewport(to layer: MapLayer) {
        let visibleRect = currentVisibleMapRect()
        let insideWindow = layer.zoomWindow.contains(visibleHeight: visibleRect.height)
        layer.viewportDidChange(insideWindow ? visibleRect : nil)
    }

    /// Fans a new viewport out to every enabled layer.
    func forwardViewportToEnabledLayers() {
        for layer in mapLayers where isMapLayerEnabled(id: layer.id) {
            forwardViewport(to: layer)
        }
    }

    /// `removeAllAnnotations` strips layer annotations behind the layers' backs;
    /// tell them so their bookkeeping and the map agree again.
    func notifyAnnotationsCleared() {
        for layer in mapLayers where isMapLayerEnabled(id: layer.id) {
            layer.mapAnnotationsWereCleared()
        }
    }

    /// Stops arrive with a fetch, well after the region change that asked for them,
    /// so a layer that has to keep clear of their markers can't learn where they
    /// are from `viewportDidChange`.
    func notifyStopMarkersChanged() {
        for layer in mapLayers where isMapLayerEnabled(id: layer.id) {
            layer.stopMarkersDidChange()
        }
    }

    /// Wholesale overlay removal strips layer overlays behind the layers' backs;
    /// tell each enabled layer so it can re-add its own.
    func notifyOverlaysCleared() {
        for layer in mapLayers where isMapLayerEnabled(id: layer.id) {
            layer.mapOverlaysWereCleared()
        }
    }

    // MARK: - Annotation & Overlay Dispatch

    func recedesBehindStopSheet(_ annotation: MKAnnotation) -> Bool {
        mapLayers.contains { $0.recedesBehindStopSheet(annotation) }
    }

    func annotationView(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        for layer in mapLayers {
            if let layerView = layer.annotationView(for: annotation, in: mapView) {
                return layerView
            }
        }
        return nil
    }

    func renderer(for overlay: MKOverlay, in mapView: MKMapView) -> MKOverlayRenderer {
        // Layers get first claim, mirroring `viewFor annotation`. This loop MUST
        // precede the `as? MKPolyline` branch below: a layer's overlay can be an
        // `MKPolyline` subclass, which that branch would otherwise claim and paint
        // as a generic 3pt brand-colored stroke.
        //
        // Deliberately unfiltered by enablement, exactly like the annotation path:
        // `deactivate()` is what removes a layer's overlays. Gating here on the
        // UserDefaults flag would leave a stale overlay falling through to the
        // generic branch instead of its own renderer.
        for layer in mapLayers {
            if let layerRenderer = layer.renderer(for: overlay, in: mapView) {
                return layerRenderer
            }
        }

        if let overlay = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: overlay)
            renderer.strokeColor = ThemeColors.shared.brand.withAlphaComponent(0.75)
            renderer.lineWidth = 3.0
            renderer.lineCap = .round

            return renderer
        }

        Logger.error("No renderer for overlay of type \(type(of: overlay)); drawing nothing.")
        return MKOverlayRenderer(overlay: overlay)
    }
}
