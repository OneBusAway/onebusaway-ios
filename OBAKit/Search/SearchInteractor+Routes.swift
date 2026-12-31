//
//  SearchInteractor+Routes.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore

// MARK: - Routes

extension SearchInteractor {

    static let clearRecentRoutesConfirmation = OBALoc(
        "search_controller.clear_recent_routes.confirmation",
        value: "Are you sure you want to clear your recent routes?",
        comment: "Confirmation message before clearing the transit routes whose pages the rider recently opened."
    )

    /// The most of the region's other routes listed among stops and places. The
    /// quick search row above them finds the rest.
    private static let regionRouteLimit = 5

    /// The current region's bookmarked routes, then its recent ones: all of them
    /// when `searchText` is empty, else those that match it, followed by the
    /// region's other routes that do. Each route is listed once.
    func routeSections(searchText: String, scope: SearchScope) -> [SearchListSection] {
        guard let region = application.currentRegion else { return [] }
        let regionID = region.regionIdentifier

        let bookmarked = application.savedRoutes.routes.map(\.route)
        let bookmarkedIDs = Set(bookmarked.map(\.id))
        let recent = application.userDataStore.recentRoutes(in: region).filter { !bookmarkedIDs.contains($0.id) }
        let others = searchText.isEmpty ? [] : regionRoutes.routes(
            matching: searchText,
            excluding: bookmarkedIDs.union(recent.map(\.id)),
            limit: scope == .routes ? RouteEntityMapping.searchResultLimit : Self.regionRouteLimit
        )

        var recentRows = routeRows(matching(searchText, in: recent, regionID: regionID), regionID: regionID)
        // Not below a search's matches, where it would seem to clear only those.
        if searchText.isEmpty, !recentRows.isEmpty {
            recentRows.append(clearRecentRoutesRow())
        }

        return [
            SearchListSection(
                id: .bookmarkedRoutes,
                title: OBALoc("search_controller.bookmarked_routes.header", value: "Bookmarked Routes", comment: "Header of the search list section holding the transit routes the rider bookmarked."),
                content: routeRows(matching(searchText, in: bookmarked, regionID: regionID), regionID: regionID)
            ),
            SearchListSection(
                id: .recentRoutes,
                title: OBALoc("search_controller.recent_routes.header", value: "Recent Routes", comment: "Header of the search list section holding the transit routes whose pages the rider recently opened."),
                content: recentRows
            ),
            SearchListSection(id: .regionRoutes, title: SearchScope.routes.title, content: routeRows(others, regionID: regionID))
        ].filter { !$0.content.isEmpty }
    }

    private func matching(_ searchText: String, in routes: [Route], regionID: Int) -> [Route] {
        guard !searchText.isEmpty else { return routes }
        return routes.filter { RouteEntityMapping.matches(searchText, RouteEntityMapping.entity(for: $0, regionID: regionID)) }
    }

    private func routeRows(_ routes: [Route], regionID: Int) -> [SearchListRow] {
        routes.map { route in
            SearchListRow(kind: .route(route), title: route.displayName, subtitle: SavedRouteRows.subtitle(for: route)) { [weak self] in
                guard let self else { return }
                delegate?.searchInteractor(self, showRoute: RouteDestination(regionID: regionID, routeID: route.id))
            }
        }
    }

    private func clearRecentRoutesRow() -> SearchListRow {
        SearchListRow(
            kind: .clearRecents,
            title: OBALoc("search_controller.clear_recent_routes", value: "Clear Recent Routes", comment: "Button below the recently opened transit routes in the search list. It clears them."),
            icon: .system("trash")
        ) { [weak self] in
            guard let self else { return }
            delegate?.searchInteractorClearRecentRoutes(self)
        }
    }
}
