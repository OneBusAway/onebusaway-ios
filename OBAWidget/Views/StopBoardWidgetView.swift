//
//  StopBoardWidgetView.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import WidgetKit

/// Renders Lock Screen accessory Stop Board complications (`.accessoryRectangular`,
/// `.accessoryCircular`, `.accessoryInline`) for the rider's selected or primary bookmark.
struct StopBoardWidgetView: View {
    let entry: StopBoardEntry
    let formatters: Formatters

    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    private var boardFamily: StopBoardFamily {
        switch widgetFamily {
        case .accessoryRectangular:
            return .accessoryRectangular
        case .accessoryCircular:
            return .accessoryCircular
        case .accessoryInline:
            return .accessoryInline
        default:
            return .accessoryRectangular
        }
    }

    private var renderingMode: StopBoardRenderingMode {
        switch widgetRenderingMode {
        case .fullColor:
            return .fullColor
        case .accented:
            return .accented
        case .vibrant:
            return .vibrant
        default:
            return .accented
        }
    }

    private var fallbackMessage: String {
        StopBoardPresentation.fallbackMessage(
            hasBookmark: entry.bookmark != nil,
            isMissingSelection: entry.isMissingSelection,
            hasLoadedDepartures: entry.hasLoadedDepartures,
            savedAt: entry.savedAt,
            noBookmarksMessage: WidgetStrings.emptyState,
            chooseBookmarkMessage: WidgetStrings.controlChooseBookmark,
            noDataMessage: WidgetStrings.tapForMoreInformation,
            noDeparturesMessage: WidgetStrings.noDepartures(inNextMinutes: 60)
        )
    }

    private var presentation: StopBoardPresentation {
        StopBoardPresentation(
            bookmark: entry.bookmark,
            departures: entry.departures,
            scheduledDepartures: entry.scheduledDepartures,
            formatters: formatters,
            now: entry.date,
            emptyTitle: WidgetStrings.stopBoardDisplayName,
            fallbackMessage: fallbackMessage,
            inlineEmptyText: entry.isMissingSelection ? WidgetStrings.controlChooseBookmark : nil,
            isStale: entry.savedAt != nil,
            savedAt: entry.savedAt
        )
    }

    private var destinationURL: URL? {
        guard let bookmark = entry.bookmark,
              let scheme = Bundle.main.extensionURLScheme else {
            return nil
        }
        return URLSchemeRouter(scheme: scheme)
            .encodeViewStop(stopID: bookmark.stopID, regionID: bookmark.regionIdentifier)
    }

    var body: some View {
        StopBoardContentView(
            presentation: presentation,
            family: boardFamily,
            renderingMode: renderingMode,
            referenceDate: entry.date,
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
