//
//  BookmarkEditorSheetView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// Native SwiftUI sheet for creating or editing a bookmark from the Bookmarks sheet.
///
/// Wraps `EditBookmarkView` in a `NavigationStack` with native Cancel and Save
/// toolbar items and save-time validation alerts.
struct BookmarkEditorSheetView: View {
    let application: Application
    let bookmark: Bookmark
    let onFinish: () -> Void

    @State private var viewModel: EditBookmarkViewModel
    @State private var alertKind: AlertKind?

    init(application: Application, bookmark: Bookmark, onFinish: @escaping () -> Void) {
        self.application = application
        self.bookmark = bookmark
        self.onFinish = onFinish
        _viewModel = State(initialValue: EditBookmarkViewModel(
            application: application,
            source: .stop(bookmark.stop),
            bookmark: bookmark
        ))
    }

    private var navigationTitle: String {
        if viewModel.isAddMode {
            return Strings.addBookmark
        }
        return OBALoc(
            "edit_bookmark_controller.title_edit",
            value: "Edit Bookmark",
            comment: "Title for the Edit Bookmark controller in edit mode"
        )
    }

    var body: some View {
        NavigationStack {
            EditBookmarkView(viewModel: viewModel)
                .navigationTitle(Text(navigationTitle))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        SheetDismissButton(.cancel) {
                            onFinish()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        saveButton
                    }
                }
        }
        .alert(
            alertKind?.title ?? "",
            isPresented: Binding(
                get: { alertKind != nil },
                set: { if !$0 { alertKind = nil } }
            ),
            presenting: alertKind
        ) { kind in
            switch kind {
            case .regionUnavailable, .stopUnavailable:
                Button(Strings.ok, role: .cancel) {}
            case .duplicate(let duplicateBookmark):
                Button(Strings.cancel, role: .cancel) {
                    viewModel.resolveDuplicate(.cancelled)
                }
                Button(OBALoc(
                    "edit_bookmark_controller.duplicate_alert.affirmative_button",
                    value: "Create Duplicate",
                    comment: "Indicates that the user wants to create a duplicate bookmark."
                )) {
                    viewModel.resolveDuplicate(.createDuplicate(duplicateBookmark))
                    onFinish()
                }
            }
        } message: { kind in
            Text(kind.message)
        }
    }

    @ViewBuilder
    private var saveButton: some View {
        if #available(iOS 26.0, *) {
            Button(Strings.save, systemImage: "checkmark", action: save)
                .buttonStyle(.borderedProminent)
                .tint(Color(uiColor: ThemeColors.shared.brandAccent))
                .accessibilityLabel(Text(Strings.save))
        } else {
            Button(action: save) {
                Image(systemName: "checkmark")
            }
            .accessibilityLabel(Text(Strings.save))
            .accessibilityShowsLargeContentViewer {
                Image(systemName: "checkmark")
                Text(Strings.save)
            }
        }
    }

    func save() {
        switch viewModel.prepareToSave() {
        case .regionUnavailable:
            alertKind = .regionUnavailable
        case .stopUnavailable:
            alertKind = .stopUnavailable
        case .readyToSaveNew(let bookmark):
            viewModel.persistNew(bookmark)
            onFinish()
        case .readyToSaveExisting(let bookmark):
            viewModel.persistExisting(bookmark)
            onFinish()
        case .duplicateRequiresConfirmation(let bookmark):
            alertKind = .duplicate(bookmark)
        }
    }
}

private enum AlertKind: Identifiable {
    case regionUnavailable
    case stopUnavailable
    case duplicate(Bookmark)

    var id: String {
        switch self {
        case .regionUnavailable: "regionUnavailable"
        case .stopUnavailable: "stopUnavailable"
        case .duplicate(let bookmark): "duplicate-\(bookmark.id.uuidString)"
        }
    }

    var title: String {
        switch self {
        case .regionUnavailable:
            OBALoc(
                "edit_bookmark_controller.region_error.title",
                value: "Unable to Save",
                comment: "Title of an alert shown when a bookmark cannot be saved because the current region is unavailable."
            )
        case .stopUnavailable:
            OBALoc(
                "edit_bookmark_controller.stop_error.title",
                value: "Unable to Save",
                comment: "Title of an alert shown when a bookmark cannot be saved because the arrival's stop is unavailable."
            )
        case .duplicate:
            OBALoc(
                "edit_bookmark_controller.duplicate_alert.title",
                value: "Duplicate Bookmark",
                comment: "The title of an alert telling the user that they have already bookmarked this thing. Noun form of 'duplicate', not the verb."
            )
        }
    }

    var message: String {
        switch self {
        case .regionUnavailable:
            OBALoc(
                "edit_bookmark_controller.region_error.body",
                value: "The current region is not available. Please try again.",
                comment: "Body of an alert shown when a bookmark cannot be saved because the current region is unavailable."
            )
        case .stopUnavailable:
            OBALoc(
                "edit_bookmark_controller.stop_error.body",
                value: "The stop for this trip is not available. Please try again.",
                comment: "Body of an alert shown when a bookmark cannot be saved because the arrival's stop reference did not resolve."
            )
        case .duplicate:
            OBALoc(
                "edit_bookmark_controller.duplicate_alert.body",
                value: "You already have this bookmarked. Did you mean to create a duplicate?",
                comment: "Body of an alert telling the user they have already bookmarked this thing."
            )
        }
    }
}
