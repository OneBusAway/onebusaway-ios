//
//  AgencyAlertsViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import Combine
import OBAKitCore
import SafariServices

/// Displays `AgencyAlert` objects loaded from a Protobuf feed.
class AgencyAlertsViewController: UIViewController,
    AgencyAlertListViewConverters,
    AppContext,
    OBAListViewCollapsibleSectionsDelegate,
    OBAListViewContextMenuDelegate,
    OBAListViewDataSource {

    // MARK: - Stores
    public let application: Application
    private let viewModel: AgencyAlertsViewModel
    private var cancellables = Set<AnyCancellable>()

    // MARK: - UI state
    let selectionFeedbackGenerator: UISelectionFeedbackGenerator? = UISelectionFeedbackGenerator()

    /// Forwards to the VM. Required by `OBAListViewCollapsibleSectionsDelegate`.
    var collapsedSections: Set<String> {
        get { viewModel.collapsedSections }
        set { viewModel.collapsedSections = newValue }
    }

    // MARK: - UI elements
    let listView = OBAListView()
    let refreshControl = UIRefreshControl()

    // MARK: - Init
    public init(application: Application) {
        self.application = application
        self.viewModel = AgencyAlertsViewModel(application: application)

        super.init(nibName: nil, bundle: nil)

        title = OBALoc("agency_alerts_controller.title", value: "Alerts", comment: "The title of the Agency Alerts controller.")
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - UIViewController
    public override func viewDidLoad() {
        super.viewDidLoad()

        refreshControl.addTarget(self, action: #selector(reloadServerData), for: .valueChanged)

        listView.obaDataSource = self
        listView.collapsibleSectionsDelegate = self
        listView.contextMenuDelegate = self
        listView.refreshControl = refreshControl
        view.addSubview(listView)
        listView.pinToSuperview(.edges)

        view.backgroundColor = ThemeColors.shared.systemBackground

        viewModel.$alerts
            .combineLatest(viewModel.$loadFailed.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.listView.applyData(animated: false)
            }
            .store(in: &cancellables)

        viewModel.$isLoading
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isLoading in
                guard let self else { return }
                if isLoading {
                    self.navigationItem.rightBarButtonItem = UIActivityIndicatorView.asNavigationItem()
                } else {
                    self.refreshControl.endRefreshing()
                    self.navigationItem.rightBarButtonItem = nil
                }
            }
            .store(in: &cancellables)

        reloadServerData()
    }

    // MARK: - Data Loading

    @objc private func reloadServerData() {
        viewModel.reloadServerData()
        refreshControl.beginRefreshing()
    }

    func contextMenu(_ listView: OBAListView, for item: AnyOBAListViewItem) -> OBAListViewMenuActions? {
        guard let alert = item.as(TransitAlertDataListViewModel.self) else { return nil }

        let preview: OBAListViewMenuActions.PreviewProvider = { [weak self] in
            return self?.previewAlert(alert)
        }

        let performPreview: VoidBlock = { [weak self] in
            self?.performPreviewActionAlert(alert)
        }

        let menuProvider: OBAListViewMenuActions.MenuProvider = { [weak self] _ in
            guard let self else { return nil }
            return UIMenu(title: "", image: nil, identifier: nil, options: [], children: [self.shareAlertAction(alert)])
        }

        return OBAListViewMenuActions(previewProvider: preview, performPreviewAction: performPreview, contextMenuProvider: menuProvider)
    }

    // MARK: - Preview

    var previewingVC: (identifier: UUID, vc: UIViewController)?

    func previewAlert(_ alert: TransitAlertDataListViewModel) -> UIViewController? {
        let viewController: UIViewController
        if let url = alert.localizedURL, url.isHTTPOrHTTPS {
            viewController = SFSafariViewController(url: url)
        } else {
            viewController = TransitAlertDetailView.makePushedController(alert: alert.transitAlert, application: application)
        }

        self.previewingVC = (alert.id, viewController)
        return viewController
    }

    func performPreviewActionAlert(_ alert: TransitAlertDataListViewModel) {
        if let previewingVC = self.previewingVC, previewingVC.identifier == alert.id {
            self.previewingVC = nil
            if previewingVC.vc is SFSafariViewController {
                application.viewRouter.present(previewingVC.vc, from: self, isModal: true)
            } else {
                application.viewRouter.navigate(to: previewingVC.vc, from: self)
            }
        } else {
            presentAlert(alert)
        }
    }

    // MARK: - Menu actions
    /// Returns a UIAction that presents a `UIActivityViewController` for sharing the URL
    /// (or title and body, if no URL) of the provided alert.
    func shareAlertAction(_ alert: TransitAlertDataListViewModel) -> UIAction {
        let activityItems = viewModel.shareActivityItems(for: alert)

        return UIAction(title: Strings.share, image: Icons.share) { [weak self] _ in
            guard let self else { return }
            let vc = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
            // iPad support: without an anchored popover, presenting a share
            // sheet on iPad throws at runtime.
            if let popover = vc.popoverPresentationController {
                popover.sourceView = self.view
                popover.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            self.present(vc, animated: true, completion: nil)
        }
    }

    // MARK: - List data

    func items(for listView: OBAListView) -> [OBAListViewSection] {
        return listSections(agencyAlerts: viewModel.alerts)
    }

    func emptyData(for listView: OBAListView) -> OBAListView.EmptyData? {
        let regionName = application.currentRegion?.name
        // "No Alerts" would be a claim the app can't make when it couldn't ask.
        let title = viewModel.loadFailed ? ErrorReport.Subject.serviceAlerts.title : Strings.emptyAlertTitle
        return .standard(.init(title: title, body: regionName))
    }
}
