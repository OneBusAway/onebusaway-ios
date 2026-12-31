//
//  AgencyAlertIndex.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// The agency alerts that name a route or a stop, filed under each route and
/// stop they name, so that a list looks up a row's alerts without testing every
/// alert against every row. `AgencyAlertsStore.alertIndex` builds one each time
/// the store's alerts change.
///
/// An alert that names neither, one for a whole agency or region, is left out:
/// it would mark every bookmark and every route, and Home lists those already.
/// So is a selector narrowed to a trip, a direction or a route type, which a
/// bookmark can't be checked against, as on the watch.
/// Whether an alert is active is asked at lookup, not when the index is built,
/// so an alert that starts or ends between two fetches is right at the next
/// lookup.
public struct AgencyAlertIndex: Sendable {
    private struct Entry: Sendable {
        let alert: AgencyAlert
        let selector: WatchServiceAlertSelector
    }

    private let byRoute: [RouteID: [Entry]]
    private let byStop: [StopID: [Entry]]

    /// Each alert's place in the list the index was built from, which the
    /// lookups keep: the store's, newest first.
    private let order: [String: Int]

    /// The `alertsRevision` of the store the index was built from.
    let revision: UInt64

    public init(alerts: [AgencyAlert]) {
        self.init(alerts: alerts, revision: 0)
    }

    init(alerts: [AgencyAlert], revision: UInt64) {
        var byRoute: [RouteID: [Entry]] = [:]
        var byStop: [StopID: [Entry]] = [:]
        var order: [String: Int] = [:]
        for alert in alerts where order[alert.id] == nil {
            order[alert.id] = order.count
            // The selectors the watch matches with (#2592, #2976), so the
            // phone and the watch mark the same bookmarks.
            for selector in alert.watchEntityScope.selectors {
                let entry = Entry(alert: alert, selector: selector)
                if let routeID = selector.routeID {
                    byRoute[routeID, default: []].append(entry)
                }
                if let stopID = selector.stopID {
                    byStop[stopID, default: []].append(entry)
                }
            }
        }
        self.byRoute = byRoute
        self.byStop = byStop
        self.order = order
        self.revision = revision
    }

    /// The alerts active at `date` that concern `bookmark`.
    ///
    /// A trip bookmark's are those naming its route at its stop, its route
    /// anywhere, or its stop, as the watch matches them: an alert for another
    /// route at the same stop is not one of them. A saved stop's are those
    /// naming the stop, or a route that serves it and passes `isShown`, so the
    /// routes a rider hid there mark nothing.
    public func alerts(
        for bookmark: Bookmark,
        showingRoute isShown: (RouteID) -> Bool = { _ in true },
        activeAt date: Date = Date()
    ) -> [AgencyAlert] {
        guard bookmark.isTripBookmark, let routeID = bookmark.routeID else {
            return alerts(forStop: bookmark.stop, showingRoute: isShown, activeAt: date)
        }
        let watchBookmark = WatchBookmark(bookmark: bookmark)
        let candidates = (byRoute[routeID] ?? []) + (byStop[bookmark.stopID] ?? [])
        return active(candidates.filter { $0.selector.matches(bookmark: watchBookmark) }, at: date)
    }

    /// The alerts active at `date` that name `stop`, or a route that serves it
    /// and passes `isShown`.
    public func alerts(
        forStop stop: Stop,
        showingRoute isShown: (RouteID) -> Bool = { _ in true },
        activeAt date: Date = Date()
    ) -> [AgencyAlert] {
        let routeEntries = stop.routeIDs.filter(isShown).flatMap { byRoute[$0] ?? [] }
        let candidates = (byStop[stop.id] ?? []) + routeEntries
        return active(candidates.filter { entry in
            let routeIsShown = entry.selector.routeID.map(isShown) ?? true
            return routeIsShown && entry.selector.matches(stop: stop)
        }, at: date)
    }

    /// The alerts active at `date` that name `routeID`: on the whole route, or
    /// at one of its stops.
    public func alerts(forRoute routeID: RouteID, activeAt date: Date = Date()) -> [AgencyAlert] {
        active(byRoute[routeID] ?? [], at: date)
    }

    /// Each alert once, if it is active at `date`, in the index's order.
    private func active(_ entries: [Entry], at date: Date) -> [AgencyAlert] {
        var seen = Set<String>()
        return entries
            .filter { seen.insert($0.alert.id).inserted && $0.alert.isActive(at: date) }
            .map(\.alert)
            .sorted { (order[$0.id] ?? Int.max) < (order[$1.id] ?? Int.max) }
    }
}
