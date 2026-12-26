//
//  OnDemandAvailabilityTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_cast

/// Spec 2.5 and 2.6 against the Charlevoix (America/Detroit, same-day) and
/// Alexandria (America/Los_Angeles, advance) fixtures. March 2026: DST began
/// on Sunday the 8th in both zones, so Detroit is UTC−4 and LA is UTC−7.
@MainActor
@Suite(.serialized)
final class OnDemandAvailabilityTests: OBATestCase {

    private let detroit = TimeZone(identifier: "America/Detroit")!
    private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!

    private func instant(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// Charlevoix `id` with the whole response JSON rewritten by `transform`.
    private func charlevoix(_ id: String, rewriting transform: ((inout [String: Any]) -> Void)? = nil) throws -> OnDemandService {
        let data = Fixtures.loadData(file: "ondemand_services_for_agency_charlevoix.json")
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        transform?(&json)
        let list = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[OnDemandService]>.self, from: JSONSerialization.data(withJSONObject: json)).list
        return try #require(list.first { $0.id == id })
    }

    /// Alexandria with the whole response JSON rewritten by `transform`.
    private func alexandria(rewriting transform: ((inout [String: Any]) -> Void)? = nil) throws -> OnDemandService {
        let data = Fixtures.loadData(file: "ondemand_service_alexandria.json")
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        transform?(&json)
        return try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<OnDemandService>.self, from: JSONSerialization.data(withJSONObject: json)).entry
    }

    /// Rewrites every element of `data.references[key]`.
    private func rewriteReferences(_ json: inout [String: Any], _ key: String, _ transform: (inout [String: Any]) -> Void) {
        var body = json["data"] as! [String: Any]
        var references = body["references"] as! [String: Any]
        references[key] = (references[key] as! [[String: Any]]).map { element in
            var element = element
            transform(&element)
            return element
        }
        body["references"] = references
        json["data"] = body
    }

    /// Rewrites every rule of every service in the response (`entry` or `list`).
    private func rewriteRules(_ json: inout [String: Any], _ transform: (inout [String: Any]) -> Void) {
        var body = json["data"] as! [String: Any]
        func rewritten(_ service: [String: Any]) -> [String: Any] {
            var service = service
            service["rules"] = (service["rules"] as! [[String: Any]]).map { rule in
                var rule = rule
                transform(&rule)
                return rule
            }
            return service
        }
        if let entry = body["entry"] as? [String: Any] {
            body["entry"] = rewritten(entry)
        }
        if let list = body["list"] as? [[String: Any]] {
            body["list"] = list.map(rewritten)
        }
        json["data"] = body
    }

    private func availability(_ service: OnDemandService, at now: Date) -> OnDemandAvailability {
        OnDemandAvailability.evaluate(service: service, timeZone: service.timeZone, now: now)
    }

    // MARK: - Running now

    /// Tuesday 2026-03-10 12:00 EDT: CC1 (07:20–16:40, same-day, 90 min notice) is open.
    @Test func `Running inside the window is open now until the window end`() throws {
        let result = availability(try charlevoix("CC_CC1"), at: instant("2026-03-10T16:00:00Z"))
        #expect(result.runningNow)
        #expect(result.runningUntil == instant("2026-03-10T20:40:00Z"))
        #expect(result.bookableNow)
        #expect(result.bookingTier == .sameDay)
        #expect(result.status == .openNow(until: instant("2026-03-10T20:40:00Z")))
        #expect(result.tags == [.sameDayBooking])
        #expect(result.usabilityTier == OnDemandAvailability.openNowTier)
    }

    /// 16:00 EDT: still running, but the 15:10 same-day cutoff has passed, so
    /// the service is not bookable now and reads as opening tomorrow: status
    /// step 3 takes the first window after the current one, while the
    /// `nextRunStart` field itself stays nil because the service is running.
    @Test func `Running past the cutoff is not bookable now and opens tomorrow`() throws {
        let result = availability(try charlevoix("CC_CC1"), at: instant("2026-03-10T20:00:00Z"))
        #expect(result.runningNow)
        #expect(!result.bookableNow)
        #expect(result.nextRunStart == nil)
        #expect(result.status == .opensAt(instant("2026-03-11T11:20:00Z")))
        #expect(result.nextBookableServiceDate == ServiceDate(year: 2026, month: 3, day: 11))
        #expect(result.usabilityTier == OnDemandAvailability.advanceTier)
        // Tomorrow's 90-minute cutoff is 15:10 EDT; the tier-3 bar title reads this line.
        #expect(result.bookingResolution == .bookBy(cutoff: instant("2026-03-11T19:10:00Z"), travelDate: ServiceDate(year: 2026, month: 3, day: 11)))
    }

    /// 03:00 EDT Tuesday: not running yet; today is still bookable, so tier 2.
    @Test func `Before the window opens today is same-day tier`() throws {
        let result = availability(try charlevoix("CC_CC1"), at: instant("2026-03-10T07:00:00Z"))
        #expect(!result.runningNow)
        #expect(result.runningUntil == nil)
        #expect(result.nextRunStart == instant("2026-03-10T11:20:00Z"))
        #expect(result.status == .opensAt(instant("2026-03-10T11:20:00Z")))
        #expect(result.usabilityTier == OnDemandAvailability.sameDayTier)
    }

    /// Sunday 12:00 EDT: CC1 has no Sunday calendar; next run is Monday 07:20.
    @Test func `On a day without service the next run start is the next active day`() throws {
        let result = availability(try charlevoix("CC_CC1"), at: instant("2026-03-15T16:00:00Z"))
        #expect(!result.runningNow)
        #expect(result.nextRunStart == instant("2026-03-16T11:20:00Z"))
        #expect(result.status == .opensAt(instant("2026-03-16T11:20:00Z")))
        #expect(result.usabilityTier == OnDemandAvailability.advanceTier)
    }

    /// Alexandria Mon–Sat 05:00–24:50: at Sunday 00:30 LA the Saturday window
    /// still contains now, found through `today − 1`. The advance rule's
    /// cutoff for Saturday passed on Friday, so the status is the book-by line.
    @Test func `A window crossing 24 hours is found from the previous service day`() throws {
        let result = availability(try alexandria(), at: instant("2026-03-15T07:30:00Z"))
        #expect(result.runningNow)
        #expect(result.runningUntil == instant("2026-03-15T07:50:00Z"))
        #expect(!result.bookableNow)
        #expect(result.bookingTier == .advance)
        guard case .bookBy(let deadline, let travelDate) = result.status else {
            Issue.record("expected bookBy, got \(result.status)")
            return
        }
        #expect(travelDate == ServiceDate(year: 2026, month: 3, day: 16))
        #expect(deadline == instant("2026-03-16T00:00:00Z"), "Sunday 17:00 LA for a Monday ride")
    }

    /// The same Saturday window with a type-1 rule: `bookableNow` is evaluated
    /// for the service date whose window contains now (Saturday), not today.
    @Test func `bookableNow evaluates the previous service day for a window past midnight`() throws {
        func alexandriaSameDay(minimumMinutes: Int) throws -> OnDemandService {
            try alexandria { json in
                self.rewriteReferences(&json, "bookingRules") { rule in
                    rule["bookingType"] = 1
                    rule["priorNoticeDurationMin"] = minimumMinutes
                    rule["priorNoticeLastDay"] = nil
                    rule["priorNoticeLastTime"] = nil
                    rule["priorNoticeStartDay"] = nil
                    rule["priorNoticeStartTime"] = nil
                }
            }
        }
        let now = instant("2026-03-15T07:30:00Z") // Sunday 00:30 LA

        let closed = availability(try alexandriaSameDay(minimumMinutes: 30), at: now)
        #expect(closed.runningNow)
        #expect(!closed.bookableNow, "Saturday's cutoff was 00:20")

        let open = availability(try alexandriaSameDay(minimumMinutes: 5), at: now)
        #expect(open.bookableNow, "Saturday's cutoff is 00:45")
        #expect(open.status == .openNow(until: instant("2026-03-15T07:50:00Z")))
        #expect(open.usabilityTier == OnDemandAvailability.openNowTier)
    }

    /// All-null pickup times run the whole service day; consecutive active
    /// days abut, so `runningUntil` is nil and the copy reads "Open".
    @Test func `All-day service on consecutive days has no running-until instant`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = nil
                rule["endPickupTime"] = nil
            }
            self.rewriteReferences(&json, "bookingRules") { rule in rule["bookingType"] = 0 }
        }
        let result = availability(service, at: instant("2026-03-10T10:00:00Z")) // Tuesday 03:00 LA
        #expect(result.runningNow)
        #expect(result.runningUntil == nil)
        #expect(result.bookingTier == .realTime)
        #expect(result.status == .openNow(until: nil))
        #expect(result.tags == [.noNoticeNeeded])
    }

    @Test func `All-day service before an inactive day keeps its running-until instant`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = nil
                rule["endPickupTime"] = nil
            }
            self.rewriteReferences(&json, "bookingRules") { rule in rule["bookingType"] = 0 }
            self.rewriteReferences(&json, "calendars") { calendar in
                if calendar["id"] as? String == "5088_c_71675_b_85952_d_64" { calendar["days"] = [] }
            }
        }
        let result = availability(service, at: instant("2026-03-14T10:00:00Z")) // Saturday 03:00 LA
        #expect(result.runningNow)
        #expect(result.runningUntil == instant("2026-03-15T07:00:00Z"), "Sunday 00:00 LA; Sunday is no longer active")
    }

    /// A 24/7 service must stay continuous across a DST transition: the
    /// wall-clock day is 23h or 25h long that week, but an all-day window's
    /// true midnight-to-midnight boundaries still abut exactly (ruling:
    /// spec §2.5 — windows must use calendar `startOfDay`, not the fixed
    /// `anchor + 24h` offset).
    @Test func `All-day service stays continuous across a DST transition`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = nil
                rule["endPickupTime"] = nil
            }
            self.rewriteReferences(&json, "bookingRules") { rule in rule["bookingType"] = 0 }
        }
        // Spring forward is 2026-03-08; noon LA on the day before is still PST.
        let springForward = availability(service, at: instant("2026-03-07T20:00:00Z"))
        #expect(springForward.runningNow)
        #expect(springForward.runningUntil == nil)

        // Fall back is 2026-11-01; noon LA on the day before is still PDT.
        let fallBack = availability(service, at: instant("2026-10-31T19:00:00Z"))
        #expect(fallBack.runningNow)
        #expect(fallBack.runningUntil == nil)
    }

    @Test func `An excepted date removes today from service`() throws {
        let service = try charlevoix("CC_CC1") { json in
            self.rewriteReferences(&json, "calendars") { calendar in
                if calendar["id"] as? String == "CC_mon-tues-wed-thurs-fri" { calendar["exceptedDates"] = ["2026-03-10"] }
            }
        }
        let result = availability(service, at: instant("2026-03-10T16:00:00Z"))
        #expect(!result.runningNow)
        #expect(result.nextRunStart == instant("2026-03-11T11:20:00Z"))
    }

    @Test func `An added calendar makes a Sunday active`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            var calendars = references["calendars"] as! [[String: Any]]
            calendars.append(["id": "CC_sat_added_20260315", "days": ["sun"], "startDate": "2026-03-15", "endDate": "2026-03-15", "exceptedDates": []])
            references["calendars"] = calendars
            body["references"] = references
            json["data"] = body
            self.rewriteRules(&json) { rule in
                if (rule["pickupBookingRuleId"] as? String) == "CC_booking_rule_CC1" {
                    rule["calendarIds"] = ["CC_mon-tues-wed-thurs-fri", "CC_sat", "CC_sat_added_20260315"]
                }
            }
        }
        let result = availability(service, at: instant("2026-03-15T16:00:00Z"))
        #expect(result.runningNow)
    }

    @Test func `After the last window of the day the next run start is tomorrow`() throws {
        let result = availability(try charlevoix("CC_CC1"), at: instant("2026-03-10T21:00:00Z")) // 17:00 EDT
        #expect(!result.runningNow)
        #expect(result.nextRunStart == instant("2026-03-11T11:20:00Z"))
    }

    // MARK: - Booking tier and status

    @Test func `Booking tier follows the pickup booking rule type`() throws {
        let now = instant("2026-03-10T16:00:00Z")
        #expect(availability(try charlevoix("CC_CC3"), at: now).bookingTier == .realTime)
        #expect(availability(try charlevoix("CC_CC1"), at: now).bookingTier == .sameDay)
        #expect(availability(try alexandria(), at: now).bookingTier == .advance)
        #expect(availability(try charlevoix("CC_CC3"), at: now).tags == [.noNoticeNeeded])
        #expect(availability(try alexandria(), at: now).tags == [.advanceBooking])
    }

    /// Two rules active on the same day, one real-time and one advance: the
    /// least demanding wins.
    @Test func `Mixed booking types resolve to the least demanding`() throws {
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            var rules = references["bookingRules"] as! [[String: Any]]
            var realTime = rules[0]
            realTime["id"] = "5088_booking_realtime"
            realTime["bookingType"] = 0
            rules.append(realTime)
            references["bookingRules"] = rules
            body["references"] = references
            var entry = body["entry"] as! [String: Any]
            var entryRules = entry["rules"] as! [[String: Any]]
            var extra = entryRules[0]
            extra["pickupBookingRuleId"] = "5088_booking_realtime"
            entryRules.append(extra)
            entry["rules"] = entryRules
            body["entry"] = entry
            json["data"] = body
        }
        let result = availability(service, at: instant("2026-03-10T16:00:00Z"))
        #expect(result.bookingTier == .realTime)
        #expect(result.tags == [.noNoticeNeeded])
    }

    /// A second rule picks up exactly where CC1's window ends: running past
    /// CC1's cutoff must find that adjacent same-day window, not skip past it
    /// to tomorrow (ruling: the past-cutoff search must include a window
    /// starting exactly at the boundary).
    @Test func `Running past cutoff finds an adjacent same-day window, not tomorrow`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            body["list"] = (body["list"] as! [[String: Any]]).map { service in
                guard service["id"] as? String == "CC_CC1" else { return service }
                var service = service
                var rules = service["rules"] as! [[String: Any]]
                var second = rules[0]
                second["startPickupTime"] = "16:40:00"
                second["endPickupTime"] = "21:40:00"
                second["pickupBookingRuleId"] = "CC_booking_rule_CC3"
                second["dropOffBookingRuleId"] = "CC_booking_rule_CC3"
                rules.append(second)
                service["rules"] = rules
                return service
            }
            json["data"] = body
        }
        // 15:30 EDT: past CC1's 15:10 cutoff, before its 16:40 window end.
        let result = availability(service, at: instant("2026-03-10T19:30:00Z"))
        #expect(result.runningNow)
        #expect(!result.bookableNow)
        #expect(result.status == .opensAt(instant("2026-03-10T20:40:00Z")))
    }

    /// Advance booking that has not opened yet is `.bookingOpens`, not
    /// `.opensAt`: the booking window opens then, the service does not.
    @Test func `Advance booking not yet open is bookingOpens`() throws {
        let service = try alexandria { json in
            self.rewriteReferences(&json, "bookingRules") { rule in
                rule["priorNoticeStartDay"] = 1
                rule["priorNoticeStartTime"] = "00:00:00"
            }
        }
        // Sunday 2026-03-08 20:00 LA: Monday's cutoff (Sunday 17:00) passed,
        // Tuesday's booking opens Monday 00:00.
        let result = availability(service, at: instant("2026-03-09T03:00:00Z"))
        #expect(result.status == .bookingOpens(instant("2026-03-09T07:00:00Z")))
    }

    @Test func `Advance status is chosen even while the service is running`() throws {
        let result = availability(try alexandria(), at: instant("2026-03-10T23:00:00Z")) // Tuesday 16:00 LA, running
        #expect(result.runningNow)
        guard case .bookBy = result.status else {
            Issue.record("expected bookBy, got \(result.status)")
            return
        }
    }

    @Test func `Service-level next bookable date is the minimum over rules`() throws {
        // Tuesday 16:00 LA: the Mon–Sat rule books Wednesday; the Sunday rule books Sunday.
        let result = availability(try alexandria(), at: instant("2026-03-10T23:00:00Z"))
        #expect(result.nextBookableServiceDate == ServiceDate(year: 2026, month: 3, day: 11))
    }

    @Test func `Missing timezone yields unknown everything and tier five`() throws {
        let service = try alexandria { json in
            self.rewriteReferences(&json, "agencies") { agency in agency["timezone"] = "Nowhere/Unknown" }
        }
        #expect(service.timeZone == nil)
        let result = availability(service, at: instant("2026-03-10T16:00:00Z"))
        #expect(result == .unknown)
        #expect(result.usabilityTier == OnDemandAvailability.unknownTier)
        #expect(result.tags.isEmpty)
    }

    /// Review Focus 1: calendars the references do not carry.
    @Test func `Unknown calendars yield an unknown status, not closed`() throws {
        let service = try charlevoix("CC_CC1") { json in
            self.rewriteRules(&json) { rule in rule["calendarIds"] = ["CC_missing"] }
        }
        let result = availability(service, at: instant("2026-03-10T16:00:00Z"))
        #expect(!result.runningNow)
        #expect(result.nextRunStart == nil)
        #expect(result.status == .unknown)
        #expect(result.usabilityTier == OnDemandAvailability.unknownTier)
    }

    @Test func `A service with no rules is unknown`() throws {
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["rules"] = []
            body["entry"] = entry
            json["data"] = body
        }
        #expect(availability(service, at: instant("2026-03-10T16:00:00Z")).status == .unknown)
    }

    @Test func `Calendars that ended make the service closed`() throws {
        let service = try charlevoix("CC_CC1") { json in
            self.rewriteReferences(&json, "calendars") { calendar in calendar["endDate"] = "2026-03-01" }
        }
        let result = availability(service, at: instant("2026-03-10T16:00:00Z"))
        #expect(result.status == .closed)
        #expect(result.usabilityTier == OnDemandAvailability.unknownTier)
    }

    /// 16:00 EDT on the calendars' last day: still running, but past the
    /// 15:10 cutoff with no later window, so nothing more can be booked.
    @Test func `Running past the cutoff on the last service day is closed`() throws {
        let service = try charlevoix("CC_CC1") { json in
            self.rewriteReferences(&json, "calendars") { calendar in calendar["endDate"] = "2026-03-10" }
        }
        let result = availability(service, at: instant("2026-03-10T20:00:00Z"))
        #expect(result.runningNow)
        #expect(!result.bookableNow)
        #expect(result.status == .closed)
    }

    /// 17:00 EDT on the calendars' last day: the 07:20–16:40 window has now ended
    /// and no future service days exist, so status must stay `.closed` rather than
    /// falling back to `.unknown` while `today` is still the final calendar date (`#2210`).
    @Test func `After the last window closes on the final service day is closed`() throws {
        let service = try charlevoix("CC_CC1") { json in
            self.rewriteReferences(&json, "calendars") { calendar in calendar["endDate"] = "2026-03-10" }
        }
        let result = availability(service, at: instant("2026-03-10T21:00:00Z"))
        #expect(!result.runningNow)
        #expect(result.nextRunStart == nil)
        #expect(result.status == .closed)
        #expect(result.usabilityTier == OnDemandAvailability.unknownTier)
    }

    /// Same final-day post-close case for a real-time (no-booking-rule) service:
    /// both `status` and `bookingResolution` must report `.closed` (`#2210`).
    @Test func `Real-time service after its last window closes on the final service day is closed`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["pickupBookingRuleId"] = NSNull()
                rule["dropOffBookingRuleId"] = NSNull()
                rule["startPickupTime"] = "09:00:00"
                rule["endPickupTime"] = "17:00:00"
            }
            self.rewriteReferences(&json, "calendars") { calendar in calendar["endDate"] = "2026-03-10" }
        }
        let result = availability(service, at: instant("2026-03-11T01:00:00Z")) // Tuesday 18:00 PDT
        #expect(!result.runningNow)
        #expect(result.bookingTier == .realTime)
        #expect(result.status == .closed)
        #expect(result.bookingResolution == .closed)
    }

    @Test func `Certification requirement adds the eligibility tag and tier four`() throws {
        let service = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            body["list"] = (body["list"] as! [[String: Any]]).map { service in
                var service = service
                service["eligibility"] = ["requirement": "certificationRequired", "infoUrl": nil]
                return service
            }
            json["data"] = body
        }
        let result = availability(service, at: instant("2026-03-10T16:00:00Z"))
        #expect(result.tags == [.sameDayBooking, .eligibilityRequired])
        #expect(result.usabilityTier == OnDemandAvailability.eligibilityTier)
    }

    // MARK: - Next change

    /// Running at 12:00 EDT: the window ends 16:40 but the 15:10 cutoff comes first.
    @Test func `Next change instant is the earliest boundary`() throws {
        let result = availability(try charlevoix("CC_CC1"), at: instant("2026-03-10T16:00:00Z"))
        #expect(result.nextChangeInstant == instant("2026-03-10T19:10:00Z"))
    }

    /// 23:00 EDT: CC1 isn't running and nothing else changes before local
    /// midnight, so the next change is the agency-zone midnight rollover
    /// itself — `usabilityTier` depends on `today` (ruling: spec §2.5).
    @Test func `Next change instant includes the agency midnight rollover`() throws {
        let result = availability(try charlevoix("CC_CC1"), at: instant("2026-03-11T03:00:00Z"))
        #expect(result.nextChangeInstant == instant("2026-03-11T04:00:00Z"))
    }

    /// A continuous real-time service has no cutoff, opening or running-until
    /// boundary, but the midnight rollover still gives it a non-nil next
    /// change instant.
    @Test func `All-day real-time service still reports a next change instant`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = nil
                rule["endPickupTime"] = nil
            }
            self.rewriteReferences(&json, "bookingRules") { rule in rule["bookingType"] = 0 }
        }
        let result = availability(service, at: instant("2026-03-10T10:00:00Z")) // Tuesday 03:00 LA
        #expect(result.nextChangeInstant != nil)
    }

    /// On DST transition eves, `BookingDeadlineEvaluator.anchor(tomorrow)` lands
    /// 1 hour before (spring-forward) or 1 hour after (fall-back) true midnight.
    /// `nextChangeInstant` must still target exact agency-zone wall-clock midnight
    /// (`#2176`).
    @Test func `Next change instant lands on true wall-clock midnight on DST transition eves`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = nil
                rule["endPickupTime"] = nil
                rule["pickupBookingRuleId"] = NSNull()
                rule["dropOffBookingRuleId"] = NSNull()
            }
        }

        // Spring-forward eve in America/Los_Angeles (2026-03-07, PST = UTC-8):
        // true midnight of 2026-03-08 is 08:00Z, whereas anchor(2026-03-08) is 07:00Z.
        let springMidnight = instant("2026-03-08T08:00:00Z")
        let springBeforeAnchor = availability(service, at: instant("2026-03-08T06:30:00Z"))
        #expect(springBeforeAnchor.nextChangeInstant == springMidnight)

        // Between 07:00Z (anchor) and 08:00Z (true midnight), nextChangeInstant must not drop to nil.
        let springAfterAnchor = availability(service, at: instant("2026-03-08T07:30:00Z"))
        #expect(springAfterAnchor.nextChangeInstant == springMidnight)

        // Fall-back eve in America/Los_Angeles (2026-10-31, PDT = UTC-7):
        // true midnight of 2026-11-01 is 07:00Z, whereas anchor(2026-11-01) is 08:00Z.
        let fallMidnight = instant("2026-11-01T07:00:00Z")
        let fallEve = availability(service, at: instant("2026-11-01T06:00:00Z"))
        #expect(fallEve.nextChangeInstant == fallMidnight)
    }

    /// On a fall-back DST day, an all-day window starts at wall-clock midnight
    /// (`startOfDay`, 07:00Z) which is 1 hour earlier than `anchor` (08:00Z).
    /// `nextWindowStart`'s early-exit check must not stop before inspecting that day.
    @Test func `Next run start does not skip an all-day window on a fall-back DST day`() throws {
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            var rules = entry["rules"] as! [[String: Any]]
            // Mon-Sat rule: starts 24:30 on 2026-10-31 -> 2026-11-01T07:30:00Z.
            rules[0]["startPickupTime"] = "24:30:00"
            rules[0]["endPickupTime"] = "25:00:00"
            // Sunday rule: all-day on 2026-11-01 -> starts at true midnight 2026-11-01T07:00:00Z.
            rules[1]["startPickupTime"] = nil
            rules[1]["endPickupTime"] = nil
            entry["rules"] = rules
            body["entry"] = entry
            json["data"] = body
            self.rewriteReferences(&json, "bookingRules") { rule in rule["bookingType"] = 0 }
        }

        let result = availability(service, at: instant("2026-11-01T06:00:00Z"))
        #expect(!result.runningNow)
        #expect(result.nextRunStart == instant("2026-11-01T07:00:00Z"))
    }

    /// On a spring-forward DST day, a non-all-day `00:00:00` rule starts at
    /// `anchor` (07:00Z), which is 1 hour earlier than `startOfDay` (08:00Z).
    /// `nextWindowStart`'s early-exit bound must still inspect that day.
    @Test func `Next run start does not skip a midnight-anchored window on a spring-forward DST day`() throws {
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            var rules = entry["rules"] as! [[String: Any]]
            // Mon-Sat rule: starts 23:30 on 2026-03-07 -> 2026-03-08T07:30:00Z.
            rules[0]["startPickupTime"] = "23:30:00"
            rules[0]["endPickupTime"] = "23:45:00"
            // Sunday rule: starts 00:00:00 on 2026-03-08 -> anchor(2026-03-08) = 2026-03-08T07:00:00Z.
            rules[1]["startPickupTime"] = "00:00:00"
            rules[1]["endPickupTime"] = "12:00:00"
            entry["rules"] = rules
            body["entry"] = entry
            json["data"] = body
            self.rewriteReferences(&json, "bookingRules") { rule in rule["bookingType"] = 0 }
        }

        let result = availability(service, at: instant("2026-03-08T06:00:00Z"))
        #expect(!result.runningNow)
        #expect(result.nextRunStart == instant("2026-03-08T07:00:00Z"))
    }

    /// When a continuous all-day rule is running but not bookable (`runningUntil == nil`,
    /// `nextRunStart == nil`), a timed rule opening later the same evening is held in
    /// `nextOpening` and must still drive `nextChangeInstant` rather than waiting until midnight.
    @Test func `Next change instant includes nextOpening when continuous unbookable rule runs`() throws {
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            var rules = entry["rules"] as! [[String: Any]]
            for index in rules.indices {
                rules[index]["startPickupTime"] = nil
                rules[index]["endPickupTime"] = nil
                rules[index]["pickupBookingRuleId"] = "missing_booking_rule"
            }
            var lateWindow = rules[0]
            lateWindow["startPickupTime"] = "23:00:00"
            lateWindow["endPickupTime"] = "24:00:00"
            lateWindow["pickupBookingRuleId"] = NSNull()
            lateWindow["dropOffBookingRuleId"] = NSNull()
            rules.append(lateWindow)
            entry["rules"] = rules
            body["entry"] = entry
            json["data"] = body
        }

        // An ordinary Tuesday, 22:00 PDT (2026-03-11T05:00:00Z): the late window opens at
        // 23:00 PDT (06:00Z), an hour before midnight (07:00Z). Not a DST eve, where the
        // service-day anchor lands an hour early and can hide a missing `nextOpening`.
        let result = availability(service, at: instant("2026-03-11T05:00:00Z"))
        let expectedOpening = instant("2026-03-11T06:00:00Z")
        #expect(result.runningNow)
        #expect(result.runningUntil == nil)
        #expect(!result.bookableNow)
        #expect(result.status == .opensAt(expectedOpening))
        #expect(result.nextChangeInstant == expectedOpening)
    }

    // MARK: - Resolution and relative formatting

    @Test func `Booking resolution carries the cutoff instant and travel date`() throws {
        let service = try alexandria()
        let evaluator = BookingDeadlineEvaluator(timeZone: losAngeles, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: instant("2026-03-10T23:00:00Z"))
        #expect(outcome.resolution == .bookBy(cutoff: instant("2026-03-11T00:00:00Z"), travelDate: ServiceDate(year: 2026, month: 3, day: 11)))
        #expect(outcome.nextChangeInstant == instant("2026-03-11T00:00:00Z"))
    }

    /// A no-booking-rule service whose operating window has ended on its final
    /// active calendar day has nothing left to book: `bookingResolution` must
    /// report `.closed`, not `.noNoticeRequired` (`#2183`).
    @Test func `Booking resolution is closed after a no-booking-rule service's final window ends`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["pickupBookingRuleId"] = NSNull()
                rule["dropOffBookingRuleId"] = NSNull()
                rule["startPickupTime"] = "09:00:00"
                rule["endPickupTime"] = "17:00:00"
            }
            self.rewriteReferences(&json, "calendars") { calendar in
                calendar["endDate"] = "2026-03-10"
            }
        }

        // Tuesday 18:00 PDT (2026-03-11T01:00:00Z): 1 hour after final day's 17:00 end.
        let result = availability(service, at: instant("2026-03-11T01:00:00Z"))
        #expect(!result.runningNow)
        #expect(result.nextBookableServiceDate == nil)
        #expect(result.bookingResolution == .closed)
    }

    /// When a no-booking-rule rule's final window for today has already ended,
    /// `OnDemandBookingResolution` must skip that ended date so another rule's
    /// upcoming booking deadline is not hidden behind `.noNoticeRequired` (`#2183`).
    @Test func `Booking resolution skips an ended no-booking-rule window so a later booking rule surfaces`() throws {
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            var rules = entry["rules"] as! [[String: Any]]
            // Mon-Sat rule: no booking rule, 09:00-17:00, ends on 2026-03-10.
            rules[0]["pickupBookingRuleId"] = NSNull()
            rules[0]["dropOffBookingRuleId"] = NSNull()
            rules[0]["startPickupTime"] = "09:00:00"
            rules[0]["endPickupTime"] = "17:00:00"
            entry["rules"] = rules
            body["entry"] = entry
            json["data"] = body
            self.rewriteReferences(&json, "calendars") { calendar in
                if calendar["id"] as? String == "5088_c_71675_b_85952_d_63" {
                    calendar["endDate"] = "2026-03-10"
                }
            }
        }

        // Tuesday 18:00 PDT: Mon-Sat rule ended at 17:00; Sunday's advance rule (2026-03-15)
        // has cutoff Saturday 2026-03-14 17:00 PDT (2026-03-15T00:00:00Z).
        let result = availability(service, at: instant("2026-03-11T01:00:00Z"))
        let sunday = ServiceDate(year: 2026, month: 3, day: 15)
        let sundayCutoff = instant("2026-03-15T00:00:00Z")
        #expect(result.nextBookableServiceDate == sunday)
        #expect(result.bookingResolution == .bookBy(cutoff: sundayCutoff, travelDate: sunday))
    }

    /// Positive control: after today's no-booking-rule window closes, a service
    /// that still runs tomorrow keeps `.noNoticeRequired` for tomorrow.
    @Test func `Booking resolution stays noNoticeRequired when a no-booking-rule service runs tomorrow`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["pickupBookingRuleId"] = NSNull()
                rule["dropOffBookingRuleId"] = NSNull()
                rule["startPickupTime"] = "09:00:00"
                rule["endPickupTime"] = "17:00:00"
            }
        }

        let result = availability(service, at: instant("2026-03-11T01:00:00Z"))
        #expect(result.nextBookableServiceDate == ServiceDate(year: 2026, month: 3, day: 11))
        #expect(result.bookingResolution == .noNoticeRequired)
    }

    @Test func `Relative date time reads tomorrow for the next day`() {
        let text = OnDemandServiceSummary.formattedRelativeDateTime(
            instant("2026-03-11T11:20:00Z"),
            now: instant("2026-03-10T16:00:00Z"),
            timeZone: detroit,
            locale: Locale(identifier: "en_US")
        )
        #expect(text.localizedCaseInsensitiveContains("tomorrow"), Comment(rawValue: text))
        #expect(text.contains("7:20"), Comment(rawValue: text))
    }

    // MARK: - Explainable eligibility tests

    @Test func `Availability carries explainable eligibility reason for open and late services`() throws {
        // Tuesday 12:00 EDT: CC1 is open now and eligible to book
        let openResult = availability(try charlevoix("CC_CC1"), at: instant("2026-03-10T16:00:00Z"))
        #expect(openResult.eligibilityReason.isEligible)
        if case .eligible(let cutoff) = openResult.eligibilityReason {
            #expect(cutoff == instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .eligible reason, got \(openResult.eligibilityReason)")
        }

        // Running past cutoff on the last day -> no next bookable date, falls back to today -> tooLate
        let lastDayService = try charlevoix("CC_CC1") { json in
            self.rewriteReferences(&json, "calendars") { calendar in calendar["endDate"] = "2026-03-10" }
        }
        let lateResult = availability(lastDayService, at: instant("2026-03-10T20:00:00Z"))
        #expect(!lateResult.eligibilityReason.isEligible)
        if case .tooLate(let cutoff) = lateResult.eligibilityReason {
            #expect(cutoff == instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .tooLate reason, got \(lateResult.eligibilityReason)")
        }
    }

    @Test func `Availability carries explainable eligibility reason for missing timezone`() throws {
        let service = try charlevoix("CC_CC1")
        let result = OnDemandAvailability.evaluate(service: service, timeZone: nil, now: instant("2026-03-10T16:00:00Z"))
        #expect(result.eligibilityReason == .unavailable(.missingTimeZone))
        #expect(!result.eligibilityReason.isEligible)
        #expect(result.eligibilityReason.domainExplanation.contains("time zone is unknown"))
    }

    @Test func `Availability carries explainable eligibility reason for certification requirement`() throws {
        let certified = try charlevoix("CC_CC1") { json in
            var list = (json["data"] as! [String: Any])["list"] as! [[String: Any]]
            list[0]["eligibility"] = ["requirement": "certificationRequired", "infoUrl": NSNull()]
            var data = json["data"] as! [String: Any]
            data["list"] = list
            json["data"] = data
        }
        let result = availability(certified, at: instant("2026-03-10T16:00:00Z"))
        #expect(result.eligibilityReason == .unavailable(.certificationRequired))
        #expect(!result.eligibilityReason.isEligible)
        #expect(result.eligibilityReason.domainExplanation.contains("certification"))
    }

    @Test func `Availability evaluateEligibility explains service dates and expired calendars`() throws {
        let service = try charlevoix("CC_CC1")
        // Sunday 2026-03-15: CC1 only operates Mon-Fri
        let sundayDate = ServiceDate("2026-03-15")!
        let sundayReason = OnDemandAvailability.evaluateEligibility(
            service: service,
            timeZone: service.timeZone,
            travelDate: sundayDate,
            now: instant("2026-03-10T16:00:00Z")
        )
        #expect(sundayReason == .unavailable(.noServiceOnDate(sundayDate)))

        // Distant future date after all calendars ended
        let futureDate = ServiceDate("2030-01-01")!
        let futureReason = OnDemandAvailability.evaluateEligibility(
            service: service,
            timeZone: service.timeZone,
            travelDate: futureDate,
            now: instant("2026-03-10T16:00:00Z")
        )
        #expect(futureReason == .unavailable(.serviceEnded))
    }

    @Test func `Availability eligibility reason for prior-day advance booking service agrees with status after cutoff`() throws {
        let service = try alexandria()

        // Tuesday 12:00 PDT (19:00 UTC) before 17:00 PDT cutoff: bookable for Wednesday
        let noonResult = availability(service, at: instant("2026-03-10T19:00:00Z"))
        let wednesday = ServiceDate("2026-03-11")!
        let todayCutoff = instant("2026-03-11T00:00:00Z")
        #expect(noonResult.nextBookableServiceDate == wednesday)
        #expect(noonResult.status == .bookBy(deadline: todayCutoff, travelDate: wednesday))
        #expect(noonResult.eligibilityReason == .eligible(cutoff: todayCutoff))

        // Tuesday 18:00 PDT (01:00 UTC next day) after 17:00 PDT cutoff:
        // Wednesday is no longer bookable; next bookable is Thursday 2026-03-12, cutoff tomorrow at 17:00 PDT
        let eveningResult = availability(service, at: instant("2026-03-11T01:00:00Z"))
        let thursday = ServiceDate("2026-03-12")!
        let tomorrowCutoff = instant("2026-03-12T00:00:00Z")
        #expect(eveningResult.nextBookableServiceDate == thursday)
        #expect(eveningResult.status == .bookBy(deadline: tomorrowCutoff, travelDate: thursday))
        #expect(eveningResult.eligibilityReason == .eligible(cutoff: tomorrowCutoff))
    }

    @Test func `Availability for rule without pickup booking rule handles closed operating window`() throws {
        let service = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            var rules = entry["rules"] as! [[String: Any]]
            rules[0]["pickupBookingRuleId"] = NSNull()
            rules[0]["startPickupTime"] = "09:00:00"
            rules[0]["endPickupTime"] = "17:00:00"
            entry["rules"] = rules
            body["entry"] = entry
            json["data"] = body
        }

        // Tuesday 18:00 PDT (2026-03-11T01:00:00Z) - after today's 17:00 PDT window ended
        let now = instant("2026-03-11T01:00:00Z")
        let result = availability(service, at: now)
        #expect(!result.runningNow)
        #expect(!result.bookableNow)
        // Today's last pickup has passed, so the next bookable date is
        // Wednesday, and the reason agrees with it.
        let wednesday = ServiceDate("2026-03-11")!
        #expect(result.nextBookableServiceDate == wednesday)
        #expect(result.eligibilityReason == .tooEarly(openInstant: instant("2026-03-11T16:00:00Z")))
        #expect(result.usabilityTier == OnDemandAvailability.advanceTier)

        // For today's date, eligibility is tooLate
        let today = ServiceDate("2026-03-10")!
        let todayReason = OnDemandAvailability.evaluateEligibility(
            service: service,
            timeZone: service.timeZone,
            travelDate: today,
            now: now
        )
        let cutoff = instant("2026-03-11T00:00:00Z")
        #expect(todayReason == .tooLate(cutoffInstant: cutoff))
    }

    /// Alexandria rewritten to a 23:00–25:00 no-notice service, with every
    /// calendar ending on `endDate` when given.
    private func overnightService(endDate: String? = nil) throws -> OnDemandService {
        try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = "23:00:00"
                rule["endPickupTime"] = "25:00:00"
                rule["pickupBookingRuleId"] = NSNull()
            }
            if let endDate {
                self.rewriteReferences(&json, "calendars") { calendar in calendar["endDate"] = endDate }
            }
        }
    }

    /// Wednesday 00:30 PDT: Tuesday's 23:00–01:00 window is running, so the
    /// service is bookable for Tuesday's service day, not "opens tonight".
    @Test func `Overnight service past midnight is eligible for the previous service day`() throws {
        let result = availability(try overnightService(), at: instant("2026-03-11T07:30:00Z"))
        #expect(result.runningNow)
        #expect(result.bookableNow)
        #expect(result.status == .openNow(until: instant("2026-03-11T08:00:00Z")))
        #expect(result.nextBookableServiceDate == ServiceDate("2026-03-10")!)
        #expect(result.eligibilityReason == .eligible(cutoff: nil))
    }

    /// The same moment on the calendar's last night: the service is still
    /// running and bookable, so it has not ended yet.
    @Test func `Overnight service past midnight on the last night is still eligible`() throws {
        let result = availability(try overnightService(endDate: "2026-03-10"), at: instant("2026-03-11T07:30:00Z"))
        #expect(result.runningNow)
        #expect(result.bookableNow)
        #expect(result.nextBookableServiceDate == ServiceDate("2026-03-10")!)
        #expect(result.eligibilityReason == .eligible(cutoff: nil))
    }

    /// Once the last night's window has closed, the service has ended.
    @Test func `Overnight service after the last night's window has ended`() throws {
        let result = availability(try overnightService(endDate: "2026-03-10"), at: instant("2026-03-11T08:30:00Z"))
        #expect(!result.runningNow)
        #expect(result.nextBookableServiceDate == nil)
        #expect(result.eligibilityReason == .unavailable(.serviceEnded))
    }

    /// A same-day rule with 15 minutes' notice on Tuesday's 23:00–01:00
    /// window: at 00:30 it is bookable for Tuesday until 00:45, so that is
    /// the next change, not the window's 01:00 end.
    @Test func `Overnight same-day service changes at the previous day's cutoff`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = "23:00:00"
                rule["endPickupTime"] = "25:00:00"
            }
            self.rewriteReferences(&json, "bookingRules") { rule in
                rule["bookingType"] = 1
                rule["priorNoticeDurationMin"] = 15
                rule["priorNoticeLastDay"] = nil
                rule["priorNoticeLastTime"] = nil
                rule["priorNoticeStartDay"] = nil
                rule["priorNoticeStartTime"] = nil
            }
        }
        let cutoff = instant("2026-03-11T07:45:00Z")
        let result = availability(service, at: instant("2026-03-11T07:30:00Z"))
        #expect(result.bookableNow)
        #expect(result.nextBookableServiceDate == ServiceDate("2026-03-10")!)
        #expect(result.eligibilityReason == .eligible(cutoff: cutoff))
        #expect(result.nextChangeInstant == cutoff)
        // The booking line agrees with the eligibility reason (#1867).
        #expect(result.bookingResolution == .bookBy(cutoff: cutoff, travelDate: ServiceDate("2026-03-10")!))
    }

    /// The same overnight rule next to a rule whose booking rule is missing:
    /// the booking line is unknown, but the valid rule's 00:45 cutoff is
    /// still the next change, not the window's 01:00 end.
    @Test func `Overnight cutoff stays the next change next to an unresolved booking rule`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = "23:00:00"
                rule["endPickupTime"] = "25:00:00"
            }
            self.rewriteReferences(&json, "bookingRules") { rule in
                rule["bookingType"] = 1
                rule["priorNoticeDurationMin"] = 15
                rule["priorNoticeLastDay"] = nil
                rule["priorNoticeLastTime"] = nil
                rule["priorNoticeStartDay"] = nil
                rule["priorNoticeStartTime"] = nil
            }
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            var rules = entry["rules"] as! [[String: Any]]
            var dangling = rules[0]
            dangling["pickupBookingRuleId"] = "missing_booking_rule"
            rules.append(dangling)
            entry["rules"] = rules
            body["entry"] = entry
            json["data"] = body
        }
        let result = availability(service, at: instant("2026-03-11T07:30:00Z"))
        #expect(result.bookingResolution == .unknown)
        #expect(result.nextChangeInstant == instant("2026-03-11T07:45:00Z"))
    }

    /// A same-day rule past its cutoff on the last night is too late for the
    /// running service day, not ended.
    @Test func `Overnight same-day service past its cutoff on the last night is too late`() throws {
        let service = try alexandria { json in
            self.rewriteRules(&json) { rule in
                rule["startPickupTime"] = "23:00:00"
                rule["endPickupTime"] = "25:00:00"
            }
            self.rewriteReferences(&json, "calendars") { calendar in calendar["endDate"] = "2026-03-10" }
            self.rewriteReferences(&json, "bookingRules") { rule in
                rule["bookingType"] = 1
                rule["priorNoticeDurationMin"] = 60
                rule["priorNoticeLastDay"] = nil
                rule["priorNoticeLastTime"] = nil
                rule["priorNoticeStartDay"] = nil
                rule["priorNoticeStartTime"] = nil
            }
        }
        let result = availability(service, at: instant("2026-03-11T07:30:00Z"))
        #expect(result.runningNow)
        #expect(!result.bookableNow)
        #expect(result.nextBookableServiceDate == nil)
        #expect(result.eligibilityReason == .tooLate(cutoffInstant: instant("2026-03-11T07:00:00Z")))
        #expect(result.bookingResolution == .closed)
    }

    // MARK: - Multi-window overlap and chaining

    /// Builds a single-day (`2026-03-10`, UTC) Alexandria-shaped service with custom windows and booking rules.
    private func singleDayUTCService(
        rulesSpecification: [(start: String, end: String, bookingRuleID: String?)],
        bookingRules: [[String: Any]] = []
    ) throws -> OnDemandService {
        try alexandria { json in
            self.rewriteReferences(&json, "agencies") { agency in
                agency["timezone"] = "UTC"
            }
            self.rewriteReferences(&json, "calendars") { calendar in
                calendar["startDate"] = "2026-03-10"
                calendar["endDate"] = "2026-03-10"
                calendar["days"] = calendar["id"] as? String == "5088_c_71675_b_85952_d_63" ? ["tue"] : []
            }
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["bookingRules"] = bookingRules
            body["references"] = references

            var entry = body["entry"] as! [String: Any]
            let templateRule = (entry["rules"] as! [[String: Any]])[0]
            entry["rules"] = rulesSpecification.map { spec in
                var rule = templateRule
                rule["calendarIds"] = ["5088_c_71675_b_85952_d_63"]
                rule["startPickupTime"] = spec.start
                rule["endPickupTime"] = spec.end
                let ruleID: Any = spec.bookingRuleID ?? NSNull()
                rule["pickupBookingRuleId"] = ruleID
                rule["dropOffBookingRuleId"] = ruleID
                return rule
            }
            body["entry"] = entry
            json["data"] = body
        }
    }

    @Test func `Overlapping bookable window after cutoff opens instead of reporting closed on final service day`() throws {
        let sameDayNoticeRule: [String: Any] = [
            "id": "same_day_120m",
            "bookingType": 1,
            "priorNoticeDurationMin": 120
        ]
        let service = try singleDayUTCService(
            rulesSpecification: [
                ("08:00:00", "18:00:00", "same_day_120m"),
                ("17:00:00", "19:00:00", nil)
            ],
            bookingRules: [sameDayNoticeRule]
        )

        // At 16:30 UTC, rule A (08:00–18:00, cutoff 16:00) is past its cutoff while
        // overlapping rule B opens at 17:00 UTC without notice.
        let beforeOpening = availability(service, at: instant("2026-03-10T16:30:00Z"))
        let expectedOpening = instant("2026-03-10T17:00:00Z")
        #expect(beforeOpening.runningNow)
        #expect(!beforeOpening.bookableNow)
        #expect(beforeOpening.status == .opensAt(expectedOpening))
        #expect(beforeOpening.nextChangeInstant == expectedOpening)

        let afterOpening = availability(service, at: instant("2026-03-10T17:01:00Z"))
        let expectedEnd = instant("2026-03-10T19:00:00Z")
        #expect(afterOpening.runningNow)
        #expect(afterOpening.bookableNow)
        #expect(afterOpening.status == .openNow(until: expectedEnd))
    }

    @Test func `Overlapping already-expired rule does not mask a later bookable window when past cutoff`() throws {
        let noticeRule: [String: Any] = [
            "id": "same_day_120m",
            "bookingType": 1,
            "priorNoticeDurationMin": 120
        ]
        let service = try singleDayUTCService(
            rulesSpecification: [
                ("08:00:00", "18:00:00", "same_day_120m"),
                ("16:45:00", "17:30:00", "same_day_120m"), // cutoff 15:30 UTC
                ("17:00:00", "19:00:00", nil)
            ],
            bookingRules: [noticeRule]
        )

        let result = availability(service, at: instant("2026-03-10T16:30:00Z"))
        #expect(result.status == .opensAt(instant("2026-03-10T17:00:00Z")))
    }

    @Test func `An early shift contained within the overnight shift keeps its closing time`() throws {
        let service = try alexandria { json in
            self.rewriteReferences(&json, "agencies") { $0["timezone"] = "UTC" }
            self.rewriteReferences(&json, "calendars") { calendar in
                let overnight = calendar["id"] as? String == "5088_c_71675_b_85952_d_63"
                calendar["days"] = overnight ? ["tue"] : ["wed"]
            }
            self.rewriteRules(&json) { rule in
                let overnight = rule["calendarIds"] as? [String] == ["5088_c_71675_b_85952_d_63"]
                rule["startPickupTime"] = overnight ? "22:00:00" : "01:00:00"
                rule["endPickupTime"] = overnight ? "29:00:00" : "02:00:00"
                rule["pickupBookingRuleId"] = NSNull()
            }
        }
        let end = instant("2026-03-11T05:00:00Z")
        for timestamp in ["2026-03-10T23:00:00Z", "2026-03-11T01:30:00Z", "2026-03-11T03:00:00Z"] {
            let result = availability(service, at: instant(timestamp))
            #expect(result.runningUntil == end)
            #expect(result.status == .openNow(until: end))
        }
    }

    @Test func `A contained early shift does not hide a later window reached by multi-day service`() throws {
        let service = try alexandria { json in
            self.rewriteReferences(&json, "agencies") { $0["timezone"] = "UTC" }
            self.rewriteReferences(&json, "calendars") { calendar in
                let multiDay = calendar["id"] as? String == "5088_c_71675_b_85952_d_63"
                calendar["days"] = multiDay ? ["tue"] : ["wed", "thu"]
            }
            self.rewriteRules(&json) { rule in
                let multiDay = rule["calendarIds"] as? [String] == ["5088_c_71675_b_85952_d_63"]
                rule["startPickupTime"] = multiDay ? "22:00:00" : "02:00:00"
                rule["endPickupTime"] = multiDay ? "51:00:00" : "04:00:00"
                rule["pickupBookingRuleId"] = NSNull()
            }
        }

        // Wednesday's 02:00–04:00 shift is contained. Thursday's starts an
        // hour before the Tuesday window ends and stays open past that end.
        let result = availability(service, at: instant("2026-03-10T23:00:00Z"))
        #expect(result.runningUntil == nil)
        #expect(result.status == .openNow(until: nil))
    }

    @Test func `Continuous same-day windows extend runningUntil across overlapping or abutting windows`() throws {
        let overlapping = try singleDayUTCService(rulesSpecification: [
            ("08:00:00", "12:00:00", nil),
            ("11:00:00", "16:00:00", nil)
        ])
        let abutting = try singleDayUTCService(rulesSpecification: [
            ("08:00:00", "12:00:00", nil),
            ("12:00:00", "16:00:00", nil)
        ])
        let gapped = try singleDayUTCService(rulesSpecification: [
            ("08:00:00", "12:00:00", nil),
            ("12:01:00", "16:00:00", nil)
        ])

        let now = instant("2026-03-10T10:00:00Z")
        let fourPM = instant("2026-03-10T16:00:00Z")
        let noon = instant("2026-03-10T12:00:00Z")

        let overlapResult = availability(overlapping, at: now)
        #expect(overlapResult.runningUntil == fourPM)
        #expect(overlapResult.status == .openNow(until: fourPM))

        let abutResult = availability(abutting, at: now)
        #expect(abutResult.runningUntil == fourPM)
        #expect(abutResult.status == .openNow(until: fourPM))

        let gapResult = availability(gapped, at: now)
        #expect(gapResult.runningUntil == noon)
        #expect(gapResult.status == .openNow(until: noon))
    }

    @Test func `Abutting window past cutoff does not extend openNow or hide noon refresh`() throws {
        // Same-day priorNoticeDurationMin counts back from endPickupTime,
        // so 16:00 minus 360 min puts the second window's cutoff at 10:00 UTC.
        let noticeRule: [String: Any] = [
            "id": "same_day_360m",
            "bookingType": 1,
            "priorNoticeDurationMin": 360
        ]
        let service = try singleDayUTCService(
            rulesSpecification: [
                ("08:00:00", "12:00:00", nil),
                ("12:00:00", "16:00:00", "same_day_360m") // cutoff 10:00 UTC
            ],
            bookingRules: [noticeRule]
        )

        let nineAM = instant("2026-03-10T09:00:00Z")
        let tenAM = instant("2026-03-10T10:00:00Z")
        let elevenAM = instant("2026-03-10T11:00:00Z")
        let noon = instant("2026-03-10T12:00:00Z")
        let fourPM = instant("2026-03-10T16:00:00Z")

        // Before the second window's 10:00 cutoff, service chains to 16:00 and refreshes at cutoff.
        let beforeCutoff = availability(service, at: nineAM)
        #expect(beforeCutoff.status == .openNow(until: fourPM))
        #expect(beforeCutoff.nextChangeInstant == tenAM)

        // At 11:00, the 12:00–16:00 window is already past its 10:00 cutoff, so openNow ends at 12:00
        // and nextChangeInstant refreshes at 12:00 rather than staying stale until 16:00.
        let afterCutoff = availability(service, at: elevenAM)
        #expect(afterCutoff.runningUntil == noon)
        #expect(afterCutoff.status == .openNow(until: noon))
        #expect(afterCutoff.nextChangeInstant == noon)
    }

    @Test func `Running past cutoff with unresolved future booking rule reports opensAt rather than closed`() throws {
        let noticeRule: [String: Any] = [
            "id": "same_day_120m",
            "bookingType": 1,
            "priorNoticeDurationMin": 120
        ]
        let service = try singleDayUTCService(
            rulesSpecification: [
                ("08:00:00", "18:00:00", "same_day_120m"), // cutoff 16:00 UTC
                ("17:00:00", "19:00:00", "missing_booking_rule")
            ],
            bookingRules: [noticeRule]
        )

        let result = availability(service, at: instant("2026-03-10T16:30:00Z"))
        #expect(result.status == .opensAt(instant("2026-03-10T17:00:00Z")))
    }

    @Test func `Spring-forward DST window anchored before midnight stays openNow after opening time`() throws {
        let timedSunday = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            let sundayRuleTemplate = (entry["rules"] as! [[String: Any]])[1]
            var sundayRule = sundayRuleTemplate
            sundayRule["startPickupTime"] = "00:00:00"
            sundayRule["endPickupTime"] = "03:00:00"
            sundayRule["pickupBookingRuleId"] = NSNull()
            sundayRule["dropOffBookingRuleId"] = NSNull()
            entry["rules"] = [sundayRule]
            body["entry"] = entry
            json["data"] = body
        }

        // Saturday March 7 2026 22:59 PST (before Sunday's noon-12h anchor at 23:00 PST).
        let beforeOpening = availability(timedSunday, at: instant("2026-03-08T06:59:00Z"))
        #expect(!beforeOpening.runningNow)
        #expect(beforeOpening.status == .opensAt(instant("2026-03-08T07:00:00Z")))

        // Saturday March 7 2026 23:30 PST: Sunday's window already opened at 23:00 PST
        // and runs until Sunday 03:00 PDT (10:00Z).
        let whileRunning = availability(timedSunday, at: instant("2026-03-08T07:30:00Z"))
        #expect(whileRunning.runningNow)
        #expect(whileRunning.bookableNow)
        #expect(whileRunning.status == .openNow(until: instant("2026-03-08T10:00:00Z")))

        // All-day rules (both pickup times nil) remain anchored at civil midnight (08:00Z).
        let allDaySunday = try alexandria { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            let sundayRuleTemplate = (entry["rules"] as! [[String: Any]])[1]
            var sundayRule = sundayRuleTemplate
            sundayRule["startPickupTime"] = nil
            sundayRule["endPickupTime"] = nil
            sundayRule["pickupBookingRuleId"] = NSNull()
            sundayRule["dropOffBookingRuleId"] = NSNull()
            entry["rules"] = [sundayRule]
            body["entry"] = entry
            json["data"] = body
        }
        let allDayBeforeMidnight = availability(allDaySunday, at: instant("2026-03-08T07:30:00Z"))
        #expect(!allDayBeforeMidnight.runningNow)
        #expect(allDayBeforeMidnight.status == .opensAt(instant("2026-03-08T08:00:00Z")))
    }

    @Test func `Overnight no-notice ride stays openNow with noNoticeNeeded when next day uses advance booking`() throws {
        let advanceRule: [String: Any] = [
            "id": "next_day_advance",
            "bookingType": 2,
            "priorNoticeLastDay": 1,
            "priorNoticeLastTime": "18:00:00"
        ]
        let service = try alexandria { json in
            self.rewriteReferences(&json, "agencies") { agency in
                agency["timezone"] = "UTC"
            }
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["bookingRules"] = [advanceRule]
            var calendars = references["calendars"] as! [[String: Any]]
            var friCal = calendars[0]
            friCal["id"] = "cal_fri"
            friCal["startDate"] = "2026-03-13"
            friCal["endDate"] = "2026-03-13"
            friCal["days"] = ["fri"]
            var satCal = calendars[1]
            satCal["id"] = "cal_sat"
            satCal["startDate"] = "2026-03-14"
            satCal["endDate"] = "2026-03-21"
            satCal["days"] = ["sat"]
            references["calendars"] = [friCal, satCal]
            body["references"] = references

            var entry = body["entry"] as! [String: Any]
            let templateRule = (entry["rules"] as! [[String: Any]])[0]
            var fridayNight = templateRule
            fridayNight["calendarIds"] = ["cal_fri"]
            fridayNight["startPickupTime"] = "22:00:00"
            fridayNight["endPickupTime"] = "26:00:00"
            fridayNight["pickupBookingRuleId"] = NSNull()
            fridayNight["dropOffBookingRuleId"] = NSNull()

            var saturdayAdvance = templateRule
            saturdayAdvance["calendarIds"] = ["cal_sat"]
            saturdayAdvance["startPickupTime"] = "14:00:00"
            saturdayAdvance["endPickupTime"] = "16:00:00"
            saturdayAdvance["pickupBookingRuleId"] = "next_day_advance"
            saturdayAdvance["dropOffBookingRuleId"] = "next_day_advance"

            entry["rules"] = [fridayNight, saturdayAdvance]
            body["entry"] = entry
            json["data"] = body
        }

        // Saturday 01:00 UTC: Friday's 22:00–26:00 no-notice window is open until 02:00 UTC.
        let overnight = availability(service, at: instant("2026-03-14T01:00:00Z"))
        #expect(overnight.runningNow)
        #expect(overnight.bookableNow)
        #expect(overnight.bookingTier == .realTime)
        #expect(overnight.tags == [.noNoticeNeeded])
        #expect(overnight.status == .openNow(until: instant("2026-03-14T02:00:00Z")))

        // Saturday 02:30 UTC: Friday's window ended; next week's Saturday advance rule applies.
        let afterOvernight = availability(service, at: instant("2026-03-14T02:30:00Z"))
        #expect(!afterOvernight.runningNow)
        #expect(afterOvernight.bookingTier == .advance)
        #expect(afterOvernight.tags == [.advanceBooking])
    }

    @Test func `Expired morning no-notice rule does not apply noNoticeNeeded to remaining same-day or advance rules`() throws {
        let sameDayRule: [String: Any] = [
            "id": "same_day_60m",
            "bookingType": 1,
            "priorNoticeDurationMin": 60
        ]
        let service = try alexandria { json in
            self.rewriteReferences(&json, "agencies") { agency in
                agency["timezone"] = "UTC"
            }
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["bookingRules"] = [sameDayRule]
            var calendars = references["calendars"] as! [[String: Any]]
            var todayOnlyCal = calendars[0]
            todayOnlyCal["id"] = "cal_tue_only"
            todayOnlyCal["startDate"] = "2026-03-10"
            todayOnlyCal["endDate"] = "2026-03-10"
            todayOnlyCal["days"] = ["tue"]
            var multiDayCal = calendars[1]
            multiDayCal["id"] = "cal_multi"
            multiDayCal["startDate"] = "2026-03-10"
            multiDayCal["endDate"] = "2026-03-17"
            multiDayCal["days"] = ["tue", "wed"]
            references["calendars"] = [todayOnlyCal, multiDayCal]
            body["references"] = references

            var entry = body["entry"] as! [String: Any]
            let templateRule = (entry["rules"] as! [[String: Any]])[0]
            var morningExpired = templateRule
            morningExpired["calendarIds"] = ["cal_tue_only"]
            morningExpired["startPickupTime"] = "08:00:00"
            morningExpired["endPickupTime"] = "09:00:00"
            morningExpired["pickupBookingRuleId"] = NSNull()
            morningExpired["dropOffBookingRuleId"] = NSNull()

            var afternoonSameDay = templateRule
            afternoonSameDay["calendarIds"] = ["cal_multi"]
            afternoonSameDay["startPickupTime"] = "16:00:00"
            afternoonSameDay["endPickupTime"] = "18:00:00"
            afternoonSameDay["pickupBookingRuleId"] = "same_day_60m"
            afternoonSameDay["dropOffBookingRuleId"] = "same_day_60m"

            entry["rules"] = [morningExpired, afternoonSameDay]
            body["entry"] = entry
            json["data"] = body
        }

        // Tuesday 15:00 UTC: morning no-notice 08:00–09:00 is over; today's only remaining
        // bookable service is the 16:00–18:00 same-day window.
        let result = availability(service, at: instant("2026-03-10T15:00:00Z"))
        #expect(result.bookingTier == .sameDay)
        #expect(result.tags == [.sameDayBooking])
        #expect(result.status == .opensAt(instant("2026-03-10T16:00:00Z")))
    }
}
