//
//  AgencyRoutesView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import UIKit

/// Every route an agency runs, grouped by mode when it runs more than one.
/// Picking a route shows only that route on the map.
struct AgencyRoutesView: View {

    let model: AgencyRoutesModel
    var regionName: String?
    let onSelectRoute: (Route) -> Void

    var body: some View {
        content
            .task { await model.loadIfNeeded() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let error):
            ErrorView(headline: Strings.agencyRoutesUnableToLoad, error: error, regionName: regionName) {
                Task { await model.load() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let routes) where routes.isEmpty:
            EmptyStateView(title: Strings.agencyRoutesEmpty, systemImage: AppSymbol.bus)
        case .loaded:
            routeList(model.sections)
        }
    }

    @ViewBuilder
    private func routeList(_ sections: [AgencyRoutesSection]) -> some View {
        if sections.isEmpty {
            ContentUnavailableView.search(text: model.query)
        } else {
            List(sections) { section in
                Section {
                    ForEach(section.routes, id: \.id) { route in
                        RouteListRow(route: route, subtitle: Self.subtitle(for: route)) {
                            onSelectRoute(route)
                        }
                    }
                } header: {
                    if let mode = section.mode, let name = Formatters.routeTypeToString(mode) {
                        Text(name)
                    }
                }
            }
        }
    }

    /// Where the route goes. Feeds put that in the long name or, as King County Metro
    /// does, in the description, so the first one that is not already the title.
    static func subtitle(for route: Route) -> String? {
        RouteListRow.subtitle(for: route, joining: [route.distinctLongName ?? route.routeDescription])
    }
}

// MARK: - Hosting controller

/// Hosts `AgencyRoutesView` in the More tab's navigation stack.
///
/// Search goes through a `UISearchController` on this controller's navigation item.
/// That is where UIKit draws a search field for a pushed screen; the SwiftUI view
/// isn't inside a `NavigationStack` for `.searchable` to attach to.
final class AgencyRoutesHostingController: UIHostingController<AgencyRoutesView>, UISearchResultsUpdating {

    private let model: AgencyRoutesModel
    private let onSelectRoute: @MainActor (Route, UIViewController) async -> Void

    /// The pick still loading its route, if any. Leaving the list or picking another
    /// route cancels it, so a slow response can't show a route the rider has left.
    private var pickTask: Task<Void, Never>?

    init(model: AgencyRoutesModel, regionName: String?, onSelectRoute: @escaping @MainActor (Route, UIViewController) async -> Void) {
        self.model = model
        self.onSelectRoute = onSelectRoute
        weak var weakSelf: AgencyRoutesHostingController?
        super.init(rootView: AgencyRoutesView(model: model, regionName: regionName) { route in
            weakSelf?.select(route)
        })
        weakSelf = self

        title = model.agencyName

        let searchController = UISearchController(searchResultsController: nil)
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = Strings.agencyRoutesSearchPrompt
        searchController.searchResultsUpdater = self
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateSearchResults(for searchController: UISearchController) {
        model.query = searchController.searchBar.text ?? ""
    }

    private func select(_ route: Route) {
        pickTask?.cancel()
        pickTask = Task {
            await onSelectRoute(route, self)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Back, or the sheet holding the list closing. A pick that went through has
        // already finished by now, so this stops only one still loading.
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            pickTask?.cancel()
        }
    }
}
