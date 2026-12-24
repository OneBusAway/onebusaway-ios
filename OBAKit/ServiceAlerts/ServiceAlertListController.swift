//
//  ServiceAlertListController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// Displays a list of `ServiceAlert` objects: `ServiceAlertList`, pushed from
/// a stop in the classic layout.
final class ServiceAlertListController: UIHostingController<ServiceAlertList>,
    AppContext,
    Previewable {

    public let application: Application

    init(application: Application, serviceAlerts: [ServiceAlert]) {
        self.application = application
        super.init(rootView: ServiceAlertList(alerts: serviceAlerts, onSelect: { _ in }))

        // A tapped alert opens from this controller, which exists only now.
        rootView = ServiceAlertList(alerts: serviceAlerts) { [weak self] alert in
            guard let self else { return }
            self.application.viewRouter.navigateTo(alert: alert, from: self)
        }

        title = Strings.serviceAlerts
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Previewable

    func enterPreviewMode() {
        // nop.
    }

    func exitPreviewMode() {
        // nop.
    }
}
