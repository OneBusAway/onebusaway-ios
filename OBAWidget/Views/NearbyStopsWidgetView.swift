//
//  NearbyStopsWidgetView.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import WidgetKit

/// The nearby stops widget. Small: the nearest stop with departures coming.
/// Medium: the two nearest, side by side. Each stop lists its next departures,
/// countdown first, with how each is running in words below its route.
struct NearbyStopsWidgetView: View {
    let entry: NearbyStopsEntry
    let formatters: Formatters

    @Environment(\.widgetFamily) private var family

    private var isSmall: Bool { family == .systemSmall }

    var body: some View {
        Group {
            if let state = entry.state {
                content(state)
            } else {
                placeholder
                    .redacted(reason: .placeholder)
            }
        }
        // Past this, a stop's name and one departure no longer fit a small widget.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder
    private func content(_ state: NearbyStopsWidgetState) -> some View {
        let shown = NearbyStopsWidgetContent(
            state: state,
            maximumStops: family.nearbyStopLimit,
            departuresPerStop: isSmall ? SmallBookmarkWidgetContent.maximumDepartures : NearbyDepartures.perStopLimit,
            at: entry.date,
            formatters: formatters
        )
        switch shown.body {
        case .stops(let stops):
            if isSmall, let stop = stops.first {
                stopView(stop, note: shown)
                    .widgetURL(url(for: stop, in: state))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    header(shown.header)
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(stops) { stop in
                            Link(destination: url(for: stop, in: state)) {
                                stopView(stop, note: nil)
                            }
                        }
                    }
                }
            }
        case .message(let message):
            VStack(alignment: .leading, spacing: 4) {
                header(isSmall ? nil : shown.header)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The widget's name, or when its data is from, with a refresh button on
    /// the medium widget. A tap reloads while the widget is on screen, which is
    /// when WidgetKit hands it the rider's location.
    private func header(_ text: String?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "location.fill")
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(verbatim: text ?? WidgetStrings.nearbyGalleryDisplayName)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if !isSmall {
                Spacer(minLength: 4)
                RefreshButton().invalidatableContent()
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(.secondary)
    }

    /// A stop's name, then as many of its departures as fit, soonest first.
    /// - Parameter note: The content whose header the small widget shows as a symbol.
    private func stopView(_ stop: NearbyStopsWidgetContent.StopDepartures, note: NearbyStopsWidgetContent?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(stop.name)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(isSmall ? 2 : 1)
                    .privacySensitive()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                // The medium widget says this in its header, which this one has no room for.
                if let note, let header = note.header, note.isStale || note.isApproximate {
                    Image(systemName: note.isStale ? "clock" : "location.circle")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(header)
                }
            }

            // Fewer departures rather than cut text, at large text sizes and in long languages.
            ViewThatFits(in: .vertical) {
                departuresView(stop.departures.prefix(3))
                departuresView(stop.departures.prefix(2))
                departuresView(stop.departures.prefix(1))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func departuresView(_ departures: ArraySlice<NearbyStopsWidgetContent.Departure>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(departures) { departure in
                departureRow(departure)
            }
        }
    }

    /// The countdown leads, beside the route, which is cut first: Russian's
    /// "СЕЙЧАС" is wider than a column's share. How it's running goes below,
    /// the stop's full width, and is never cut: in Russian it can take two lines.
    private func departureRow(_ departure: NearbyStopsWidgetContent.Departure) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                WidgetCountdownText(
                    departure: departure.departure,
                    font: .system(.headline, design: .rounded, weight: .bold),
                    formatters: formatters
                )
                .widgetAccentable()
                .layoutPriority(1)

                Text(departure.departure.routeAndHeadsign)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            Text(departure.status)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(departure.departure.accessibilityLabel)
    }

    /// Opens the stop, as a bookmark's row does. Stops are only listed when loaded.
    private func url(for stop: NearbyStopsWidgetContent.StopDepartures, in state: NearbyStopsWidgetState) -> URL {
        var regionID = 0
        if case .loaded(let data) = state { regionID = data.regionID }
        return URLSchemeRouter(scheme: Bundle.main.extensionURLScheme!).encodeViewStop(stopID: stop.id, regionID: regionID)
    }

    /// The layout's shape for the placeholder and the gallery, drawn redacted:
    /// no real stops, and no rider's location.
    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !isSmall {
                header(nil)
            }
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<family.nearbyStopLimit, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: "0000000 00 0000")
                            .font(.footnote.weight(.semibold))
                        ForEach(0..<2, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 0) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(verbatim: "00m")
                                        .font(.system(.headline, design: .rounded, weight: .bold))
                                    Text(verbatim: "00 - 0000000")
                                        .font(.caption.weight(.semibold))
                                }
                                Text(verbatim: "0000000 0000")
                                    .font(.caption2)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
