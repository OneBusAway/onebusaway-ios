//
//  AgenciesViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// The classic layout's list of agencies in the current region.
///
/// The list and an agency's options are `MoreAgenciesView`, the screen the map
/// panel's More sheet shows. This controller pushes what those options open.
final class AgenciesViewController: UIHostingController<MoreAgenciesView>, AppContext {
    let application: Application

    init(application: Application) {
        self.application = application
        weak var weakSelf: AgenciesViewController?
        super.init(rootView: MoreAgenciesView(
            application: application,
            matchesClassicTabs: true,
            onShowWebsite: { url in
                weakSelf?.showWebsite(url)
            },
            onSelectRoutes: { agency in
                weakSelf?.showRoutes(agency)
            },
            onSelectOnDemandAgency: { agency in
                weakSelf?.showOnDemandServices(agency)
            }
        ))
        weakSelf = self

        title = OBALoc("agencies_controller.title", value: "Agencies", comment: "Title of the Agencies controller")
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // The grouped colour, so the list's cards keep their edges.
        view.backgroundColor = .systemGroupedBackground
    }

    /// Pushes the agency's route list. It needs only the agency ID, so it opens
    /// even when the agency's details didn't resolve.
    func showRoutes(_ agency: AgencyWithCoverage) {
        let controller = AgencyRoutesHostingController(
            model: AgencyRoutesModel(agency: agency, application: application),
            regionName: application.currentRegion?.name
        ) { [weak self] route, host in
            guard let self else { return }
            await self.application.viewRouter.showRouteOnMap(route, from: host)
        }
        application.viewRouter.navigate(to: controller, from: self)
    }

    func showOnDemandServices(_ agency: Agency) {
        let controller = OnDemandServicesListViewController(application: application, agency: agency)
        application.viewRouter.navigate(to: controller, from: self)
    }

    /// Shows an agency's web page in Safari over the whole tab.
    func showWebsite(_ url: URL) {
        application.viewRouter.openURL(url, from: self)
    }
}
