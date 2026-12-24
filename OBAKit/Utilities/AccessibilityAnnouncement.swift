//
//  AccessibilityAnnouncement.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import UIKit
import OBAKitCore

/// Speaks transient feedback — a HUD, a toast, "Copied" — that VoiceOver would
/// otherwise never reach: these views appear and vanish without taking focus.
enum AccessibilityAnnouncement {

    /// Posts `message` as a VoiceOver announcement.
    ///
    /// Queued behind current speech rather than interrupting it. The confirmations
    /// this carries usually land as the activated control is still being read back,
    /// or alongside a screen change, and an unqueued announcement loses that race.
    static func post(_ message: String?) {
        guard let message, !message.isEmpty else { return }
        let attributed = NSAttributedString(string: message, attributes: [.accessibilitySpeechQueueAnnouncement: true])
        UIAccessibility.post(notification: .announcement, argument: attributed)
    }
}

/// Deduplicates rider-initiated VoiceOver arrival announcements so repeated refreshes
/// within a short cooldown stay quiet when the lead upcoming filtered departure has not
/// materially changed.
///
/// Background auto-refreshes are intentionally silent: they run every 15 seconds and
/// would interrupt whatever VoiceOver is reading.
@MainActor
final class AccessibleAnnouncementPolicy {
    struct ArrivalSnapshot: Equatable, Sendable {
        let tripID: String
        let routeShortName: String
        let minutesUntilArrival: Int
        let deviationMinutes: Int
    }

    private var lastSnapshotByTrip: [String: ArrivalSnapshot] = [:]
    private var lastAnnouncedAt: Date?
    private let minimumAnnouncementCooldown: TimeInterval
    private let significantDeviationDeltaMinutes: Int

    init(
        minimumAnnouncementCooldown: TimeInterval = 30,
        significantDeviationDeltaMinutes: Int = 3
    ) {
        self.minimumAnnouncementCooldown = minimumAnnouncementCooldown
        self.significantDeviationDeltaMinutes = significantDeviationDeltaMinutes
    }

    /// Selects the upcoming, route-visible arrivals eligible to drive an announcement.
    /// Departures that have already left (`temporalState(at: now) == .past`) are excluded.
    static func eligibleUpcomingArrivals(
        from arrivals: [ArrivalDeparture],
        isRouteVisible: (RouteID) -> Bool = { _ in true },
        now: Date = Date()
    ) -> [ArrivalDeparture] {
        arrivals.filter { $0.temporalState(at: now) != .past && isRouteVisible($0.routeID) }
    }

    /// Evaluates whether a refresh should announce to VoiceOver and returns a queued
    /// announcement string, or `nil` when speech should be suppressed.
    ///
    /// - Parameters:
    ///   - arrivals: Candidate arrivals (already filtered or unfiltered; past departures are skipped).
    ///   - userInitiated: Must be `true` to speak. Background refreshes (`false`) never announce.
    ///   - isRouteVisible: Optional route filter predicate; defaults to allowing all routes.
    ///   - message: Localized message to speak when announcing; defaults to ``StopPageView/refreshedAnnouncement``.
    ///   - isVoiceOverRunning: Whether VoiceOver is active (callers injecting a custom announcer may pass `true`).
    ///   - now: Reference timestamp for arrival minutes, past filtering, and cooldown evaluation.
    func evaluateAnnouncement(
        for arrivals: [ArrivalDeparture],
        userInitiated: Bool,
        isRouteVisible: (RouteID) -> Bool = { _ in true },
        message: String = StopPageView.refreshedAnnouncement,
        isVoiceOverRunning: Bool = UIAccessibility.isVoiceOverRunning,
        now: Date = Date()
    ) -> NSAttributedString? {
        // Background auto-refreshes must stay silent so VoiceOver isn't interrupted.
        guard userInitiated, isVoiceOverRunning else {
            return nil
        }

        let eligible = Self.eligibleUpcomingArrivals(from: arrivals, isRouteVisible: isRouteVisible, now: now)
        let currentSnapshots = eligible.prefix(5).map {
            ArrivalSnapshot(
                tripID: $0.tripID,
                routeShortName: $0.routeShortName,
                minutesUntilArrival: $0.arrivalDepartureMinutes(from: now),
                deviationMinutes: $0.deviationFromScheduleInMinutes
            )
        }

        let withinCooldown = lastAnnouncedAt.map { now.timeIntervalSince($0) < minimumAnnouncementCooldown } ?? false

        guard let lead = currentSnapshots.first else {
            if withinCooldown {
                return nil
            }
            lastAnnouncedAt = now
            return NSAttributedString(
                string: message,
                attributes: [.accessibilitySpeechQueueAnnouncement: true]
            )
        }

        let shouldAnnounce: Bool
        if let previous = lastSnapshotByTrip[lead.tripID] {
            let becameImminent = previous.minutesUntilArrival > 1 && lead.minutesUntilArrival <= 1
            let delayDelta = lead.deviationMinutes - previous.deviationMinutes
            let hasMaterialChange = becameImminent || abs(delayDelta) >= significantDeviationDeltaMinutes
            shouldAnnounce = hasMaterialChange || !withinCooldown
        } else {
            shouldAnnounce = true
        }

        guard shouldAnnounce else { return nil }
        for snap in currentSnapshots {
            lastSnapshotByTrip[snap.tripID] = snap
        }
        lastAnnouncedAt = now
        return NSAttributedString(
            string: message,
            attributes: [.accessibilitySpeechQueueAnnouncement: true]
        )
    }
}
