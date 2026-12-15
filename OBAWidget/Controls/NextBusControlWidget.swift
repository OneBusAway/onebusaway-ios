//
//  NextBusControlWidget.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import OBAKitCore
import SwiftUI
import WidgetKit

/// An iOS 18 Control Center, Lock Screen, and Action button control showing the
/// next departure countdown for the rider's primary bookmark and opening its stop on tap.
struct NextBusControlWidget: ControlWidget {
    static let kind = WidgetKinds.nextBusControl

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: NextBusControlValueProvider()) { value in
            ControlWidgetButton(action: OpenBookmarkControlIntent(bookmarkID: value.bookmarkID)) {
                Label {
                    Text(value.title)
                    Text(value.subtitle)
                } icon: {
                    Image(systemName: value.systemImageName)
                }
            }
            .tint(.accentColor)
        }
        .displayName(LocalizedStringResource("next_bus_control.display_name", defaultValue: "Next Departure", table: "AppIntents", bundle: #bundle))
        .description(LocalizedStringResource("next_bus_control.description", defaultValue: "See the next departure countdown and open its stop.", table: "AppIntents", bundle: #bundle))
    }
}

struct NextBusControlValueProvider: ControlValueProvider {
    var previewValue: NextBusControlState {
        let state = BookmarkControlStore.storedState()
        let dataProvider = WidgetDataProvider.shared
        return NextBusControlResolver.resolve(
            bookmarks: state.bookmarks,
            regionIdentifier: state.region?.regionIdentifier,
            arrivalsForBookmark: { _ in [] },
            formatters: dataProvider.formatters,
            now: Date(),
            emptyTitle: WidgetStrings.controlNextBusEmptyTitle,
            emptySubtitle: WidgetStrings.controlNextBusEmptySubtitle,
            noDeparturesSubtitle: WidgetStrings.controlNextBusNoDepartures
        )
    }

    func currentValue() async throws -> NextBusControlState {
        let state = BookmarkControlStore.storedState()
        let dataProvider = WidgetDataProvider.shared
        let now = Date()

        guard let region = state.region,
              let primary = NextBusControlResolver.primaryBookmark(
                from: state.bookmarks,
                regionIdentifier: region.regionIdentifier
              ),
              let apiKey = Bundle.main.restServerAPIKey else {
            return resolve(
                bookmarks: state.bookmarks,
                regionIdentifier: state.region?.regionIdentifier,
                now: now
            )
        }

        let service = RESTAPIService.standalone(
            region: region,
            apiKey: apiKey,
            appVersion: Bundle.main.appVersion,
            uuid: UserUUID.value(in: dataProvider.userDefaults)
        )
        let loaded = await BookmarkArrivalsLoader(
            minutesAfter: 60,
            savedArrivals: .appDefault,
            agencyTimeZoneProvider: .shared
        ).departuresByBookmarkKeepingSaved(for: [primary], using: service)

        return resolve(
            bookmarks: [primary],
            regionIdentifier: region.regionIdentifier,
            arrivalsForBookmark: { loaded.departures[$0.id] ?? [] },
            scheduledForBookmark: { loaded.scheduledDepartures[$0.id] ?? [] },
            now: now
        )
    }

    private func resolve(
        bookmarks: [Bookmark],
        regionIdentifier: Int?,
        arrivalsForBookmark: (Bookmark) -> [ArrivalDeparture] = { _ in [] },
        scheduledForBookmark: (Bookmark) -> [ScheduledDeparture] = { _ in [] },
        now: Date
    ) -> NextBusControlState {
        NextBusControlResolver.resolve(
            bookmarks: bookmarks,
            regionIdentifier: regionIdentifier,
            arrivalsForBookmark: arrivalsForBookmark,
            scheduledForBookmark: scheduledForBookmark,
            formatters: WidgetDataProvider.shared.formatters,
            now: now,
            emptyTitle: WidgetStrings.controlNextBusEmptyTitle,
            emptySubtitle: WidgetStrings.controlNextBusEmptySubtitle,
            noDeparturesSubtitle: WidgetStrings.controlNextBusNoDepartures
        )
    }
}
