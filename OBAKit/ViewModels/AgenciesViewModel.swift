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

/// Shared ViewModel for `AgenciesViewController` and `MoreAgenciesView`.
///
/// Owns the agency list fetch, sorting, and the ordered agency options sheet
/// actions so UIKit and SwiftUI never drift.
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

    // MARK: - Private

    private let application: Application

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

    /// Ordered option items for `agency`, matching `AgenciesViewController.agencyOptionsAlert`.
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

    // MARK: - Intent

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
