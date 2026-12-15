//
//  OBAWidget.swift
//  OBAWidget
//
//  Created by Manu on 2024-10-15.
//

import Foundation
import WidgetKit
import SwiftUI
import OBAKitCore

struct OBAWidget: Widget {
    let kind: String = WidgetKinds.bookmarksWidget

    var body: some WidgetConfiguration {
        // WidgetDataProvider.shared is main-actor-isolated; Widget.body is
        // evaluated on the main actor, so resolve it here instead of in a
        // stored property (whose default value would be nonisolated).
        let dataProvider = WidgetDataProvider.shared
        return AppIntentConfiguration(
            kind: kind,
            provider: BookmarkTimelineProvider(dataProvider: dataProvider)
        ) { entry in
            OBAWidgetEntryView(entry: entry, formatters: dataProvider.formatters)
                .containerBackground(.fill.quaternary, for: .widget)
        }
        .configurationDisplayName(WidgetStrings.galleryDisplayName)
        .description(WidgetStrings.galleryDescription)
        // Lock Screen and StandBy accessory families (.accessoryRectangular,
        // .accessoryCircular, .accessoryInline) are hosted by `NextDepartureWidget`
        // over the shared `BookmarkTimelineProvider` so the widget gallery stays distinct.
        .supportedFamilies([.systemMedium, .systemLarge])

    }
}

#Preview(as: .systemMedium) {
    OBAWidget()
} timeline: {
    BookmarkEntry(date: .now, bookmarks: [])
    BookmarkEntry(date: .distantFuture, bookmarks: [])
}
