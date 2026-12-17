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
            ? dataProvider.localContent(for: context.family)
            : await dataProvider.load(for: context.family)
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
            relevance: relevance
        )
    }

    // MARK: Actual Timelines
    /// One fetch, several entries, one slow reload.
    ///
    /// `WidgetTimelinePlanner` puts an entry at each departure boundary, so the
    /// widget drops a bus as it leaves without asking for a reload, and sets the
    /// reload 30 minutes out (60 when nothing is coming). Never reload on the
    /// next departure: WidgetKit budgets 40–70 reloads a day.
    func timeline(for configuration: ConfigurationAppIntent, in context: Context) async -> Timeline<BookmarkEntry> {
        let content = await dataProvider.load(for: context.family)
        let now = Date()

        let plan = WidgetTimelinePlanner().plan(
            // Offline, timetable departures count too, so each one drops off
            // the widget as it leaves.
            departureDates: content.departures.values.flatMap { $0.map(\.arrivalDepartureDate) }
                + content.scheduledDepartures.values.flatMap { $0.map(\.date) },
            now: now
        )

        let entries = plan.entryDates.map { date in
            let visibleDepartures = content.departures.mapValues { departures in
                WidgetTimelinePlanner.departures(departures, visibleAt: date)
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
                relevance: relevance
            )
        }

        return Timeline(entries: entries, policy: .after(plan.reloadDate))
    }

    private static func timelineRelevance(
        departures: [UUID: [ArrivalDeparture]],
        scheduledDepartures: [UUID: [ScheduledDeparture]],
        at entryDate: Date
    ) -> TimelineEntryRelevance {
        let departureDates = departures.values.flatMap { $0.map(\.arrivalDepartureDate) }
            + scheduledDepartures.values.flatMap { $0.map(\.date) }
        let relevance = WidgetTimelinePlanner.relevance(departureDates: departureDates, at: entryDate)
        return TimelineEntryRelevance(score: relevance.score, duration: relevance.duration)
    }
}
