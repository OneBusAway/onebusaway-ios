//
//  StationSiblingsSection.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

/// The stop page's "Also at this station" card: one row per other platform or
/// bay of the stop's station, each opening that stop's page.
///
/// Sits at the end of the page rather than above the departures. A big bus
/// station such as Lynnwood City Center has 18 other bays, which would push the
/// departures off screen.
struct StationSiblingsSection: View {
    let stops: [Stop]
    let onSelect: (Stop) -> Void

    /// What the rows render; exposed so tests assert the projection without a host.
    var rows: [StationSiblingListing] {
        stops.map(StationSiblingListing.init)
    }

    func select(_ row: StationSiblingListing) {
        guard let stop = stops.first(where: { $0.id == row.id }) else { return }
        onSelect(stop)
    }

    var body: some View {
        StopPageTintedCard(tint: .accentColor) {
            StopPageCardHeader(systemImage: "signpost.right.and.left.fill", title: Strings.title, tint: .accentColor)
                .accessibilityAddTraits(.isHeader)
            ForEach(rows) { row in
                StopPageCardDivider()
                siblingRow(row)
            }
        }
    }

    private func siblingRow(_ row: StationSiblingListing) -> some View {
        StopPageCardRow {
            select(row)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(row.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        // On the row's own button, so VoiceOver reads one element: the stop's
        // name, direction and routes, as the nearby stops list reads it.
        .accessibilityLabel(row.accessibilityLabel)
    }

    enum Strings {
        static let title = OBALoc("stop_page.station_siblings.title", value: "Also at this station", comment: "Title of the stop page card listing the other platforms or bays of the station the stop is in.")
    }
}

/// One row of `StationSiblingsSection`: the same title, subtitle and spoken
/// label the nearby stops list gives a stop.
struct StationSiblingListing: Identifiable, Equatable {
    let id: StopID
    /// Name and direction: "Westlake (NE)".
    let title: String
    /// Stop code and routes: "#1121 · Routes: 1 Line, 2 Line".
    let subtitle: String
    let accessibilityLabel: String

    init(stop: Stop) {
        id = stop.id
        title = Formatters.formattedTitle(stop: stop)
        subtitle = stop.subtitle(separator: " · ")
        accessibilityLabel = Formatters.formattedAccessibilityLabel(stop: stop)
    }
}
