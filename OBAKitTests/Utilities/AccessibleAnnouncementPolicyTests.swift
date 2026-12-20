//
//  AccessibleAnnouncementPolicyTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
struct AccessibleAnnouncementPolicyTests {

    private func makeArrival(tripID: String, routeShortName: String, minutesAway: Int, deviationSeconds: Int) -> ArrivalDeparture {
        let now = Date()
        let scheduled = now.addingTimeInterval(TimeInterval(minutesAway * 60 - deviationSeconds))
        let predicted = now.addingTimeInterval(TimeInterval(minutesAway * 60))
        return ArrivalDeparture(
            lastUpdated: now,
            numberOfStopsAway: minutesAway,
            predicted: true,
            predictedArrival: predicted,
            predictedDeparture: predicted,
            routeID: "r1",
            routeShortName: routeShortName,
            scheduledArrival: scheduled,
            scheduledDeparture: scheduled,
            serviceDate: now,
            stopID: "s1",
            tripHeadsign: "Downtown",
            tripID: tripID
        )
    }

    @Test func `Policy skips background chatter on unchanged minutes and queues announcement on delay jump or imminent arrival`() throws {
        let policy = AccessibleAnnouncementPolicy(minimumAnnouncementCooldown: 30, significantDeviationDeltaMinutes: 3)
        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)

        let baseline = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 8, deviationSeconds: 0)]
        // Background initial baseline should stay quiet.
        #expect(policy.evaluateAnnouncement(for: baseline, userInitiated: false, isVoiceOverRunning: true, now: t0) == nil)

        // Unchanged poll should stay quiet.
        let same = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 8, deviationSeconds: 60)]
        #expect(policy.evaluateAnnouncement(for: same, userInitiated: false, isVoiceOverRunning: true, now: t0.addingTimeInterval(35)) == nil)

        // Material delay jump >= 3 min triggers queued polite speech.
        let delayed = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 12, deviationSeconds: 240)]
        let delayAnnouncement = try #require(
            policy.evaluateAnnouncement(for: delayed, userInitiated: false, isVoiceOverRunning: true, now: t0.addingTimeInterval(70))
        )
        #expect(delayAnnouncement.string.contains("44"))
        let attrs = delayAnnouncement.attributes(at: 0, effectiveRange: nil)
        #expect(attrs[.accessibilitySpeechQueueAnnouncement] as? Bool == true)

        // Cooldown suppresses immediate subsequent background chatter, even if imminent.
        let imminentTooSoon = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 1, deviationSeconds: 240)]
        #expect(policy.evaluateAnnouncement(for: imminentTooSoon, userInitiated: false, isVoiceOverRunning: true, now: t0.addingTimeInterval(75)) == nil)

        // After cooldown, imminent transition announces.
        let imminent = try #require(
            policy.evaluateAnnouncement(for: imminentTooSoon, userInitiated: false, isVoiceOverRunning: true, now: t0.addingTimeInterval(110))
        )
        #expect(imminent.string.contains("arriving now"))
    }
}
