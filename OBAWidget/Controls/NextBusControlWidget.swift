//
//  NextBusControlWidget.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import OBAKitCore
import SwiftUI
import WidgetKit

/// An iOS 18 Control Center, Lock Screen, and Action button control that automatically
/// follows the rider's first favorited bookmark in the active region and opens its stop.
struct NextBusControlWidget: ControlWidget {
    static let kind = WidgetKinds.primaryBookmarkControl

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: NextBusControlValueProvider()) { value in
            ControlWidgetButton(action: OpenBookmarkControlIntent(bookmarkID: value.bookmarkID)) {
                Label {
                    Text(value.title)
                    Text(value.subtitle)
                } icon: {
                    Image(systemName: value.systemImageName)
                }
            }
            .tint(.accentColor)
        }
        .displayName(LocalizedStringResource("next_bus_control.display_name", defaultValue: "Primary Bookmark", table: "AppIntents", bundle: #bundle))
        .description(LocalizedStringResource("next_bus_control.description", defaultValue: "Automatically follow and open your first favorited bookmark.", table: "AppIntents", bundle: #bundle))
    }
}

struct NextBusControlValueProvider: ControlValueProvider {
    var previewValue: NextBusControlState {
        resolvedState()
    }

    func currentValue() async throws -> NextBusControlState {
        resolvedState()
    }

    private func resolvedState() -> NextBusControlState {
        let state = BookmarkControlStore.storedState()
        return NextBusControlResolver.resolve(
            bookmarks: state.bookmarks,
            groups: state.groups,
            regionIdentifier: state.region?.regionIdentifier,
            emptyTitle: WidgetStrings.controlNextBusEmptyTitle,
            emptySubtitle: WidgetStrings.controlNextBusEmptySubtitle
        )
    }
}
