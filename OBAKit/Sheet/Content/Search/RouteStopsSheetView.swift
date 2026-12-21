//
//  RouteStopsSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import MapKit
import OBAKitCore

/// One row of the route-stops list. A plain value so the mapping — including the
/// direction formatting and the unresolved-stops case — is testable without a view.
struct RouteStopsRow: Identifiable {
    let stopID: Stop.ID
    let title: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D

    var id: Stop.ID { stopID }

    /// `StopsForRoute.stops` is an implicitly-unwrapped optional filled in by
    /// `HasReferences`; an unresolved payload yields no rows rather than a crash.
    static func rows(from stopsForRoute: StopsForRoute) -> [RouteStopsRow] {
        (stopsForRoute.stops ?? []).map { stop in
            RouteStopsRow(
                stopID: stop.id,
                title: stop.name,
                subtitle: Formatters.adjectiveFormOfCardinalDirection(stop.direction) ?? "",
                coordinate: stop.coordinate
            )
        }
    }
}

/// `AppSheetRoute.routeStops` — the stop list for a searched route, opening at the
/// medium detent so the polyline stays on screen. The list is `RouteStopsView`,
/// which the classic layout's `RouteStopsViewController` shows as well.
///
/// The polyline itself is drawn by `MapPanelRootView` and dropped when this route
/// leaves the sheet stack — the sheet doesn't clear the map on its own way out. See
/// `MapSearchDisplayModel.owner`.
struct RouteStopsSheetView: View {
    let stopsForRoute: StopsForRoute

    /// Only used to pan the map alongside the list; the drawn route's lifetime is
    /// not this view's business.
    let displayModel: MapSearchDisplayModel

    let application: Application

    @SheetCoordinatorEnvironment var coordinator: SheetCoordinator<AppSheetRoute>
    @Environment(\.dismiss) private var dismiss
    @State private var schedule: ScheduleSheetItem?

    var body: some View {
        RouteStopsView(
            stopsForRoute: stopsForRoute,
            application: application,
            onClose: { dismiss() },
            onSelectStop: { row in
                // Keep the map in step with the list — something the UIKit
                // controller can't do, since it has no handle on the map.
                displayModel.focus(coordinate: row.coordinate)
                coordinator.push(.stopDetails(stopID: row.stopID))
            },
            onShowSchedule: { routeID in
                schedule = ScheduleSheetItem(id: routeID)
            }
        )
        .sheet(item: $schedule) { item in
            ScheduleForRouteView(routeID: item.id, application: application)
        }
    }
}

/// A route's stops under a title bar with its name and a Close button. Shared by the
/// map panel's `RouteStopsSheetView` and the classic layout's
/// `RouteStopsViewController`, each of which says what a tap does.
struct RouteStopsView: View {
    let stopsForRoute: StopsForRoute
    let application: Application
    let onClose: () -> Void
    let onSelectStop: (RouteStopsRow) -> Void

    /// Opens the route's schedule. Its row is left out when there is none to show.
    let onShowSchedule: (RouteID) -> Void

    private var rows: [RouteStopsRow] { RouteStopsRow.rows(from: stopsForRoute) }

    /// The route the Schedule row opens, or nil to leave the row out. A route sheet
    /// has no stop to fall back to, so there is none when the server has no
    /// schedule-for-route (OBA 2.0.x).
    static func scheduleRouteID(for stopsForRoute: StopsForRoute, application: Application) -> RouteID? {
        guard ScheduleViewControllerFactory.canPresentSchedule(stopID: nil, application: application) else { return nil }
        return stopsForRoute.id
    }

    /// `StopsForRoute.route` is an implicitly-unwrapped optional filled in by
    /// `HasReferences`, so an unresolved payload gets a blank title, not a trap.
    static func title(for stopsForRoute: StopsForRoute) -> String {
        stopsForRoute.route?.displayName ?? ""
    }

    /// The long name when it differs from the title, else the agency. `Route.agency`
    /// may be missing even when the route resolved, which leaves no subtitle.
    static func subtitle(for stopsForRoute: StopsForRoute) -> String? {
        guard let route = stopsForRoute.route else { return nil }
        return route.distinctLongName ?? route.agency?.name
    }

    var body: some View {
        NavigationStack {
            content
                // The host's background: the sheet's in the map panel, the
                // controller's in the classic layout, where the stack would
                // otherwise paint `systemBackground` and hide the list's cards.
                .containerBackground(.clear, for: .navigation)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(Self.title(for: stopsForRoute))
                                .font(.headline)
                            if let subtitle = Self.subtitle(for: stopsForRoute) {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        SheetDismissButton(.close) { onClose() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if rows.isEmpty {
            // `RouteStopsRow.rows(from:)` yields nothing for an unresolved payload.
            // Say so, rather than showing a blank list the user can only read as a
            // broken screen — the same treatment `SearchResultsSheetView` gives its
            // empty case.
            EmptyStateView(
                title: OBALoc(
                    "route_stops_sheet.empty.title",
                    value: "No stops",
                    comment: "Title shown when a route's stop list could not be loaded or is empty."
                ),
                systemImage: AppSymbol.error
            )
        } else {
            List {
                if let routeID = Self.scheduleRouteID(for: stopsForRoute, application: application) {
                    Section {
                        Button {
                            onShowSchedule(routeID)
                        } label: {
                            HStack {
                                Label(Strings.schedule, systemImage: "calendar")
                                Spacer()
                                disclosureChevron
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section {
                    ForEach(rows) { row in
                        Button {
                            onSelectStop(row)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.title)
                                    if !row.subtitle.isEmpty {
                                        Text(row.subtitle)
                                            .font(.callout)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                disclosureChevron
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchListChrome()
        }
    }

    private var disclosureChevron: some View {
        Image(systemName: "chevron.forward")
            .font(.footnote)
            .fontWeight(.semibold)
            .foregroundStyle(Color(uiColor: ThemeColors.shared.brand))
    }
}

/// `.sheet(item:)` needs an `Identifiable` payload, and `RouteID` is a `String`.
private struct ScheduleSheetItem: Identifiable {
    let id: RouteID
}
