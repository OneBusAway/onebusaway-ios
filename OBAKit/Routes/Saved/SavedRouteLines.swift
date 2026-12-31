//
//  SavedRouteLines.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

/// What a saved route's row shows below its name.
struct SavedRouteContent {
    let lines: [SavedRouteLine]
    /// In place of the lines, while the route's stops load or when they can't.
    let statusText: String?
    /// "Offline, saved 8:42 AM", when the times are from before the device went offline.
    let savedText: String?

    /// The whole of it, for a row that's one VoiceOver element.
    var spokenText: String {
        ([savedText, statusText].compactMap { $0 } + lines.map(\.spokenText)).joined(separator: ". ")
    }
}

/// One direction of a saved route: where it's headed, the stop nearest the
/// rider, and when it leaves.
struct SavedRouteLine: Identifiable {
    struct Time {
        /// "7m", or "NOW".
        let text: String
        let status: DepartureStatus
        /// Leaves before the rider could walk to the stop.
        let isMissed: Bool
        let spokenText: String
    }

    let id: Int
    let headsign: String?
    let stopName: String
    /// "4 min walk", or nil when the rider is at the stop.
    let walkText: String?
    /// The next departure, then, when that one is missed, the first that isn't.
    let times: [Time]
    /// In place of the times: loading, none coming, or a failed load.
    let statusText: String?

    /// Each part keeps its own direction: in Arabic, a stop's English name comes
    /// before an Arabic walk time.
    var placeText: String {
        let locale = Locale.autoupdatingCurrent
        let parts = [stopName, walkText].compactMap { $0 }.map { Formatters.isolateBidirectionalSegment($0, locale: locale) }
        return Formatters.isolateRTLString(parts.joined(separator: " · "), locale: locale)
    }

    var spokenText: String {
        ([headsign, stopName, walkText].compactMap { $0 } + times.map(\.spokenText) + [statusText].compactMap { $0 }).joined(separator: ", ")
    }
}

/// Draws a `SavedRouteContent`. At accessibility sizes the times go below the
/// headsign instead of cutting it short.
struct SavedRouteLines: View {
    let content: SavedRouteContent

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(content.lines) { line in
                VStack(alignment: .leading, spacing: 0) {
                    if typeSize.isAccessibilitySize {
                        headsign(line)
                        times(line)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            headsign(line)
                            Spacer(minLength: 0)
                            times(line)
                        }
                    }
                    secondary(line.placeText)
                    if let statusText = line.statusText {
                        secondary(statusText)
                    }
                }
            }
            if let statusText = content.statusText {
                secondary(statusText)
            }
            if let savedText = content.savedText {
                // Not a `Label`: in a list its icon takes a wide column of its own.
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "wifi.slash")
                        .imageScale(.small)
                    Text(savedText)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func headsign(_ line: SavedRouteLine) -> some View {
        if let headsign = line.headsign {
            Text(headsign)
                .font(.footnote)
                .foregroundStyle(.primary)
        }
    }

    private func times(_ line: SavedRouteLine) -> some View {
        HStack(spacing: 8) {
            // Positional identity: two trips can leave at the same time.
            ForEach(Array(line.times.enumerated()), id: \.offset) { _, time in
                // Lighter as well as gray when missed: a time with no real-time
                // data is gray too.
                StatusGlyphLabel(text: time.text, status: time.status)
                    .font(.footnote.weight(time.isMissed ? .regular : .bold))
                    .monospacedDigit()
                    .foregroundStyle(time.isMissed ? .secondary : Color(uiColor: time.status.color))
            }
        }
        .layoutPriority(1)
    }

    private func secondary(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
