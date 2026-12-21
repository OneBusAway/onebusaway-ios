//
//  AddBookmarkView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The whole stop, and each trip at it, as things to bookmark, for
/// `AddBookmarkViewController`.
struct AddBookmarkView: View {
    let model: AddBookmarkModel

    var body: some View {
        List {
            // Blank while the departures load, as the UIKit list was: the stop
            // row and the trips arrive together.
            if let tripChoices = model.tripChoices {
                Section {
                    row(title: model.stopTitle) {
                        model.selectStop()
                    }
                } header: {
                    Text(OBALoc(
                        "add_bookmark_controller.bookmark_stop_header",
                        value: "Bookmark the Stop",
                        comment: "Text for the table header for bookmarking an entire stop."
                    ))
                }

                Section {
                    if tripChoices.isEmpty {
                        tripUnavailableRow
                    } else {
                        ForEach(tripChoices) { choice in
                            row(title: choice.title) {
                                model.select(choice)
                            }
                        }
                    }
                } header: {
                    Text(OBALoc(
                        "add_bookmark_controller.bookmark_trip_header",
                        value: "Bookmark a Trip",
                        comment: "Text for the table header for bookmarking an individual trip."
                    ))
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - Rows

    private func row(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                // Inside a List button, `.primary` resolves against the tint.
                Text(title)
                    .foregroundStyle(Color(uiColor: .label))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.body.weight(.semibold))
                    .imageScale(.small)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
    }

    private var tripUnavailableRow: some View {
        Label {
            Text(OBALoc(
                "add_bookmark_controller.trip_bookmark_unavailable",
                value: "Route bookmarks are only available when there are upcoming departures for this stop.",
                comment: "Explanatory text shown when route bookmarking is unavailable due to no upcoming departures."
            ))
        } icon: {
            Image(systemName: "info.circle")
                .foregroundStyle(.tint)
        }
    }
}
