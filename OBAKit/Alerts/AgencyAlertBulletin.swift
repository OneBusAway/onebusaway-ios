//
//  AgencyAlertBulletin.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore
import UIKit

/// Displays a modal card UI that informs the user about high severity `AgencyAlert`s.
class AgencyAlertBulletin: NSObject {
    private let title: String
    private let message: String?
    private let url: URL?

    public var showMoreInformationHandler: ((URL) -> Void)?

    init?(agencyAlert: AgencyAlert, locale: Locale) {
        guard let title = agencyAlert.title(forLocale: locale) else {
            return nil
        }

        self.title = title
        message = agencyAlert.body(forLocale: locale)
        url = agencyAlert.url(forLocale: locale)

        super.init()
    }

    /// What the card shows. Learn More, there when the alert has a link, hands the link to
    /// `showMoreInformationHandler`; like Dismiss, it then closes the card.
    var card: PromptCard {
        let squircleRenderer = ImageBadgeRenderer(fillColor: .white, backgroundColor: ThemeColors.shared.errorColor)

        return PromptCard(
            badge: squircleRenderer.drawImageOnRoundedRect(Icons.errorOutline),
            title: title,
            message: message,
            primary: url.map { url in
                PromptCard.Action(title: Strings.learnMore) { [weak self] in
                    self?.showMoreInformationHandler?(url)
                }
            },
            secondary: PromptCard.Action(title: Strings.dismiss) {}
        )
    }

    @MainActor
    func show(in application: UIApplication) {
        PromptCardPresenter.shared.show(card, in: application)
    }
}
