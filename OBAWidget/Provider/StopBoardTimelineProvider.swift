//
//  StopBoardTimelineProvider.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore
import WidgetKit

/// Timeline entry for the configurable Lock Screen Stop Departures Board widget.
struct StopBoardEntry: TimelineEntry {
    let date: Date
    let bookmark: BookmarkSnapshot?
    let departures: [ArrivalDeparture]
    let scheduledDepartures: [ScheduledDeparture]
    let savedAt: Date?
    let hasLoadedDepartures: Bool
    let isMissingSelection: Bool

    init(
        date: Date,
        bookmark: BookmarkSnapshot?,
        departures: [ArrivalDeparture] = [],
        scheduledDepartures: [ScheduledDeparture] = [],
        savedAt: Date? = nil,
        hasLoadedDepartures: Bool = false,
        isMissingSelection: Bool = false
    ) {
        self.date = date
        self.bookmark = bookmark
        self.departures = departures
        self.scheduledDepartures = scheduledDepartures
        self.savedAt = savedAt
        self.hasLoadedDepartures = hasLoadedDepartures
        self.isMissingSelection = isMissingSelection
    }
}

/// Supplies configurable bookmark timeline entries for `StopBoardWidget`, fetching live
/// departures (with offline timetable fallback) for either the user-chosen bookmark or
/// the rider's top favorited bookmark in the active region.
struct StopBoardTimelineProvider: AppIntentTimelineProvider {
    let dataProvider: WidgetDataProvider

    func placeholder(in context: Context) -> StopBoardEntry {
        StopBoardEntry(date: .now, bookmark: nil)
    }

    func snapshot(for configuration: SelectStopBoardBookmarkIntent, in context: Context) async -> StopBoardEntry {
        let now = Date()
        let content = context.isPreview
            ? dataProvider.localStopBoard(bookmarkID: configuration.bookmark?.id)
            : await dataProvider.loadStopBoard(bookmarkID: configuration.bookmark?.id)

        return StopBoardEntry(
            date: now,
            bookmark: content.bookmark,
            departures: WidgetTimelinePlanner.boardableDepartures(content.departures, visibleAt: now),
            scheduledDepartures: content.scheduledDepartures.filter { $0.date > now },
            savedAt: content.savedAt,
            hasLoadedDepartures: content.hasLoadedDepartures,
            isMissingSelection: content.isMissingSelection
        )
    }

    func timeline(for configuration: SelectStopBoardBookmarkIntent, in context: Context) async -> Timeline<StopBoardEntry> {
        let content = await dataProvider.loadStopBoard(bookmarkID: configuration.bookmark?.id)
        let now = Date()

        let departureDates: [Date]
        if let bookmark = content.bookmark {
            departureDates = WidgetTimelinePlanner.plannedBoardableDepartureDates(
                departures: [bookmark.id: content.departures],
                scheduledDepartures: [bookmark.id: content.scheduledDepartures],
                after: now
            )
        } else {
            departureDates = []
        }

        let plan = CountdownTimelinePlanner().plan(departureDates: departureDates, now: now)

        let entries = plan.entryDates.map { date in
            StopBoardEntry(
                date: date,
                bookmark: content.bookmark,
                departures: WidgetTimelinePlanner.boardableDepartures(content.departures, visibleAt: date),
                scheduledDepartures: content.scheduledDepartures.filter { $0.date > date },
                savedAt: content.savedAt,
                hasLoadedDepartures: content.hasLoadedDepartures,
                isMissingSelection: content.isMissingSelection
            )
        }

        return Timeline(entries: entries, policy: .after(plan.reloadDate))
    }
}
