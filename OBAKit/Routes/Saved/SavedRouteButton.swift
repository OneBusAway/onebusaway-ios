//
//  SavedRouteButton.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

/// Saves the route whose page this is on, or deletes it once it's saved.
///
/// Deleting asks nothing first, unlike in the Bookmarks list: a second tap here
/// brings the route back.
struct SavedRouteButton: View {
    let route: Route
    let model: SavedRoutesModel

    /// Speaks the outcome of a tap; defaults to `AccessibilityAnnouncement.post(_:)`.
    var announce: (String) -> Void = { AccessibilityAnnouncement.post($0) }

    var body: some View {
        let isSaved = model.isSaved(route)
        Button(action: toggle) {
            Label(Self.title(isSaved: isSaved), systemImage: isSaved ? "bookmark.fill" : "bookmark")
        }
        .onAppear { model.refresh(with: route) }
    }

    func toggle() {
        guard model.toggle(route) else { return }
        announce(Self.announcement(isSaved: model.isSaved(route)))
    }

    /// What a tap does next.
    static func title(isSaved: Bool) -> String {
        isSaved
            ? OBALoc("bookmarks_controller.delete_bookmark.actionsheet.title", value: "Delete Bookmark", comment: "The title to display to confirm the user's action to delete a bookmark.")
            : Strings.addBookmark
    }

    /// What a tap just did.
    static func announcement(isSaved: Bool) -> String {
        isSaved
            ? OBALoc("stops_controller.created_new_bookmark", value: "Added Bookmark", comment: "Message displayed when a new bookmark is created.")
            : OBALoc("stops_controller.deleted_bookmark", value: "Deleted Bookmark", comment: "Spoken by VoiceOver after the rider deletes a saved route's bookmark from the route's page.")
    }
}
