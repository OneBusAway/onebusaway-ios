//
//  NextDepartureComplicationView.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import WidgetKit

/// Renders Lock Screen and StandBy accessory complications (`.accessoryRectangular`,
/// `.accessoryCircular`, `.accessoryInline`) for the primary bookmarked stop or trip.
struct NextDepartureComplicationView: View {
    let entry: BookmarkTimelineProvider.Entry
    let formatters: Formatters

    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    private var complicationFamily: ComplicationFamily {
        switch widgetFamily {
        case .accessoryCircular:
            return .accessoryCircular
        case .accessoryInline:
            return .accessoryInline
        default:
            return .accessoryRectangular
        }
    }

    private var renderingMode: ComplicationRenderingMode {
        switch widgetRenderingMode {
        case .accented:
            return .accented
        case .vibrant:
            return .vibrant
        default:
            return .fullColor
        }
    }

    private var primaryBookmark: Bookmark? {
        entry.bookmarks.first
    }

    private var fallbackMessage: String {
        guard let bookmark = primaryBookmark else {
            return WidgetStrings.emptyState
        }
        let departures = entry.departures[bookmark.id]
        let scheduled = entry.scheduledDepartures[bookmark.id]?.filter { $0.date > entry.date }
        guard departures != nil, scheduled == nil || scheduled?.isEmpty == true else {
            return WidgetStrings.tapForMoreInformation
        }
        return WidgetStrings.noDepartures(inNextMinutes: 60)
    }

    private var presentation: ComplicationPresentation {
        let bookmark = primaryBookmark
        let departures = bookmark.flatMap { entry.departures[$0.id] }
        let scheduled = bookmark.flatMap { entry.scheduledDepartures[$0.id] }
        return ComplicationPresentation(
            bookmark: bookmark,
            departures: departures,
            scheduledDepartures: scheduled,
            formatters: formatters,
            now: entry.date,
            emptyTitle: WidgetStrings.nextDepartureDisplayName,
            fallbackMessage: fallbackMessage,
            isStale: entry.savedAt != nil
        )
    }

    private var destinationURL: URL? {
        guard let bookmark = primaryBookmark,
              let scheme = Bundle.main.extensionURLScheme else {
            return nil
        }
        return URLSchemeRouter(scheme: scheme)
            .encodeViewStop(stopID: bookmark.stopID, regionID: bookmark.regionIdentifier)
    }

    var body: some View {
        NextDepartureComplicationContentView(
            presentation: presentation,
            family: complicationFamily,
            renderingMode: renderingMode,
            statusColor: { status in
                Color(formatters.colorForScheduleStatus(status))
            }
        )
        .widgetURL(destinationURL)
        .containerBackground(for: .widget) {
            Color.clear
        }
    }
}
