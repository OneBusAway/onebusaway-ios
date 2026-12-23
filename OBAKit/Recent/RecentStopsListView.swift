//
//  RecentStopsListView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Navigation and external actions emitted by `RecentStopsListView`, fulfilled by
/// `RecentStopsViewController` so the SwiftUI view stays router-free and holds no
/// `Application` reference.
struct RecentStopsNavigationHandler {
    let selectStop: (Stop) -> Void
    let selectAlarm: (RecentStopsViewController.AlarmViewModel) -> Void
    let deleteAlarm: (RecentStopsViewController.AlarmViewModel) -> Void
    let exploreMap: () -> Void
    let makeStopPreview: (StopID) -> AnyView
}

/// The Recent tab: displays active arrival alarms (when present) and recently
/// viewed transit stops, with swipe actions for quick bookmarking and deletion.
struct RecentStopsListView: View {
    @ObservedObject var viewModel: RecentStopsViewModel
    let navigation: RecentStopsNavigationHandler

    /// The alarm rows' bell and chevron. Not `brand`, which is 2.8:1 on white.
    static let alarmAccent = Color.homeAccent

    /// Behind the bookmark swipe action's white label. On `brand` it is 2.8:1.
    static let bookmarkSwipeTint = Color(uiColor: ThemeColors.shared.brandAccent)

    var alarmRows: [RecentStopsViewController.AlarmViewModel] {
        viewModel.alarms.compactMap { alarm in
            RecentStopsViewController.AlarmViewModel(
                withAlarm: alarm,
                onSelect: navigation.selectAlarm,
                onDelete: navigation.deleteAlarm
            )
        }
    }

    var isShowingEmptyState: Bool {
        alarmRows.isEmpty && viewModel.recentStops.isEmpty
    }

    var stopsSectionTitle: String? {
        alarmRows.isEmpty ? nil : Strings.recentStops
    }

    var body: some View {
        Group {
            if isShowingEmptyState {
                emptyStateView
            } else {
                list
            }
        }
        .recentStopBookmarkPrompts(viewModel: viewModel)
    }

    // MARK: - List

    private var list: some View {
        List {
            if !alarmRows.isEmpty {
                Section {
                    ForEach(alarmRows, id: \.id) { alarmRow in
                        alarmRowView(alarmRow)
                    }
                } header: {
                    Text(HomeAlarmsSectionModel.title)
                }
                .textCase(nil)
            }

            if !viewModel.recentStops.isEmpty {
                if let title = stopsSectionTitle {
                    Section {
                        recentStopRows
                    } header: {
                        Text(title)
                    }
                    .textCase(nil)
                } else {
                    Section {
                        recentStopRows
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private var recentStopRows: some View {
        ForEach(viewModel.recentStops, id: \.id) { stop in
            stopRowView(stop)
        }
    }

    // MARK: - Rows

    private func alarmRowView(_ alarmRow: RecentStopsViewController.AlarmViewModel) -> some View {
        Button {
            navigation.selectAlarm(alarmRow)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "bell.fill")
                    .foregroundStyle(Self.alarmAccent)
                    .accessibilityHidden(true)

                Text(alarmRow.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)

                Spacer()

                Image(systemName: "chevron.forward")
                    .font(.footnote)
                    .fontWeight(.semibold)
                    .foregroundStyle(Self.alarmAccent)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // No full swipe: deleting an alarm can't be undone.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(Strings.delete, role: .destructive) {
                navigation.deleteAlarm(alarmRow)
            }
        }
    }

    private func stopRowView(_ stop: Stop) -> some View {
        let isBookmarked = viewModel.isBookmarked(stop)

        return HomeStopRow(stop: stop) {
            navigation.selectStop(stop)
        }
        .recentStopSwipeActions(for: stop, viewModel: viewModel)
        .contextMenu {
            Button {
                viewModel.toggleBookmark(for: stop)
            } label: {
                RecentStopBookmarkLabel(isBookmarked: isBookmarked)
            }

            Button(role: .destructive) {
                viewModel.delete(recentStop: stop)
            } label: {
                Label(Strings.delete, systemImage: "trash")
            }
        } preview: {
            navigation.makeStopPreview(stop.id)
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        EmptyStateView(
            title: OBALoc(
                "recent_stops.empty_set.title",
                value: "No Recent Stops",
                comment: "Title for the empty set indicator on the Recent Stops controller."
            ),
            description: OBALoc(
                "recent_stops.empty_set.body",
                value: "Transit stops that you view in the app will appear here.",
                comment: "Body for the empty set indicator on the Recent Stops controller."
            ),
            systemImage: "clock"
        ) {
            Button {
                navigation.exploreMap()
            } label: {
                Label(
                    OBALoc(
                        "recent_stops.empty_set.button",
                        value: "Find Stops on Maps",
                        comment: "The button title for taking the user to the map view to find stops."
                    ),
                    systemImage: "map"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(uiColor: ThemeColors.shared.brandAccent))
        }
    }
}

// MARK: - Shared Recent Stop Actions

/// Label for adding or removing a quick stop bookmark, shared by swipe actions
/// and row context menus.
struct RecentStopBookmarkLabel: View {
    let isBookmarked: Bool

    var body: some View {
        if isBookmarked {
            Label(
                OBALoc(
                    "bookmarks_controller.delete_bookmark.actionsheet.title",
                    value: "Delete Bookmark",
                    comment: "The title to display to confirm the user's action to delete a bookmark."
                ),
                systemImage: "bookmark.slash"
            )
        } else {
            Label(Strings.bookmark, systemImage: "bookmark")
        }
    }
}

extension View {
    /// Leading quick-bookmark toggle and trailing destructive delete swipe
    /// actions shared by `RecentStopsListView` and `RecentStopsSheetView`.
    func recentStopSwipeActions(for stop: Stop, viewModel: RecentStopsViewModel) -> some View {
        let isBookmarked = viewModel.isBookmarked(stop)

        return self
            .swipeActions(edge: .leading, allowsFullSwipe: !isBookmarked) {
                Button {
                    viewModel.toggleBookmark(for: stop)
                } label: {
                    RecentStopBookmarkLabel(isBookmarked: isBookmarked)
                }
                .tint(isBookmarked ? .orange : RecentStopsListView.bookmarkSwipeTint)
            }
            .swipeActions(edge: .trailing) {
                Button(Strings.delete, role: .destructive) {
                    viewModel.delete(recentStop: stop)
                }
            }
    }

    /// Presents the confirmation dialog when quick-unbookmarking a stop and
    /// the fallback alert when a stop has multiple whole-stop bookmarks.
    func recentStopBookmarkPrompts(viewModel: RecentStopsViewModel) -> some View {
        let isShowingMultipleAlert = Binding(
            get: { viewModel.isShowingMultipleBookmarksAlert },
            set: { viewModel.isShowingMultipleBookmarksAlert = $0 }
        )
        let isConfirmingDeletion = Binding(
            get: { viewModel.pendingBookmarkDeletion != nil },
            set: { if !$0 { viewModel.cancelBookmarkDeletion() } }
        )

        return self
            .alert(
                OBALoc(
                    "recent_stops.multiple_bookmarks.title",
                    value: "Multiple Bookmarks",
                    comment: "Alert title shown when quick-unbookmarking a stop that has more than one stop bookmark."
                ),
                isPresented: isShowingMultipleAlert
            ) {
                Button(Strings.ok, role: .cancel) { }
            } message: {
                Text(OBALoc(
                    "recent_stops.multiple_bookmarks.body",
                    value: "This stop has multiple bookmarks. Use the Bookmarks tab to manage them.",
                    comment: "Alert message directing the user to the Bookmarks tab when a stop has multiple bookmarks."
                ))
            }
            .confirmationDialog(
                OBALoc(
                    "bookmarks_controller.delete_bookmark.actionsheet.title",
                    value: "Delete Bookmark",
                    comment: "The title to display to confirm the user's action to delete a bookmark."
                ),
                isPresented: isConfirmingDeletion,
                titleVisibility: .visible
            ) {
                Button(Strings.delete, role: .destructive) {
                    viewModel.confirmBookmarkDeletion()
                }
                Button(Strings.cancel, role: .cancel) {
                    viewModel.cancelBookmarkDeletion()
                }
            }
    }
}
