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

    /// The rows for one direction of the route, in travel order: the direction
    /// `RouteStopsView.direction(withID:in:)` picks for `directionID`.
    ///
    /// A route with no directions lists every stop, in the server's order.
    /// `StopsForRoute.stops` is an implicitly-unwrapped optional filled in by
    /// `HasReferences`; an unresolved payload yields no rows rather than a crash.
    static func rows(from stopsForRoute: StopsForRoute, directionID: StopsForRoute.Direction.ID?) -> [RouteStopsRow] {
        let direction = RouteStopsView.direction(withID: directionID, in: stopsForRoute)
        return (direction?.stops ?? stopsForRoute.stops ?? []).map { stop in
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

    /// Pans the map alongside the list and holds the direction both show; the
    /// drawn route's lifetime is not this view's business. Observed, so the list
    /// follows the direction on the map: the sheet system rebuilds this view
    /// without the rider leaving, and a direction kept in view state would fall
    /// back to the first one while the map still drew the other.
    @ObservedObject var displayModel: MapSearchDisplayModel

    let application: Application

    @SheetCoordinatorEnvironment var coordinator: SheetCoordinator<AppSheetRoute>
    @Environment(\.dismiss) private var dismiss
    @State private var schedule: ScheduleSheetItem?

    /// The direction the map is drawing for this route, which the list shows too.
    var selectedDirectionID: StopsForRoute.Direction.ID? {
        displayModel.directionID(of: stopsForRoute)
    }

    /// Draws `direction` on the map. The camera only moves when the direction is
    /// off screen; `lastVisibleMapRect` is the panel map's settled viewport.
    func select(_ direction: StopsForRoute.Direction) {
        displayModel.show(
            direction: direction,
            of: stopsForRoute,
            visibleMapRect: application.mapRegionManager.lastVisibleMapRect
        )
    }

    var body: some View {
        RouteStopsView(
            stopsForRoute: stopsForRoute,
            application: application,
            selectedDirectionID: selectedDirectionID,
            onClose: { dismiss() },
            onSelectStop: { row in
                // Keep the map in step with the list — something the UIKit
                // controller can't do, since it has no handle on the map.
                displayModel.focus(coordinate: row.coordinate)
                coordinator.push(.stopDetails(stopID: row.stopID))
            },
            onShowSchedule: { routeID in
                schedule = ScheduleSheetItem(id: routeID)
            },
            onSelectDirection: { select($0) }
        )
        .sheet(item: $schedule) { item in
            ScheduleForRouteView(routeID: item.id, application: application)
        }
    }
}

/// A route's stops under a title bar with its name and a Close button: one
/// direction at a time, in travel order, with a picker when the route has more than
/// one. Shared by the map panel's `RouteStopsSheetView` and the classic layout's
/// `RouteStopsViewController`, each of which says what a tap does and holds the
/// direction, since each draws it on its own map.
struct RouteStopsView: View {
    let stopsForRoute: StopsForRoute
    let application: Application

    /// The direction the host is showing. See `direction(withID:in:)` for what the
    /// list shows when this names none.
    let selectedDirectionID: StopsForRoute.Direction.ID?

    let onClose: () -> Void
    let onSelectStop: (RouteStopsRow) -> Void

    /// Opens the route's schedule. Its row is left out when there is none to show.
    let onShowSchedule: (RouteID) -> Void

    /// The rider picked another direction. The host draws it on its map and hands
    /// its id back as `selectedDirectionID`.
    let onSelectDirection: (StopsForRoute.Direction) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var rows: [RouteStopsRow] {
        RouteStopsRow.rows(from: stopsForRoute, directionID: selectedDirectionID)
    }

    /// The direction to show for `id`: the one with that id, or the route's first
    /// when `id` is nil or names none. Nil for a route with no directions.
    static func direction(withID id: StopsForRoute.Direction.ID?, in stopsForRoute: StopsForRoute) -> StopsForRoute.Direction? {
        stopsForRoute.directions.first { $0.id == id } ?? stopsForRoute.directions.first
    }

    /// What the picker calls a direction: the server's name for it, or
    /// "Direction 2" for one the server left unnamed.
    static func name(for direction: StopsForRoute.Direction) -> String {
        let name = direction.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? ScheduleStrings.directionNumber(direction.id + 1) : name
    }

    /// Two directions sit side by side in a segmented control. More than two, or
    /// two at an accessibility text size, go in a menu: a segmented control keeps
    /// its small text however large the rider's is set.
    static func usesSegmentedPicker(directionCount: Int, dynamicTypeSize: DynamicTypeSize) -> Bool {
        directionCount == 2 && !dynamicTypeSize.isAccessibilitySize
    }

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
                if stopsForRoute.directions.count > 1,
                   let selected = Self.direction(withID: selectedDirectionID, in: stopsForRoute) {
                    Section {
                        directionPicker(selected: selected)
                    }
                }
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

    /// Chooses the direction the list and the map show. Left out for a route with
    /// one direction or none.
    @ViewBuilder
    private func directionPicker(selected: StopsForRoute.Direction) -> some View {
        let directions = stopsForRoute.directions
        let picker = Picker(ScheduleStrings.direction, selection: Binding(
            get: { selected.id },
            set: { id in
                guard let direction = directions.first(where: { $0.id == id }) else { return }
                onSelectDirection(direction)
            }
        )) {
            ForEach(directions) { direction in
                Text(Self.name(for: direction)).tag(direction.id)
            }
        }

        if Self.usesSegmentedPicker(directionCount: directions.count, dynamicTypeSize: dynamicTypeSize) {
            // The control stands on its own above the cards, the way it does in
            // the schedule. Its title is not drawn, so VoiceOver is given it.
            picker
                .pickerStyle(.segmented)
                .accessibilityLabel(ScheduleStrings.direction)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        } else {
            // A menu behind a row laid out like the stop rows, so a long name wraps
            // at any text size. A menu picker's own row does not grow with its
            // text at the accessibility sizes.
            Menu {
                picker.pickerStyle(.inline)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ScheduleStrings.direction)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(Self.name(for: selected))
                            .foregroundStyle(.primary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color(uiColor: ThemeColors.shared.brand))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ScheduleStrings.direction)
            .accessibilityValue(Self.name(for: selected))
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
