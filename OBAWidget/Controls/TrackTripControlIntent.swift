//
//  TrackTripControlIntent.swift
//  OBAWidget
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import Foundation
import OBAKitCore
import WidgetKit

/// Runs when the rider toggles Live Activity trip tracking from Control Center
/// or the Lock Screen (`TrackTripControlToggle`).
///
/// Compiled into both `OBAWidget` and `App` (`Apps/Shared/app_shared.yml`) so
/// starting a Live Activity brings the app forward to request ActivityKit
/// tracking while stopping an existing activity ends and unregisters it cleanly.
struct TrackTripControlIntent: SetValueIntent {
    static let title = LocalizedStringResource(
        "track_trip_control_intent.title",
        defaultValue: "Toggle Trip Tracking",
        table: "AppIntents",
        bundle: #bundle
    )
    // iOS 18-25. Deprecated in iOS 26, where `supportedModes` takes precedence.
    static let openAppWhenRun = true

    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource(
        "track_trip_control_intent.value_parameter_title",
        defaultValue: "Tracking",
        table: "AppIntents",
        bundle: #bundle
    ))
    var value: Bool

    init() {}

    init(value: Bool) {
        self.value = value
    }

    func perform() async throws -> some IntentResult {
        guard let suite = Bundle.main.appGroup,
              let defaults = UserDefaults(suiteName: suite) else {
            throw TrackTripControlError.noTripBookmarks
        }

        let state = BookmarkControlStore.storedState()
        let action = try TrackTripControlResolver.toggleAction(
            targetValue: value,
            bookmarks: state.bookmarks,
            groups: state.groups,
            regionIdentifier: state.region?.regionIdentifier,
            runningActivities: TrackTripControlResolver.liveActivitiesSnapshot()
        )

        switch action {
        case .startTracking(let bookmarkID):
            LiveActivityShortcutRequest.store(bookmarkID, userDefaults: defaults)
        case .stopTracking(let activityID):
            let handler = LiveActivityControlHandler(
                appGroupIdentifier: Bundle.main.appGroup,
                bundledRegionsFilePath: Bundle.main.bundledRegionsFilePath,
                restServerAPIKey: Bundle.main.restServerAPIKey,
                appVersion: Bundle.main.appVersion
            )
            await handler.end(activityID: activityID)
        case .alreadyStopped:
            break
        }

        ControlCenter.shared.reloadControls(ofKind: WidgetKinds.trackTripControl)
        return .result()
    }
}
