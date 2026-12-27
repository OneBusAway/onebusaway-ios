//
//  TransitAlertDetailModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore

/// What the alert page shows: the alert's text, when it applies, and which routes
/// it is about.
@Observable
final class TransitAlertDetailModel {
    typealias RouteLoader = @MainActor (_ agencyID: String) async throws -> [Route]
    typealias CachedRoutes = @MainActor (_ routeIDs: [RouteID]) -> [Route]

    let content: TransitAlertDetailContent

    /// When the alert applies, one line per period. Empty when the feed doesn't say.
    let timeframe: [String]

    /// The alert's routes, in the order a rider reads route numbers.
    private(set) var routes: [Route]

    /// Routes the alert names that its server response didn't describe. An alert
    /// from a stop's arrivals names every line it affects, but the response only
    /// describes the routes at that stop; an alert from the regional feed
    /// describes none.
    @ObservationIgnored private var unresolvedRouteIDs: Set<RouteID>
    @ObservationIgnored private let informedRouteAgencyIDs: [RouteID: String]
    @ObservationIgnored private let cachedRoutes: CachedRoutes?
    @ObservationIgnored private let routeLoader: RouteLoader?

    init(
        alert: TransitAlertViewModel,
        locale: Locale = .current,
        timeframe: TransitAlertTimeframe,
        now: Date = Date(),
        cachedRoutes: CachedRoutes?,
        routeLoader: RouteLoader?
    ) {
        self.content = TransitAlertDetailContent(alert: alert, locale: locale)
        self.timeframe = timeframe.lines(for: alert.activePeriods, now: now)
        let routes = Self.sorted(alert.affectedRoutes)
        self.routes = routes
        self.unresolvedRouteIDs = alert.informedRouteIDs.subtracting(routes.map(\.id))
        self.informedRouteAgencyIDs = alert.informedRouteAgencyIDs
        self.cachedRoutes = cachedRoutes
        self.routeLoader = routeLoader
    }

    /// Times in the zone the app shows clock times in, and routes from the cache and
    /// the server of the region the page was opened in.
    convenience init(alert: TransitAlertViewModel, application: Application, locale: Locale = .current) {
        var cachedRoutes: CachedRoutes?
        if let repository = application.stopCacheRepository,
           let regionID = application.currentRegion?.regionIdentifier {
            cachedRoutes = { routeIDs in repository.routes(routeIDs: routeIDs, regionId: regionID) }
        }
        var routeLoader: RouteLoader?
        if let apiService = application.apiService {
            routeLoader = { agencyID in try await apiService.getRoutesForAgency(agencyID: agencyID).list }
        }
        self.init(
            alert: alert,
            locale: locale,
            timeframe: TransitAlertTimeframe(timeZone: application.formatters.timeZone, locale: locale),
            cachedRoutes: cachedRoutes,
            routeLoader: routeLoader
        )
    }

    /// Looks up the routes the alert's response didn't describe, once: first in the
    /// app's route cache, then with one request per agency for the routes the cache
    /// doesn't have. A route neither lists stays off the page, and so does an
    /// agency's whole set when its request fails: the routes already shown are
    /// still right.
    func loadUnresolvedRoutes() async {
        guard !unresolvedRouteIDs.isEmpty else { return }
        let wanted = unresolvedRouteIDs
        unresolvedRouteIDs = []

        let cached = (cachedRoutes?(wanted.sorted()) ?? []).filter { wanted.contains($0.id) }
        if !cached.isEmpty {
            routes = Self.sorted(routes + cached)
        }

        let missing = wanted.subtracting(cached.map(\.id))
        guard let routeLoader, !missing.isEmpty else { return }

        let agencyIDs = missing.compactMap { routeID in
            String.nilifyBlankValue(informedRouteAgencyIDs[routeID]) ?? Self.agencyID(of: routeID)
        }
        var found: [Route] = []
        for agencyID in Set(agencyIDs).sorted() {
            do {
                found += try await routeLoader(agencyID).filter { missing.contains($0.id) }
            } catch {
                Logger.warn("Alert page couldn't load agency \(agencyID)'s routes: \(error)")
            }
        }

        guard !found.isEmpty else { return }
        routes = Self.sorted(routes + found)
    }

    /// Legacy fallback for alerts that provide only a combined route ID.
    static func agencyID(of routeID: RouteID) -> String? {
        guard let separator = routeID.firstIndex(of: "_"), separator > routeID.startIndex else {
            return nil
        }
        return String(routeID[..<separator])
    }

    /// The name a rider knows the route by: its short name, or its long name when
    /// the agency gives no short one.
    static func displayName(of route: Route) -> String {
        String.nilifyBlankValue(route.shortName) ?? route.longName ?? route.id
    }

    /// One of each route, ordered by name the way route numbers read ("2" before "10").
    private static func sorted(_ routes: some Sequence<Route>) -> [Route] {
        var seen = Set<RouteID>()
        return routes
            .filter { seen.insert($0.id).inserted }
            .sorted { lhs, rhs in
                switch displayName(of: lhs).localizedStandardCompare(displayName(of: rhs)) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return lhs.id < rhs.id
                }
            }
    }
}
