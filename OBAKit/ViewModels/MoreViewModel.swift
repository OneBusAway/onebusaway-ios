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
/// Owns: the list's sections and rows, configured external links, donations
/// eligibility, current region display, analytics reporting, and contact-us
/// email helpers.
@MainActor
@Observable
final class MoreViewModel: NSObject, RegionsServiceDelegate {

    /// A labeled external link rendered in More's agency-contact, help-out, or custom-links sections.
    struct LinkItem: Identifiable, Hashable {
        let id: String
        let title: String
        let url: URL
    }

    /// Names a section of the More screen.
    enum SectionID: String {
        case donate
        case updatesAndAlerts = "updates_and_alerts"
        case myLocation = "my_location"
        case agencyContact = "agency_contact"
        case helpOut = "help_out"
        case customLinks = "custom_links"
        case about
    }

    /// A titled group of rows on the More screen.
    struct Section: Identifiable {
        let id: SectionID
        let title: String
        let rows: [Row]
    }

    /// One row of the More screen.
    struct Row: Identifiable, Hashable {
        let id: String
        let title: String
        /// Shown at the row's trailing edge: the current region's name.
        var value: String?
        let action: Action
    }

    /// What tapping a row does.
    enum Action: Hashable {
        /// Opens a configured link outside the app.
        case openLink(URL)
        case manageDonations
        case rateApp
        /// Opens a screen on top of the list's.
        case push(PushedScreen)
        /// Opens something only the screen showing the list can present.
        case present(Presentation)
    }

    /// A screen a row pushes.
    enum PushedScreen: Hashable {
        case alerts, agencies, credits, logs
    }

    /// Something a row asks the screen showing the list to present.
    enum Presentation: Hashable {
        case donations
        case regionPicker
        case farePayments
        case privacyPolicy(URL)
    }

    let application: Application
    @ObservationIgnored lazy var contactUsHelper = ContactUsHelper(application: application)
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
    }

    func refreshRegion() {
        currentRegionName = application.currentRegion?.name
        supportsMobileFarePayment = application.currentRegion?.supportsMobileFarePayment ?? false
        donationsEnabled = application.donationsManager.donationsEnabled
    }

    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        refreshRegion()
    }

    func regionsService(_ service: RegionsService, updatedCustomRegions regions: [Region]) {
        refreshRegion()
    }

    // MARK: - Sections

    /// The list's sections in display order, below the header. A section with
    /// nothing to show is left out.
    var sections: [Section] {
        [
            donateSection,
            updatesAndAlertsSection,
            myLocationSection,
            linkSection(
                .agencyContact,
                title: OBALoc("more_controller.agency_contact.header", value: "Contact & Help", comment: "Header for More-tab rows that open tutorial, phone, or text links configured by the agency."),
                items: agencyContactItems
            ),
            linkSection(
                .helpOut,
                title: OBALoc("more_controller.help_out", value: "Help make the app better", comment: "Header for the volunteer section."),
                items: helpOutItems
            ),
            linkSection(
                .customLinks,
                title: OBALoc("more_controller.custom_links.header", value: "Resources", comment: "Header for the custom links section configured by the transit agency."),
                items: customLinkItems
            ),
            aboutSection
        ].compactMap { $0 }
    }

    private var donateSection: Section? {
        guard donationsEnabled else { return nil }

        return Section(
            id: .donate,
            title: OBALoc("more_controller.donate", value: "Be a Supporter", comment: "Header for the donate section."),
            rows: [
                Row(id: "donate", title: donateTitle, action: .present(.donations)),
                Row(
                    id: "manage_donations",
                    title: OBALoc("more_controller.manage_donations", value: "Manage Donations", comment: "A button that will open a web based donation portal."),
                    action: .manageDonations
                )
            ]
        )
    }

    private var updatesAndAlertsSection: Section {
        Section(
            id: .updatesAndAlerts,
            title: OBALoc("more_controller.updates_and_alerts.header", value: "Updates and Alerts", comment: "Updates and Alerts header text"),
            rows: [
                Row(
                    id: "alerts",
                    title: OBALoc("more_controller.alerts_for_region", value: "Alerts", comment: "Alerts for region row in the More controller"),
                    action: .push(.alerts)
                )
            ]
        )
    }

    private var myLocationSection: Section {
        var rows = [
            Row(
                id: "region",
                title: OBALoc("more_controller.my_location.region_row_title", value: "Region", comment: "Title of the row that lets the user choose their current region."),
                value: currentRegionName ?? "",
                action: .present(.regionPicker)
            )
        ]

        if supportsMobileFarePayment {
            rows.append(Row(
                id: "pay_fare",
                title: OBALoc("more_controller.my_location.pay_fare", value: "Pay My Fare", comment: "Title of the mobile fare payment row"),
                action: .present(.farePayments)
            ))
        }

        rows.append(Row(
            id: "agencies",
            title: OBALoc("more_controller.my_location.agencies", value: "Agencies", comment: "Title of the Agencies row in the My Location section"),
            action: .push(.agencies)
        ))

        return Section(
            id: .myLocation,
            title: OBALoc("more_controller.my_location.header", value: "My Location", comment: "'My Location' section header on the 'More' controller."),
            rows: rows
        )
    }

    /// A section of configured links, or nil when none are configured.
    private func linkSection(_ id: SectionID, title: String, items: [LinkItem]) -> Section? {
        guard !items.isEmpty else { return nil }
        return Section(id: id, title: title, rows: items.map { Row(id: $0.id, title: $0.title, action: .openLink($0.url)) })
    }

    private var aboutSection: Section {
        var rows: [Row] = []

        if let rateAppTitle {
            rows.append(Row(id: "rate_app", title: rateAppTitle, action: .rateApp))
        }

        rows.append(Row(
            id: "credits",
            title: OBALoc("more_controller.credits_row_title", value: "Credits", comment: "Credits - like who should get credit for creating this."),
            action: .push(.credits)
        ))

        if let privacyPolicyURL {
            rows.append(Row(
                id: "privacy_policy",
                title: OBALoc("more_controller.privacy_row_title", value: "Privacy Policy", comment: "A link to the app's Privacy Policy"),
                action: .present(.privacyPolicy(privacyPolicyURL))
            ))
        }

        rows.append(Row(
            id: "logs",
            title: OBALoc("more_controller.view_logs_row_title", value: "View Logs", comment: "A link to view application logs"),
            action: .push(.logs)
        ))

        return Section(
            id: .about,
            title: OBALoc("more_controller.about_app", value: "About this App", comment: "Header for a section that shows the user information about this app."),
            rows: rows
        )
    }

    /// Does what tapping `row` does. Links, the donation portal and the review
    /// page open from here. A row that opens a screen goes to `push` or
    /// `present`, for whichever screen is showing the list.
    func select(_ row: Row, push: (PushedScreen) -> Void, present: (Presentation) -> Void) {
        switch row.action {
        case .openLink(let url):
            openExternalURL(url)
        case .manageDonations:
            openManageDonations()
        case .rateApp:
            openRateApp()
        case .push(let screen):
            push(screen)
        case .present(let presentation):
            present(presentation)
        }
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
