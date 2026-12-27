//
//  TransitAlertViewModel.swift
//  OBAKitCore
//
//  Created by Alan Chu on 1/18/21.
//

import Foundation

/// Wraps `AgencyAlert` and `ServiceAlert` into a common view model for displaying alert details in-app.
public protocol TransitAlertViewModel {
    /// The closest matching localized title text for the specified `Locale`.
    func title(forLocale locale: Locale) -> String?

    /// The closest matching localized body text describing the alert in full detail for the specified `Locale`.
    func body(forLocale locale: Locale) -> String?

    /// The closest matching localized URL for the specified `Locale`.
    func url(forLocale locale: Locale) -> URL?

    /// When the alert is in effect, as its feed states it.
    var activePeriods: [TransitAlertActivePeriod] { get }

    /// The full IDs (`agency_route`) of the routes the alert is about.
    var informedRouteIDs: Set<RouteID> { get }

    /// Agencies explicitly identified for particular affected routes.
    var informedRouteAgencyIDs: [RouteID: String] { get }

    /// The routes among `informedRouteIDs` that the alert's own server response
    /// describes, so a page can name them without asking the server again.
    var affectedRoutes: Set<Route> { get }
}

/// An alert that knows none of these shows only its title, body and link.
public extension TransitAlertViewModel {
    var activePeriods: [TransitAlertActivePeriod] { [] }
    var informedRouteIDs: Set<RouteID> { [] }
    var informedRouteAgencyIDs: [RouteID: String] { [:] }
    var affectedRoutes: Set<Route> { [] }
}

/// A GTFS-RT alert names its routes by ID only, so it keeps the empty
/// `affectedRoutes`. Its periods and route IDs are in AgencyAlert.swift, next to
/// the feed they are read from.
extension AgencyAlert: TransitAlertViewModel {}

extension ServiceAlert: TransitAlertViewModel {
    public func title(forLocale locale: Locale) -> String? {
        return summary?.value
    }

    public func body(forLocale locale: Locale) -> String? {
        var body = ""

        if let situationDescription = situationDescription {
            body = "\(situationDescription.value)\r\n\r\n"
        }

        if affectedAgencies.count > 0 {
            body = body.appending(affectedAgencies.map { $0.name }.sorted().joined(separator: ", "))
        }

        return body
    }

    public func url(forLocale locale: Locale) -> URL? {
        guard let urlString = self.urlString else { return nil }
        return URL(string: urlString.value)
    }

    /// The server sends `0` for a missing start, and `to` decodes to
    /// `distantFuture` when it is absent.
    public var activePeriods: [TransitAlertActivePeriod] {
        activeWindows.compactMap { window in
            let start = window.from.timeIntervalSince1970 > 0 ? window.from : nil
            let isOpenEnded = window.to == .distantFuture || window.to.timeIntervalSince1970 <= 0
            return TransitAlertActivePeriod(start: start, end: isOpenEnded ? nil : window.to)
        }
    }

    public var informedRouteIDs: Set<RouteID> {
        Set(affectedEntities.compactMap(\.routeID))
    }

    public var informedRouteAgencyIDs: [RouteID: String] {
        let scopedRoutes = affectedEntities.compactMap { entity -> (RouteID, String)? in
            guard let routeID = entity.routeID,
                  let agencyID = entity.agencyID,
                  routeID.hasPrefix("\(agencyID)_") else { return nil }
            return (routeID, agencyID)
        }
        return Dictionary(scopedRoutes, uniquingKeysWith: { first, _ in first })
    }
}
