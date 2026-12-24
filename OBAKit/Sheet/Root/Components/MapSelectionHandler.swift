//
//  MapSelectionHandler.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import OBAKitCore
import OTPKit
import UIKit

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

// MARK: - MapSelectionHandler

/// Routes map pin taps, long-press pin drops, and vehicle selections from
/// ``MapCanvasView`` to the sheet coordinator and map display models.
struct MapSelectionHandler {
    let application: Application
    let coordinator: SheetCoordinator<AppSheetRoute>
    let layersModel: MapPanelLayersModel
    let probeController: OnDemandProbeController
    let tripPlannerDisplay: TripPlannerMapDisplayModel
    let searchDisplay: MapSearchDisplayModel
    let stopFocusDisplay: StopFocusMapDisplayModel

    /// Processes a selected map pin, pushing the matching sheet or forwarding
    /// trip-planner annotations back to OTPKit.
    func handle(_ selection: MapPinSelection) {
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
            guard !members.isEmpty else { return }
            layersModel.pinForOpenSheet(members)
            reportRentalSelected(isCluster: true)
            coordinator.selectFromMap(.rentalCluster(memberIDs: members.map(\.id)))
        case .onDemandZone(let markerID):
            guard let route = layersModel.onDemandServiceRoute(
                forMarkerID: markerID,
                locationCheck: probeController.locationCheck(forServiceID:)
            ) else { return }
            coordinator.selectFromMap(route)
        case .tripPlannerAnnotation(let identifier):
            // Hand the tap straight back to OTPKit, which owns what a pin on
            // its own route means. No route is pushed: the planner sheet is
            // already on the stack and reacts to this itself.
            tripPlannerDisplay.handleAnnotationSelection(identifier: identifier)
        }
    }

    /// Opens the place sheet for a dropped pin, over home, and marks it on the map.
    func dropPin(at coordinate: CLLocationCoordinate2D) {
        let mapItem = DroppedPin.mapItem(at: coordinate)
        let route = AppSheetRoute.mapItem(mapItem)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        coordinator.popToRoot()
        searchDisplay.show(mapItem: mapItem, animated: true, owner: route)
        coordinator.push(route)
    }

    /// A tapped vehicle opens its trip over the stop, as tapping its departure in
    /// the sheet does, and the trip then takes the map.
    func followStopVehicle(_ vehicle: StopFocusMapDisplayModel.Vehicle) {
        guard let owner = stopFocusDisplay.owner else { return }
        coordinator.open(.tripDetails(TripConvertible(arrivalDeparture: vehicle.departure)), from: owner)
    }

    /// A tapped vehicle opens its trip over the route's page, as tapping it in the
    /// page's list does.
    func followRouteVehicle(_ vehicle: RouteVehicle) {
        guard let owner = searchDisplay.owner else { return }
        coordinator.open(.tripDetails(TripConvertible(tripDetails: vehicle.trip)), from: owner)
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
}
