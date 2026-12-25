//
//  WatchNextDepartureWidget.swift
//  OBAWatchWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore
import SwiftUI
import WidgetKit

struct WatchNextDepartureEntry: TimelineEntry {
    let date: Date
    let item: WatchComplicationTimelineItem
}

struct WatchNextDepartureTimelineProvider: TimelineProvider {
    let dataProvider: WatchComplicationDataProvider?

    func placeholder(in context: Context) -> WatchNextDepartureEntry {
        let now = Date()
        return WatchNextDepartureEntry(
            date: now,
            item: WatchComplicationTimelineItem(
                date: now,
                regionName: nil,
                bookmark: WatchBookmark(
                    id: UUID(),
                    name: WatchComplicationDataProvider.WatchComplicationStrings.placeholderStopName,
                    regionIdentifier: 1,
                    stopID: "placeholder",
                    stopName: WatchComplicationDataProvider.WatchComplicationStrings.placeholderStopName,
                    latitude: 0,
                    longitude: 0,
                    isFavorite: true,
                    routeID: "route",
                    routeShortName: "44",
                    tripHeadsign: nil
                ),
                departure: nil
            )
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (WatchNextDepartureEntry) -> Void) {
        if context.isPreview {
            let snapshot = dataProvider?.localSnapshot() ?? .empty()
            let first = snapshot.entries.first ?? WatchComplicationTimelineItem(
                date: .now,
                regionName: nil,
                bookmark: nil,
                departure: nil
            )
            completion(WatchNextDepartureEntry(date: first.date, item: first))
            return
        }

        Task { @MainActor in
            let snapshot = await dataProvider?.loadTimeline() ?? .empty()
            let first = snapshot.entries.first ?? WatchComplicationTimelineItem(
                date: .now,
                regionName: nil,
                bookmark: nil,
                departure: nil
            )
            completion(WatchNextDepartureEntry(date: first.date, item: first))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WatchNextDepartureEntry>) -> Void) {
        Task { @MainActor in
            let snapshot = await dataProvider?.loadTimeline() ?? .empty()
            let entries = snapshot.entries.map { item in
                WatchNextDepartureEntry(date: item.date, item: item)
            }
            completion(Timeline(entries: entries, policy: .after(snapshot.reloadDate)))
        }
    }
}

struct WatchNextDepartureWidget: Widget {
    static let kind = "org.onebusaway.watch.next-departure"

    var body: some WidgetConfiguration {
        let dataProvider = WatchComplicationDataProvider.fromMainBundle()
        let formatters = Formatters(
            locale: Locale.autoupdatingCurrent,
            calendar: Calendar.autoupdatingCurrent,
            themeColors: ThemeColors.shared
        )

        return StaticConfiguration(
            kind: Self.kind,
            provider: WatchNextDepartureTimelineProvider(dataProvider: dataProvider)
        ) { entry in
            WatchComplicationEntryView(entry: entry, formatters: formatters)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName(WatchComplicationDataProvider.WatchComplicationStrings.displayName)
        .description(WatchComplicationDataProvider.WatchComplicationStrings.description)
        .supportedFamilies([
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryInline,
            .accessoryCorner,
        ])
    }
}
