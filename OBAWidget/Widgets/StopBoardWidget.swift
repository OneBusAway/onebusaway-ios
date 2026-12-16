//
//  StopBoardWidget.swift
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

/// Configuration intent allowing riders to pin any bookmarked stop to a Lock Screen
/// or StandBy Stop Board accessory widget instance (or follow their top favorite by default).
struct SelectStopBoardBookmarkIntent: WidgetConfigurationIntent {
    static let title = LocalizedStringResource(
        "select_stop_board_bookmark_intent.title",
        defaultValue: "Choose Stop Board Bookmark",
        table: "AppIntents",
        bundle: #bundle
    )
    static let description = IntentDescription(
        LocalizedStringResource(
            "select_stop_board_bookmark_intent.description",
            defaultValue: "Pick which bookmark the Stop Departures Board displays on your Lock Screen or in StandBy.",
            table: "AppIntents",
            bundle: #bundle
        )
    )
    static let isDiscoverable = false

    @Parameter(
        title: LocalizedStringResource(
            "control_bookmark_entity.parameter_title",
            defaultValue: "Bookmark",
            table: "AppIntents",
            bundle: #bundle
        )
    )
    var bookmark: ControlBookmarkEntity?

    init() {}
}

/// Configurable Lock Screen and StandBy accessory widget displaying multi-route departures
/// and offline timetable fallbacks for a rider-selected (or top favorited) bookmark.
struct StopBoardWidget: Widget {
    let kind: String = WidgetKinds.stopBoardWidget

    var body: some WidgetConfiguration {
        let dataProvider = WidgetDataProvider.shared
        return AppIntentConfiguration(
            kind: kind,
            intent: SelectStopBoardBookmarkIntent.self,
            provider: StopBoardTimelineProvider(dataProvider: dataProvider)
        ) { entry in
            StopBoardWidgetView(entry: entry, formatters: dataProvider.formatters)
        }
        .configurationDisplayName(WidgetStrings.stopBoardDisplayName)
        .description(WidgetStrings.stopBoardDescription)
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

#Preview(as: .accessoryRectangular) {
    StopBoardWidget()
} timeline: {
    StopBoardEntry(date: .now, bookmark: nil)
}
