//
//  BookmarkProvider.swift
//  OBAWidget
//
//  Created by Manu on 2024-10-14.
//

import Foundation
import OBAKitCore
import WidgetKit

/// Timeline provider for generating widget updates based on bookmark data.
struct BookmarkTimelineProvider: AppIntentTimelineProvider {

    let dataProvider: WidgetDataProvider

    // MARK: Placeholder
    func placeholder(in context: Context) -> BookmarkEntry {
        BookmarkEntry(date: .now, bookmarks: [])
    }

    // MARK: Snapshot
    /// Also draws the widget gallery's preview. WidgetKit wants that fast, so the
    /// gallery gets the rider's own bookmarks from local data, with no fetch.
    func snapshot(for configuration: ConfigurationAppIntent, in context: Context) async -> BookmarkEntry {
        let now = Date()
        let content = context.isPreview
            ? dataProvider.localContent(for: context.family, groupID: configuration.groupID)
            : await dataProvider.load(for: context.family, groupID: configuration.groupID)
        let relevance = Self.timelineRelevance(
            departures: content.departures,
            scheduledDepartures: content.scheduledDepartures,
            at: now
        )
        return BookmarkEntry(
            date: now,
            bookmarks: content.bookmarks,
            departures: content.departures,
            fetchedAt: content.fetchedAt,
            scheduledDepartures: content.scheduledDepartures,
            savedAt: content.savedAt,
            currentPage: content.currentPage,
            totalPages: content.totalPages,
            relevance: relevance,
            groupID: configuration.groupID,
            isMissingGroup: content.isMissingGroup
        )
    }

    // MARK: Actual Timelines
    /// One fetch, several entries, one slow reload.
    ///
    /// `WidgetTimelinePlanner` puts an entry at each departure boundary, so the
    /// widget drops a bus as it leaves without asking for a reload, and sets the
    /// reload 30 minutes out (60 when nothing is coming). Never reload on the
    /// next departure: WidgetKit budgets 40–70 reloads a day.
    ///
    /// The small widget's countdown is drawn as it reads at each entry's date
    /// when the screen is dimmed, so `CountdownTimelinePlanner` gives it an
    /// entry every time that changes, on the same reload interval.
    func timeline(for configuration: ConfigurationAppIntent, in context: Context) async -> Timeline<BookmarkEntry> {
        let content = await dataProvider.load(for: context.family, groupID: configuration.groupID)
        let now = Date()
        let isAccessory = BookmarkEntry.isAccessoryFamily(context.family)

        // Offline, timetable departures count too once a bookmark's saved arrivals pass,
        // so each one drops off the widget as it leaves without hiding or boosting saved rows.
        let departureDates = isAccessory
            ? WidgetTimelinePlanner.plannedBoardableDepartureDates(
                departures: content.departures,
                scheduledDepartures: content.scheduledDepartures,
                after: now
            )
            : WidgetTimelinePlanner.plannedDepartureDates(
                departures: content.departures,
                scheduledDepartures: content.scheduledDepartures,
                after: now
            )

        let plan: WidgetTimelinePlanner.Plan
        if isAccessory {
            plan = WidgetTimelinePlanner.singleBookmarkComplication().plan(departureDates: departureDates, now: now)
        } else if context.family == .systemSmall {
            plan = CountdownTimelinePlanner().plan(departureDates: departureDates, now: now)
        } else {
            plan = WidgetTimelinePlanner().plan(departureDates: departureDates, now: now)
        }

        let entries = plan.entryDates.map { date in
            let visibleDepartures = content.departures.mapValues { departures in
                isAccessory
                    ? WidgetTimelinePlanner.boardableDepartures(departures, visibleAt: date)
                    : WidgetTimelinePlanner.departures(departures, visibleAt: date)
            }
            let relevance = Self.timelineRelevance(
                departures: visibleDepartures,
                scheduledDepartures: content.scheduledDepartures,
                at: date
            )
            return BookmarkEntry(
                date: date,
                bookmarks: content.bookmarks,
                // `mapValues` keeps a fetched-but-now-empty bookmark present
                // (as `[]`), so it reads "no departures", not "no data".
                departures: visibleDepartures,
                fetchedAt: content.fetchedAt,
                scheduledDepartures: content.scheduledDepartures,
                savedAt: content.savedAt,
                currentPage: content.currentPage,
                totalPages: content.totalPages,
                relevance: relevance,
                groupID: configuration.groupID,
                isMissingGroup: content.isMissingGroup
            )
        }

        return Timeline(entries: entries, policy: .after(plan.reloadDate))
    }

    private static func timelineRelevance(
        departures: [UUID: [ArrivalDeparture]],
        scheduledDepartures: [UUID: [ScheduledDeparture]],
        at entryDate: Date
    ) -> TimelineEntryRelevance {
        let relevance = WidgetTimelinePlanner.relevance(
            departures: departures,
            scheduledDepartures: scheduledDepartures,
            at: entryDate
        )
        return TimelineEntryRelevance(score: relevance.score, duration: relevance.duration)
    }
}
