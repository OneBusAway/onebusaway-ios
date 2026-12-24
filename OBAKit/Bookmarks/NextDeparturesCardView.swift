//
//  NextDeparturesCardView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// The Next Departures card that Siri, Spotlight and Shortcuts show on iOS 26
/// (#1554): the bookmark, its route and headsign, and up to three departures;
/// or a stop's name and up to three departures, each with its route and
/// headsign; or the sentence the dialog speaks when there are none to list.
///
/// The buttons come from the caller: in the snippet they are `Button(intent:)`
/// controls, which this view has no reason to know about.
///
/// The line limits hold at accessibility sizes too, unlike the app's lists: a
/// snippet is at most 400 pt tall, and a name that wraps freely would push the
/// departures, the card's reason to exist, out of it. The bookmark's headsign is
/// the one exception (see `header`).
struct NextDeparturesCardView<Actions: View>: View {
    let model: NextDeparturesCardModel
    @ViewBuilder let actions: () -> Actions
    // Not private: that would make the memberwise initializer private too.
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let bookmarkName = model.bookmarkName, let routeShortName = model.routeShortName {
                header(bookmarkName: bookmarkName, routeShortName: routeShortName)
            }

            if let stopName = model.stopName {
                Text(stopName)
                    .font(.headline)
                    // At every size; see the type's note on line limits.
                    .lineLimit(2)
            }

            switch model.state {
            case let .departures(rows):
                VStack(spacing: 8) {
                    ForEach(rows) { row in
                        departureRow(row)
                    }
                }
            case let .empty(message), let .error(message):
                Text(message)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                actions()
            }
        }
        .padding()
    }

    private func header(bookmarkName: String, routeShortName: String) -> some View {
        HStack(spacing: 12) {
            RouteBadgeView(
                routeShortName: routeShortName,
                routeColor: Color(uiColor: ThemeColors.shared.brand),
                size: 40
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(bookmarkName)
                    .font(.headline)
                    // At every size; see the type's note on line limits.
                    .lineLimit(2)
                if let headsign = model.headsign {
                    Text(headsign)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        // The destination decides the card; don't cut it off at large text sizes.
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func departureRow(_ row: NextDeparturesCardModel.Row) -> some View {
        Group {
            if let routeShortName = row.routeShortName {
                stopDepartureRow(row, routeShortName: routeShortName)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    timeText(row)
                    Spacer(minLength: 8)
                    statusText(row)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityLabel)
    }

    /// A stop's row names its own route and headsign, since they differ row to row.
    private func stopDepartureRow(_ row: NextDeparturesCardModel.Row, routeShortName: String) -> some View {
        HStack(spacing: 12) {
            RouteBadgeView(
                routeShortName: routeShortName,
                routeColor: Color(uiColor: ThemeColors.shared.brand),
                size: 32
            )
            VStack(alignment: .leading, spacing: 2) {
                if let headsign = row.headsign {
                    Text(headsign)
                        .font(.subheadline.weight(.semibold))
                        // At every size; see the type's note on line limits.
                        .lineLimit(1)
                }
                statusText(row)
            }
            Spacer(minLength: 8)
            timeText(row)
        }
    }

    private func timeText(_ row: NextDeparturesCardModel.Row) -> some View {
        Text(row.timeText)
            .font(.title3.weight(.heavy))
            .monospacedDigit()
    }

    /// In words as well as color, so color is never the only signal.
    private func statusText(_ row: NextDeparturesCardModel.Row) -> some View {
        Text(row.statusText)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color(uiColor: row.status.color))
            // At every size; see the type's note on line limits.
            .lineLimit(1)
    }
}
