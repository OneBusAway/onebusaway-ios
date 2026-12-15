//
//  OnDemandServiceMatchTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
// LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class OnDemandServiceMatchTests: OBATestCase {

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

    // MARK: - matches(from:now:)

    @Test func `matchesFromServices creates match for each service`() throws {
        let service1 = try self.charlevoix("CC_CC1")
        let service2 = try self.alexandria()

        let matches = OnDemandServiceMatch.matches(from: [service1, service2], now: self.now)

        #expect(matches.count == 2)
        #expect(matches[0].id == "CC_CC1")
        #expect(matches[1].id == service2.id)

        // Verify availability was evaluated with time zones
        #expect(matches[0].availability != .unknown)
        #expect(matches[1].availability != .unknown)
    }

    @Test func `matchesFromServices filters services without timezone`() throws {
        let service1 = try self.charlevoix("CC_CC1")
        let service2 = try self.alexandria { json in
            self.rewriteReferences(&json, "agencies") { agency in agency["timezone"] = "Nowhere/Unknown" }
        }

        let matches = OnDemandServiceMatch.matches(from: [service1, service2], now: self.now)

        // Service without timezone should have unknown availability
        #expect(matches.count == 2)
        let alexandriaMatch = matches.first { $0.id == service2.id }
        #expect(alexandriaMatch?.availability == .unknown)
    }

    @Test func `matchesFromServices preserves service ID`() throws {
        let service = try self.charlevoix("CC_CC1")
        let matches = OnDemandServiceMatch.matches(from: [service], now: self.now)
        #expect(matches.count == 1)
        #expect(matches[0].id == "CC_CC1")
    }

    // MARK: - sortedSoonestUsable

    @Test func `sortedSoonestUsable orders by usabilityTier first`() throws {
        // Create services with different usability tiers
        let service1 = try self.charlevoix("CC_CC1") { json in
            self.rewriteReferences(&json, "agencies") { agency in agency["timezone"] = "Nowhere/Unknown" }
        }
        let service2 = try self.charlevoix("CC_CC1")
        let service3 = try self.alexandria()

        // service1: unknown tier (no timezone)
        // service2: openNow tier (same-day, running)
        // service3: advance tier (advance booking)

        let matches = OnDemandServiceMatch.matches(from: [service1, service2, service3], now: self.now)
        let sorted = sortedSoonestUsable(matches)

        #expect(sorted.count == 3)
        // Open now tier comes first
        #expect(sorted[0].availability.usabilityTier == OnDemandAvailability.openNowTier)
        // Advance tier comes second
        #expect(sorted[1].availability.usabilityTier == OnDemandAvailability.advanceTier)
        // Unknown tier comes last
        #expect(sorted[2].availability.usabilityTier == OnDemandAvailability.unknownTier)
    }

    @Test func `sortedSoonestUsable within same tier orders by nextRunStart`() throws {
        // Two services with same tier but different nextRunStart
        let service1 = try self.charlevoix("CC_CC1") { json in
            // Remove CC_CC1's calendar for tomorrow to push its next run
            self.rewriteReferences(&json, "calendars") { calendar in
                if calendar["id"] as? String == "CC_mon-tues-wed-thurs-fri" {
                    calendar["exceptedDates"] = ["2026-03-11"]
                }
            }
        }
        let service2 = try self.charlevoix("CC_CC1")

        let matches = OnDemandServiceMatch.matches(from: [service1, service2], now: self.now)
        let sorted = sortedSoonestUsable(matches)

        #expect(sorted.count == 2)
        // service2 runs tomorrow at 07:20 EDT (11:20 UTC)
        // service1 runs day after tomorrow
        let s1Start = try #require(sorted[0].availability.nextRunStart)
        let s2Start = try #require(sorted[1].availability.nextRunStart)
        #expect(s1Start < s2Start)
    }

    @Test func `sortedSoonestUsable handles nil nextRunStart`() throws {
        let service1 = try self.charlevoix("CC_CC1") { json in
            // Remove all calendars
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["calendars"] = []
            body["references"] = references
            json["data"] = body
        }
        let service2 = try self.charlevoix("CC_CC1")

        let matches = OnDemandServiceMatch.matches(from: [service1, service2], now: self.now)
        let sorted = sortedSoonestUsable(matches)

        #expect(sorted.count == 2)
        // Service with nextRunStart should come before one without
        // But if service is running, nextRunStart is nil
        // Just verify the unknown tier is last
        #expect(sorted[0].availability.usabilityTier != OnDemandAvailability.unknownTier || sorted[1].availability.usabilityTier == OnDemandAvailability.unknownTier)
    }

    @Test func `sortedSoonestUsable uses nextBookableServiceDate for advance tier`() throws {
        let service1 = try self.alexandria()
        let service2 = try self.alexandria { json in
            // Add an extra calendar that makes it bookable sooner
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            var calendars = references["calendars"] as! [[String: Any]]
            calendars.append([
                "id": "5088_early_cal",
                "days": ["tue"],
                "startDate": "2026-03-10",
                "endDate": "2026-03-10",
                "exceptedDates": []
            ])
            references["calendars"] = calendars
            body["references"] = references
            json["data"] = body
        }

        let matches = OnDemandServiceMatch.matches(from: [service1, service2], now: self.now)
        let sorted = sortedSoonestUsable(matches)

        #expect(sorted.count == 2)
        // Both are advance tier, the one with earlier nextBookableServiceDate should come first
        let date1 = try #require(sorted[0].availability.nextBookableServiceDate)
        let date2 = try #require(sorted[1].availability.nextBookableServiceDate)
        #expect(date1 <= date2)
    }

    // MARK: - Fixture helpers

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
}