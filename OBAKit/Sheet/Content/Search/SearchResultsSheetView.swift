//
//  SearchResultsSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// `AppSheetRoute.searchResults` — disambiguation for a search that matched several
/// things. Native replacement for `SearchResultsController`, on the stacked layer so
/// the search sheet stays alive beneath with its query intact.
struct SearchResultsSheetView: View {
    let application: Application
    let router: SearchResultRouter

    @State private var viewModel: SearchViewModel
    @StateObject private var selectionOwner: ViewModelOwner<SearchResultsSelection>
    @State private var selectionTask: Task<Void, Never>?
    @SheetCoordinatorEnvironment var coordinator: SheetCoordinator<AppSheetRoute>
    @Environment(\.dismiss) private var dismiss

    init(application: Application, response: SearchResponse, router: SearchResultRouter) {
        self.application = application
        self.router = router
        _viewModel = State(initialValue: SearchViewModel(searchResponse: response, application: application))
        _selectionOwner = StateObject(wrappedValue: ViewModelOwner(SearchResultsSelection(router: router)))
    }

    private var selection: SearchResultsSelection { selectionOwner.viewModel }

    var body: some View {
        NavigationStack {
            SearchResultsList(
                viewModel: viewModel,
                application: application,
                selectionError: selection.error,
                failedResult: selection.failedResult,
                onSelect: { result in
                    select(result)
                },
                onSelectVehicle: { vehicleID in
                    Task { await viewModel.selectVehicle(vehicleID: vehicleID) }
                }
            )
            .navigationTitle(Text(OBALoc(
                "search_results_controller.title",
                value: "Search Results",
                comment: "The title of the Search Results controller."
            )))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    SheetDismissButton(.close) { dismiss() }
                }
            }
        }
        .onChange(of: viewModel.vehicleSearchResponse) { _, response in
            guard let result = response?.results.first else { return }
            select(result)
        }
        .onDisappear {
            selectionTask?.cancel()
        }
    }

    /// Also titles the search sheet's alert when a search matches nothing.
    static let noResultsTitle = OBALoc(
        "search_results_sheet.empty.title",
        value: "No results",
        comment: "Title shown when a disambiguation sheet has no results to show."
    )

    private func select(_ result: Any) {
        selectionTask?.cancel()
        selectionTask = Task {
            guard !Task.isCancelled else { return }
            await selection.select(result, coordinator: coordinator)
        }
    }
}

/// The rows of a search that matched several things, under a header with the count
/// and the query. Shared by the map panel's `SearchResultsSheetView` and the classic
/// layout's `SearchResultsController`, each of which says what a tap does.
struct SearchResultsList: View {
    let viewModel: SearchViewModel
    let application: Application

    /// Why the last tapped row could not be opened, and that row, so it can be
    /// retried. Only the map panel has these: the classic layout hands the row to
    /// the map, which opens it after the list has closed.
    var selectionError: Error?
    var failedResult: Any?

    /// Called for every row but a vehicle, and to retry a failed one.
    let onSelect: (Any) -> Void

    /// A vehicle needs its details fetched before it can be opened. Also retries a
    /// failed lookup.
    let onSelectVehicle: (String) -> Void

    var body: some View {
        switch content {
        case .noResults:
            EmptyStateView(
                title: SearchResultsSheetView.noResultsTitle,
                systemImage: AppSymbol.error
            )
        case .resultsUnavailable:
            EmptyStateView(
                title: Self.resultsUnavailableTitle,
                systemImage: AppSymbol.error
            )
        case .rows(let rows):
            List {
                Section {
                    ForEach(rows) { row in
                        SearchListRowView(row: row)
                    }
                } header: {
                    // "12 results · Route 44"
                    Text("\(resultCountText) · \(viewModel.subtitle)")
                        .font(.headline)
                }

                if let errorRow {
                    Section {
                        SearchListRowView(row: errorRow)
                    }
                }
            }
            .searchListChrome()
        }
    }

    enum Content {
        case noResults
        case resultsUnavailable
        case rows([SearchListRow])
    }

    /// Checks the rows actually built, not just whether results arrived: when
    /// every result is dropped (for example, vehicles with no id), the rider has
    /// to be told the results can't be shown instead of seeing a header over
    /// nothing.
    var content: Content {
        let builtRows = rows
        if viewModel.results.isEmpty { return .noResults }
        if builtRows.isEmpty { return .resultsUnavailable }
        return .rows(builtRows)
    }

    static let resultsUnavailableTitle = OBALoc(
        "search_results_controller.results_unavailable.title",
        value: "Results can't be shown",
        comment: "Title shown when a search found results but none of them can be displayed in the list."
    )

    var errorRow: SearchListRow? {
        SearchResultRow.inlineErrorRow(
            selectionError: selectionError,
            failedResult: failedResult,
            onRetrySelect: onSelect
        )
    }

    private var resultCountText: String {
        let format = OBALoc(
            "search_results_sheet.result_count_fmt",
            value: "%d results",
            comment: "Header showing how many results a search matched, e.g. '12 results'. %d is the number of results. Plural forms live in Localizable.stringsdict; the value above is only the not-found fallback."
        )
        // `localizedStringWithFormat`, not `String(format:)`: the latter expands
        // `%#@count@` but always resolves it against the root plural rule, so the
        // `few`/`many`/`zero`/`two` forms in the ar, pl, and ru entries could never
        // be selected. Invisible in English; wrong everywhere with more than two.
        return String.localizedStringWithFormat(format, viewModel.results.count)
    }

    var rows: [SearchListRow] {
        SearchResultRow.rows(
            for: viewModel.results,
            loadingVehicleID: viewModel.loadingVehicleID,
            failedVehicleID: viewModel.failedVehicleID,
            vehicleError: viewModel.vehicleError,
            application: application,
            onSelectVehicle: onSelectVehicle,
            onSelect: onSelect
        )
    }
}
