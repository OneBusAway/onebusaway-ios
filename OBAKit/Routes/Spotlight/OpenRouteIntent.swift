//
//  OpenRouteIntent.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import AppIntents
import OBAKitCore

/// Shows a route on the map from Shortcuts, the way picking it in the app does.
///
/// Declares neither `openAppWhenRun` nor `supportedModes`: `OpenIntent`
/// supplies the foreground execution mode directly.
///
/// Not `nonisolated`, for the same `@Parameter` reason as `TrackBookmarkIntent`.
/// Strings come from `AppIntents.strings`; see `TrackBookmarkIntent` for why.
public struct OpenRouteIntent: OpenIntent {
    public static let title = LocalizedStringResource("open_route_intent.title", defaultValue: "Open Route", table: "AppIntents")
    public static let description = IntentDescription(LocalizedStringResource("open_route_intent.description", defaultValue: "Open a route to see it on the map.", table: "AppIntents"))

    public init() {}

    @Parameter(title: LocalizedStringResource("route_entity.parameter_title", defaultValue: "Route", table: "AppIntents"))
    public var target: RouteEntity

    public func perform() async throws -> some IntentResult {
        OpenRouteRequest.post(target.destination)
        return .result()
    }
}

extension Notification.Name {
    /// Posted by `OpenRouteRequest.post(_:)`. `Application` opens the route.
    nonisolated static let openRouteRequested = Notification.Name("OBA.OpenRouteRequested")
}

/// Hands an Open Route request to `Application`, which an intent can't reach.
/// `Application` observes this from its own `init`, as it does Open Stop's
/// (see `OpenStopRequest`), and `Application.queueOrOpenRoute(_:)` holds the
/// route until the UI and region are ready.
nonisolated enum OpenRouteRequest {
    static let destinationUserInfoKey = "destination"

    static func post(_ destination: RouteDestination) {
        NotificationCenter.default.post(name: .openRouteRequested, object: nil, userInfo: [destinationUserInfoKey: destination])
    }
}
