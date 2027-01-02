//
//  MoreAgenciesView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Displays agencies in the current region: inside `MoreSheetView`'s
/// `NavigationStack` on the map panel, and hosted by `AgenciesViewController`
/// on the classic tabs. Whichever shows it opens an agency's routes and
/// on-demand services.
struct MoreAgenciesView: View {
    let application: Application
    let onSelectRoutes: (AgencyWithCoverage) -> Void
    let onSelectOnDemandAgency: (Agency) -> Void

    /// Shows an agency's web page. Nil on the map panel, which shows it in a
    /// Safari sheet of its own.
    let onShowWebsite: ((URL) -> Void)?

    /// Draws the list as the classic tabs have theirs: brand green chevrons,
    /// and an agency's options pointing at the middle of the screen, where the
    /// tabs' action sheet sat.
    let matchesClassicTabs: Bool

    @StateObject private var viewModelOwner: ViewModelOwner<AgenciesViewModel>

    init(
        application: Application,
        matchesClassicTabs: Bool = false,
        onShowWebsite: ((URL) -> Void)? = nil,
        onSelectRoutes: @escaping (AgencyWithCoverage) -> Void = { _ in },
        onSelectOnDemandAgency: @escaping (Agency) -> Void
    ) {
        self.application = application
        self.matchesClassicTabs = matchesClassicTabs
        self.onShowWebsite = onShowWebsite
        self.onSelectRoutes = onSelectRoutes
        self.onSelectOnDemandAgency = onSelectOnDemandAgency
        _viewModelOwner = StateObject(wrappedValue: ViewModelOwner(AgenciesViewModel(application: application)))
    }

    var body: some View {
        @Bindable var viewModel = viewModelOwner.viewModel

        Group {
            if viewModel.isLoading && viewModel.agencies.isEmpty {
                ProgressView(Strings.loading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError = viewModel.loadError, viewModel.agencies.isEmpty {
                ErrorView(
                    headline: Strings.error,
                    error: loadError,
                    regionName: application.currentRegion?.name
                ) {
                    Task { await viewModel.reload() }
                }
            } else {
                List(viewModel.agencies, id: \.id) { agency in
                    Button {
                        viewModel.showOptions(for: agency)
                    } label: {
                        HStack {
                            Text(agency.agency?.name ?? agency.agencyID)
                                .foregroundStyle(.primary)
                            Spacer()
                            if matchesClassicTabs {
                                HomeRowChevron()
                            } else {
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .searchListChrome()
            }
        }
        .navigationTitle(Text(OBALoc(
            "agencies_controller.title",
            value: "Agencies",
            comment: "Title of the Agencies controller"
        )))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadIfNeeded()
        }
        .background {
            // What the options point at: the whole list on the map panel, and
            // one point in the middle of it on the classic tabs.
            Color.clear
                .frame(maxWidth: matchesClassicTabs ? 1 : .infinity, maxHeight: matchesClassicTabs ? 1 : .infinity)
                .confirmationDialog(
                    viewModel.optionsTitle,
                    isPresented: $viewModel.isShowingOptions,
                    titleVisibility: .visible
                ) {
                    if let agency = viewModel.selectedAgency {
                        ForEach(viewModel.options(for: agency)) { option in
                            Button(option.title) {
                                viewModel.perform(
                                    option.action,
                                    for: agency,
                                    showRoutes: onSelectRoutes,
                                    showOnDemandServices: onSelectOnDemandAgency,
                                    showWebsite: onShowWebsite
                                )
                            }
                        }
                    }

                    Button(Strings.cancel, role: .cancel) {}
                }
        }
        .alert(
            OBALoc(
                "agencies_controller.error_title",
                value: "Error",
                comment: "Error dialog title"
            ),
            isPresented: $viewModel.isShowingInvalidPhoneAlert
        ) {
            Button(Strings.ok, role: .cancel) {}
        } message: {
            Text(OBALoc(
                "agencies_controller.invalid_phone",
                value: "Invalid phone number.",
                comment: "Error message for invalid phone"
            ))
        }
        .sheet(item: $viewModel.safariLink) { link in
            SafariSheetView(url: link.url)
        }
    }
}

/// Hosts `AgencyRoutesView` inside `MoreSheetView`'s `NavigationStack`.
struct MoreAgencyRoutesView: View {
    @State private var model: AgencyRoutesModel
    let regionName: String?
    let onSelectRoute: (@MainActor (Route) async -> Void)?

    @State private var pickTask: Task<Void, Never>?

    init(
        model: AgencyRoutesModel,
        regionName: String?,
        onSelectRoute: (@MainActor (Route) async -> Void)?
    ) {
        _model = State(initialValue: model)
        self.regionName = regionName
        self.onSelectRoute = onSelectRoute
    }

    var body: some View {
        AgencyRoutesView(model: model, regionName: regionName) { route in
            pickTask?.cancel()
            pickTask = Task {
                await onSelectRoute?(route)
            }
        }
        .navigationTitle(model.agencyName)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $model.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Strings.agencyRoutesSearchPrompt
        )
        .onDisappear {
            pickTask?.cancel()
        }
    }
}

/// Hosts `OnDemandServicesListView` inside `MoreSheetView`'s `NavigationStack`,
/// owning the model via `ViewModelOwner` so parent sheet-stack rebuilds do not reset
/// loaded services back to the `.loading` spinner.
struct MoreOnDemandServicesView: View {
    @StateObject private var modelOwner: ViewModelOwner<OnDemandServicesListModel>
    let onSelect: (OnDemandService) -> Void

    init(
        agencyID: String,
        apiService: RESTAPIService?,
        regionName: String?,
        onSelect: @escaping (OnDemandService) -> Void
    ) {
        _modelOwner = StateObject(wrappedValue: ViewModelOwner(OnDemandServicesListModel(
            agencyID: agencyID,
            apiService: apiService,
            regionName: regionName
        )))
        self.onSelect = onSelect
    }

    var body: some View {
        OnDemandServicesListView(model: modelOwner.viewModel, onSelect: onSelect)
            .navigationTitle(Text(Strings.onDemandListTitle))
            .navigationBarTitleDisplayMode(.inline)
    }
}
