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
/// Shows `MoreListView`, the list `MoreViewController` hosts on the classic
/// tab, so both layouts draw the same rows from one `MoreViewModel`.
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
            MoreListView(
                viewModel: viewModel,
                onPresent: present
            )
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

    // MARK: - Navigation Destinations

    @ViewBuilder
    private func destinationView(for destination: MoreDestination) -> some View {
        switch destination {
        case .alerts:
            MoreAlertsView(application: application)
        case .alertDetail(let alert):
            TransitAlertDetailView(model: TransitAlertDetailModel(alert: alert, application: application))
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
            MoreOnDemandServicesView(
                agencyID: agency.id,
                apiService: application.apiService,
                regionName: application.currentRegionName
            ) { service in
                onSelectOnDemandService?(service)
            }
        case .credits:
            MoreCreditsView(application: application)
        case .creditDetail(let entry):
            MoreCreditDetailView(entry: entry)
        case .logs:
            MoreLogsView()
        }
    }

    // MARK: - Actions

    private func present(_ presentation: MoreViewModel.Presentation) {
        switch presentation {
        case .donations:
            isShowingDonations = true
        case .regionPicker:
            isShowingRegionPicker = true
        case .farePayments:
            uiKitPresenter.beginFarePaymentsWorkflow()
        case .privacyPolicy(let url):
            if url.isHTTPOrHTTPS {
                safariLink = MoreSafariLink(url: url)
            } else {
                viewModel.openExternalURL(url)
            }
        }
    }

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
