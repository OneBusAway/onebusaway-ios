//
//  ManageBookmarksSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Coordinates state between `ManageGroupsViewModel` and `ManageBookmarksViewModel`
/// for `ManageBookmarksSheetView`.
@MainActor
@Observable
final class ManageBookmarksSheetModel {
    enum Tab: Hashable {
        case groups
        case bookmarks
    }

    /// Open on Bookmarks: deleting or renaming one is the common reason to tap Edit (#481).
    var selectedTab: Tab = .bookmarks

    let groupsViewModel: ManageGroupsViewModel
    let bookmarksViewModel: ManageBookmarksViewModel
    @ObservationIgnored private let onChange: () -> Void
    @ObservationIgnored private let onClose: () -> Void

    init(
        application: Application,
        onChange: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.groupsViewModel = ManageGroupsViewModel(application: application)
        self.bookmarksViewModel = ManageBookmarksViewModel(application: application)
        self.onChange = onChange
        self.onClose = onClose
    }

    /// Syncs pending edits when switching between Groups and Bookmarks.
    func switchTab(to tab: Tab) {
        selectedTab = tab
        switch tab {
        case .groups:
            bookmarksViewModel.restoreEmptyBookmarkNames()
        case .bookmarks:
            // Persist group additions/deletions/renames so the bookmarks
            // list sees the current groups when it reloads its rows.
            groupsViewModel.commit()
            bookmarksViewModel.reloadRows()
        }
    }

    /// Commits pending group edits, restores blank bookmark names, and notifies the caller.
    func commitChanges() {
        groupsViewModel.commit()
        bookmarksViewModel.restoreEmptyBookmarkNames()
        onChange()
    }

    func close() {
        commitChanges()
        onClose()
    }
}

/// Native SwiftUI sheet for reordering/renaming bookmarks and managing groups.
struct ManageBookmarksSheetView: View {
    let application: Application
    let onChange: () -> Void
    let onClose: () -> Void

    @State private var model: ManageBookmarksSheetModel

    init(
        application: Application,
        onChange: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.application = application
        self.onChange = onChange
        self.onClose = onClose
        _model = State(initialValue: ManageBookmarksSheetModel(
            application: application,
            onChange: onChange,
            onClose: onClose
        ))
    }

    var body: some View {
        NavigationStack {
            Group {
                switch model.selectedTab {
                case .groups:
                    ManageGroupsView(viewModel: model.groupsViewModel)
                case .bookmarks:
                    ManageBookmarksView(viewModel: model.bookmarksViewModel)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker(
                        Strings.bookmarks,
                        selection: $model.selectedTab
                    ) {
                        Text(OBALoc(
                            "manage_bookmarks_groups.toggle.groups",
                            value: "Groups",
                            comment: "Segmented control item for Groups"
                        ))
                        .tag(ManageBookmarksSheetModel.Tab.groups)

                        Text(OBALoc(
                            "manage_bookmarks_groups.toggle.bookmarks",
                            value: "Bookmarks",
                            comment: "Segmented control item for bookmarks"
                        ))
                        .tag(ManageBookmarksSheetModel.Tab.bookmarks)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .accessibilityLabel(Text(Strings.bookmarks))
                }

                ToolbarItem(placement: .topBarTrailing) {
                    SheetDismissButton(.close) {
                        model.close()
                    }
                }
            }
        }
        .onChange(of: model.selectedTab) { _, newTab in
            model.switchTab(to: newTab)
        }
        .onDisappear {
            model.commitChanges()
        }
    }
}
