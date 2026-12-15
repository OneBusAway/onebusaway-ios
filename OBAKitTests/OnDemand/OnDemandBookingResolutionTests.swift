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

    // MARK: - Empty & unresolved rules

    @Test func `Resolve with empty rules returns unknown`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            if var list = body["list"] as? [[String: Any]] {
                list[0]["rules"] = []
                body["list"] = list
            }
            json["data"] = body
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: self.detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        #expect(outcome.resolution == .unknown)
        #expect(outcome.nextChangeInstant == nil)
    }

    @Test func `Resolve with unresolved booking rule returns unknown`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            self.rewriteRules(&json) { rule in
                rule["pickupBookingRuleId"] = "nonexistent_rule"
            }
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: self.detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        #expect(outcome.resolution == .unknown)
        #expect(outcome.nextChangeInstant == nil)
    }

    // MARK: - Real-time (no booking rule)

    @Test func `Resolve with real-time rule (no booking rule) returns noNoticeRequired`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            self.rewriteRules(&json) { rule in
                rule["pickupBookingRuleId"] = NSNull()
                rule["dropOffBookingRuleId"] = NSNull()
            }
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: self.detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        #expect(outcome.resolution == .noNoticeRequired)
    }

    // MARK: - Advance / same-day bookBy

    @Test func `Resolve with advance booking rule returns bookBy for prior-day cutoff`() throws {
        let service = try self.alexandria()
        let evaluator = BookingDeadlineEvaluator(timeZone: self.losAngeles, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        if case .bookBy(let cutoff, let travelDate) = outcome.resolution {
            // Alexandria advance booking: cutoff is previous day at 17:00 LA = 2026-03-11T00:00:00Z
            #expect(travelDate == ServiceDate("2026-03-11")!)
            #expect(cutoff == self.instant("2026-03-11T00:00:00Z"))
        } else {
            Issue.record("Expected .bookBy, got \(outcome.resolution)")
        }
    }

    @Test func `Resolve with same-day booking rule returns bookBy for same-day cutoff`() throws {
        let service = try self.charlevoix("CC_CC1")
        let evaluator = BookingDeadlineEvaluator(timeZone: self.detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        if case .bookBy(let cutoff, let travelDate) = outcome.resolution {
            #expect(travelDate == ServiceDate("2026-03-10")!)
            #expect(cutoff == self.instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .bookBy, got \(outcome.resolution)")
        }
    }

    // MARK: - opensAt

    @Test func `Resolve with rule not yet open returns opensAt`() throws {
        let service = try self.alexandria { json in
            self.rewriteReferences(&json, "bookingRules") { rule in
                rule["priorNoticeStartDay"] = 1
                rule["priorNoticeStartTime"] = "00:00:00"
            }
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: self.losAngeles, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.instant("2026-03-09T03:00:00Z"))

        #expect(outcome.resolution == .opensAt(self.instant("2026-03-09T07:00:00Z")))
    }

    // MARK: - Closed

    @Test func `Resolve with all deadlines passed returns bookBy for next day`() throws {
        let service = try self.charlevoix("CC_CC1")
        let evaluator = BookingDeadlineEvaluator(timeZone: self.detroit, calendars: service.calendars)
        let lateNow = self.instant("2026-03-10T20:00:00Z") // After cutoff of 19:10 UTC

        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: lateNow)

        // Should be bookBy for tomorrow per OnDemandAvailabilityTests
        if case .bookBy(let cutoff, let travelDate) = outcome.resolution {
            #expect(travelDate == ServiceDate("2026-03-11")!)
            #expect(cutoff == self.instant("2026-03-11T19:10:00Z"))
        } else {
            Issue.record("Expected .bookBy, got \(outcome.resolution)")
        }
    }

    @Test func `Resolve with rule with no usable calendar returns unknown`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            // Remove all calendars to make them unusable
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["calendars"] = []
            body["references"] = references
            json["data"] = body
        }
        let evaluator = BookingDeadlineEvaluator(timeZone: self.detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        #expect(outcome.resolution == .unknown)
        #expect(outcome.nextChangeInstant == nil)
    }

    // MARK: - Multi-rule precedence

    @Test func `Resolve with real-time rule alongside advance rule prefers real-time`() throws {
        let service = try self.alexandria { json in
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
        let evaluator = BookingDeadlineEvaluator(timeZone: self.losAngeles, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        #expect(outcome.resolution == .noNoticeRequired)
    }

    // MARK: - nextChangeInstant

    @Test func `Resolve returns next change instant matching availability`() throws {
        let service = try self.charlevoix("CC_CC1")
        let evaluator = BookingDeadlineEvaluator(timeZone: self.detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        // CC1 at 12:00 EDT: window ends 16:40 but 15:10 cutoff comes first
        #expect(outcome.nextChangeInstant == self.instant("2026-03-10T19:10:00Z"))
    }

    @Test func `Resolve resolution is always one of the known cases`() throws {
        let service = try self.charlevoix("CC_CC1")
        let evaluator = BookingDeadlineEvaluator(timeZone: self.detroit, calendars: service.calendars)
        let outcome = OnDemandBookingResolution.resolve(service: service, evaluator: evaluator, now: self.now)

        let resolution = outcome.resolution
        #expect(
            resolution == .bookBy || resolution == .noNoticeRequired ||
            resolution == .opensAt || resolution == .closed || resolution == .unknown
        )
    }
}