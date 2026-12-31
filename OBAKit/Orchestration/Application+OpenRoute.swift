//
//  Application+OpenRoute.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore

// MARK: - Open Route

extension Application {
    /// Open Route reaches `Application` only through this notification, so the
    /// observer is added from `init`, before any intent can run.
    func observeOpenRouteRequests() {
        notificationCenter.addObserver(
            forName: .openRouteRequested,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let destination = notification.userInfo?[OpenRouteRequest.destinationUserInfoKey] as? RouteDestination else {
                Logger.warn("Open Route request has no route destination; nothing to open.")
                return
            }
            MainActor.assumeIsolated {
                self.queueOrOpenRoute(destination)
            }
        }
    }

    /// Shows `destination` on the map now, or holds it until the root UI, the
    /// route's region and its API service exist. Never looks the route up
    /// against another region's API: a route from another region is dropped,
    /// and the rider told why, here or when the held route is drained.
    ///
    /// A search still held is dropped too, even when this route is refused:
    /// the newest request of any kind wins, Search included.
    ///
    /// An older route still loading stops — and one still held is dropped —
    /// either way, so neither can open after this one is refused. The same
    /// holds for a trip Plan Trip is still opening or holding: the newest
    /// request of either kind wins, rather than an older one opening over it
    /// once a modal has closed.
    ///
    /// - Parameter isUIReady: Whether the root UI can show a route now. Nil
    ///   asks the window; tests, which have none, pass it.
    func queueOrOpenRoute(_ destination: RouteDestination, isUIReady: Bool? = nil) {
        pendingSearchText = nil
        routeOpening?.cancel()
        pendingRouteDestination = nil
        tripPlannerOpening?.cancel()
        pendingTripPlannerDestination = nil
        if let current = currentRegion?.regionIdentifier, current != destination.regionID {
            Logger.warn("Route \(destination.routeID) belongs to region \(destination.regionID) but region \(current) is selected; dropping it.")
            showRouteInOtherRegion()
            return
        }

        launchRouteGate.suppress()

        if isUIReady ?? canShowRoute, currentRegion != nil, apiService != nil {
            openRoute(destination)
            return
        }

        pendingRouteDestination = destination
    }

    /// Stops `destination` from opening, whether it is still loading or held, for a
    /// rider who has left the list they picked it from. A newer request stays.
    func cancelOpeningRoute(_ destination: RouteDestination) {
        if pendingRouteDestination == destination { pendingRouteDestination = nil }
        if openingRouteDestination == destination { routeOpening?.cancel() }
    }

    /// Opens the held route once the root UI, a region and its API service
    /// exist. One from another region is dropped, and the rider told why, as
    /// `queueOrOpenRoute(_:isUIReady:)` does; the UI exists by then to show it.
    func drainPendingRoute(isUIReady: Bool? = nil) {
        guard let destination = pendingRouteDestination, isUIReady ?? canShowRoute,
              let current = currentRegion?.regionIdentifier, apiService != nil else {
            return
        }
        pendingRouteDestination = nil
        guard current == destination.regionID else {
            Logger.warn("Route \(destination.routeID) belongs to region \(destination.regionID) but region \(current) is selected; dropping it.")
            showRouteInOtherRegion()
            return
        }
        openRoute(destination)
    }

    /// The root UI exists, and isn't onboarding, for the reason
    /// `queueOrOpenStop(_:)` gives.
    private var canShowRoute: Bool {
        topViewController != nil && !isOnboardingRoot
    }

    private func showRouteInOtherRegion() {
        Task { @MainActor in
            await self.displayError(UnstructuredError(OBALoc(
                "application.route_in_other_region",
                value: "This route is in a different region than the one you're using, so it can't be opened.",
                comment: "Shown when the rider opens a route from Shortcuts that belongs to a transit region other than the currently selected one."
            )))
        }
    }

    /// Finds the route, then shows only it on the map, as picking it in an
    /// agency's route list does. Any older route still loading was stopped by
    /// `queueOrOpenRoute(_:isUIReady:)`.
    func openRoute(_ destination: RouteDestination) {
        openingRouteDestination = destination
        routeOpening = Task { [weak self] in
            guard let self, let route = await self.resolveRoute(destination) else { return }
            // The rider may have switched regions, or opened another route, meanwhile.
            guard !Task.isCancelled, self.currentRegion?.regionIdentifier == destination.regionID else { return }
            await self.viewRouter.showRouteOnMap(
                route,
                from: self.topViewController,
                isStillWanted: self.isStillWanted(self.routeOpening, regionID: destination.regionID)
            )
        }
    }

    /// The cached route, which costs no request. Otherwise the route
    /// `stops-for-route` returns, as `SearchResultRouter` loads one. A failed
    /// load shows its error; a cancelled one shows nothing.
    func resolveRoute(_ destination: RouteDestination) async -> Route? {
        if let route = stopCacheRepository?.route(id: destination.routeID, regionId: destination.regionID) {
            return route
        }
        guard let apiService else {
            Logger.error("Open Route: no API service; cannot load route \(destination.routeID).")
            return nil
        }
        do {
            let stopsForRoute = try await apiService.getStopsForRoute(routeID: destination.routeID).entry
            guard let route = stopsForRoute.route else {
                Logger.error("Open Route: stops-for-route \(destination.routeID) names no route; nothing to open.")
                return nil
            }
            return route
        } catch {
            guard !Task.isCancelled else { return nil }
            Logger.error("Open Route: failed to load route \(destination.routeID): \(error)")
            await displayError(error)
            return nil
        }
    }
}
