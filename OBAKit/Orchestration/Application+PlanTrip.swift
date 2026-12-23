//
//  Application+PlanTrip.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OBAKitCore

// MARK: - Plan Trip

extension Application {
    /// Plan Trip reaches `Application` only through this notification, so the
    /// observer is added from `init`, before any intent can run.
    func observePlanTripRequests() {
        notificationCenter.addObserver(
            forName: .planTripRequested,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let destination = notification.userInfo?[PlanTripRequest.destinationUserInfoKey] as? TripDestination else {
                Logger.warn("Plan Trip request has no destination; nothing to plan.")
                return
            }
            MainActor.assumeIsolated {
                self.queueOrPlanTrip(destination)
            }
        }
    }

    /// Opens the trip planner to `destination` now, or holds it until the root
    /// UI, a region and its API service exist. It replaces any destination
    /// still held, which would otherwise open over it at the next drain, and
    /// stops an older one still looking its stop up, even when this one is
    /// then refused: the rider asked for this trip, not that one. A route Open
    /// Route is still opening or holding stops the same way: the newest
    /// request of either kind wins.
    ///
    /// Held even when it is plainly from another region: that is dropped, and
    /// the rider told why, only once there is a window to say it in. Said
    /// before then, the message would only be logged.
    ///
    /// A search still held is dropped too: the newest request of any kind
    /// wins, Search included.
    ///
    /// - Parameter isUIReady: Whether the root UI can show the planner now. Nil
    ///   asks the window; tests, which have none, pass it.
    func queueOrPlanTrip(_ destination: TripDestination, isUIReady: Bool? = nil) {
        tripPlannerOpening?.cancel()
        routeOpening?.cancel()
        pendingRouteDestination = nil
        launchRouteGate.suppress()
        pendingTripPlannerDestination = destination
        pendingSearchText = nil
        drainPendingTripPlanner(isUIReady: isUIReady)
    }

    /// Opens the planner to the held destination once the root UI, a region
    /// and its API service exist. One from another region is dropped, and the
    /// rider told why: its stop or place is outside the region the planner
    /// searches.
    func drainPendingTripPlanner(isUIReady: Bool? = nil) {
        guard let destination = pendingTripPlannerDestination, isUIReady ?? canPlanTrip,
              let current = currentRegion?.regionIdentifier, apiService != nil else {
            return
        }
        pendingTripPlannerDestination = nil
        guard current == destination.regionID else {
            Logger.warn("Plan Trip: \(destination.logDescription) belongs to region \(destination.regionID) but region \(current) is selected; dropping it.")
            showTripDestinationInOtherRegion()
            return
        }
        planTrip(to: destination)
    }

    /// The root UI exists, and isn't onboarding, for the reason
    /// `queueOrOpenStop(_:)` gives.
    private var canPlanTrip: Bool {
        topViewController != nil && !isOnboardingRoot
    }

    /// Opens the planner on whichever layout is showing, unless this region
    /// can't plan trips, which the rider is told instead. Any older request
    /// still looking its stop up was stopped by `queueOrPlanTrip(_:isUIReady:)`.
    func planTrip(to destination: TripDestination) {
        if let message = tripPlannerUnavailableMessage {
            Logger.warn("Plan Trip: the trip planner isn't available in region \(destination.regionID); not opening it.")
            show(message)
            return
        }

        tripPlannerOpening = Task { [weak self] in
            guard let self, let request = await self.tripPlannerRequest(for: destination) else { return }
            // The rider may have switched regions, or asked for another trip, meanwhile.
            guard !Task.isCancelled, self.currentRegion?.regionIdentifier == destination.regionID else { return }
            let from = self.topViewController
            guard self.viewRouter.mapPanelRootController(from: from) == nil else {
                self.viewRouter.navigate(to: .tripPlanner(request), from: from, popToRootFirst: true)
                return
            }
            // `navigate(to:)`'s classic path, which opens the planner only once a
            // modal over the tabs has closed, so the request is checked again then.
            StopTripPlannerAction.present(
                request,
                application: self,
                from: from,
                isStillWanted: self.isStillWanted(self.tripPlannerOpening, regionID: destination.regionID)
            )
        }
    }

    /// Why this region can't plan a trip, or nil when it can. The same test as
    /// `StopTripPlannerAction.isAvailable(application:)`, split so the rider
    /// isn't told the region has no planner when it does.
    var tripPlannerUnavailableMessage: String? {
        guard features.tripPlanning == .running, let region = currentRegion else {
            return OBALoc(
                "plan_trip.unavailable_in_region",
                value: "Trip planning isn't available in this region.",
                comment: "Shown when the rider asks Siri or Shortcuts to plan a trip, but the selected transit region has no trip planner."
            )
        }
        guard userDataStore.isTripPlanningEnabled(for: region) else {
            return OBALoc(
                "plan_trip.turned_off_in_region",
                value: "Trip planning is turned off for this region.",
                comment: "Shown when the rider asks Siri or Shortcuts to plan a trip, but trip planning was turned off for the selected transit region."
            )
        }
        return nil
    }

    /// The planner's request: the destination, and the rider's current
    /// location as the start. A stop with no coordinate is looked up, in the
    /// stop cache first, which costs no request. A failed load shows its
    /// error; a cancelled one shows nothing.
    func tripPlannerRequest(for destination: TripDestination) async -> TripPlannerRequest? {
        switch destination {
        case .place(_, let name, let coordinate):
            return TripPlannerRequest(destination: Self.mapItem(name: name, coordinate: coordinate))
        case .stop(_, _, let name, let coordinate?):
            return TripPlannerRequest(destination: Self.mapItem(name: name, coordinate: coordinate))
        case .stop(let regionID, let stopID, _, nil):
            guard let stop = await resolveStop(stopID, regionID: regionID) else { return nil }
            return TripPlannerRequest(destination: TripPlannerEndpoints.mapItem(from: stop))
        }
    }

    private func resolveStop(_ stopID: StopID, regionID: Int) async -> Stop? {
        if let stop = stopCacheRepository?.stop(stopID: stopID, regionId: regionID) {
            return stop
        }
        guard let apiService else {
            Logger.error("Plan Trip: no API service; cannot load stop \(stopID).")
            return nil
        }
        do {
            return try await apiService.getStop(id: stopID).entry
        } catch {
            guard !Task.isCancelled else { return nil }
            Logger.error("Plan Trip: failed to load stop \(stopID): \(error)")
            await displayError(error)
            return nil
        }
    }

    private static func mapItem(name: String?, coordinate: TripDestination.Coordinate) -> MKMapItem {
        let mapItem = MKMapItem(placemark: MKPlacemark(coordinate: coordinate.clCoordinate))
        mapItem.name = name
        return mapItem
    }

    private func showTripDestinationInOtherRegion() {
        show(OBALoc(
            "plan_trip.destination_in_other_region",
            value: "This destination is in a different region than the one you're using, so a trip can't be planned to it.",
            comment: "Shown when the rider asks Siri or Shortcuts to plan a trip to a stop or place in a transit region other than the currently selected one."
        ))
    }

    private func show(_ message: String) {
        Task { @MainActor in
            await self.displayError(UnstructuredError(message))
        }
    }
}
