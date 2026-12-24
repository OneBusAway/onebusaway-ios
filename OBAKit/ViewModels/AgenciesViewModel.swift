//
//  AgenciesViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Combine
import OBAKitCore

/// ViewModel for `MoreAgenciesView`, the Agencies screen in both layouts.
///
/// Owns the agency list fetch, sorting, the ordered agency options sheet
/// actions, and what each of them does.
@MainActor
final class AgenciesViewModel: ObservableObject {

    /// Actions offered when a rider taps an agency row.
    enum AgencyAction: Hashable {
        case routes
        case openWebsite
        case callAgency
        case onDemandServices
    }

    /// One action entry in the agency options sheet.
    struct AgencyOption: Identifiable, Equatable {
        let action: AgencyAction
        let title: String

        var id: AgencyAction { action }
    }

    // MARK: - Published State

    /// Agencies sorted by name. Empty until `loadData()` completes successfully.
    @Published private(set) var agencies: [AgencyWithCoverage] = []

    /// A load is in flight.
    @Published private(set) var isLoading = false

    /// Why the last load failed. Cleared when the next one starts.
    @Published private(set) var loadError: Error?

    /// The agency whose options are showing. Kept once they close, so the
    /// sheet's title doesn't empty out while it animates away.
    @Published private(set) var selectedAgency: AgencyWithCoverage?

    @Published var isShowingOptions = false

    /// Call Agency found a number it can't dial.
    @Published var isShowingInvalidPhoneAlert = false

    /// The agency website to show in Safari.
    @Published var safariLink: MoreSafariLink?

    // MARK: - Private

    private let application: Application

    /// Whether a load has ended with a list or an error to show. One that was
    /// cancelled has neither.
    private var hasFinishedLoad = false

    // MARK: - Init

    init(application: Application) {
        self.application = application
    }

    // MARK: - Options

    /// Hidden once the current server has proven it lacks `/api/ondemand`.
    /// Whether an agency has zero services is only known after fetching, so
    /// the list itself shows the empty state in that case.
    var showsOnDemandAction: Bool {
        guard let apiService = application.apiService else { return false }
        return !apiService.onDemandSupport.isKnownUnsupported(baseURL: apiService.baseURL)
    }

    func showOptions(for agency: AgencyWithCoverage) {
        selectedAgency = agency
        isShowingOptions = true
    }

    /// The options' title: the agency's name, or its ID when its details
    /// didn't resolve.
    var optionsTitle: String {
        selectedAgency?.agency?.name ?? selectedAgency?.agencyID ?? ""
    }

    /// Ordered option items for `agency`.
    func options(for agency: AgencyWithCoverage) -> [AgencyOption] {
        var result: [AgencyOption] = [
            AgencyOption(action: .routes, title: Strings.agenciesRoutes),
            AgencyOption(
                action: .openWebsite,
                title: OBALoc(
                    "agencies_controller.open_website",
                    value: "Open Website",
                    comment: "Action to open agency website"
                )
            )
        ]

        if let resolvedAgency = agency.agency, !resolvedAgency.phone.isEmpty {
            result.append(AgencyOption(
                action: .callAgency,
                title: OBALoc(
                    "agencies_controller.call_agency",
                    value: "Call Agency",
                    comment: "Action to call agency"
                )
            ))
        }

        if showsOnDemandAction {
            result.append(AgencyOption(
                action: .onDemandServices,
                title: Strings.agenciesOnDemandServices
            ))
        }

        return result
    }

    /// Does what picking `action` from `agency`'s options does. Routes and
    /// on-demand services open a screen, which is the caller's to show. So is
    /// the agency's web page when the caller passes `showWebsite`; without it
    /// the page goes in `safariLink`.
    func perform(
        _ action: AgencyAction,
        for agency: AgencyWithCoverage,
        showRoutes: (AgencyWithCoverage) -> Void,
        showOnDemandServices: (Agency) -> Void,
        showWebsite: ((URL) -> Void)? = nil
    ) {
        switch action {
        case .routes:
            // Needs only the agency ID, so it opens even when the agency's
            // details didn't resolve.
            showRoutes(agency)
        case .openWebsite:
            openWebsite(of: agency, showWebsite: showWebsite)
        case .callAgency:
            if let resolvedAgency = agency.agency {
                call(resolvedAgency)
            }
        case .onDemandServices:
            if let resolvedAgency = agency.agency {
                showOnDemandServices(resolvedAgency)
            }
        }
    }

    private func openWebsite(of agency: AgencyWithCoverage, showWebsite: ((URL) -> Void)?) {
        guard let url = agency.agency?.agencyURL else { return }
        if url.isHTTPOrHTTPS {
            if let showWebsite {
                showWebsite(url)
            } else {
                safariLink = MoreSafariLink(url: url)
            }
        } else if !url.isBlockedExternalURL {
            application.open(url, options: [:], completionHandler: nil)
        }
    }

    private func call(_ agency: Agency) {
        guard let phoneURL = agency.callURL else {
            isShowingInvalidPhoneAlert = true
            return
        }
        application.open(phoneURL, options: [:], completionHandler: nil)
    }

    // MARK: - Intent

    /// Loads the agencies when the screen appears, unless an earlier load
    /// finished. Switching tabs hides the screen, which cancels its load, so
    /// coming back has to start over.
    func loadIfNeeded() async {
        guard !hasFinishedLoad else { return }
        await reload()
    }

    /// Loads the agencies for the screen, keeping `isLoading` and `loadError`
    /// up to date.
    func reload() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            _ = try await loadData()
            hasFinishedLoad = true
        } catch {
            // Leaving the screen cancels the load, which isn't a failure to
            // show. The task's flag decides, not the error: a
            // `URLError.cancelled` this task didn't ask for is an ordinary
            // failure, with Retry.
            if Task.isCancelled { return }
            loadError = error
            hasFinishedLoad = true
        }
    }

    func loadData() async throws -> [AgencyWithCoverage] {
        guard let apiService = application.apiService else {
            throw UnstructuredError("No API Service")
        }

        let list = try await apiService.getAgenciesWithCoverage().list
        // `agency` is an IUO that stays nil when the payload's references
        // omit the agency; fall back to the ID so sorting never traps.
        let sorted = list.sorted { ($0.agency?.name ?? $0.agencyID) < ($1.agency?.name ?? $1.agencyID) }
        agencies = sorted
        return sorted
    }
}
