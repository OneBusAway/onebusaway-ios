//
//  RentalMapLayer.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OTPKit

/// A rental micromobility layer — Bikes or Scooters — on the main map.
///
/// The two sibling layers share one `RentalLayerCoordinator` (and thus one
/// `VehicleRentalSource`), so enabling both costs one fetch. Each layer only
/// declares what it shows; the coordinator does the work.
@MainActor final class RentalMapLayer: NSObject, MapLayer {

    static let bikesLayerID = "bikes"
    static let scootersLayerID = "scooters"

    let id: String
    let title: String
    let iconName: String
    let isEnabledByDefault: Bool
    let formFactors: Set<VehicleFormFactor>

    private let coordinator: RentalLayerCoordinator

    /// Receives detail-sheet actions ("Plan a trip using this bike", deep links).
    /// Set by `MapViewController` at registration.
    weak var actionsDelegate: RentalLayerActionsDelegate?

    /// Re-attaches annotations after a wholesale map clear. Set by
    /// `MapViewController` at registration; nil on the SwiftUI panel, which has
    /// no `MKMapView` to re-attach to.
    weak var annotationSyncer: RentalAnnotationSyncer?

    /// Builds the Bikes layer: off by default to keep the first-run map calm,
    /// fail-open entities included (matching the framework filter).
    static func bikesLayer(coordinator: RentalLayerCoordinator) -> RentalMapLayer {
        RentalMapLayer(
            id: bikesLayerID,
            title: OBALoc("map_layers.bikes", value: "Bikes", comment: "Map sheet row for the rental bikes layer"),
            iconName: "bicycle",
            isEnabledByDefault: false,
            formFactors: [.bicycle, .cargoBicycle],
            coordinator: coordinator
        )
    }

    /// Builds the Scooters layer: off by default, like Bikes, but one tap away —
    /// scooters are 74% of the launch region's supply.
    static func scootersLayer(coordinator: RentalLayerCoordinator) -> RentalMapLayer {
        RentalMapLayer(
            id: scootersLayerID,
            title: OBALoc("map_layers.scooters", value: "Scooters", comment: "Map sheet row for the rental scooters layer"),
            iconName: "scooter",
            isEnabledByDefault: false,
            formFactors: [.scooter, .scooterSeated, .scooterStanding],
            coordinator: coordinator
        )
    }

    private init(
        id: String,
        title: String,
        iconName: String,
        isEnabledByDefault: Bool,
        formFactors: Set<VehicleFormFactor>,
        coordinator: RentalLayerCoordinator
    ) {
        self.id = id
        self.title = title
        self.iconName = iconName
        self.isEnabledByDefault = isEnabledByDefault
        self.formFactors = formFactors
        self.coordinator = coordinator
        super.init()
    }

    // MARK: - MapLayer

    var tintColor: UIColor { .rentalPurple }
    var group: MapLayerGroup { .otherModes }
    var availability: MapLayerAvailability { coordinator.availability }

    /// Stricter than the stop gate (40,000): `vehicleRentalsByBbox` has no
    /// server-side result limit, so the client must keep bounding boxes small.
    /// Also the threshold for the "Zoom in to see bikes and scooters" pill —
    /// see `MapRegionManager.shouldShowRentalZoomHint`.
    static let maxVisibleHeight: Double = 20_000

    var zoomWindow: MapLayerZoomWindow { MapLayerZoomWindow(maxVisibleHeight: Self.maxVisibleHeight) }

    /// Where the `onebusaway://rentals` link lands: 500 m square, centred on the
    /// link's coordinate — a few blocks of choice, with individual vehicles visible.
    ///
    /// Sized against `maxVisibleHeight`, not by eye. MapKit fits the region to the
    /// view's narrower side, so on a portrait phone the visible height is about
    /// twice this, ~1.1 km; and map points per metre grow with latitude. That stays
    /// under 20,000 map points to about 65°, so rentals draw on arrival. 800 m, the
    /// first guess, came within 5% of the threshold in Seattle.
    static func focusRegion(around coordinate: CLLocationCoordinate2D) -> MKCoordinateRegion {
        MKCoordinateRegion(center: coordinate, latitudinalMeters: 500, longitudinalMeters: 500)
    }

    var densityBudget: Int { 500 }
    var isClusterable: Bool { true }
    var refreshPolicy: MapLayerRefreshPolicy { .onViewportChange }

    /// Riders distrust stale micromobility data faster than stale bus data.
    ///
    /// The single source of truth for the window. Both surfaces reach it through
    /// the `staleAfter` below rather than restating the literal — the UIKit map
    /// off the layer it renders, the panel off
    /// `MapPanelLayersModel.rentalStaleAfter` — so the two cannot drift apart.
    static let freshnessWindow: Duration = .seconds(120)

    var staleAfter: Duration? { Self.freshnessWindow }

    /// When the last rental data arrived — feeds the detail sheet's freshness line.
    var lastSnapshotAt: Date? { coordinator.lastSnapshotAt }

    func activate() {
        coordinator.setLayer(id: id, enabled: true, formFactors: formFactors)
    }

    func deactivate() {
        coordinator.setLayer(id: id, enabled: false, formFactors: formFactors)
    }

    func viewportDidChange(_ mapRect: MKMapRect?) {
        coordinator.viewportDidChange(mapRect)
    }

    func mapAnnotationsWereCleared() {
        annotationSyncer?.reattachAnnotations()
    }

    func annotationView(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        if annotation is RentalAnnotation {
            return mapView.dequeueReusableAnnotationView(
                withIdentifier: MKMapView.reuseIdentifier(for: RentalAnnotationView.self),
                for: annotation
            )
        }

        // Claim only rental clusters. Registering the default cluster reuse
        // identifier instead would take over cluster rendering for every
        // annotation type on the map.
        if let cluster = annotation as? MKClusterAnnotation, cluster.memberAnnotations.first is RentalAnnotation {
            return mapView.dequeueReusableAnnotationView(
                withIdentifier: MKMapView.reuseIdentifier(for: RentalClusterAnnotationView.self),
                for: annotation
            )
        }

        return nil
    }

    /// Rentals are ambient context: while a stop sheet is up they recede to gray
    /// dots so the selected stop's route lines stay legible.
    ///
    /// Recognizes exactly what `annotationView(for:in:)` above claims — the two
    /// must agree, or a rental either keeps its full marker behind the sheet or
    /// disappears from the map instead of receding.
    func recedesBehindStopSheet(_ annotation: MKAnnotation) -> Bool {
        if annotation is RentalAnnotation { return true }
        if let cluster = annotation as? MKClusterAnnotation {
            return cluster.memberAnnotations.first is RentalAnnotation
        }
        return false
    }

    func detailViewController(for annotation: MKAnnotation) -> UIViewController? {
        if let rentalAnnotation = annotation as? RentalAnnotation {
            return RentalDetailViewController(
                rental: rentalAnnotation.rental,
                fetchedAt: coordinator.lastSnapshotAt,
                staleAfter: staleAfter,
                userLocation: coordinator.userLocation,
                walkingSpeed: coordinator.walkingSpeed,
                actionsDelegate: actionsDelegate
            )
        }

        if let cluster = annotation as? MKClusterAnnotation {
            let rentals = cluster.memberAnnotations.compactMap { ($0 as? RentalAnnotation)?.rental }
            guard !rentals.isEmpty else { return nil }
            return RentalClusterListViewController(
                rentals: rentals,
                fetchedAt: coordinator.lastSnapshotAt,
                staleAfter: staleAfter,
                userLocation: coordinator.userLocation,
                walkingSpeed: coordinator.walkingSpeed,
                actionsDelegate: actionsDelegate
            )
        }

        return nil
    }
}

// MARK: - Zoom hint

extension MapRegionManager {

    /// Whether the "Zoom in to see bikes and scooters" hint should show: a rental
    /// layer is on, and the map is zoomed out past where rentals draw but not so
    /// far that stops vanish too — there, "Zoom in for stops" already says it.
    ///
    /// Without the hint, a rider who switched Bikes on at a stop-level zoom saw
    /// stops and no bikes, with nothing to say the layer was working. Shared by
    /// both surfaces, like `shouldShowZoomInWarning`.
    static func shouldShowRentalZoomHint(forVisibleMapRectHeight height: Double, rentalLayerEnabled: Bool) -> Bool {
        rentalLayerEnabled
            && height > RentalMapLayer.maxVisibleHeight
            && !shouldShowZoomInWarning(forVisibleMapRectHeight: height)
    }

    /// True when a rental layer is registered for this region, switched on, and
    /// working. A layer whose server is down is excluded: zooming in would not
    /// make its vehicles appear, so the hint would be a false promise.
    var isAnyRentalLayerShowing: Bool {
        mapLayers.contains { layer in
            layer is RentalMapLayer && layer.availability == .available && isMapLayerEnabled(id: layer.id)
        }
    }

    /// The UIKit map's hint state, from its own `MKMapView`. The panel computes
    /// the same thing from its SwiftUI camera.
    var rentalZoomHintStatus: Bool {
        MapRegionManager.shouldShowRentalZoomHint(
            forVisibleMapRectHeight: mapView.visibleMapRect.height,
            rentalLayerEnabled: isAnyRentalLayerShowing
        )
    }
}
