//
//  WatchVehicleLine.swift
//  OBAKitWatch
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import OBAKitCore

/// "Vehicle 1402 · position updated 12s ago" on the trip screen.
///
/// The age counts up on screen: a poll is 30 seconds away, or longer, so text
/// worked out once per response would be wrong for most of that time.
struct WatchVehicleLine: View {
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    let vehicle: WatchVehicleStatus
    /// When the response arrived, by the watch's clock.
    let receivedAt: Date
    let formatters: Formatters

    var body: some View {
        let style = WatchAmbientStyle(isLuminanceReduced: isLuminanceReduced)
        TimelineView(.periodic(from: receivedAt, by: 1)) { context in
            let showsSeconds = style.showsSeconds(refreshesEverySecond: context.cadence <= .seconds)
            if let text = vehicle.provenance(at: context.date, receivedAt: receivedAt, showsSeconds: showsSeconds) {
                Text(text)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spokenText(for: vehicle, formatters: formatters))
    }

    /// The time of day instead of an age: VoiceOver would start over at every
    /// second of one.
    static func spokenText(for vehicle: WatchVehicleStatus, formatters: Formatters) -> String {
        [
            vehicle.vehicleLabel,
            vehicle.positionTime.map { WatchTripMapView.lastReportedText(at: $0, formatters: formatters) }
        ]
        .compactMap { $0 }
        .joined(separator: ", ")
    }
}
