//
//  ServiceAlertViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import UIKit

/// Classic UIKit host wrapping the native SwiftUI `ServiceAlertDetailView` for a `ServiceAlert`.
final class ServiceAlertViewController: UIHostingController<ServiceAlertDetailView> {
    private let application: Application
    let viewModel: ServiceAlertViewModel

    init(serviceAlert: ServiceAlert, application: Application) {
        self.application = application
        let viewModel = ServiceAlertViewModel(serviceAlert: serviceAlert, application: application)
        self.viewModel = viewModel

        var openURLFromHost: ((URL) -> Void)?
        let detailView = ServiceAlertDetailView(
            viewModel: viewModel,
            onOpenURL: { url in
                openURLFromHost?(url)
            }
        )
        super.init(rootView: detailView)

        openURLFromHost = { [weak self] url in
            _ = self?.openAlertURL(url)
        }

        title = Strings.serviceAlert
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ThemeColors.shared.systemBackground
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        viewModel.viewDidAppear()
    }

    // MARK: - Link Routing

    static func isSafariURL(_ url: URL) -> Bool {
        url.isHTTPOrHTTPS
    }

    static func isBlockedURL(_ url: URL) -> Bool {
        url.isBlockedExternalURL
    }

    /// Validates `url` against the alert link allowlist before handing off to `ViewRouter`.
    @discardableResult
    func openAlertURL(_ url: URL) -> Bool {
        guard ServiceAlertHTMLSanitizer.isAllowedLinkURL(url) else {
            return false
        }
        application.viewRouter.openURL(url, from: self)
        return true
    }
}
