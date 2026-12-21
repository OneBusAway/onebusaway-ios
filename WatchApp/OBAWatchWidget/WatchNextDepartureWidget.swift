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

struct WatchNextDepartureTimelineProvider: AppIntentTimelineProvider {
    typealias Entry = WatchNextDepartureEntry
    typealias Intent = SelectWatchBookmarkIntent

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

    func snapshot(for configuration: SelectWatchBookmarkIntent, in context: Context) async -> WatchNextDepartureEntry {
        let bookmarkID = configuration.bookmark?.id
        if context.isPreview {
            let snapshot = dataProvider?.localSnapshot(bookmarkID: bookmarkID) ?? .empty()
            let first = snapshot.entries.first ?? WatchComplicationTimelineItem(
                date: .now,
                regionName: nil,
                bookmark: nil,
                departure: nil
            )
            return WatchNextDepartureEntry(date: first.date, item: first)
        }

        let snapshot = await dataProvider?.loadTimeline(bookmarkID: bookmarkID) ?? .empty()
        let first = snapshot.entries.first ?? WatchComplicationTimelineItem(
            date: .now,
            regionName: nil,
            bookmark: nil,
            departure: nil
        )
        return WatchNextDepartureEntry(date: first.date, item: first)
    }

    func timeline(for configuration: SelectWatchBookmarkIntent, in context: Context) async -> Timeline<WatchNextDepartureEntry> {
        let snapshot = await dataProvider?.loadTimeline(bookmarkID: configuration.bookmark?.id) ?? .empty()
        let entries = snapshot.entries.map { item in
            WatchNextDepartureEntry(date: item.date, item: item)
        }
        return Timeline(entries: entries, policy: .after(snapshot.reloadDate))
    }

    func recommendations() -> [AppIntentRecommendation<SelectWatchBookmarkIntent>] {
        let bookmarks = dataProvider?.availableBookmarks() ?? []
        // Match WatchComplicationSlotCache.maxSlots so riders can pin up to 16
        // bookmarks without unbounded complication gallery growth.
        return bookmarks.prefix(WatchComplicationSlotCache.maxSlots).map { bookmark in
            AppIntentRecommendation(
                intent: SelectWatchBookmarkIntent(bookmark: WatchBookmarkEntity(bookmark)),
                description: bookmark.name
            )
        }
    }
}

struct WatchNextDepartureWidget: Widget {
    static let kind = "org.onebusaway.watch.next-departure"

    private let dataProvider = WatchComplicationDataProvider.fromMainBundle()

    var body: some WidgetConfiguration {
        let formatters = Formatters(
            locale: Locale.autoupdatingCurrent,
            calendar: Calendar.autoupdatingCurrent,
            themeColors: ThemeColors.shared
        )

        return AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectWatchBookmarkIntent.self,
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
