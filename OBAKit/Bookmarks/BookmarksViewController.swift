//
//  BookmarksViewController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import SwiftUI
import OBAKitCore
import WidgetKit
import ActivityKit

/// Hosting shell for the SwiftUI Bookmarks tab. Owns UIKit-side chrome (the
/// Edit bar button and Sort menu), the Live Activity lifecycle, and the modals
/// the tab presents (bookmark editor, manage bookmarks/groups). Everything
/// that leaves the list — row taps, edit/delete/track actions, pull-to-refresh
/// completion feedback — routes here through `BookmarksNavigationHandler`, so
/// the SwiftUI layer stays router-free and holds no `Application` reference.
class BookmarksViewController: UIHostingController<BookmarksRootView>,
    AppContext,
    BookmarkEditorDelegate,
    ManageBookmarksDelegate,
    ModalDelegate {

    let application: Application
    let viewModel: BookmarksViewModel
    private var observationTasks: [Task<Void, Never>] = []

    private lazy var dataLoadFeedbackGenerator = DataLoadFeedbackGenerator(application: application)
    private lazy var bookmarkActions = BookmarkActions(application: application)

    init(application: Application) {
        self.application = application
        self.viewModel = BookmarksViewModel(application: application)

        // Seed with placeholder closures; `self` isn't available until super.init
        // returns, so the real handler (which captures `self`) is installed below.
        super.init(rootView: BookmarksRootView(
            viewModel: viewModel,
            userDefaults: application.userDefaults,
            navigation: Self.placeholderNavigation,
            formatters: application.formatters
        ))

        rootView.navigation = makeNavigationHandler()

        title = Strings.bookmarksTabTitle
        tabBarItem.image = Icons.bookmarksTabIcon
        tabBarItem.selectedImage = Icons.bookmarksSelectedTabIcon
        tabBarItem.accessibilityIdentifier = "tab_bookmarks"

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: OBALoc("bookmarks_controller.groups_button_title", value: "Edit", comment: "Groups button title in Bookmarks controller"), style: .plain, target: self, action: #selector(manageGroups))
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
        for task in observationTasks {
            task.cancel()
        }
    }

    // MARK: - UIViewController

    override func viewDidLoad() {
        super.viewDidLoad()
        rebuildSortMenu(sortByGroup: viewModel.sortByGroup)
        bindViewModel()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.start()

        application.notificationCenter.addObserver(self, selector: #selector(applicationEnteredBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        application.notificationCenter.addObserver(self, selector: #selector(applicationWillEnterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)

        application.notificationCenter.removeObserver(self, name: UIApplication.didEnterBackgroundNotification, object: nil)
        application.notificationCenter.removeObserver(self, name: UIApplication.willEnterForegroundNotification, object: nil)

        viewModel.deactivate()
    }

    // MARK: - Navigation Handler

    /// A no-op handler used only to satisfy the required `rootView` before
    /// `self` is available; replaced immediately with `makeNavigationHandler()`.
    /// The assertions turn a future regression that ships the placeholder
    /// (e.g. an init reorder) into a loud debug-time trap instead of a
    /// Bookmarks tab where taps silently do nothing.
    private static let placeholderNavigation = BookmarksNavigationHandler(
        selectBookmark: { _ in assertionFailure("placeholder navigation handler invoked") },
        editBookmark: { _ in assertionFailure("placeholder navigation handler invoked") },
        deleteBookmark: { _ in assertionFailure("placeholder navigation handler invoked") },
        trackBookmark: { _ in assertionFailure("placeholder navigation handler invoked") },
        togglePin: { _ in assertionFailure("placeholder navigation handler invoked") },
        liveActivitiesEnabled: {
            assertionFailure("placeholder navigation handler invoked")
            return false
        },
        refresh: { assertionFailure("placeholder navigation handler invoked") },
        makeStopPreview: { _ in
            assertionFailure("placeholder navigation handler invoked")
            return AnyView(EmptyView())
        }
    )

    private func makeNavigationHandler() -> BookmarksNavigationHandler {
        BookmarksNavigationHandler(
            selectBookmark: { [weak self] bookmark in
                guard let self else { return }
                self.application.viewRouter.navigateTo(stop: bookmark.stop, from: self, bookmark: bookmark)
                self.bookmarkActions.reportOpen(of: bookmark)
            },
            editBookmark: { [weak self] bookmark in
                guard let self else { return }
                let editor = self.bookmarkActions.makeBookmarkEditor(for: bookmark, delegate: self)
                self.application.viewRouter.present(editor, from: self)
            },
            deleteBookmark: { [weak self] bookmark in
                guard let self else { return }
                self.bookmarkActions.reportDeletion(of: bookmark)
                self.viewModel.deleteBookmark(bookmark)
            },
            trackBookmark: { [weak self] bookmark in
                guard let self else { return }
                let arrivals = self.viewModel.arrivalDepartures(for: bookmark)
                if self.bookmarkActions.startLiveActivity(for: bookmark, arrivalDepartures: arrivals) == .failed {
                    self.showLiveActivityErrorAlert()
                }
            },
            togglePin: { [weak self] bookmark in
                guard let self else { return }
                self.bookmarkActions.togglePin(for: bookmark)
            },
            liveActivitiesEnabled: { ActivityAuthorizationInfo().areActivitiesEnabled },
            refresh: { [weak self] in
                guard let self else { return }
                self.dataLoadFeedbackGenerator.prepare(.success)
                self.dataLoadFeedbackGenerator.prepare(.failed)
                await self.viewModel.refreshAndWait()
                // Haptic confirms the user-pull completed; the 30 s auto-refresh
                // never routes through here, so the device doesn't buzz unprompted.
                // Reflect whether the just-completed batch reported any fetch
                // failure (superseded batches don't count) so a failed pull
                // doesn't buzz success.
                self.dataLoadFeedbackGenerator.dataLoad(self.viewModel.lastRefreshHadError ? .failed : .success)
            },
            makeStopPreview: { [weak self] stopID in
                guard let self else { return AnyView(EmptyView()) }
                return AnyView(
                    StopPagePreview(stopID: stopID, application: self.application)
                        .frame(width: 320, height: 400)
                )
            },
            showAlert: { [weak self] alert in
                guard let self else { return }
                self.application.viewRouter.navigateTo(alert: alert, from: self)
            }
        )
    }

    // MARK: - Sorting

    private func rebuildSortMenu(sortByGroup: Bool) {
        let groupTitle = OBALoc("bookmarks_controller.sort_menu.sort_by_group", value: "Sort by Group", comment: "A menu item that allows the user to sort their bookmarks into groups.")
        let groupSortAction = UIAction(title: groupTitle, image: UIImage(systemName: "folder")) { [weak self] _ in
            self?.viewModel.updateSortType(byGroup: true)
        }

        let distanceTitle = OBALoc("bookmarks_controller.sort_menu.sort_by_distance", value: "Sort by Distance", comment: "A menu item that allows the user to sort their bookmarks by distance from the user.")
        let distanceSortAction = UIAction(title: distanceTitle, image: UIImage(systemName: "location.circle")) { [weak self] _ in
            self?.viewModel.updateSortType(byGroup: false)
        }

        if sortByGroup {
            groupSortAction.state = .on
            distanceSortAction.state = .off
        }
        else {
            groupSortAction.state = .off
            distanceSortAction.state = .on
        }

        let sortMenu = UIMenu(title: Strings.sort, options: .displayInline, children: [groupSortAction, distanceSortAction])
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: Strings.sort, image: UIImage(systemName: "arrow.up.arrow.down.circle"), menu: sortMenu)
    }

    // MARK: - Refresh Widget

    /// Pushes freshly-loaded *arrival times* to the widget. Changes to the
    /// bookmark set itself are handled app-wide by `BookmarkWidgetRefresher`,
    /// which observes the store — this tab is not the only surface that edits
    /// bookmarks, so it must not be the only thing that refreshes the widget.
    func reloadWidget() {
        Logger.info("Reloading the widget")
        BookmarkWidgetRefresher.reloadAllTimelines()
    }

    // MARK: - Live Activity Management

    func updateRunningLiveActivities() {
        BookmarkActions.updateRunningLiveActivities(application: application) { [viewModel] bookmark in
            viewModel.arrivalDepartures(for: bookmark)
        }
    }

    // MARK: - Notifications

    @objc private func applicationEnteredBackground(note: Notification) {
        viewModel.deactivate()
    }

    @objc private func applicationWillEnterForeground() {
        viewModel.start()
    }

    // MARK: - Bookmark Groups

    @objc private func manageGroups() {
        let manageGroupsController = ManageBookmarksAndGroupsViewController(application: application, delegate: self)
        let navigation = UINavigationController(rootViewController: manageGroupsController)
        application.viewRouter.present(navigation, from: self)
    }

    // MARK: - BookmarkEditorDelegate

    func bookmarkEditorCancelled(_ viewController: UIViewController) {
        viewController.dismiss(animated: true, completion: nil)
    }

    func bookmarkEditor(_ viewController: UIViewController, editedBookmark bookmark: Bookmark, isNewBookmark: Bool) {
        viewController.dismiss(animated: true, completion: nil)
        viewModel.rebuildSections()
    }

    // MARK: - ModalDelegate

    func dismissModalController(_ controller: UIViewController) {
        controller.dismiss(animated: true, completion: nil)
    }

    // MARK: - ManageBookmarksDelegate

    func manageBookmarksReloadData(_ controller: ManageBookmarksAndGroupsViewController) {
        viewModel.rebuildSections()
    }
}

// MARK: - ViewModel Binding

private extension BookmarksViewController {
    func bindViewModel() {
        // Per-bookmark fetch completions: the view model has already rebuilt
        // its sections; push the fresh data into any running Live Activities.
        let arrivalUpdates = viewModel.arrivalUpdates()
        observationTasks.append(Task { [weak self] in
            for await _ in arrivalUpdates {
                guard let self, !Task.isCancelled else { break }
                self.updateRunningLiveActivities()
            }
        })

        // Batch-boundary signal: reload the widget timeline once per completed
        // batch rather than once per per-bookmark fetch. (The user-pull haptic
        // lives in the navigation handler's `refresh` closure, which only runs
        // for explicit pulls.)
        observationTasks.append(observeTracking(
            appliesInitial: false,
            track: { [weak self] in self?.viewModel.isLoading },
            apply: { [weak self] isLoading in
                guard let self, isLoading == false else { return }
                self.reloadWidget()
            }
        ))

        // Keep the Sort menu's checkmarks in sync with the preference.
        observationTasks.append(observeTracking(
            appliesInitial: false,
            track: { [weak self] in self?.viewModel.sortByGroup },
            apply: { [weak self] sortByGroup in
                guard let self, let sortByGroup else { return }
                self.rebuildSortMenu(sortByGroup: sortByGroup)
            }
        ))
    }
}

// MARK: - Stop Preview

/// Lazily-built UIKit preview for row long-presses; the stop controller is
/// constructed only when SwiftUI actually presents the context-menu preview.
struct StopPagePreview: UIViewControllerRepresentable {
    let stopID: StopID
    let application: Application

    func makeUIViewController(context: Context) -> UIViewController {
        makeController()
    }

    /// In preview mode, like every other peek. SwiftUI can't commit this preview, so
    /// it stays there. Separate because tests can't build a `Context`.
    func makeController() -> UIViewController {
        let controller = application.viewRouter.makeStopController(stopID: stopID)
        (controller as? Previewable)?.enterPreviewMode()
        return controller
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
