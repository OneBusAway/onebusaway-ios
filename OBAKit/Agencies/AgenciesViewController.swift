//
//  AgenciesViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import OBAKitCore

/// Loads and displays a list of agencies in the current region.
class AgenciesViewController: TaskController<[AgencyWithCoverage]>, OBAListViewDataSource {
    let listView = OBAListView()
    private let viewModel: AgenciesViewModel

    override init(application: Application) {
        self.viewModel = AgenciesViewModel(application: application)
        super.init(application: application)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()

        view.backgroundColor = ThemeColors.shared.systemBackground

        listView.obaDataSource = self
        view.addSubview(listView)
        listView.pinToSuperview(.edges)

        title = OBALoc("agencies_controller.title", value: "Agencies", comment: "Title of the Agencies controller")
    }

    override func loadData() async throws -> [AgencyWithCoverage] {
        ProgressHUD.show()
        defer {
            Task { @MainActor in
                ProgressHUD.dismiss()
            }
        }

        return try await viewModel.loadData()
    }

    @MainActor
    override func updateUI() {
        listView.applyData()
    }

    // MARK: - OBAListKit
    func items(for listView: OBAListView) -> [OBAListViewSection] {
        let agencies = viewModel.agencies
        guard !agencies.isEmpty else { return [] }

        let rows = agencies
            .map { agency -> OBAListRowView.DefaultViewModel in
                OBAListRowView.DefaultViewModel(
                    title: agency.agency?.name ?? agency.agencyID,
                    accessoryType: .disclosureIndicator,
                    onSelectAction: { [weak self] _ in
                        self?.showAgencyOptions(agency)
                    })
            }

        return [OBAListViewSection(id: "agencies", title: nil, contents: rows)]
    }

    func showAgencyOptions(_ agency: AgencyWithCoverage) {
        application.viewRouter.present(
            agencyOptionsAlert(agency),
            from: self,
            isPopover: traitCollection.horizontalSizeClass == .regular,
            // An action sheet presented as a popover with no source raises.
            popoverSourceView: view,
            popoverSourceFrame: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0),
            popoverBarButtonItem: nil
        )
    }

    func agencyOptionsAlert(_ agency: AgencyWithCoverage) -> UIAlertController {
        let alert = UIAlertController(title: agency.agency?.name ?? agency.agencyID, message: nil, preferredStyle: .actionSheet)

        alert.addAction(UIAlertAction(title: Strings.agenciesRoutes, style: .default) { [weak self] _ in
            self?.showRoutes(agency)
        })

        alert.addAction(UIAlertAction(
            title: OBALoc("agencies_controller.open_website", value: "Open Website", comment: "Action to open agency website"),
            style: .default
        ) { [weak self] _ in
            self?.openAgencyWebsite(agency)
        })

        if let resolvedAgency = agency.agency, !resolvedAgency.phone.isEmpty {
            alert.addAction(UIAlertAction(
                title: OBALoc("agencies_controller.call_agency", value: "Call Agency", comment: "Action to call agency"),
                style: .default
            ) { [weak self] _ in
                self?.callAgency(resolvedAgency)
            })
        }

        if showsOnDemandAction {
            alert.addAction(UIAlertAction(title: Strings.agenciesOnDemandServices, style: .default) { [weak self] _ in
                self?.showOnDemandServices(agency)
            })
        }

        alert.addAction(UIAlertAction.cancelAction)
        return alert
    }

    /// Hidden once the current server has proven it lacks `/api/ondemand`.
    /// Whether an agency has zero services is only known after fetching, so
    /// the list itself shows the empty state in that case.
    var showsOnDemandAction: Bool {
        guard let apiService = application.apiService else { return false }
        return !apiService.onDemandSupport.isKnownUnsupported(baseURL: apiService.baseURL)
    }

    /// Pushes the agency's route list. It needs only the agency ID, so it opens
    /// even when the agency's details didn't resolve.
    func showRoutes(_ agency: AgencyWithCoverage) {
        let controller = AgencyRoutesHostingController(
            model: AgencyRoutesModel(agency: agency, application: application),
            regionName: application.currentRegion?.name
        ) { [weak self] route, host in
            guard let self else { return }
            Task { await self.application.viewRouter.showRouteOnMap(route, from: host) }
        }
        application.viewRouter.navigate(to: controller, from: self)
    }

    func showOnDemandServices(_ agency: AgencyWithCoverage) {
        guard let resolvedAgency = agency.agency else { return }
        let controller = OnDemandServicesListViewController(application: application, agency: resolvedAgency)
        application.viewRouter.navigate(to: controller, from: self)
    }

    func openAgencyWebsite(_ agency: AgencyWithCoverage) {
        guard let resolvedAgency = agency.agency else { return }
        self.application.viewRouter.openURL(resolvedAgency.agencyURL, from: self)
    }

    func callAgency(_ agency: Agency) {
        guard let phoneURL = agency.callURL else {
            showAlert(
                title: OBALoc("agencies_controller.error_title", value: "Error", comment: "Error dialog title"),
                message: OBALoc("agencies_controller.invalid_phone", value: "Invalid phone number.", comment: "Error message for invalid phone")
            )
            return
        }
        application.open(phoneURL, options: [:], completionHandler: nil)
    }

    func showAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.ok, style: .default))
        present(alert, animated: true)
    }
}
