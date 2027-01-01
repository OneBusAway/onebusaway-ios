//
//  BookmarksSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import ActivityKit
import OBAKitCore

/// The Bookmarks index — `AppSheetRoute.bookmarksAll`.
///
/// Renders the same `BookmarksListView` the Bookmarks tab does, so group
/// sections, collapse state, and the row context menu can't drift between the
/// two. Two things differ: the navigation handler — taps stack `.stopDetails`
/// on the sheet coordinator instead of pushing through `viewRouter` — and
/// `Presentation.sheet`, which swaps pull-to-refresh for a toolbar button,
/// since a downward drag here is already the sheet's dismiss gesture.
///
/// Edit opens Manage Bookmarks/Groups, as the tab's Edit button does: the panel
/// has no tab to leave it to.
struct BookmarksSheetView: View {
    let application: Application

    @StateObject private var viewModelOwner: ViewModelOwner<BookmarksViewModel>
    @SheetCoordinatorEnvironment var coordinator: SheetCoordinator<AppSheetRoute>
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isHomeSheetTab) private var isHomeSheetTab
    @Environment(\.isCoveredBySheet) private var isCoveredBySheet
    @Environment(\.isHomeSheetCollapsed) private var isHomeSheetCollapsed

    @State private var editingBookmark: Bookmark?
    @State private var isManaging = false
    @State private var isShowingTrackError = false
    /// Between `onAppear` and `onDisappear`. A home sheet tab that isn't selected
    /// is still in the hierarchy and still sees `isCoveredBySheet` change, but
    /// mustn't start polling when it does.
    @State private var isOnScreen = false

    /// The one rule `onAppear` and both `onChange` handlers start and stop the
    /// poll by; see `HomeTabs.shouldPoll`.
    private var shouldPoll: Bool {
        HomeTabs.shouldPoll(isOnScreen: isOnScreen, isCovered: isCoveredBySheet, isCollapsed: isHomeSheetCollapsed)
    }

    private func updatePolling() {
        guard isOnScreen else { return }
        if shouldPoll { viewModel.start() } else { viewModel.deactivate() }
    }

    /// A refresh the user asked for, as opposed to the 30 s poll `start()`
    /// installs. Deliberately not `viewModel.isLoading`, which the background
    /// poll also raises — a toolbar spinner appearing every 30 seconds on its
    /// own would read as the screen doing something the user didn't ask for.
    @State private var isRefreshing = false

    /// How long the spinner stays up at minimum. A batch served from cache can
    /// finish in a few milliseconds; without a floor the spinner would appear
    /// and vanish inside one or two frames, leaving the user unsure the tap
    /// registered at all.
    private static let minimumSpinnerDuration: Duration = .milliseconds(300)

    private let actions: BookmarkActions
    @StateObject private var feedback: DataLoadFeedbackGenerator

    init(application: Application) {
        self.application = application
        self.actions = BookmarkActions(application: application)
        _feedback = StateObject(wrappedValue: DataLoadFeedbackGenerator(application: application))
        _viewModelOwner = StateObject(wrappedValue: ViewModelOwner(BookmarksViewModel(application: application)))
    }

    private var viewModel: BookmarksViewModel { viewModelOwner.viewModel }

    /// Builds the handler the list is driven by. Static and fully injected so
    /// the wiring is assertable without a `UIHostingController`.
    ///
    /// Presentation stays with the caller: `onEdit` and `onTrackFailure` are how
    /// this view raises its own SwiftUI sheet and alert.
    static func makeNavigationHandler(
        application: Application,
        viewModel: BookmarksViewModel,
        actions: BookmarkActions,
        coordinator: SheetCoordinator<AppSheetRoute>,
        feedback: DataLoadFeedbackGenerator,
        onEdit: @escaping (Bookmark) -> Void,
        onTrackFailure: @escaping () -> Void
    ) -> BookmarksNavigationHandler {
        BookmarksNavigationHandler(
            selectBookmark: { bookmark in
                coordinator.push(.stopDetails(stopID: bookmark.stopID))
                actions.reportOpen(of: bookmark)
            },
            editBookmark: onEdit,
            deleteBookmark: { bookmark in
                actions.reportDeletion(of: bookmark)
                viewModel.deleteBookmark(bookmark)
            },
            trackBookmark: { bookmark in
                let arrivals = viewModel.arrivalDepartures(for: bookmark)
                if actions.startLiveActivity(for: bookmark, arrivalDepartures: arrivals) == .failed {
                    onTrackFailure()
                }
            },
            togglePin: { bookmark in
                actions.togglePin(for: bookmark)
            },
            liveActivitiesEnabled: { ActivityAuthorizationInfo().areActivitiesEnabled },
            refresh: {
                feedback.prepare(.success)
                feedback.prepare(.failed)
                await viewModel.refreshAndWait()
                // Haptic confirms the user-pull completed; the 30 s auto-refresh
                // never routes through here, so the device doesn't buzz unprompted.
                feedback.dataLoad(viewModel.lastRefreshHadError ? .failed : .success)
            },
            makeStopPreview: { stopID in
                AnyView(
                    StopPagePreview(stopID: stopID, application: application)
                        .frame(width: 320, height: 400)
                )
            },
            showAlert: { alert in
                coordinator.push(.transitAlert(alertID: alert.id))
            }
        )
    }

    /// Computed (rebuilt on each body evaluation) to capture current environment and
    /// state values. `coordinator` comes from `@SheetCoordinatorEnvironment` and `editingBookmark`,
    /// `isShowingTrackError` are `@State` — none are available in `init()`, and the
    /// latter two must be written through their projected bindings, which exist only
    /// during body evaluation. Rebuilding the handler's eight closures is cheap (stack
    /// allocation), and `BookmarksListView` stores it as a plain `let` without keying
    /// view identity off it, so per-eval rebuilds are safe and correct.
    private var navigationHandler: BookmarksNavigationHandler {
        Self.makeNavigationHandler(
            application: application,
            viewModel: viewModel,
            actions: actions,
            coordinator: coordinator,
            feedback: feedback,
            onEdit: { editingBookmark = $0 },
            onTrackFailure: { isShowingTrackError = true }
        )
    }

    var body: some View {
        NavigationStack {
            BookmarksListView(
                viewModel: viewModel,
                navigation: navigationHandler,
                presentation: .sheet
            )
                .environment(\.obaFormatters, application.formatters)
                .navigationTitle(Text(Strings.bookmarks))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if !isHomeSheetTab {
                        ToolbarItem(placement: .topBarLeading) {
                            SheetDismissButton(.close) { dismiss() }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(OBALoc("bookmarks_controller.groups_button_title", value: "Edit", comment: "Groups button title in Bookmarks controller")) {
                            isManaging = true
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        refreshButton
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        sortMenu
                    }
                }
        }
        .onAppear {
            isOnScreen = true
            if shouldPoll { viewModel.start() }
        }
        // Stops the 30 s poll when the sheet goes away. The tab does the same on
        // `viewWillDisappear`.
        .onDisappear {
            isOnScreen = false
            viewModel.deactivate()
        }
        // Covered by a stacked sheet it stays in the hierarchy, so `onDisappear`
        // never runs, and the poll stops here. (As a home sheet tab, `TabView`
        // runs `onAppear`/`onDisappear` on each switch.)
        .onChange(of: isCoveredBySheet) { updatePolling() }
        // As a home sheet tab it stays on screen when the sheet collapses, hidden
        // under the search field's room, so the poll stops here too.
        .onChange(of: isHomeSheetCollapsed) { updatePolling() }
        // Fresh arrivals for running Live Activities, as the tab pushes them. The
        // home sheet only loads the bookmarks it previews, so an activity for any
        // other bookmark gets its content from here.
        .task {
            let model = viewModel
            let updates = model.arrivalUpdates()
            for await _ in updates {
                guard !Task.isCancelled else { break }
                BookmarkActions.updateRunningLiveActivities(application: application) { bookmark in
                    model.arrivalDepartures(for: bookmark)
                }
            }
        }
        .onChange(of: coordinator.stackedRoutes.count) { previousCount, count in
            // Rebuild when a sheet stacked above this one closes: the stop page it
            // pushes can add or remove a bookmark, and this view is never removed
            // from the hierarchy while covered, so `onAppear` won't fire again.
            // Without this the list would carry the stale set until the 30 s poll
            // happened to come round.
            guard StackedSheetReturn.wasUncovered(previousDepth: previousCount, depth: count) else { return }
            viewModel.rebuildSections()
        }
        .sheet(item: $editingBookmark) { bookmark in
            BookmarkEditorSheetView(application: application, bookmark: bookmark) {
                editingBookmark = nil
                viewModel.rebuildSections()
            }
        }
        .sheet(isPresented: $isManaging) {
            ManageBookmarksSheetView(
                application: application,
                onChange: { viewModel.rebuildSections() },
                onClose: { isManaging = false }
            )
        }
        // Swiping the editor away doesn't call its delegate, and a reorder saves
        // as it goes, so the list rebuilds however the editor went.
        .onChange(of: isManaging) { _, isManaging in
            if !isManaging { viewModel.rebuildSections() }
        }
        .alert(
            OBALoc("live_activity.error.title", value: "Unable to Start Tracking", comment: "Alert title when Live Activity fails to start"),
            isPresented: $isShowingTrackError
        ) {
            Button(Strings.ok, role: .cancel) { }
        } message: {
            Text(OBALoc("live_activity.error.message", value: "Please check your Live Activities settings in Settings.", comment: "Alert message for Live Activity error. \"Settings\" is the iOS Settings app."))
        }
    }

    /// Replaces pull-to-refresh, which on a sheet competes with the drag-down
    /// dismiss gesture. Drives the same `navigation.refresh()` closure the tab's
    /// pull gesture does, so the fetch and its completion haptic are identical.
    ///
    /// Tapping covers the button with a spinner immediately, held for at least
    /// `minimumSpinnerDuration` so even an instant refresh is visibly
    /// acknowledged. The button is disabled for the duration, so a second tap
    /// can't stack another batch on the first. It stays in place rather than
    /// being swapped out, so VoiceOver focus stays on it and reads "Loading".
    private var refreshButton: some View {
        Button {
            Task {
                isRefreshing = true
                let startedAt = ContinuousClock.now

                await navigationHandler.refresh()

                // Pad out the remainder of the floor, if the fetch beat it.
                let elapsed = ContinuousClock.now - startedAt
                if elapsed < Self.minimumSpinnerDuration {
                    try? await Task.sleep(for: Self.minimumSpinnerDuration - elapsed)
                }

                isRefreshing = false
            }
        } label: {
            Label(Strings.refresh, systemImage: AppSymbol.refresh)
                .opacity(isRefreshing ? 0 : 1)
        }
        .disabled(isRefreshing)
        .overlay {
            if isRefreshing {
                ProgressView()
                    .accessibilityHidden(true)
            }
        }
        .accessibilityValue(isRefreshing ? Strings.loading : "")
    }

    /// Mirrors the tab's `rebuildSortMenu`, including which item is checked.
    private var sortMenu: some View {
        Menu {
            Picker(Strings.sort, selection: sortSelection) {
                Label(
                    OBALoc("bookmarks_controller.sort_menu.sort_by_group", value: "Sort by Group", comment: "A menu item that allows the user to sort their bookmarks into groups."),
                    systemImage: "folder"
                )
                .tag(true)

                Label(
                    OBALoc("bookmarks_controller.sort_menu.sort_by_distance", value: "Sort by Distance", comment: "A menu item that allows the user to sort their bookmarks by distance from the user."),
                    systemImage: "location.circle"
                )
                .tag(false)
            }
            .pickerStyle(.inline)
        } label: {
            Label(Strings.sort, systemImage: "arrow.up.arrow.down.circle")
        }
    }

    private var sortSelection: Binding<Bool> {
        Binding(
            get: { viewModel.sortByGroup },
            set: { viewModel.updateSortType(byGroup: $0) }
        )
    }
}
