//
//  AgencyAlertsViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore
import SafariServices

/// The classic layout's list of `AgencyAlert` objects loaded from a Protobuf feed.
///
/// The list is `MoreAlertsView`, the screen the map panel's More sheet shows.
/// This controller opens a tapped alert and builds an alert's long-press preview.
final class AgencyAlertsViewController: UIHostingController<MoreAlertsView>, AppContext {
    let application: Application

    init(application: Application) {
        self.application = application
        weak var weakSelf: AgencyAlertsViewController?
        super.init(rootView: MoreAlertsView(
            application: application,
            host: MoreAlertsView.Host(
                open: { alert in
                    weakSelf?.showAlert(alert)
                },
                preview: { alert in
                    weakSelf?.previewController(for: alert)
                }
            )
        ))
        weakSelf = self

        title = OBALoc("agency_alerts_controller.title", value: "Alerts", comment: "The title of the Agency Alerts controller.")
    }

    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        // The grouped colour, so the list's cards keep their edges.
        view.backgroundColor = .systemGroupedBackground
    }

    func showAlert(_ alert: AgencyAlert) {
        application.viewRouter.navigateTo(alert: alert, from: self)
    }

    /// What a long press on `alert` previews: its web page when it links to
    /// one, otherwise its details.
    func previewController(for alert: TransitAlertViewModel) -> UIViewController {
        if let url = alert.url(forLocale: .current), url.isHTTPOrHTTPS {
            return SFSafariViewController(url: url)
        }
        return TransitAlertDetailView.makePushedController(alert: alert, application: application)
    }
}
