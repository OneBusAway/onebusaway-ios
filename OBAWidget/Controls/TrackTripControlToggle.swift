//
//  TrackTripControlToggle.swift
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

/// An iOS 18 Control Center and Lock Screen toggle control that starts or stops
/// Live Activity tracking for the rider's primary trip bookmark.
struct TrackTripControlToggle: ControlWidget {
    static let kind = WidgetKinds.trackTripControl

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: TrackTripControlValueProvider()) { value in
            ControlWidgetToggle(
                isOn: value.isTracking,
                action: TrackTripControlIntent()
            ) {
                Label(value.title, systemImage: value.isTracking ? "location.fill" : "bus.fill")
            } valueLabel: { _ in
                Text(value.subtitle)
            }
            .tint(.accentColor)
        }
        .displayName(LocalizedStringResource("track_trip_control.display_name", defaultValue: "Track Trip", table: "AppIntents", bundle: #bundle))
        .description(LocalizedStringResource("track_trip_control.description", defaultValue: "Start or stop Live Activity tracking for your primary trip bookmark.", table: "AppIntents", bundle: #bundle))
    }
}

struct TrackTripControlValueProvider: ControlValueProvider {
    var previewValue: TrackTripControlState {
        resolvedState()
    }

    func currentValue() async throws -> TrackTripControlState {
        resolvedState()
    }

    private func resolvedState() -> TrackTripControlState {
        let state = BookmarkControlStore.storedState()
        return TrackTripControlResolver.resolve(
            bookmarks: state.bookmarks,
            groups: state.groups,
            regionIdentifier: state.region?.regionIdentifier,
            runningActivities: TrackTripControlResolver.liveActivitiesSnapshot(),
            emptyTitle: WidgetStrings.controlTrackTripEmptyTitle,
            trackingSubtitle: WidgetStrings.controlTrackTripTrackingValue,
            idleSubtitle: WidgetStrings.controlTrackTripIdleValue
        )
    }
}
