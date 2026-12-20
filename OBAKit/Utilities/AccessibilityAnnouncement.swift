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

/// Tracks VoiceOver arrival updates so background 30s polls announce material changes
/// politely (`accessibilitySpeechQueueAnnouncement`) without chattering on unchanged rows.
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

    /// Evaluates incoming arrivals and returns an optional queued VoiceOver announcement.
    /// Background polls stay silent unless a vehicle just reached imminent arrival (<= 1 min)
    /// or its schedule deviation shifted by at least `significantDeviationDeltaMinutes`.
    func evaluateAnnouncement(
        for arrivals: [ArrivalDeparture],
        userInitiated: Bool,
        isVoiceOverRunning: Bool = UIAccessibility.isVoiceOverRunning,
        now: Date = Date()
    ) -> NSAttributedString? {
        guard isVoiceOverRunning, !arrivals.isEmpty else {
            recordSnapshots(for: arrivals)
            return nil
        }

        if let lastAnnouncedAt,
           !userInitiated,
           now.timeIntervalSince(lastAnnouncedAt) < minimumAnnouncementCooldown {
            return nil
        }

        let currentSnapshots = arrivals.prefix(5).map {
            ArrivalSnapshot(
                tripID: $0.tripID,
                routeShortName: $0.routeShortName,
                minutesUntilArrival: $0.arrivalDepartureMinutes,
                deviationMinutes: $0.deviationFromScheduleInMinutes
            )
        }

        defer {
            for snap in currentSnapshots {
                lastSnapshotByTrip[snap.tripID] = snap
            }
        }

        guard let lead = currentSnapshots.first else { return nil }

        let message: String?
        if let previous = lastSnapshotByTrip[lead.tripID] {
            let becameImminent = previous.minutesUntilArrival > 1 && lead.minutesUntilArrival <= 1
            let delayDelta = lead.deviationMinutes - previous.deviationMinutes

            if becameImminent {
                let fmt = OBALoc(
                    "accessibility.announcement.arriving_now_fmt",
                    value: "Route %@ arriving now.",
                    comment: "Polite VoiceOver announcement when the next vehicle is now 1 minute or less away."
                )
                message = String(format: fmt, lead.routeShortName)
            } else if abs(delayDelta) >= significantDeviationDeltaMinutes {
                let fmt = OBALoc(
                    "accessibility.announcement.delay_shift_fmt",
                    value: "Route %1$@ now %2$d minutes away.",
                    comment: "Polite VoiceOver announcement when predicted minutes shift materially."
                )
                message = String(format: fmt, lead.routeShortName, max(0, lead.minutesUntilArrival))
            } else {
                message = nil
            }
        } else if userInitiated {
            let fmt = OBALoc(
                "accessibility.announcement.refreshed_fmt",
                value: "Updated. Next arrival: Route %1$@ in %2$d minutes.",
                comment: "Polite VoiceOver announcement after a user-initiated refresh."
            )
            message = String(format: fmt, lead.routeShortName, max(0, lead.minutesUntilArrival))
        } else {
            message = nil
        }

        guard let message else { return nil }
        lastAnnouncedAt = now
        return NSAttributedString(
            string: message,
            attributes: [.accessibilitySpeechQueueAnnouncement: true]
        )
    }

    func postIfNeeded(
        for arrivals: [ArrivalDeparture],
        userInitiated: Bool,
        isVoiceOverRunning: Bool = UIAccessibility.isVoiceOverRunning,
        now: Date = Date()
    ) {
        guard let attributed = evaluateAnnouncement(
            for: arrivals,
            userInitiated: userInitiated,
            isVoiceOverRunning: isVoiceOverRunning,
            now: now
        ) else {
            return
        }
        AccessibilityAnnouncement.post(attributed.string)
    }

    private func recordSnapshots(for arrivals: [ArrivalDeparture]) {
        for item in arrivals.prefix(5) {
            lastSnapshotByTrip[item.tripID] = ArrivalSnapshot(
                tripID: item.tripID,
                routeShortName: item.routeShortName,
                minutesUntilArrival: item.arrivalDepartureMinutes,
                deviationMinutes: item.deviationFromScheduleInMinutes
            )
        }
    }
}
