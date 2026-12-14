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

    // MARK: - MatchReason Tests

    @Test func `MatchReason cases are hashable`() {
        let reasons: [MatchReason] = [.areaContainsPoint, .areaNearby, .unknown]
        let set = Set(reasons)
        #expect(set.count == 3)
    }

    // MARK: - ProbeSource Tests

    @Test func `ProbeSource cases are equatable`() {
        let rider = ProbeSource.rider
        let mapCenter = ProbeSource.mapCenter
        let pointA = ProbeSource.point(label: "A")
        let pointB = ProbeSource.point(label: "B")
        let pointA2 = ProbeSource.point(label: "A")

        #expect(rider == rider)
        #expect(rider != mapCenter)
        #expect(pointA == pointA2)
        #expect(pointA != pointB)
    }

    // MARK: - OnDemandLocationCheck Tests

    @Test func `OnDemandLocationCheck equality considers all fields`() {
        let coord1 = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let coord2 = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let check1 = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Charlevoix", coordinate: coord1)
        let check2 = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Charlevoix", coordinate: coord1)
        let check3 = OnDemandLocationCheck(source: .rider, isInside: false, locality: "Charlevoix", coordinate: coord1)
        let check4 = OnDemandLocationCheck(source: .mapCenter, isInside: true, locality: "Charlevoix", coordinate: coord1)
        let check5 = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Petoskey", coordinate: coord1)
        let check6 = OnDemandLocationCheck(source: .rider, isInside: true, locality: "Charlevoix", coordinate: coord2)

        #expect(check1 == check2)
        #expect(check1 != check3)
        #expect(check1 != check4)
        #expect(check1 != check5)
        #expect(check1 != check6)
    }

    @Test func `OnDemandLocationCheck withLocality returns new instance with updated locality`() {
        let coord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let check = OnDemandLocationCheck(source: .rider, isInside: true, locality: nil, coordinate: coord)
        let updated = check.withLocality("Charlevoix")

        #expect(updated.locality == "Charlevoix")
        #expect(updated.source == check.source)
        #expect(updated.isInside == check.isInside)
        #expect(updated.coordinate.latitude == check.coordinate.latitude)
        #expect(updated.coordinate.longitude == check.coordinate.longitude)
        #expect(check.locality == nil) // Original unchanged
    }

    // MARK: - OnDemandServiceMatch Initialization Tests

    @Test func `Init with service and availability computes distance fields from areas`() throws {
        let service = try charlevoix("CC_CC1") { json in
            // Set distanceToArea on the areas
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            var areas = references["serviceAreas"] as! [[String: Any]]
            for i in 0..<areas.count {
                if (areas[i]["id"] as? String) == "CC_charlevoix_county" {
                    areas[i]["distanceToArea"] = 50.0
                    areas[i]["nearestPointOnBoundary"] = [-85.2, 45.4]
                } else {
                    areas[i]["distanceToArea"] = 100.0
                    areas[i]["nearestPointOnBoundary"] = [-85.1, 45.3]
                }
            }
            references["serviceAreas"] = areas
            body["references"] = references
            json["data"] = body
        }
        let availability = OnDemandAvailability.unknown

        let match = OnDemandServiceMatch(service: service, availability: availability)

        #expect(match.matchReason == .unknown)
        #expect(match.distanceToArea == 50.0) // Minimum distance
        #expect(match.nearestPointOnBoundary?.latitude == 45.4)
        #expect(match.nearestPointOnBoundary?.longitude == -85.2)
        #expect(match.availability == availability)
    }

    @Test func `Init with explicit fields preserves provided values`() throws {
        let service = try charlevoix("CC_CC1")
        let availability = OnDemandAvailability.unknown
        let distance = 250.0
        let boundary = CLLocationCoordinate2D(latitude: 45.5, longitude: -85.0)

        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: distance,
            nearestPointOnBoundary: boundary,
            availability: availability
        )

        #expect(match.matchReason == .areaContainsPoint)
        #expect(match.distanceToArea == distance)
        #expect(match.nearestPointOnBoundary?.latitude == 45.5)
        #expect(match.nearestPointOnBoundary?.longitude == -85.0)
        #expect(match.availability == availability)
    }

    // MARK: - isInside / isNearby Tests

    @Test func `isInside is true when matchReason is areaContainsPoint`() throws {
        let service = try charlevoix("CC_CC1")
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: 0.0,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isInside == true)
    }

    @Test func `isInside is false for other match reasons`() throws {
        let service = try charlevoix("CC_CC1")
        let matchNearby = OnDemandServiceMatch(
            service: service,
            matchReason: .areaNearby,
            distanceToArea: 100.0,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )
        let matchUnknown = OnDemandServiceMatch(
            service: service,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(matchNearby.isInside == false)
        #expect(matchUnknown.isInside == false)
    }

    @Test func `isNearby is true when outside with finite distance within radius`() throws {
        let service = try charlevoix("CC_CC1")
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .areaNearby,
            distanceToArea: 1000.0,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isInside == false)
        #expect(match.isNearby == true)
    }

    @Test func `isNearby is false when distance exceeds radius`() throws {
        let service = try charlevoix("CC_CC1")
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .areaNearby,
            distanceToArea: 10_000.0,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isNearby == false)
    }

    @Test func `isNearby is false when distance is nil`() throws {
        let service = try charlevoix("CC_CC1")
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isNearby == false)
    }

    @Test func `isNearby is false when inside`() throws {
        let service = try charlevoix("CC_CC1")
        let match = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: 0.0,
            nearestPointOnBoundary: nil,
            availability: .unknown
        )

        #expect(match.isInside == true)
        #expect(match.isNearby == false)
    }

    // MARK: - matches(from:) Static Method Tests

    @Test func `matchesFromServices creates match for each service`() throws {
        let service1 = try charlevoix("CC_CC1")
        let service2 = try alexandria()

        let matches = OnDemandServiceMatch.matches(from: [service1, service2], now: now)

        #expect(matches.count == 2)
        #expect(matches[0].id == "CC_CC1")
        #expect(matches[1].id == "alexandria")

        // Verify availability was evaluated with time zones
        let expectedAvail1 = OnDemandAvailability.evaluate(service: service1, timeZone: service1.timeZone, now: now)
        let expectedAvail2 = OnDemandAvailability.evaluate(service: service2, timeZone: service2.timeZone, now: now)
        #expect(matches[0].availability == expectedAvail1)
        #expect(matches[1].availability == expectedAvail2)
    }

    // MARK: - sortedSoonestUsable Tests

    @Test func `SortedSoonestUsable orders by usabilityTier first`() throws {
        let service1 = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "A Service"
            body["entry"] = entry
            json["data"] = body
        }
        let service2 = try alexandria() { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "B Service"
            body["entry"] = entry
            json["data"] = body
        }
        let service3 = try alexandria() { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "C Service"
            body["entry"] = entry
            json["data"] = body
        }

        let match1 = OnDemandServiceMatch(service: service1, availability: OnDemandAvailability(
            runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
            nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 3, nextChangeInstant: nil
        ))
        let match2 = OnDemandServiceMatch(service: service2, availability: OnDemandAvailability(
            runningNow: true, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: true,
            nextBookableServiceDate: nil, status: .openNow(until: nil), tags: [], usabilityTier: 1, nextChangeInstant: nil
        ))
        let match3 = OnDemandServiceMatch(service: service3, availability: OnDemandAvailability(
            runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
            nextBookableServiceDate: nil, status: .opensAt(now), tags: [], usabilityTier: 2, nextChangeInstant: nil
        ))

        let sorted = sortedSoonestUsable([match1, match2, match3])

        #expect(sorted[0].id == service2.id) // usabilityTier 1
        #expect(sorted[1].id == service3.id) // usabilityTier 2
        #expect(sorted[2].id == service1.id) // usabilityTier 3
    }

    @Test func `SortedSoonestUsable orders by distance ascending for same tier`() throws {
        let service1 = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "A Service"
            body["entry"] = entry
            json["data"] = body
        }
        let service2 = try alexandria() { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "B Service"
            body["entry"] = entry
            json["data"] = body
        }
        let service3 = try alexandria() { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "C Service"
            body["entry"] = entry
            json["data"] = body
        }

        let match1 = OnDemandServiceMatch(
            service: service1,
            matchReason: .areaNearby,
            distanceToArea: 500.0,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .opensAt(now), tags: [], usabilityTier: 2, nextChangeInstant: nil
            )
        )
        let match2 = OnDemandServiceMatch(
            service: service2,
            matchReason: .areaNearby,
            distanceToArea: 100.0,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .opensAt(now), tags: [], usabilityTier: 2, nextChangeInstant: nil
            )
        )
        let match3 = OnDemandServiceMatch(
            service: service3,
            matchReason: .areaNearby,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .opensAt(now), tags: [], usabilityTier: 2, nextChangeInstant: nil
            )
        )

        let sorted = sortedSoonestUsable([match1, match2, match3])

        #expect(sorted[0].id == service2.id) // distance 100
        #expect(sorted[1].id == service1.id) // distance 500
        #expect(sorted[2].id == service3.id) // nil distance last
    }

    @Test func `SortedSoonestUsable orders by name for same tier and distance`() throws {
        let service1 = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "B Service"
            body["entry"] = entry
            json["data"] = body
        }
        let service2 = try alexandria() { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "A Service"
            body["entry"] = entry
            json["data"] = body
        }

        let match1 = OnDemandServiceMatch(
            service: service1,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 5, nextChangeInstant: nil
            )
        )
        let match2 = OnDemandServiceMatch(
            service: service2,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 5, nextChangeInstant: nil
            )
        )

        let sorted = sortedSoonestUsable([match1, match2])

        #expect(sorted[0].id == service2.id) // "A Service" < "B Service"
        #expect(sorted[1].id == service1.id)
    }

    @Test func `SortedSoonestUsable orders by id for same tier, distance, and name`() throws {
        let service1 = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "Same Service"
            entry["id"] = "svc2"
            body["entry"] = entry
            json["data"] = body
        }
        let service2 = try alexandria() { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "Same Service"
            entry["id"] = "svc1"
            body["entry"] = entry
            json["data"] = body
        }

        let match1 = OnDemandServiceMatch(
            service: service1,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 5, nextChangeInstant: nil
            )
        )
        let match2 = OnDemandServiceMatch(
            service: service2,
            matchReason: .unknown,
            distanceToArea: nil,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: false, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: false,
                nextBookableServiceDate: nil, status: .unknown, tags: [], usabilityTier: 5, nextChangeInstant: nil
            )
        )

        let sorted = sortedSoonestUsable([match1, match2])

        #expect(sorted[0].id == "svc1") // "svc1" < "svc2"
        #expect(sorted[1].id == "svc2")
    }

    @Test func `SortedSoonestUsable handles inside matches (distance 0) before nearby`() throws {
        let serviceInside = try charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "Inside Service"
            entry["id"] = "svcInside"
            body["entry"] = entry
            json["data"] = body
        }
        let serviceNearby = try alexandria() { json in
            var body = json["data"] as! [String: Any]
            var entry = body["entry"] as! [String: Any]
            entry["name"] = "Nearby Service"
            entry["id"] = "svcNearby"
            body["entry"] = entry
            json["data"] = body
        }

        let matchInside = OnDemandServiceMatch(
            service: serviceInside,
            matchReason: .areaContainsPoint,
            distanceToArea: 0.0,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: true, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: true,
                nextBookableServiceDate: nil, status: .openNow(until: nil), tags: [], usabilityTier: 1, nextChangeInstant: nil
            )
        )
        let matchNearby = OnDemandServiceMatch(
            service: serviceNearby,
            matchReason: .areaNearby,
            distanceToArea: 100.0,
            nearestPointOnBoundary: nil,
            availability: OnDemandAvailability(
                runningNow: true, runningUntil: nil, nextRunStart: nil, bookingTier: nil, bookableNow: true,
                nextBookableServiceDate: nil, status: .openNow(until: nil), tags: [], usabilityTier: 1, nextChangeInstant: nil
            )
        )

        let sorted = sortedSoonestUsable([matchNearby, matchInside])

        #expect(sorted[0].id == "svcInside") // distance 0 (inside) comes before 100
        #expect(sorted[1].id == "svcNearby")
    }

    // MARK: - Equatable Tests

    @Test func `OnDemandServiceMatch equality compares all fields`() throws {
        let service = try charlevoix("CC_CC1")
        let availability = OnDemandAvailability.unknown
        let boundary = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)

        let match1 = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: 100.0,
            nearestPointOnBoundary: boundary,
            availability: availability
        )
        let match2 = OnDemandServiceMatch(
            service: service,
            matchReason: .areaContainsPoint,
            distanceToArea: 100.0,
            nearestPointOnBoundary: boundary,
            availability: availability
        )
        let match3 = OnDemandServiceMatch(
            service: service,
            matchReason: .areaNearby,
            distanceToArea: 100.0,
            nearestPointOnBoundary: boundary,
            availability: availability
        )

        #expect(match1 == match2)
        #expect(match1 != match3)
    }
}