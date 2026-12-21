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

    private func makeArrival(
        tripID: String,
        routeID: RouteID = "r1",
        routeShortName: String,
        minutesAway: Int,
        deviationSeconds: Int
    ) -> ArrivalDeparture {
        let now = Date()
        let scheduled = now.addingTimeInterval(TimeInterval(minutesAway * 60 - deviationSeconds))
        let predicted = now.addingTimeInterval(TimeInterval(minutesAway * 60))
        return ArrivalDeparture(
            lastUpdated: now,
            numberOfStopsAway: minutesAway,
            predicted: true,
            predictedArrival: predicted,
            predictedDeparture: predicted,
            routeID: routeID,
            routeShortName: routeShortName,
            scheduledArrival: scheduled,
            scheduledDeparture: scheduled,
            serviceDate: now,
            stopID: "s1",
            tripHeadsign: "Downtown",
            tripID: tripID
        )
    }

    @Test func `Background refreshes never announce even for imminent arrivals or delay jumps`() {
        let policy = AccessibleAnnouncementPolicy(minimumAnnouncementCooldown: 30, significantDeviationDeltaMinutes: 3)
        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)

        let baseline = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 8, deviationSeconds: 0)]
        #expect(policy.evaluateAnnouncement(for: baseline, userInitiated: false, isVoiceOverRunning: true, now: t0) == nil)

        let delayed = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 12, deviationSeconds: 240)]
        #expect(policy.evaluateAnnouncement(for: delayed, userInitiated: false, isVoiceOverRunning: true, now: t0.addingTimeInterval(60)) == nil)

        let imminent = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 1, deviationSeconds: 240)]
        #expect(policy.evaluateAnnouncement(for: imminent, userInitiated: false, isVoiceOverRunning: true, now: t0.addingTimeInterval(120)) == nil)
    }

    @Test func `Rider-initiated refresh deduplicates unchanged repeats within cooldown and speaks on material change`() throws {
        let policy = AccessibleAnnouncementPolicy(minimumAnnouncementCooldown: 30, significantDeviationDeltaMinutes: 3)
        let t0 = Date(timeIntervalSinceReferenceDate: 700_000_000)

        // First rider refresh announces once with speech queueing.
        let initial = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 8, deviationSeconds: 0)]
        let first = try #require(
            policy.evaluateAnnouncement(for: initial, userInitiated: true, isVoiceOverRunning: true, now: t0)
        )
        #expect(first.string == StopPageView.refreshedAnnouncement)
        #expect(first.attributes(at: 0, effectiveRange: nil)[.accessibilitySpeechQueueAnnouncement] as? Bool == true)

        // Repeated rider refresh within cooldown with unchanged arrival is suppressed.
        let unchanged = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 8, deviationSeconds: 60)]
        #expect(policy.evaluateAnnouncement(for: unchanged, userInitiated: true, isVoiceOverRunning: true, now: t0.addingTimeInterval(10)) == nil)

        // Material delay jump >= 3 min still announces inside cooldown on rider refresh.
        let delayed = [makeArrival(tripID: "t1", routeShortName: "44", minutesAway: 12, deviationSeconds: 240)]
        let delayAnnouncement = try #require(
            policy.evaluateAnnouncement(for: delayed, userInitiated: true, isVoiceOverRunning: true, now: t0.addingTimeInterval(15))
        )
        #expect(delayAnnouncement.string == StopPageView.refreshedAnnouncement)

        // Immediate repeat with same delay is suppressed.
        #expect(policy.evaluateAnnouncement(for: delayed, userInitiated: true, isVoiceOverRunning: true, now: t0.addingTimeInterval(20)) == nil)

        // After cooldown elapses, rider refresh announces again.
        let afterCooldown = try #require(
            policy.evaluateAnnouncement(for: delayed, userInitiated: true, isVoiceOverRunning: true, now: t0.addingTimeInterval(50))
        )
        #expect(afterCooldown.string == StopPageView.refreshedAnnouncement)
    }

    @Test func `Eligible arrivals exclude past departures and filtered-out routes`() {
        let past = makeArrival(tripID: "past", routeID: "r1", routeShortName: "44", minutesAway: -3, deviationSeconds: 0)
        let hidden = makeArrival(tripID: "hidden", routeID: "r2", routeShortName: "8", minutesAway: 4, deviationSeconds: 0)
        let visible = makeArrival(tripID: "visible", routeID: "r1", routeShortName: "44", minutesAway: 6, deviationSeconds: 0)

        let eligible = AccessibleAnnouncementPolicy.eligibleUpcomingArrivals(
            from: [past, hidden, visible],
            isRouteVisible: { $0 == "r1" }
        )
        #expect(eligible.map(\.tripID) == ["visible"])
    }
}
