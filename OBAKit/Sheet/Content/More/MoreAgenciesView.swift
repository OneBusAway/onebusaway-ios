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

/// Displays agencies in the current region inside `MoreSheetView`'s `NavigationStack`.
struct MoreAgenciesView: View {
    let application: Application
    let onSelectRoutes: (AgencyWithCoverage) -> Void
    let onSelectOnDemandAgency: (Agency) -> Void

    @StateObject private var viewModel: AgenciesViewModel
    @State private var isLoading = false
    @State private var loadError: Error?
    @State private var hasLoaded = false
    @State private var selectedAgency: AgencyWithCoverage?
    @State private var isShowingOptions = false
    @State private var isShowingInvalidPhoneAlert = false
    @State private var safariLink: MoreSafariLink?

    init(
        application: Application,
        onSelectRoutes: @escaping (AgencyWithCoverage) -> Void = { _ in },
        onSelectOnDemandAgency: @escaping (Agency) -> Void
    ) {
        self.application = application
        self.onSelectRoutes = onSelectRoutes
        self.onSelectOnDemandAgency = onSelectOnDemandAgency
        _viewModel = StateObject(wrappedValue: AgenciesViewModel(application: application))
    }

    var body: some View {
        Group {
            if isLoading && viewModel.agencies.isEmpty {
                ProgressView(Strings.loading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError, viewModel.agencies.isEmpty {
                ErrorView(
                    headline: Strings.error,
                    error: loadError,
                    regionName: application.currentRegion?.name
                ) {
                    Task { await reload() }
                }
            } else {
                List(viewModel.agencies, id: \.id) { agency in
                    Button {
                        selectedAgency = agency
                        isShowingOptions = true
                    } label: {
                        HStack {
                            Text(agency.agency?.name ?? agency.agencyID)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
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
            guard !hasLoaded else { return }
            hasLoaded = true
            await reload()
        }
        .confirmationDialog(
            selectedAgency?.agency?.name ?? selectedAgency?.agencyID ?? "",
            isPresented: $isShowingOptions,
            titleVisibility: .visible
        ) {
            if let agency = selectedAgency {
                ForEach(viewModel.options(for: agency)) { option in
                    Button(option.title) {
                        perform(option.action, for: agency)
                    }
                }
            }

            Button(Strings.cancel, role: .cancel) {}
        }
        .alert(
            OBALoc(
                "agencies_controller.error_title",
                value: "Error",
                comment: "Error dialog title"
            ),
            isPresented: $isShowingInvalidPhoneAlert
        ) {
            Button(Strings.ok, role: .cancel) {}
        } message: {
            Text(OBALoc(
                "agencies_controller.invalid_phone",
                value: "Invalid phone number.",
                comment: "Error message for invalid phone"
            ))
        }
        .sheet(item: $safariLink) { link in
            SafariSheetView(url: link.url)
        }
    }

    private func reload() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            _ = try await viewModel.loadData()
        } catch {
            if Task.isCancelled || error.isCancellation { return }
            loadError = error
        }
    }

    private func openAgencyWebsite(_ agency: AgencyWithCoverage) {
        guard let url = agency.agency?.agencyURL else { return }
        if url.isHTTPOrHTTPS {
            safariLink = MoreSafariLink(url: url)
        } else if !url.isBlockedExternalURL {
            application.open(url, options: [:], completionHandler: nil)
        }
    }

    private func perform(_ action: AgenciesViewModel.AgencyAction, for agency: AgencyWithCoverage) {
        switch action {
        case .routes:
            onSelectRoutes(agency)
        case .openWebsite:
            openAgencyWebsite(agency)
        case .callAgency:
            if let resolvedAgency = agency.agency {
                callAgency(resolvedAgency)
            }
        case .onDemandServices:
            if let resolvedAgency = agency.agency {
                onSelectOnDemandAgency(resolvedAgency)
            }
        }
    }

    private func callAgency(_ agency: Agency) {
        guard let phoneURL = agency.callURL else {
            isShowingInvalidPhoneAlert = true
            return
        }
        application.open(phoneURL, options: [:], completionHandler: nil)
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
/// owning the model with `@StateObject` so parent sheet-stack rebuilds do not reset
/// loaded services back to the `.loading` spinner.
struct MoreOnDemandServicesView: View {
    @StateObject private var model: OnDemandServicesListModel
    let onSelect: (OnDemandService) -> Void

    init(
        agencyID: String,
        apiService: RESTAPIService?,
        regionName: String?,
        onSelect: @escaping (OnDemandService) -> Void
    ) {
        _model = StateObject(wrappedValue: OnDemandServicesListModel(
            agencyID: agencyID,
            apiService: apiService,
            regionName: regionName
        ))
        self.onSelect = onSelect
    }

    var body: some View {
        OnDemandServicesListView(model: model, onSelect: onSelect)
            .navigationTitle(Text(Strings.onDemandListTitle))
            .navigationBarTitleDisplayMode(.inline)
    }
}
