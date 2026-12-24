//
//  NearbyStopsViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import CoreLocation
import OBAKitCore

/// The classic layout's Nearby Stops screen, pushed from a stop. The list is
/// `NearbyStopsList`, the same one the map panel's Nearby Stops sheet shows.
/// The search field stays a UIKit `UISearchController`, so searching works as
/// it did.
final class NearbyStopsViewController: UIHostingController<NearbyStopsPage>,
    AppContext,
    UISearchResultsUpdating {

    let application: Application
    private let viewModel: NearbyStopsViewModel
    private let pageState: NearbyStopsPageState

    private(set) var loadTask: Task<Void, Never>?

    // MARK: - Init

    public init(coordinate: CLLocationCoordinate2D, application: Application) {
        let viewModel = NearbyStopsViewModel(coordinate: coordinate, application: application)
        let pageState = NearbyStopsPageState()
        self.application = application
        self.viewModel = viewModel
        self.pageState = pageState

        super.init(rootView: NearbyStopsPage(viewModel: viewModel, state: pageState, onSelect: { _ in }))

        // A tapped stop opens from this controller, which exists only now.
        rootView = NearbyStopsPage(viewModel: viewModel, state: pageState) { [weak self] stopID in
            guard let self else { return }
            self.application.viewRouter.navigateTo(stopID: stopID, from: self)
        }

        title = OBALoc("nearby_stops_controller.title", value: "Nearby Stops", comment: "The title of the Nearby Stops controller.")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - UIViewController

    isolated deinit {
        loadTask?.cancel()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()

        // The list's own background is hidden so the map panel's glass shows
        // through it; here it sits on the grouped grey the UIKit list had.
        view.backgroundColor = ThemeColors.shared.groupedTableBackground
        configureSearchController()

        // Started here rather than in a SwiftUI `.task`, so the stops load as
        // soon as the screen is built and stop when it goes away.
        loadTask = Task(priority: .userInitiated) { [weak self] in
            await self?.viewModel.loadStops()
            self?.pageState.hasCompletedFirstLoad = true
        }
    }

    // MARK: - Search

    private lazy var searchController = UISearchController(searchResultsController: nil)

    func updateSearchResults(for searchController: UISearchController) {
        pageState.searchText = searchController.searchBar.text ?? ""
    }

    private func configureSearchController() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        navigationItem.searchController = searchController
        definesPresentationContext = true
    }
}

/// What `NearbyStopsViewController` tells its list.
@Observable
final class NearbyStopsPageState {
    /// The search field's text.
    var searchText = ""
    var hasCompletedFirstLoad = false
}

/// The classic screen's list, fed by `NearbyStopsViewController`.
struct NearbyStopsPage: View {
    let viewModel: NearbyStopsViewModel
    let state: NearbyStopsPageState
    let onSelect: (StopID) -> Void

    var body: some View {
        NearbyStopsList(
            viewModel: viewModel,
            searchText: state.searchText,
            hasCompletedFirstLoad: state.hasCompletedFirstLoad,
            onSelect: onSelect
        )
    }
}
