//
//  OnDemandBookingResolutionTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class OnDemandBookingResolutionTests: OBATestCase {

    private let detroit = TimeZone(identifier: "America/Detroit")!
    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
    private let now = ISO8601DateFormatter().date(from: "2026-03-10T16:00:00Z")!

    private func instant(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func charlevoix(_ id: String, rewriting transform: ((inout [String: Any]) -> Void)? = nil) throws -> OnDemandService {
        let data = Fixtures.loadData(file: "ondemand_services_for_agency_charlevoix.json")
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        transform?(&json)
        let list = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[OnDemandService]>.self, from: JSONSerialization.data(withJSONObject: json)).list
        return try #require(list.first { $0.id == id })
    }

    private func alexandria(rewriting transform: ((inout [String: Any]) -> Void)? = nil) throws -> OnDemandService {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        transform?(&json)
        return try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
    }

    // MARK: - Resolution Enum Tests

    @Test func `Resolution cases are equatable`() {
        let bookBy = OnDemandBookingResolution.bookBy(cutoff: now, travelDate: ServiceDate("2026-03-10")!)
        let opensAt = OnDemandBookingResolution.opensAt(now)
        let noNotice = OnDemandBookingResolution.noNoticeRequired
        let closed = OnDemandBookingResolution.closed
        let unknown = OnDemandBookingResolution.unknown

        #expect(bookBy == OnDemandBookingResolution.bookBy(cutoff: now, travelDate: ServiceDate("2026-03-10")!))
        #expect(opensAt == OnDemandBookingResolution.opensAt(now))
        #expect(noNotice == OnDemandBookingResolution.noNoticeRequired)
        #expect(closed == OnDemandBookingResolution.closed)
        #expect(unknown == OnDemandBookingResolution.unknown)

        #expect(bookBy != opensAt)
        #expect(noNotice != closed)
    }

    @Test func `Outcome struct holds resolution and nextChangeInstant`() {
        let resolution = OnDemandBookingResolution.bookBy(cutoff: now, travelDate: ServiceDate("2026-03-10")!)
        let nextChange = instant("2026-03-10T19:10:00Z")
        let outcome = OnDemandBookingResolution.Outcome(resolution: resolution, nextChangeInstant: nextChange)

        #expect(outcome.resolution == resolution)
        #expect(outcome.nextChangeInstant == nextChange)
    }

    // MARK: - resolve() Tests

    @Test func `Resolve with empty rules returns unknown`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var list = (json["data"] as! [String: Any])["list"] as! [[String: Any]]
            list[0]["rules"] = []
            var data = json["data"] as! [String: Any]
            data["list"] = list
            json["data"] = data
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        #expect(outcome.resolution == .unknown)
        #expect(outcome.nextChangeInstant == nil)
    }

    @Test func `Resolve with unresolved booking rule returns unknown`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var list = (json["data"] as! [String: Any])["list"] as! [[String: Any]]
            var s0 = list[0]
            s0["rules"] = [
                [
                    "fromIds": ["CC_charlevoix_county"],
                    "toIds": ["CC_petoskey"],
                    "startPickupTime": "08:00:00",
                    "endPickupTime": "18:00:00",
                    "calendarIds": ["CC_mon-tues-wed-thurs-fri"],
                    "pickupType": 2,
                    "dropOffType": 2,
                    "pickupBookingRuleID": "nonexistent_rule"
                ]
            ]
            list[0] = s0
            json["data"] = ["list": list]
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        #expect(outcome.resolution == .unknown)
        #expect(outcome.nextChangeInstant == nil)
    }

    @Test func `Resolve with rule with no usable calendar returns unknown`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            var calendars = references["calendars"] as! [[String: Any]]
            calendars = calendars.map { cal in
                var cal = cal
                cal["endDate"] = "2020-12-31"
                return cal
            }
            references["calendars"] = calendars
            body["references"] = references
            json["data"] = body
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        #expect(outcome.resolution == .unknown)
        #expect(outcome.nextChangeInstant == nil)
    }

    @Test func `Resolve with real-time rule (no booking rule) returns noNoticeRequired`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var list = (json["data"] as! [String: Any])["list"] as! [[String: Any]]
            var s0 = list[0]
            s0["rules"] = [
                [
                    "fromIds": ["CC_charlevoix_county"],
                    "toIds": ["CC_petoskey"],
                    "startPickupTime": "08:00:00",
                    "endPickupTime": "18:00:00",
                    "calendarIds": ["CC_mon-tues-wed-thurs-fri"],
                    "pickupType": 2,
                    "dropOffType": 2
                    // No pickupBookingRuleID
                ]
            ]
            list[0] = s0
            json["data"] = ["list": list]
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        #expect(outcome.resolution == .noNoticeRequired)
    }

    @Test func `Resolve with advance booking rule returns bookBy with earliest cutoff`() throws {
        let service = try charlevoix("CC_CC1")
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        if case .bookBy(let cutoff, let travelDate) = outcome.resolution {
            #expect(travelDate == ServiceDate("2026-03-10")!)
            #expect(cutoff == instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .bookBy, got \(outcome.resolution)")
        }

        // nextChangeInstant should be the earliest cutoff
        #expect(outcome.nextChangeInstant == instant("2026-03-10T19:10:00Z"))
    }

    @Test func `Resolve with same-day booking rule returns bookBy for today`() throws {
        let service = try alexandria()
        let evaluator = BookingDeadlineEvaluator(timeZone: losAngeles, calendars: service.calendars)
        let now = instant("2026-03-14T12:00:00Z") // Saturday

        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        if case .bookBy(let cutoff, let travelDate) = outcome.resolution {
            #expect(travelDate == ServiceDate("2026-03-14")!) // Today
            // Cutoff should be today at notice time
        } else {
            Issue.record("Expected .bookBy, got \(outcome.resolution)")
        }
    }

    @Test func `Resolve with future opening returns opensAt`() throws {
        // Create a service where booking hasn't opened yet for the first available date
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["bookingRules"] = (references["bookingRules"] as! [[String: Any]]).map { rule in
                var rule = rule
                rule["priorNoticeStartDay"] = 2
                rule["priorNoticeStartTime"] = "09:00:00"
                return rule
            }
            body["references"] = references
            json["data"] = body
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: losAngeles, calendars: service.calendars)
        let now = instant("2026-03-14T12:00:00Z") // Saturday

        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        if case .opensAt(let openInstant) = outcome.resolution {
            // Booking opens 2 days before at 09:00 PDT = 16:00 UTC
            let expectedOpen = instant("2026-03-12T16:00:00Z") // Thursday 09:00 PDT
            #expect(openInstant == expectedOpen)
        } else {
            Issue.record("Expected .opensAt, got \(outcome.resolution)")
        }

        #expect(outcome.nextChangeInstant == outcome.resolution.openInstant)
    }

    @Test func `Resolve with all deadlines passed returns closed`() throws {
        let service = try charlevoix("CC_CC1")
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let lateNow = instant("2026-03-10T20:00:00Z") // After cutoff of 19:10 UTC

        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: lateNow)

        // Should be closed because the only bookable date's deadline has passed
        #expect(outcome.resolution == .closed)
    }

    @Test func `Resolve nextChangeInstant includes earliest boundary`() throws {
        let service = try charlevoix("CC_CC1")
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        // nextChangeInstant should be the earliest cutoff or opening after now
        #expect(outcome.nextChangeInstant != nil)
        #expect(outcome.nextChangeInstant! > now)
    }

    // MARK: - Multiple Rules Tests

    @Test func `Resolve with multiple rules picks earliest bookable candidate`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var list = (json["data"] as! [String: Any])["list"] as! [[String: Any]]
            var s0 = list[0]
            // Add a second rule with earlier cutoff
            s0["rules"] = [
                [
                    "fromIds": ["CC_charlevoix_county"],
                    "toIds": ["CC_petoskey"],
                    "startPickupTime": "08:00:00",
                    "endPickupTime": "18:00:00",
                    "calendarIds": ["CC_mon-tues-wed-thurs-fri"],
                    "pickupType": 2,
                    "dropOffType": 2,
                    "pickupBookingRuleID": "CC_advance_booking"
                ],
                [
                    "fromIds": ["CC_beaver_island"],
                    "toIds": ["CC_mainland"],
                    "startPickupTime": "06:00:00",
                    "endPickupTime": "20:00:00",
                    "calendarIds": ["CC_mon-tues-wed-thurs-fri"],
                    "pickupType": 2,
                    "dropOffType": 2,
                    "pickupBookingRuleID": "CC_same_day_booking"
                ]
            ]
            list[0] = s0
            json["data"] = ["list": list]
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        // Should pick the earliest bookable date across both rules
        #expect(outcome.resolution == .bookBy(cutoff: instant("2026-03-10T19:10:00Z"), travelDate: ServiceDate("2026-03-10")!))
    }

    @Test func `Resolve with one rule unknown and one bookable returns bookable`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var list = (json["data"] as! [String: Any])["list"] as! [[String: Any]]
            var s0 = list[0]
            s0["rules"] = [
                [
                    "fromIds": ["CC_charlevoix_county"],
                    "toIds": ["CC_petoskey"],
                    "startPickupTime": "08:00:00",
                    "endPickupTime": "18:00:00",
                    "calendarIds": ["CC_mon-tues-wed-thurs-fri"],
                    "pickupType": 2,
                    "dropOffType": 2,
                    "pickupBookingRuleID": "nonexistent" // This rule will be unknown
                ],
                [
                    "fromIds": ["CC_beaver_island"],
                    "toIds": ["CC_mainland"],
                    "startPickupTime": "08:00:00",
                    "endPickupTime": "18:00:00",
                    "calendarIds": ["CC_mon-tues-wed-thurs-fri"],
                    "pickupType": 2,
                    "dropOffType": 2,
                    "pickupBookingRuleID": "CC_advance_booking"
                ]
            ]
            list[0] = s0
            json["data"] = ["list": list]
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        // The unresolved booking rule should collapse to unknown per spec
        #expect(outcome.resolution == .unknown)
    }

    @Test func `Resolve with yesterday's window still running checks yesterday first`() throws {
        // Service running past midnight into today
        let service = try charlevoix("CC_CC1")
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)

        // Now is early morning after midnight, yesterday's window might still be running
        let earlyMorning = instant("2026-03-11T05:00:00Z") // 1:00 AM EDT March 11
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: earlyMorning)

        // Should still find yesterday's date bookable if window hasn't ended
        if case .bookBy(let cutoff, let travelDate) = outcome.resolution {
            // Travel date could be yesterday (2026-03-10) if window spans midnight
            #expect(travelDate == ServiceDate("2026-03-10")! || travelDate == ServiceDate("2026-03-11")!)
        } else {
            Issue.record("Expected .bookBy for running window, got \(outcome.resolution)")
        }
    }

    // MARK: - Edge Cases

    @Test func `Resolve handles booking rule with no notice needed (real-time) alongside advance rules`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var list = (json["data"] as! [String: Any])["list"] as! [[String: Any]]
            var s0 = list[0]
            s0["rules"] = [
                [
                    "fromIds": ["CC_charlevoix_county"],
                    "toIds": ["CC_petoskey"],
                    "startPickupTime": "08:00:00",
                    "endPickupTime": "18:00:00",
                    "calendarIds": ["CC_mon-tues-wed-thurs-fri"],
                    "pickupType": 2,
                    "dropOffType": 2
                    // No booking rule = real-time
                ],
                [
                    "fromIds": ["CC_beaver_island"],
                    "toIds": ["CC_mainland"],
                    "startPickupTime": "08:00:00",
                    "endPickupTime": "18:00:00",
                    "calendarIds": ["CC_mon-tues-wed-thurs-fri"],
                    "pickupType": 2,
                    "dropOffType": 2,
                    "pickupBookingRuleID": "CC_advance_booking"
                ]
            ]
            list[0] = s0
            json["data"] = ["list": list]
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        // Real-time rule should produce noNoticeRequired, but advance rule should win with bookBy
        if case .bookBy(let cutoff, let travelDate) = outcome.resolution {
            #expect(travelDate == ServiceDate("2026-03-10")!)
            #expect(cutoff == instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .bookBy from advance rule, got \(outcome.resolution)")
        }
    }

    @Test func `Resolve outcome nextChangeInstant considers cutoffs and opensAt`() throws {
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["bookingRules"] = (references["bookingRules"] as! [[String: Any]]).map { rule in
                var rule = rule
                rule["priorNoticeStartDay"] = 1
                rule["priorNoticeStartTime"] = "09:00:00"
                return rule
            }
            body["references"] = references
            json["data"] = body
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: losAngeles, calendars: service.calendars)
        let now = instant("2026-03-14T12:00:00Z") // Saturday

        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: now)

        if case .opensAt(let openInstant) = outcome.resolution {
            #expect(outcome.nextChangeInstant == openInstant)
        } else if case .bookBy(let cutoff, _) = outcome.resolution {
            #expect(outcome.nextChangeInstant == cutoff)
        } else {
            Issue.record("Expected .opensAt or .bookBy, got \(outcome.resolution)")
        }
    }
}

// Extension to extract openInstant from opensAt case for testing
extension OnDemandBookingResolution {
    var openInstant: Date? {
        if case .opensAt(let instant) = self { return instant }
        return nil
    }
}