//
//  MoreViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MessageUI
import Observation
import OBAKitCore

/// Shared ViewModel for `MoreSheetView` and `MoreViewController`.
///
/// Owns: section visibility, configured external links, donations eligibility,
/// current region display, analytics reporting, and contact-us email helpers.
@MainActor
@Observable
final class MoreViewModel: NSObject, RegionsServiceDelegate {

    /// A labeled external link rendered in More's agency-contact, help-out, or custom-links sections.
    struct LinkItem: Identifiable, Hashable {
        let id: String
        let title: String
        let url: URL
    }

    let application: Application
    @ObservationIgnored lazy var contactUsHelper = ContactUsHelper(application: application)
    @ObservationIgnored var onDidUpdate: (() -> Void)?
    @ObservationIgnored private var eligibilityObserver: NSObjectProtocol?

    private(set) var currentRegionName: String?
    private(set) var supportsMobileFarePayment: Bool
    private(set) var donationsEnabled: Bool

    init(application: Application) {
        self.application = application
        self.currentRegionName = application.currentRegion?.name
        self.supportsMobileFarePayment = application.currentRegion?.supportsMobileFarePayment ?? false
        self.donationsEnabled = application.donationsManager.donationsEnabled
        super.init()

        application.regionsService.addDelegate(self)
        eligibilityObserver = application.notificationCenter.addObserver(
            forName: .donationsEligibilityDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshEligibility()
            }
        }
    }

    isolated deinit {
        if let eligibilityObserver {
            application.notificationCenter.removeObserver(eligibilityObserver)
        }
    }

    // MARK: - Reactivity

    func refreshEligibility() {
        donationsEnabled = application.donationsManager.donationsEnabled
        onDidUpdate?()
    }

    func refreshRegion() {
        currentRegionName = application.currentRegion?.name
        supportsMobileFarePayment = application.currentRegion?.supportsMobileFarePayment ?? false
        donationsEnabled = application.donationsManager.donationsEnabled
        onDidUpdate?()
    }

    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        refreshRegion()
    }

    func regionsService(_ service: RegionsService, updatedCustomRegions regions: [Region]) {
        refreshRegion()
    }

    // MARK: - Header & Donate

    var headerSupportText: String {
        let customText = application.applicationBundle.moreTabConfiguration.headerSupportText
        if let customText, !customText.isEmpty {
            return customText
        }
        return OBALoc(
            "more_header.support_us_label_text",
            value: "This app is made and supported by volunteers.",
            comment: "Explanation about how this app is built and maintained by volunteers."
        )
    }

    var donateTitle: String {
        String(
            format: OBALoc(
                "more_controller.donate_description_fmt",
                value: "Donate to %@",
                comment: "Call to action for donations. %@ is the app name."
            ),
            Bundle.main.appName
        )
    }

    var donationManagementPortalURL: URL? {
        guard donationsEnabled else { return nil }
        return application.applicationBundle.donationManagementPortal
    }

    func openManageDonations() {
        guard let url = donationManagementPortalURL else { return }
        // The default browser, never an in-app Safari sheet: App Review treats a
        // payment page shown inside the app as an in-app purchase mechanism
        // (guideline 3.1.1). Only links out to the browser are allowed.
        application.open(url, options: [:], completionHandler: nil)
    }

    // MARK: - Configured Sections

    var agencyContactItems: [LinkItem] {
        let config = application.applicationBundle.moreTabConfiguration
        var items: [LinkItem] = []

        if let tutorialURL = config.tutorialURL {
            items.append(LinkItem(
                id: "tutorial",
                title: OBALoc(
                    "more_controller.tutorials",
                    value: "Tutorials",
                    comment: "Opens the agency's tutorial or user-manual page from the More tab."
                ),
                url: tutorialURL
            ))
        }

        if let phoneURL = config.phoneURL {
            items.append(LinkItem(
                id: "phone",
                title: OBALoc(
                    "more_controller.call_agency",
                    value: "Call Agency",
                    comment: "Opens a tel: link to call the transit agency from the More tab."
                ),
                url: phoneURL
            ))
        }

        if let textURL = config.textURL {
            items.append(LinkItem(
                id: "text",
                title: OBALoc(
                    "more_controller.text_agency",
                    value: "Message Agency",
                    comment: "Opens the agency's text information service, which may be an sms: link or a web page — so the label names neither."
                ),
                url: textURL
            ))
        }

        return items
    }

    var helpOutItems: [LinkItem] {
        let config = application.applicationBundle.moreTabConfiguration
        guard config.showHelpOutSection else { return [] }

        var items: [LinkItem] = []

        if let translateURL = config.translateURL {
            items.append(LinkItem(
                id: "translate",
                title: OBALoc(
                    "more_controller.translate_the_app",
                    value: "Help Translate the App",
                    comment: "Request to help localize the app"
                ),
                url: translateURL
            ))
        }

        if let developURL = config.developURL {
            items.append(LinkItem(
                id: "develop",
                title: OBALoc(
                    "more_controller.develop_the_app",
                    value: "Help Fix Bugs & Build New Features",
                    comment: "Request to help develop the app"
                ),
                url: developURL
            ))
        }

        return items
    }

    var customLinkItems: [LinkItem] {
        application.applicationBundle.moreTabConfiguration.customLinks.enumerated().map { index, link in
            LinkItem(id: "custom-\(index)-\(link.url.absoluteString)", title: link.title, url: link.url)
        }
    }

    // MARK: - About

    var rateAppTitle: String? {
        guard Bundle.main.appStoreID != nil else { return nil }
        return String(
            format: OBALoc(
                "more_controller.rate_app",
                value: "Rate %@",
                comment: "A row that opens the App Store review form. %@ is the app name."
            ),
            Bundle.main.appName
        )
    }

    var privacyPolicyURL: URL? {
        Bundle.main.privacyPolicyURL
    }

    func openRateApp() {
        application.analytics?.reportEvent(
            pageURL: "app://localhost/feedback",
            label: AnalyticsLabels.rateAppRowTapped,
            value: nil
        )
        FeedbackPromptPresenter.openWriteReviewPage()
    }

    func openExternalURL(_ url: URL) {
        application.open(url, options: [:], completionHandler: nil)
    }

    // MARK: - Contact Us

    func reportContactAnalytics(target: EmailTarget) {
        let value = switch target {
        case .appDevelopers: "feedback_app_feedback_email"
        case .transitAgency: "feedback_customer_service"
        }
        application.analytics?.reportEvent(
            pageURL: "app://localhost/more",
            label: AnalyticsLabels.reportProblem,
            value: value
        )
    }
}
