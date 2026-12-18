//
//  RecentStopsViewController.swift
//  OBAKit
//
//  Created by Aaron Brethorst on 5/20/19.
//

import UIKit
import SwiftUI
import Combine
import OBAKitCore

/// Provides an interface to browse recently-viewed information, mostly `Stop`s.
public class RecentStopsViewController: UIViewController, AppContext {

    let application: Application

    let viewModel: RecentStopsViewModel
    private(set) var hostingController: UIHostingController<RecentStopsListView>?
    private var cancellables = Set<AnyCancellable>()
    private(set) var alarmNavigationTask: Task<Void, Never>?
    private var alarmNavigationGeneration: UInt64 = 0

    // MARK: - Init

    public init(application: Application) {
        self.application = application
        self.viewModel = RecentStopsViewModel(application: application)

        super.init(nibName: nil, bundle: nil)

        title = Strings.recentTabTitle
        tabBarItem.image = Icons.recentTabIcon
        tabBarItem.selectedImage = Icons.recentSelectedTabIcon
        tabBarItem.accessibilityIdentifier = "tab_recent"
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - UIViewController

    public override func viewDidLoad() {
        super.viewDidLoad()

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: OBALoc("recent_stops.delete_all", value: "Delete All", comment: "A button that deletes all of the recent stops in the app."),
            style: .plain,
            target: self,
            action: #selector(deleteAll)
        )

        view.backgroundColor = ThemeColors.shared.systemBackground

        let listView = RecentStopsListView(
            viewModel: viewModel,
            navigation: makeNavigationHandler()
        )
        let hostingController = UIHostingController(rootView: listView)
        addChild(hostingController)
        view.addSubview(hostingController.view)
        hostingController.view.pinToSuperview(.edges)
        hostingController.didMove(toParent: self)
        self.hostingController = hostingController

        updateDeleteAllButtonState()
        bindViewModel()
    }

    private func bindViewModel() {
        viewModel.$recentStops
            .sink { [weak self] stops in
                self?.navigationItem.rightBarButtonItem?.isEnabled = !stops.isEmpty
            }
            .store(in: &cancellables)
    }

    private func updateDeleteAllButtonState() {
        navigationItem.rightBarButtonItem?.isEnabled = !viewModel.recentStops.isEmpty
    }

    isolated deinit {
        alarmNavigationTask?.cancel()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        cancelAlarmNavigation()
    }

    func cancelAlarmNavigation() {
        alarmNavigationGeneration &+= 1
        let hadTask = alarmNavigationTask != nil
        alarmNavigationTask?.cancel()
        alarmNavigationTask = nil
        if hadTask {
            LoadingOverlayPresenter.dismiss()
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        viewModel.loadData()
        updateDeleteAllButtonState()
    }

    // MARK: - Navigation Handler

    func makeNavigationHandler() -> RecentStopsNavigationHandler {
        RecentStopsNavigationHandler(
            selectStop: { [weak self] stop in
                guard let self else { return }
                self.application.viewRouter.navigateTo(stopID: stop.id, from: self)
            },
            selectAlarm: { [weak self] alarmViewModel in
                self?.onSelectAlarm(alarmViewModel)
            },
            deleteAlarm: { [weak self] alarmViewModel in
                self?.onDeleteAlarm(alarmViewModel)
            },
            exploreMap: { [weak self] in
                guard let self else { return }
                self.application.viewRouter.rootNavigateTo(page: .map, from: self)
            },
            makeStopPreview: { [weak self] stopID in
                guard let self else { return AnyView(EmptyView()) }
                return AnyView(
                    StopPagePreview(stopID: stopID, application: self.application)
                        .frame(width: 320, height: 400)
                )
            }
        )
    }

    // MARK: - Actions

    @objc func deleteAll() {
        let title = OBALoc("recent_stops.confirmation_alert.title", value: "Are you sure you want to delete all of your recent stops?", comment: "Title for a confirmation alert displayed before the user deletes all of their recent stops.")

        let alertController = UIAlertController.deletionAlert(title: title) { [weak self] _ in
            self?.viewModel.deleteAllRecentStops()
            self?.updateDeleteAllButtonState()
        }

        present(alertController, animated: true, completion: nil)
    }

    func onSelectAlarm(_ viewModel: AlarmViewModel) {
        cancelAlarmNavigation()
        alarmNavigationTask = Task(priority: .userInitiated) { [weak self] in
            await self?.showDeepLink(deepLink: viewModel.deepLink)
        }
    }

    func showDeepLink(deepLink: ArrivalDepartureDeepLink) async {
        guard !Task.isCancelled else { return }
        guard self.application.currentRegion?.regionIdentifier == deepLink.regionID else {
            let activeRegion = (self.application.currentRegion?.regionIdentifier).map(String.init) ?? "none"
            Logger.warn("Dropping alarm deep link for trip \(deepLink.tripID) in region \(deepLink.regionID) because active region is \(activeRegion).")
            let message = OBALoc(
                "recent_stops.alarm_in_other_region",
                value: "This alarm is in a different region than the one you're using, so it can't be opened.",
                comment: "Shown when the rider taps a recent alarm that belongs to a transit region other than the currently selected one."
            )
            await self.application.displayError(UnstructuredError(message))
            return
        }
        guard let apiService = self.application.apiService else { return }

        alarmNavigationGeneration &+= 1
        let generation = alarmNavigationGeneration

        let loadingToken = LoadingOverlayPresenter.show()

        defer {
            if self.alarmNavigationGeneration == generation {
                LoadingOverlayPresenter.dismiss(token: loadingToken)
            }
        }

        do {
            let response = try await apiService.getTripArrivalDepartureAtStop(deepLink: deepLink)
            guard !Task.isCancelled,
                  self.alarmNavigationGeneration == generation,
                  self.application.currentRegion?.regionIdentifier == deepLink.regionID else {
                return
            }

            self.application.viewRouter.navigateTo(
                arrivalDeparture: response.entry,
                from: self,
                destinationStopID: deepLink.destinationStopID
            )
        } catch is CancellationError {
            return
        } catch let error where error.isCancellation || Task.isCancelled || self.alarmNavigationGeneration != generation || self.application.currentRegion?.regionIdentifier != deepLink.regionID {
            return
        } catch {
            await self.application.displayError(error)
        }
    }

    /// The delete runs on the server first; tests await the returned task.
    @discardableResult
    func onDeleteAlarm(_ alarmViewModel: AlarmViewModel) -> Task<Void, Never> {
        viewModel.delete(alarm: alarmViewModel.alarm)
    }
}
