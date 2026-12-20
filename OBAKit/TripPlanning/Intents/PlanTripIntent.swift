//
//  PlanTripIntent.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import OBAKitCore

/// Opens the trip planner from Siri or Shortcuts, with the destination filled
/// in and the rider's current location as the start, as Directions to Here does.
///
/// Foreground, like `TrackBookmarkIntent`: `openAppWhenRun` below iOS 26,
/// `.foreground(.immediate)` from 26. A region without a trip planner can't be
/// told apart in the intent's static metadata, so the app opens and says why.
///
/// Not `nonisolated`, for the same `@Parameter` reason as `TrackBookmarkIntent`.
/// Strings come from `AppIntents.strings`; see `TrackBookmarkIntent` for why.
public struct PlanTripIntent: AppIntent {
    public static let title = LocalizedStringResource("plan_trip_intent.title", defaultValue: "Plan Trip", table: "AppIntents")
    public static let description = IntentDescription(LocalizedStringResource("plan_trip_intent.description", defaultValue: "Open the trip planner with a destination filled in.", table: "AppIntents"))
    // iOS 18 to 25. Deprecated in iOS 26, where `supportedModes` takes precedence.
    public static let openAppWhenRun = true

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .foreground(.immediate) }

    public init() {}

    @Parameter(
        title: LocalizedStringResource("trip_destination_entity.parameter_title", defaultValue: "Destination", table: "AppIntents"),
        requestValueDialog: IntentDialog(LocalizedStringResource("plan_trip_intent.destination_prompt", defaultValue: "Where do you want to go?", table: "AppIntents"))
    )
    public var destination: TripDestinationEntity

    public func perform() async throws -> some IntentResult {
        PlanTripRequest.post(destination.destination)
        return .result()
    }
}

extension Notification.Name {
    /// Posted by `PlanTripRequest.post(_:)`. `Application` opens the planner.
    nonisolated static let planTripRequested = Notification.Name("OBA.PlanTripRequested")
}

/// Hands a Plan Trip request to `Application`, which an intent can't reach,
/// the way `OpenStopRequest` does. `Application` observes it from `init`, and
/// `queueOrPlanTrip(_:isUIReady:)` holds the destination until the UI and
/// region are ready.
nonisolated enum PlanTripRequest {
    static let destinationUserInfoKey = "destination"

    static func post(_ destination: TripDestination) {
        NotificationCenter.default.post(name: .planTripRequested, object: nil, userInfo: [destinationUserInfoKey: destination])
    }
}
