//
//  SavedRoutesModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore

/// The routes the rider saved, for the Bookmarks list and for the button on a
/// route's page. `Application` owns the only one, so the two always agree.
@MainActor
@Observable
final class SavedRoutesModel: NSObject, RegionsServiceDelegate {

    /// The current region's saved routes, sorted by the name their rows show.
    private(set) var routes: [SavedRoute] = []

    /// Every region's saved routes: a route page can outlive a region change.
    private var allRoutes: [SavedRoute] = []

    /// Where each route stops, by `SavedRoute.id`, for the ones a list needed.
    /// Kept here until the app quits because the map panel makes a new list each
    /// time it opens, and stops rarely change.
    private(set) var stopsForRoutes: [SavedRoute.ID: StopsForRoute] = [:]

    @ObservationIgnored private let store: any UserDataStore
    @ObservationIgnored private let regionsService: RegionsService
    @ObservationIgnored private let openRoute: (RouteDestination) -> Void

    /// - Parameter openRoute: Shows a route on the map.
    init(store: any UserDataStore, regionsService: RegionsService, openRoute: @escaping (RouteDestination) -> Void) {
        self.store = store
        self.regionsService = regionsService
        self.openRoute = openRoute
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(savedRoutesDidChange), name: .savedRoutesDidChange, object: store)
        regionsService.addDelegate(self)
        reload()
    }

    isolated deinit {
        regionsService.removeDelegate(self)
    }

    // MARK: - A route's page

    func isSaved(_ route: Route) -> Bool {
        storedCopy(of: route) != nil
    }

    /// Saves `route`, or deletes it when it's already saved.
    /// - Returns: `false` when nothing changed.
    @discardableResult
    func toggle(_ route: Route) -> Bool {
        guard let savedRoute = makeSavedRoute(route) else {
            Logger.error("Can't save route \(route.id): it has no region.")
            return false
        }
        return isSaved(route) ? store.delete(savedRoute: savedRoute) : store.add(savedRoute: savedRoute)
    }

    /// Replaces the stored copy of a saved route when the agency has since
    /// renamed or recolored it. Does nothing for a route that isn't saved.
    func refresh(with route: Route) {
        guard let stored = storedCopy(of: route)?.route, let savedRoute = makeSavedRoute(route) else { return }
        // `Route.isEqual` leaves the agency out, and the row shows its name.
        guard stored != route || stored.agency?.name != route.agency?.name else { return }
        store.add(savedRoute: savedRoute)
    }

    // MARK: - The Bookmarks list

    func open(_ savedRoute: SavedRoute) {
        openRoute(RouteDestination(regionID: savedRoute.regionIdentifier, routeID: savedRoute.route.id))
    }

    func delete(_ savedRoute: SavedRoute) {
        store.delete(savedRoute: savedRoute)
    }

    func loadStops(for savedRoute: SavedRoute, using apiService: RESTAPIService) async throws {
        let stops = try await apiService.getStopsForRoute(routeID: savedRoute.route.id).entry
        try Task.checkCancellation()
        stopsForRoutes[savedRoute.id] = stops
    }

    // MARK: - Loading

    private func makeSavedRoute(_ route: Route) -> SavedRoute? {
        guard let regionID = route.regionIdentifier ?? regionsService.currentRegion?.regionIdentifier else { return nil }
        return SavedRoute(regionIdentifier: regionID, route: route)
    }

    private func storedCopy(of route: Route) -> SavedRoute? {
        guard let id = makeSavedRoute(route)?.id else { return nil }
        return allRoutes.first { $0.id == id }
    }

    private func reload() {
        allRoutes = store.savedRoutes
        let regionID = regionsService.currentRegion?.regionIdentifier
        routes = allRoutes
            .filter { $0.regionIdentifier == regionID }
            .sorted { lhs, rhs in
                // Numbers in order: 8 before 44. The ID keeps two routes of the
                // same name in one order.
                switch lhs.route.displayName.localizedStandardCompare(rhs.route.displayName) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: lhs.id < rhs.id
                }
            }
    }

    /// The store can post from any thread. On the main one this runs at once, so
    /// a tapped button never draws its old state first.
    @objc private nonisolated func savedRoutesDidChange() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { reload() }
        } else {
            Task { @MainActor [weak self] in self?.reload() }
        }
    }

    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        reload()
    }
}
