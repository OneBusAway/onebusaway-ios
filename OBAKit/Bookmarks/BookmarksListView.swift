//
//  BookmarksListView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Everything that navigates away from — or presents a modal over — the
/// Bookmarks tab, implemented by the hosting `BookmarksViewController` so the
/// SwiftUI layer stays router-free and holds no `Application` reference.
struct BookmarksNavigationHandler {
    /// Pushes the stop page for a tapped bookmark, carrying bookmark context.
    let selectBookmark: (Bookmark) -> Void
    /// Presents the bookmark editor modal (row context menu).
    let editBookmark: (Bookmark) -> Void
    /// Deletes the bookmark, reporting analytics first (row swipe action, or row
    /// context menu, whose nested confirm step has already happened by the time
    /// this runs).
    let deleteBookmark: (Bookmark) -> Void
    /// Starts a Live Activity tracking the bookmark on the Lock Screen.
    let trackBookmark: (Bookmark) -> Void
    /// Pins or unpins the bookmark (row context menu). Pinning affects the home
    /// sheet's bookmarks section only; this tab's ordering is unchanged.
    let togglePin: (Bookmark) -> Void
    /// Whether the system allows starting Live Activities; gates the Track item.
    let liveActivitiesEnabled: () -> Bool
    /// Drives pull-to-refresh: kicks off a batch, returns when it completes,
    /// and fires the completion haptic.
    let refresh: () async -> Void
    /// Lazily builds the row long-press stop-page preview.
    let makeStopPreview: (StopID) -> AnyView
    /// Opens a service alert from a row's alert line, context menu or
    /// VoiceOver actions.
    var showAlert: (AgencyAlert) -> Void = { _ in }
}

/// Thin hosting wrapper for `BookmarksListView`, mirroring `StopPageRootView`:
/// applies `.defaultAppStorage` for parity with the Stop page (no `@AppStorage`
/// consumers here yet) and injects the app's shared `Formatters`.
struct BookmarksRootView: View {
    let viewModel: BookmarksViewModel
    let userDefaults: UserDefaults
    /// Mutable so the hosting controller can install the real handler after
    /// `super.init` (closures capturing the controller can't exist before it).
    var navigation: BookmarksNavigationHandler
    let formatters: Formatters

    var body: some View {
        BookmarksListView(viewModel: viewModel, navigation: navigation)
            .defaultAppStorage(userDefaults)
            .environment(\.obaFormatters, formatters)
    }
}

/// The Bookmarks tab: collapsible group sections of trip-bookmark cards and
/// whole-stop bookmark rows, then the rider's saved routes.
struct BookmarksListView: View {
    @ObservedObject var viewModel: BookmarksViewModel
    let navigation: BookmarksNavigationHandler

    /// Where this list is being shown. The two surfaces differ in chrome, not
    /// in content: one parameter rather than a flag per difference, so the
    /// call site says which screen it is and the differences stay listed
    /// together in `list` below.
    enum Presentation {
        /// The Bookmarks tab: a full-screen plain list with pull-to-refresh.
        case tab

        /// The home sheet's Bookmarks index: inset-grouped cards matching the
        /// Nearby and Recent index sheets, and no pull-to-refresh — a downward
        /// drag there is the sheet's own dismiss gesture, so refreshing is a
        /// toolbar button driving the same `navigation.refresh()`.
        case sheet
    }

    var presentation: Presentation = .tab

    var body: some View {
        if viewModel.sections.isEmpty && viewModel.savedRoutes.routes.isEmpty {
            let empty = viewModel.emptyState
            EmptyStateView(title: empty.title, description: empty.body, systemImage: "bookmark")
        } else {
            list
        }
    }

    /// Branches rather than applying the modifiers conditionally: an installed
    /// `.refreshable` shows the pull spinner whether or not its body does
    /// anything, and `listStyle` has no "leave it alone" value. `presentation`
    /// is fixed per call site, so the branch doesn't churn view identity.
    @ViewBuilder
    private var list: some View {
        switch presentation {
        case .tab:
            baseList
                .listStyle(.plain)
                .refreshable {
                    await navigation.refresh()
                }
        case .sheet:
            baseList
                // The same chrome the Nearby and Recent index sheets wear, so
                // all three read as one family. Pairs with
                // `SheetBackground.grouped` on the enclosing sheet.
                .searchListChrome()
                // Grouped styles uppercase section headers by default, which
                // would shout the user's own group names back at them.
                .textCase(nil)
        }
    }

    private var baseList: some View {
        List {
            ForEach(viewModel.sections) { section in
                Section {
                    if !viewModel.isCollapsed(section) {
                        ForEach(section.rows) { row in
                            bookmarkRow(row)
                        }
                    }
                } header: {
                    if let title = section.title {
                        sectionHeader(id: section.id, title: title, collapsed: viewModel.isCollapsed(section))
                    }
                }
            }

            if !viewModel.savedRoutes.routes.isEmpty {
                let id = BookmarksViewModel.savedRoutesSectionID
                let collapsed = viewModel.isCollapsed(sectionID: id)
                Section {
                    if !collapsed {
                        SavedRouteRows(model: viewModel.savedRoutes, departures: viewModel.savedRouteDepartures)
                    }
                } header: {
                    sectionHeader(id: id, title: SavedRouteRows.sectionTitle, collapsed: collapsed)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: viewModel.collapsedSectionIDs)
    }

    // MARK: - Section Header

    private func sectionHeader(id: String, title: String, collapsed: Bool) -> some View {
        Button {
            withAnimation {
                viewModel.toggleSectionCollapsed(id)
            }
        } label: {
            HStack {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(collapsed
            ? OBALoc("stop_page.grouped.a11y_collapsed", value: "collapsed", comment: "VoiceOver value of a collapsible header or grouped route card whose contents are hidden.")
            : OBALoc("stop_page.grouped.a11y_expanded", value: "expanded", comment: "VoiceOver value of a collapsible header or grouped route card whose contents are showing."))
    }

    // MARK: - Rows

    private func bookmarkRow(_ row: BookmarkRowViewModel) -> some View {
        Group {
            if row.isTripBookmark {
                BookmarkCardView(row: row, onSelectAlert: navigation.showAlert)
            } else {
                StopBookmarkRow(row: row, onSelectAlert: navigation.showAlert)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            navigation.selectBookmark(row.bookmark)
        }
        // Both row views announce `.isButton`, but `.onTapGesture` is invisible
        // to assistive tech — without a default action VoiceOver says "button"
        // and activating does nothing. Same contract as `DepartureRowView`.
        .accessibilityAction {
            navigation.selectBookmark(row.bookmark)
        }
        // No full swipe: deleting a bookmark can't be undone, so a stray
        // swipe while scrolling shouldn't be enough to lose one.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(Strings.delete, role: .destructive) {
                navigation.deleteBookmark(row.bookmark)
            }
        }
        .contextMenu {
            contextMenuItems(for: row)
        } preview: {
            navigation.makeStopPreview(row.stopID)
        }
    }

    @ViewBuilder
    private func contextMenuItems(for row: BookmarkRowViewModel) -> some View {
        if !row.serviceAlerts.isEmpty {
            Section {
                ServiceAlertMenuItems(alerts: row.serviceAlerts, onSelect: navigation.showAlert)
            }
        }

        // Track is gated on isTripBookmark and loaded arrival data in addition
        // to the system setting — the legacy menu offered it on stop bookmarks
        // and still-loading rows too, where starting an activity always failed
        // for lack of a trip's arrival data.
        if row.isTripBookmark && !row.arrivalDepartures.isEmpty && navigation.liveActivitiesEnabled() {
            Button {
                navigation.trackBookmark(row.bookmark)
            } label: {
                Label(
                    OBALoc("bookmarks_controller.context_menu.track_live_activity", value: "Track on Lock Screen", comment: "Action to start a Live Activity, which follows the next arrival for a specific bookmark on the Lock Screen"),
                    systemImage: Icons.liveActivitySymbolName
                )
            }
        }

        BookmarkPinButton(isPinned: row.isPinned) {
            navigation.togglePin(row.bookmark)
        }

        Button {
            navigation.editBookmark(row.bookmark)
        } label: {
            Label(Strings.edit, systemImage: "square.and.pencil")
        }

        // Nested menu reproduces the legacy delete → confirm two-step.
        Menu {
            Button(role: .destructive) {
                navigation.deleteBookmark(row.bookmark)
            } label: {
                Label(Strings.confirmDelete, systemImage: "trash.fill")
            }
        } label: {
            Label(
                OBALoc("bookmarks_controller.delete_bookmark.actionsheet.title", value: "Delete Bookmark", comment: "The title to display to confirm the user's action to delete a bookmark."),
                systemImage: "trash.fill"
            )
        }
    }
}
