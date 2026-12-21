//
//  StopTripPlannerAction.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKitCore
import OTPKit

/// Stop-page trip-planner menu actions. Menus and toolbars can gate on
/// `canPresent` without instantiating a view controller.
enum StopTripPlannerAction {
    /// Prefill destination as the stop; origin stays current location.
    case directionsToStop
    /// Prefill origin as the stop; destination left empty for the rider to pick.
    case directionsFromStop

    /// `true` when OTP trip planning is running for the current region and the
    /// rider has not disabled it for that region. Does not imply the classic
    /// map tab can present the planner — see `canPresent`.
    static func isAvailable(application: Application) -> Bool {
        guard application.features.tripPlanning == .running,
              let region = application.regionsService.currentRegion,
              application.userDataStore.isTripPlanningEnabled(for: region) else {
            return false
        }
        return true
    }

    /// Whether the classic tab root can host `MapViewController.showTripPlanner`.
    /// A host with its own planner (the map panel) doesn't need it: see
    /// `StopPageActionPresenter.onShowTripPlannerInSheet`.
    static func canPresent(application: Application, from fromController: UIViewController? = nil) -> Bool {
        isAvailable(application: application) && application.viewRouter.rootController(from: fromController) != nil
    }

    /// Pops to the map tab and opens the existing trip planner, with `mode`
    /// preselected when given. No-ops (with a log) when `canPresent` is false.
    static func present(
        _ action: StopTripPlannerAction,
        stop: Stop,
        mode: TransportMode? = nil,
        application: Application,
        from fromController: UIViewController? = nil
    ) {
        present(action.request(stop: stop, mode: mode), application: application, from: fromController)
    }

    /// Pops to the map tab and opens the existing trip planner with `request`:
    /// the classic counterpart of the map panel's `.tripPlanner` route, which
    /// Plan Trip also opens. Anything presented over the tabs, such as
    /// Settings, closes first, or it would cover the planner. No-ops (with a
    /// log) when `canPresent` is false.
    ///
    /// - Parameter isStillWanted: Asked just before the planner opens, which is
    ///   after that modal has closed. Plan Trip's request may have been
    ///   replaced, or the region switched, by then.
    @discardableResult
    static func present(
        _ request: TripPlannerRequest,
        application: Application,
        from fromController: UIViewController? = nil,
        isStillWanted: @escaping @MainActor () -> Bool = { true }
    ) -> Bool {
        guard canPresent(application: application, from: fromController),
              let rootController = application.viewRouter.rootController(from: fromController) else {
            if isAvailable(application: application) {
                Logger.error("StopTripPlannerAction: present dropped — no classic root controller, and the host has no planner of its own")
            }
            return false
        }

        application.withUncoveredRoot {
            guard isStillWanted() else {
                Logger.info("StopTripPlannerAction: present dropped, no longer wanted once the modal over the tabs closed")
                return
            }
            rootController.navigate(to: .map)

            let mapController = rootController.mapController
            mapController.navigationController?.popToRootViewController(animated: false)
            // Map-pin stops live in `stopSheet`, not the nav stack. Same teardown
            // as opening a map item or another panel (#883).
            mapController.dismissStopSheetForReplacement()

            mapController.showTripPlanner(
                origin: request.origin,
                destination: request.destination,
                viaPoint: request.viaPoint,
                preselectedMode: request.transportMode
            )
        }
        return true
    }

    /// The planner's request: the stop as destination or origin, and `mode`.
    func request(stop: Stop, mode: TransportMode?) -> TripPlannerRequest {
        let stopMapItem = TripPlannerEndpoints.mapItem(from: stop)
        switch self {
        case .directionsToStop:
            return TripPlannerRequest(destination: stopMapItem, transportMode: mode)
        case .directionsFromStop:
            return TripPlannerRequest(origin: stopMapItem, transportMode: mode)
        }
    }

    static var directionsToHereTitle: String {
        OBALoc(
            "stops_controller.directions_to_here",
            value: "Directions to Here",
            comment: "Stop Location menu action that opens the trip planner with this stop as the destination."
        )
    }

    static var directionsFromHereTitle: String {
        OBALoc(
            "stops_controller.directions_from_here",
            value: "Directions from Here",
            comment: "Stop Location menu action that opens the trip planner with this stop as the origin."
        )
    }
}
