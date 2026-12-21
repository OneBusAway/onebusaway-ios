//
//  MoreViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import MessageUI
import OBAKitCore

/// Provides access to OneBusAway Settings (Region configuration, etc.)
///
/// The list is `MoreListView`, the one the map panel's More sheet shows. This
/// controller keeps the tab's bar buttons, and opens what the list's rows ask for.
@objc(OBAMoreViewController)
public class MoreViewController: UIViewController,
    AppContext,
    FarePaymentsDelegate,
    MFMailComposeViewControllerDelegate {

    // MARK: - Stores
    public let application: Application
    let viewModel: MoreViewModel

    /// A helper object that crafts support emails or alerts when the user's email client isn't configured properly.
    private var contactUsHelper: ContactUsHelper { viewModel.contactUsHelper }

    // MARK: - UI elements
    private(set) lazy var hostingController = UIHostingController(rootView: MoreListView(
        viewModel: viewModel,
        onPush: { [weak self] screen in
            self?.push(screen)
        },
        onPresent: { [weak self] presentation in
            self?.open(presentation)
        }
    ))

    // MARK: - Init
    public init(application: Application) {
        self.application = application
        self.viewModel = MoreViewModel(application: application)
        super.init(nibName: nil, bundle: nil)

        title = Strings.moreTabTitle
        tabBarItem.image = Icons.moreTabIcon
        tabBarItem.selectedImage = Icons.moreSelectedTabIcon
        tabBarItem.accessibilityIdentifier = "tab_more"

        let contactUs = OBALoc("more_controller.contact_us", value: "Contact Us", comment: "A button to contact transit agency/developers.")
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: contactUs, style: .plain, target: self, action: #selector(showContactUsDialog(_:)))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: Strings.settings, style: .plain, target: self, action: #selector(showSettings))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - UIViewController
    public override func viewDidLoad() {
        super.viewDidLoad()

        // The grouped colour, so the list's cards keep their edges.
        view.backgroundColor = .systemGroupedBackground

        hostingController.view.backgroundColor = .clear
        addChild(hostingController)
        view.addSubview(hostingController.view)
        hostingController.view.pinToSuperview(.edges)
        hostingController.didMove(toParent: self)
    }

    // MARK: - Rows

    /// Pushes the screen a row opens onto the tab's navigation stack.
    func push(_ screen: MoreViewModel.PushedScreen) {
        let controller: UIViewController = switch screen {
        case .alerts: AgencyAlertsViewController(application: application)
        case .agencies: AgenciesViewController(application: application)
        case .credits: CreditsViewController(application: application)
        case .logs: LogViewerViewController(application: application)
        }
        application.viewRouter.navigate(to: controller, from: self)
    }

    /// Presents what a row opens over the tab.
    func open(_ presentation: MoreViewModel.Presentation) {
        switch presentation {
        case .donations:
            showDonationUI()
        case .regionPicker:
            let regionPicker = UIHostingController(
                rootView: NavigationView {
                    RegionPickerView(regionProvider: RegionPickerCoordinator(regionsService: self.application.regionsService, userDataStore: self.application.userDataStore))
                        .interactiveDismissDisabled()
                }.navigationViewStyle(.stack)
            )

            self.application.viewRouter.present(regionPicker, from: self)
        case .farePayments:
            farePayments.beginFarePaymentsWorkflow()
        case .privacyPolicy(let url):
            application.viewRouter.openURL(url, from: self)
        }
    }

    private func showDonationUI() {
        guard application.donationsManager.donationsEnabled else { return }

        let view = application.donationsManager.buildLearnMoreView(presentingController: self)
        presentDonationModal(view, coordinator: application.promptCoordinator)
    }

    // MARK: - Actions

    @objc func showSettings() {
        application.viewRouter.presentSettings(from: self)
    }

    // MARK: - Contact Us Button
    func presentEmailFeedbackForm(target: EmailTarget) {
        guard let composer = contactUsHelper.buildMailComposer(target: target) else {
            let alert = contactUsHelper.buildCantSendEmailAlert(target: target)
            present(alert, animated: true, completion: nil)
            return
        }

        composer.mailComposeDelegate = self
        present(composer, animated: true, completion: nil)
    }

    public func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
        controller.dismiss(animated: true, completion: nil)

        if let error = error {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await AlertPresenter.show(error: error, presentingController: self)
            }
        }
    }

    @objc func showContactUsDialog(_ sender: UIBarButtonItem) {
        let sheetTitle = OBALoc("more_controller.contact_us_alert_title", value: "Contact Us", comment: "Contact Us alert title.")
        let sheet = UIAlertController(title: sheetTitle, message: nil, preferredStyle: .actionSheet)

        // Contact Developers
        sheet.addAction(title: OBALoc("more_controller.contact_developers", value: "Feature Request/Bug Report", comment: "Title of the action sheet option for contacting the developers of the app.")) { [weak self] _ in
            guard let self else { return }
            self.application.analytics?.reportEvent(pageURL: "app://localhost/more", label: AnalyticsLabels.reportProblem, value: "feedback_app_feedback_email")
            self.presentEmailFeedbackForm(target: .appDevelopers)
        }

        // Contact Transit Agency
        sheet.addAction(title: OBALoc("more_controller.contact_transit", value: "Vehicle/Schedule Problem", comment: "Title of the action sheet option for contacting a user's transit agency.")) { [weak self] _ in
            guard let self else { return }
            self.application.analytics?.reportEvent(pageURL: "app://localhost/more", label: AnalyticsLabels.reportProblem, value: "feedback_customer_service")
            self.presentEmailFeedbackForm(target: .transitAgency)
        }

        sheet.addAction(UIAlertAction.cancelAction)

        application.viewRouter.present(
            sheet,
            from: self,
            isPopover: traitCollection.horizontalSizeClass == .regular,
            popoverBarButtonItem: sender
        )
    }

    // MARK: - Fare Payments

    private lazy var farePayments = FarePayments(application: application, delegate: self)

    public func farePayments(_ farePayments: FarePayments, present viewController: UIViewController, animated: Bool, completion: VoidBlock?) {
        application.viewRouter.present(viewController, from: self, isModal: true)
    }

    public func farePayments(_ farePayments: FarePayments, present error: Error) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await AlertPresenter.show(error: error, presentingController: self)
        }
    }
}
