//
//  SearchInteractor+Routes.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore

// MARK: - Bookmarked and recent routes

extension SearchInteractor {

    static let clearRecentRoutesConfirmation = OBALoc(
        "search_controller.clear_recent_routes.confirmation",
        value: "Are you sure you want to clear your recent routes?",
        comment: "Confirmation message before clearing the transit routes whose pages the rider recently opened."
    )

    /// The current region's bookmarked routes, then its recent ones: all of them
    /// when `searchText` is empty, else those that match it. A recent route that is
    /// also bookmarked is listed once, with the bookmarks.
    func routeSections(searchText: String) -> [SearchListSection] {
        guard let region = application.currentRegion else { return [] }

        let bookmarked = application.savedRoutes.routes.map(\.route)
        let bookmarkedIDs = Set(bookmarked.map(\.id))
        let recent = application.userDataStore.recentRoutes(in: region).filter { !bookmarkedIDs.contains($0.id) }

        let bookmarkedRows = routeRows(bookmarked, matching: searchText, regionID: region.regionIdentifier)
        var recentRows = routeRows(recent, matching: searchText, regionID: region.regionIdentifier)
        // Not below a search's matches, where it would seem to clear only those.
        if searchText.isEmpty, !recentRows.isEmpty {
            recentRows.append(clearRecentRoutesRow())
        }

        return [
            SearchListSection(
                id: .bookmarkedRoutes,
                title: OBALoc("search_controller.bookmarked_routes.header", value: "Bookmarked Routes", comment: "Header of the search list section holding the transit routes the rider bookmarked."),
                content: bookmarkedRows
            ),
            SearchListSection(
                id: .recentRoutes,
                title: OBALoc("search_controller.recent_routes.header", value: "Recent Routes", comment: "Header of the search list section holding the transit routes whose pages the rider recently opened."),
                content: recentRows
            )
        ].filter { !$0.content.isEmpty }
    }

    private func routeRows(_ routes: [Route], matching searchText: String, regionID: Int) -> [SearchListRow] {
        routes
            .filter { searchText.isEmpty || RouteEntityMapping.matches(searchText, RouteEntityMapping.entity(for: $0, regionID: regionID)) }
            .map { route in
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
