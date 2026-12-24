//
//  NearbyStopsWidget.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import WidgetKit

/// The next departures from the stops closest to the rider, for riders without
/// bookmarks, or away from them.
struct NearbyStopsWidget: Widget {
    var body: some WidgetConfiguration {
        // Resolved here, on the main actor, as `OBAWidget` does.
        let formatters = NearbyStopsDataProvider.shared.formatters
        return StaticConfiguration(kind: WidgetKinds.nearbyStopsWidget, provider: NearbyStopsTimelineProvider()) { entry in
            NearbyStopsWidgetView(entry: entry, formatters: formatters)
                .containerBackground(.fill.quaternary, for: .widget)
        }
        .configurationDisplayName(WidgetStrings.nearbyGalleryDisplayName)
        .description(WidgetStrings.nearbyGalleryDescription)
        // StandBy shows small widgets.
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// Nonisolated, as its provider is: WidgetKit asks for entries off the main thread.
nonisolated struct NearbyStopsEntry: TimelineEntry {
    let date: Date
    /// Nil for the placeholder, which draws the layout redacted.
    let state: NearbyStopsWidgetState?
}

/// One load, then entries as `BookmarkTimelineProvider` plans them: one at each
/// departure for the medium widget, one each time the countdown changes for
/// the small one, and a reload 30 minutes out (60 when nothing is coming).
/// WidgetKit also reloads a location widget when the rider moves far.
nonisolated struct NearbyStopsTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> NearbyStopsEntry {
        NearbyStopsEntry(date: .now, state: nil)
    }

    /// The gallery's preview is the placeholder: WidgetKit wants it fast, and
    /// the gallery has no business with the rider's location.
    func getSnapshot(in context: Context, completion: @escaping @Sendable (NearbyStopsEntry) -> Void) {
        guard !context.isPreview else {
            completion(placeholder(in: context))
            return
        }
        Task { @MainActor in
            let state = await NearbyStopsDataProvider.shared.load()
            completion(NearbyStopsEntry(date: Date(), state: state))
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<NearbyStopsEntry>) -> Void) {
        let family = context.family
        Task { @MainActor in
            let state = await NearbyStopsDataProvider.shared.load()
            let now = Date()
            let departureDates = state.departureDates(maximumStops: family.nearbyStopLimit)
            let plan = family == .systemSmall
                ? CountdownTimelinePlanner().plan(departureDates: departureDates, now: now)
                : WidgetTimelinePlanner().plan(departureDates: departureDates, now: now)
            let entries = plan.entryDates.map { NearbyStopsEntry(date: $0, state: state) }
            completion(Timeline(entries: entries, policy: .after(plan.reloadDate)))
        }
    }
}

nonisolated extension WidgetFamily {
    /// How many stops the nearby stops widget shows.
    var nearbyStopLimit: Int { self == .systemSmall ? 1 : 2 }
}
