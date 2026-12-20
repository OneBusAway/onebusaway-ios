//
//  MoreSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MessageUI
import SwiftUI
import OBAKitCore

/// Destinations pushed inside `MoreSheetView`'s `NavigationStack`.
enum MoreDestination: Hashable {
    case alerts
    case alertDetail(AgencyAlert)
    case agencies
    case routes(AgencyWithCoverage)
    case onDemandServices(Agency)
    case credits
    case creditDetail(CreditEntry)
    case logs
}

/// Identifiable URL wrapper for `SafariSheetView` presentations inside More.
struct MoreSafariLink: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// Native SwiftUI destination for `AppSheetRoute.more`.
///
/// Shares `MoreViewModel` with `MoreViewController` so configured links,
/// donations eligibility, region updates, and analytics stay in sync without
/// duplicating business logic.
struct MoreSheetView: View {
    let application: Application
    var presentingController: (() -> UIViewController?)?
    var onOpenSettings: (() -> Void)?
    var onSelectRoute: (@MainActor (Route) async -> Void)?
    var onSelectOnDemandService: ((OnDemandService) -> Void)?
    var onClose: (() -> Void)?

    @State private var viewModel: MoreViewModel
    @State private var navigationPath: [MoreDestination] = []
    @State private var isShowingContactDialog = false
    @State private var cantSendEmailAlert: CantSendEmailAlert?
    @State private var isShowingRegionPicker = false
    @State private var isShowingDonations = false
    @State private var isShowingSettingsFallback = false
    @State private var safariLink: MoreSafariLink?
    @State private var uiKitPresenter: MoreUIKitPresenter

    init(
        application: Application,
        presentingController: (() -> UIViewController?)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onSelectRoute: (@MainActor (Route) async -> Void)? = nil,
        onSelectOnDemandService: ((OnDemandService) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.application = application
        self.presentingController = presentingController
        self.onOpenSettings = onOpenSettings
        self.onSelectRoute = onSelectRoute
        self.onSelectOnDemandService = onSelectOnDemandService
        self.onClose = onClose
        _viewModel = State(initialValue: MoreViewModel(application: application))
        _uiKitPresenter = State(initialValue: MoreUIKitPresenter(
            application: application,
            presentingController: presentingController
        ))
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            List {
                headerSection
                if viewModel.donationsEnabled {
                    donateSection
                }
                updatesAndAlertsSection
                myLocationSection
                if !viewModel.agencyContactItems.isEmpty {
                    linksSection(
                        title: OBALoc(
                            "more_controller.agency_contact.header",
                            value: "Contact & Help",
                            comment: "Header for More-tab rows that open tutorial, phone, or text links configured by the agency."
                        ),
                        items: viewModel.agencyContactItems
                    )
                }
                if !viewModel.helpOutItems.isEmpty {
                    linksSection(
                        title: OBALoc(
                            "more_controller.help_out",
                            value: "Help make the app better",
                            comment: "Header for the volunteer section."
                        ),
                        items: viewModel.helpOutItems
                    )
                }
                if !viewModel.customLinkItems.isEmpty {
                    linksSection(
                        title: OBALoc(
                            "more_controller.custom_links.header",
                            value: "Resources",
                            comment: "Header for the custom links section configured by the transit agency."
                        ),
                        items: viewModel.customLinkItems
                    )
                }
                aboutSection
            }
            .searchListChrome()
            .navigationTitle(Text(Strings.moreTabTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(OBALoc(
                        "more_controller.contact_us",
                        value: "Contact Us",
                        comment: "A button to contact transit agency/developers."
                    )) {
                        isShowingContactDialog = true
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(Strings.settings) {
                        if let onOpenSettings {
                            onOpenSettings()
                        } else {
                            isShowingSettingsFallback = true
                        }
                    }
                    if let onClose {
                        SheetDismissButton(.close, action: onClose)
                    }
                }
            }
            .navigationDestination(for: MoreDestination.self) { destination in
                destinationView(for: destination)
            }
        }
        .confirmationDialog(
            OBALoc("more_controller.contact_us_alert_title", value: "Contact Us", comment: "Contact Us alert title."),
            isPresented: $isShowingContactDialog,
            titleVisibility: .visible
        ) {
            Button(OBALoc(
                "more_controller.contact_developers",
                value: "Feature Request/Bug Report",
                comment: "Title of the action sheet option for contacting the developers of the app."
            )) {
                contact(target: .appDevelopers)
            }
            Button(OBALoc(
                "more_controller.contact_transit",
                value: "Vehicle/Schedule Problem",
                comment: "Title of the action sheet option for contacting a user's transit agency."
            )) {
                contact(target: .transitAgency)
            }
            Button(Strings.cancel, role: .cancel) {}
        }
        .alert(
            ContactUsHelper.cantSendEmailTitle,
            isPresented: Binding(
                get: { cantSendEmailAlert != nil },
                set: { if !$0 { cantSendEmailAlert = nil } }
            ),
            presenting: cantSendEmailAlert
        ) { item in
            Button(ContactUsHelper.copyEmailButtonTitle) {
                viewModel.contactUsHelper.copyEmailToClipboard(for: item.target)
            }
            Button(ContactUsHelper.copyMessageButtonTitle) {
                viewModel.contactUsHelper.copyDebugInfoToClipboard(for: item.target)
            }
            Button(Strings.cancel, role: .cancel) {}
        } message: { item in
            Text(viewModel.contactUsHelper.cantSendEmailBody(for: item.target))
        }
        .sheet(isPresented: $isShowingRegionPicker) {
            RegionPickerView(
                regionProvider: RegionPickerCoordinator(
                    regionsService: application.regionsService,
                    userDataStore: application.userDataStore
                )
            )
            .interactiveDismissDisabled()
        }
        .sheet(isPresented: $isShowingDonations) {
            if let donationModel = application.donationsManager.buildObservableDonationModel() {
                DonationLearnMoreView()
                    .environmentObject(donationModel)
                    .environmentObject(AnalyticsModel(application.analytics))
                    .onAppear {
                        application.promptCoordinator.noteShown(.donationModal)
                    }
            }
        }
        .sheet(isPresented: $isShowingSettingsFallback) {
            SettingsSheetView(application: application) {
                isShowingSettingsFallback = false
            }
        }
        .sheet(item: $safariLink) { link in
            SafariSheetView(url: link.url)
        }
        .errorAlert(error: $uiKitPresenter.presentedError)
    }

    // MARK: - Sections

    private var headerSection: some View {
        Section {
            VStack(spacing: 4) {
                Image("header", bundle: .obaKit)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 60)
                    .padding(.bottom, ThemeMetrics.controllerMargin / 2)
                    .accessibilityHidden(true)

                Text(Bundle.main.appName)
                    .font(.body.bold())
                Text(Bundle.main.appVersion)
                    .font(.footnote)
                Text(Bundle.main.copyright)
                    .font(.footnote)
                Text(viewModel.headerSupportText)
                    .font(.footnote)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(Color(uiColor: ThemeColors.shared.lightText))
            .frame(maxWidth: .infinity)
            .padding(ThemeMetrics.controllerMargin)
            .listRowBackground(Color(uiColor: ThemeColors.shared.brandAccent))
            .listRowInsets(EdgeInsets())
        }
    }

    private var donateSection: some View {
        Section(OBALoc(
            "more_controller.donate",
            value: "Be a Supporter",
            comment: "Header for the donate section."
        )) {
            Button(viewModel.donateTitle) {
                isShowingDonations = true
            }
            .foregroundStyle(.primary)

            Button(OBALoc(
                "more_controller.manage_donations",
                value: "Manage Donations",
                comment: "A button that will open a web based donation portal."
            )) {
                viewModel.openManageDonations()
            }
            .foregroundStyle(.primary)
        }
    }

    private var updatesAndAlertsSection: some View {
        Section(OBALoc(
            "more_controller.updates_and_alerts.header",
            value: "Updates and Alerts",
            comment: "Updates and Alerts header text"
        )) {
            NavigationLink(value: MoreDestination.alerts) {
                Text(OBALoc(
                    "more_controller.alerts_for_region",
                    value: "Alerts",
                    comment: "Alerts for region row in the More controller"
                ))
            }
        }
    }

    private var myLocationSection: some View {
        Section(OBALoc(
            "more_controller.my_location.header",
            value: "My Location",
            comment: "'My Location' section header on the 'More' controller."
        )) {
            Button {
                isShowingRegionPicker = true
            } label: {
                LabeledContent(
                    OBALoc(
                        "more_controller.my_location.region_row_title",
                        value: "Region",
                        comment: "Title of the row that lets the user choose their current region."
                    ),
                    value: viewModel.currentRegionName ?? ""
                )
            }
            .foregroundStyle(.primary)

            if viewModel.supportsMobileFarePayment {
                Button(OBALoc(
                    "more_controller.my_location.pay_fare",
                    value: "Pay My Fare",
                    comment: "Title of the mobile fare payment row"
                )) {
                    uiKitPresenter.beginFarePaymentsWorkflow()
                }
                .foregroundStyle(.primary)
            }

            NavigationLink(value: MoreDestination.agencies) {
                Text(OBALoc(
                    "more_controller.my_location.agencies",
                    value: "Agencies",
                    comment: "Title of the Agencies row in the My Location section"
                ))
            }
        }
    }

    private func linksSection(title: String, items: [MoreViewModel.LinkItem]) -> some View {
        Section(title) {
            ForEach(items) { item in
                Button(item.title) {
                    viewModel.openExternalURL(item.url)
                }
                .foregroundStyle(.primary)
            }
        }
    }

    private var aboutSection: some View {
        Section(OBALoc(
            "more_controller.about_app",
            value: "About this App",
            comment: "Header for a section that shows the user information about this app."
        )) {
            if let rateTitle = viewModel.rateAppTitle {
                Button(rateTitle) {
                    viewModel.openRateApp()
                }
                .foregroundStyle(.primary)
            }

            NavigationLink(value: MoreDestination.credits) {
                Text(OBALoc(
                    "more_controller.credits_row_title",
                    value: "Credits",
                    comment: "Credits - like who should get credit for creating this."
                ))
            }

            if let privacyURL = viewModel.privacyPolicyURL {
                Button(OBALoc(
                    "more_controller.privacy_row_title",
                    value: "Privacy Policy",
                    comment: "A link to the app's Privacy Policy"
                )) {
                    if privacyURL.isHTTPOrHTTPS {
                        safariLink = MoreSafariLink(url: privacyURL)
                    } else {
                        viewModel.openExternalURL(privacyURL)
                    }
                }
                .foregroundStyle(.primary)
            }

            NavigationLink(value: MoreDestination.logs) {
                Text(OBALoc(
                    "more_controller.view_logs_row_title",
                    value: "View Logs",
                    comment: "A link to view application logs"
                ))
            }
        }
    }

    // MARK: - Navigation Destinations

    @ViewBuilder
    private func destinationView(for destination: MoreDestination) -> some View {
        switch destination {
        case .alerts:
            MoreAlertsView(application: application)
        case .alertDetail(let alert):
            MoreAlertDetailView(alert: alert)
        case .agencies:
            MoreAgenciesView(
                application: application,
                onSelectRoutes: { agency in
                    navigationPath.append(.routes(agency))
                },
                onSelectOnDemandAgency: { agency in
                    navigationPath.append(.onDemandServices(agency))
                }
            )
        case .routes(let agency):
            MoreAgencyRoutesView(
                model: AgencyRoutesModel(agency: agency, application: application),
                regionName: application.currentRegionName,
                onSelectRoute: onSelectRoute
            )
        case .onDemandServices(let agency):
            OnDemandServicesListView(
                model: OnDemandServicesListModel(
                    agencyID: agency.id,
                    apiService: application.apiService,
                    regionName: application.currentRegionName
                )
            ) { service in
                onSelectOnDemandService?(service)
            }
            .navigationTitle(Text(Strings.onDemandListTitle))
            .navigationBarTitleDisplayMode(.inline)
        case .credits:
            MoreCreditsView(application: application)
        case .creditDetail(let entry):
            MoreCreditDetailView(entry: entry)
        case .logs:
            MoreLogsView()
        }
    }

    // MARK: - Actions

    private func contact(target: EmailTarget) {
        viewModel.reportContactAnalytics(target: target)
        guard let composer = viewModel.contactUsHelper.buildMailComposer(target: target),
              let presenter = presentingController?()
        else {
            cantSendEmailAlert = CantSendEmailAlert(target: target)
            return
        }
        uiKitPresenter.presentMailComposer(composer, from: presenter)
    }
}

private struct CantSendEmailAlert: Identifiable {
    let target: EmailTarget
    var id: Int { target.rawValue }
}

/// Handles UIKit-only modal SDKs (`MFMailComposeViewController`, `FarePayments` StoreKit sheet)
/// via the host's `presentingController` callback without embedding `UIViewControllerRepresentable`.
@MainActor
@Observable
private final class MoreUIKitPresenter: NSObject, FarePaymentsDelegate, MFMailComposeViewControllerDelegate {
    var presentedError: Error?

    @ObservationIgnored private let application: Application
    @ObservationIgnored private let presentingController: (() -> UIViewController?)?
    @ObservationIgnored private lazy var farePayments = FarePayments(application: application, delegate: self)

    init(application: Application, presentingController: (() -> UIViewController?)?) {
        self.application = application
        self.presentingController = presentingController
        super.init()
    }

    func beginFarePaymentsWorkflow() {
        farePayments.beginFarePaymentsWorkflow()
    }

    func presentMailComposer(_ composer: MFMailComposeViewController, from presenter: UIViewController) {
        composer.mailComposeDelegate = self
        presenter.present(composer, animated: true)
    }

    func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
        controller.dismiss(animated: true)
        if let error {
            presentedError = error
        }
    }

    func farePayments(_ farePayments: FarePayments, present viewController: UIViewController, animated: Bool, completion: VoidBlock?) {
        guard let presenter = presentingController?() else { return }
        presenter.present(viewController, animated: animated, completion: completion)
    }

    func farePayments(_ farePayments: FarePayments, present error: Error) {
        presentedError = error
    }
}
