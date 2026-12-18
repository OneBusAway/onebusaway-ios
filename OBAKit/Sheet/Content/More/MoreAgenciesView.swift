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
    let onSelectOnDemandAgency: (Agency) -> Void

    @StateObject private var viewModel: AgenciesViewModel
    @State private var isLoading = false
    @State private var loadError: Error?
    @State private var hasLoaded = false
    @State private var selectedAgency: AgencyWithCoverage?
    @State private var isShowingOptions = false
    @State private var isShowingInvalidPhoneAlert = false
    @State private var safariLink: MoreSafariLink?

    init(application: Application, onSelectOnDemandAgency: @escaping (Agency) -> Void) {
        self.application = application
        self.onSelectOnDemandAgency = onSelectOnDemandAgency
        _viewModel = StateObject(wrappedValue: AgenciesViewModel(application: application))
    }

    /// Hidden once the current server has proven it lacks `/api/ondemand`.
    private var showsOnDemandAction: Bool {
        guard let apiService = application.apiService else { return false }
        return !apiService.onDemandSupport.isKnownUnsupported(baseURL: apiService.baseURL)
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
                Button(OBALoc(
                    "agencies_controller.open_website",
                    value: "Open Website",
                    comment: "Action to open agency website"
                )) {
                    openAgencyWebsite(agency)
                }

                if let resolvedAgency = agency.agency, !resolvedAgency.phone.isEmpty {
                    Button(OBALoc(
                        "agencies_controller.call_agency",
                        value: "Call Agency",
                        comment: "Action to call agency"
                    )) {
                        callAgency(resolvedAgency)
                    }
                }

                if showsOnDemandAction, let resolvedAgency = agency.agency {
                    Button(Strings.agenciesOnDemandServices) {
                        onSelectOnDemandAgency(resolvedAgency)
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

    private func callAgency(_ agency: Agency) {
        guard let phoneURL = agency.callURL else {
            isShowingInvalidPhoneAlert = true
            return
        }
        application.open(phoneURL, options: [:], completionHandler: nil)
    }
}
