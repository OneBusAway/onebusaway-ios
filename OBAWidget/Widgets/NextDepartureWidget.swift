//
//  NextDepartureWidget.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import WidgetKit

/// Lock Screen and StandBy accessory widget displaying the next departure for the
/// rider's primary widget-enabled bookmark across rectangular, circular, and inline families.
struct NextDepartureWidget: Widget {
    let kind: String = WidgetKinds.nextDepartureWidget

    var body: some WidgetConfiguration {
        let dataProvider = WidgetDataProvider.shared
        return AppIntentConfiguration(
            kind: kind,
            provider: BookmarkTimelineProvider(dataProvider: dataProvider)
        ) { entry in
            NextDepartureComplicationView(entry: entry, formatters: dataProvider.formatters)
        }
        .configurationDisplayName(WidgetStrings.nextDepartureDisplayName)
        .description(WidgetStrings.nextDepartureDescription)
        .supportedFamilies([.accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

#Preview(as: .accessoryRectangular) {
    NextDepartureWidget()
} timeline: {
    BookmarkEntry(date: .now, bookmarks: [])
}
