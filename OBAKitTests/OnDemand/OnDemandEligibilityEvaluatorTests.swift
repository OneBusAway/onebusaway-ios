//
//  OnDemandEligibilityEvaluatorTests.swift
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

@MainActor
@Suite(.serialized)
final class OnDemandEligibilityEvaluatorTests: OBATestCase {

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

    /// Rewrites every rule of every service in the response, preserving references.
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

    // MARK: - evaluateService Tests

    @Test func `Evaluate service with missing timezone returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1")
        let reason = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: nil, now: self.now)

        #expect(reason == .unavailable(.missingTimeZone))
    }

    @Test func `Evaluate service with certification required returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var list = body["list"] as! [[String: Any]]
            list[0]["eligibility"] = ["requirement": "certificationRequired", "infoUrl": NSNull()]
            body["list"] = list
            json["data"] = body
        }
        let reason = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, now: self.now)

        #expect(reason == .unavailable(.certificationRequired))
    }

    @Test func `Evaluate service with empty rules returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            self.rewriteRules(&json) { rule in
                rule["rules"] = []
            }
        }
        let reason = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, now: self.now)

        #expect(reason == .unavailable(.noRules))
    }

    @Test func `Evaluate service with no usable calendar returns serviceEnded`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            // Remove all calendars to make them unusable
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["calendars"] = []
            body["references"] = references
            json["data"] = body
        }
        let reason = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, now: self.now)

        #expect(reason == .unavailable(.serviceEnded))
    }

    @Test func `Evaluate service with inactive date returns noServiceOnDate`() throws {
        let service = try self.charlevoix("CC_CC1")
        let sunday = ServiceDate("2026-03-15")! // Sunday
        let reason = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, travelDate: sunday, now: self.now)

        #expect(reason == .unavailable(.noServiceOnDate(sunday)))
    }

    @Test func `Evaluate service with date after calendar end returns serviceEnded`() throws {
        let service = try self.charlevoix("CC_CC1")
        let expired = ServiceDate("2030-01-01")!
        let reason = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, travelDate: expired, now: self.now)

        #expect(reason == .unavailable(.serviceEnded))
    }

    @Test func `Evaluate service with eligible rules returns eligible with earliest cutoff`() throws {
        let service = try self.charlevoix("CC_CC1")
        let travelDate = ServiceDate("2026-03-10")!
        let eligibleNow = self.instant("2026-03-10T16:00:00Z")
        let expectedCutoff = self.instant("2026-03-10T19:10:00Z")

        let reason = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, travelDate: travelDate, now: eligibleNow)

        if case .eligible(let cutoff) = reason {
            #expect(cutoff == expectedCutoff)
        } else {
            Issue.record("Expected .eligible, got \(reason)")
        }
    }

    // MARK: - evaluateRules Tests

    @Test func `Evaluate rules subset with missing timezone returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1")
        let reason = OnDemandEligibilityEvaluator.evaluateRules(service.rules, in: service, timeZone: nil, now: self.now)

        #expect(reason == .unavailable(.missingTimeZone))
    }

    @Test func `Evaluate rules subset with certification returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var list = body["list"] as! [[String: Any]]
            list[0]["eligibility"] = ["requirement": "certificationRequired", "infoUrl": NSNull()]
            body["list"] = list
            json["data"] = body
        }
        let reason = OnDemandEligibilityEvaluator.evaluateRules(service.rules, in: service, timeZone: self.detroit, now: self.now)

        #expect(reason == .unavailable(.certificationRequired))
    }

    @Test func `Evaluate rules subset with empty rules returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1")
        let reason = OnDemandEligibilityEvaluator.evaluateRules([], in: service, timeZone: self.detroit, now: self.now)

        #expect(reason == .unavailable(.noRules))
    }

    @Test func `Evaluate rules subset filters to active rules on travel date`() throws {
        let service = try self.charlevoix("CC_CC1")
        let travelDate = ServiceDate("2026-03-15")! // Sunday - weekday rules inactive
        let reason = OnDemandEligibilityEvaluator.evaluateRules(service.rules, in: service, timeZone: self.detroit, travelDate: travelDate, now: self.now)

        #expect(reason == .unavailable(.noServiceOnDate(travelDate)))
    }

    // MARK: - evaluateTrip (with OnDemandServiceMatch) Tests

    @Test func `Evaluate trip with both endpoints missing returns missingEndpoint both`() throws {
        let service = try self.charlevoix("CC_CC1")
        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originMatch: nil,
            destinationMatch: nil,
            now: self.now
        )

        #expect(reason == .missingEndpoint(.both))
    }

    @Test func `Evaluate trip with origin missing returns missingEndpoint origin`() throws {
        let service = try self.charlevoix("CC_CC1")
        let destMatch = OnDemandServiceMatch(service: service, availability: .unknown)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originMatch: nil,
            destinationMatch: destMatch,
            now: self.now
        )

        #expect(reason == .missingEndpoint(.origin))
    }

    @Test func `Evaluate trip with destination missing returns missingEndpoint destination`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originMatch = OnDemandServiceMatch(service: service, availability: .unknown)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originMatch: originMatch,
            destinationMatch: nil,
            now: self.now
        )

        #expect(reason == .missingEndpoint(.destination))
    }

    @Test func `Evaluate trip with origin outside returns outsideZone originOutside`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originMatch = OnDemandServiceMatch(service: service, matchReason: .areaNearby, distanceToArea: 1000.0, nearestPointOnBoundary: nil, availability: .unknown)
        let destMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originMatch: originMatch,
            destinationMatch: destMatch,
            now: self.now
        )

        #expect(reason == .outsideZone(.originOutside))
    }

    @Test func `Evaluate trip with destination outside returns outsideZone destinationOutside`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)
        let destMatch = OnDemandServiceMatch(service: service, matchReason: .areaNearby, distanceToArea: 1000.0, nearestPointOnBoundary: nil, availability: .unknown)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originMatch: originMatch,
            destinationMatch: destMatch,
            now: self.now
        )

        #expect(reason == .outsideZone(.destinationOutside))
    }

    @Test func `Evaluate trip with no connecting rules returns outsideZone disconnected`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)
        let destMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)

        // Create a service with rules that don't connect these areas
        let disconnectedService = try self.charlevoix("CC_CC1") { json in
            self.rewriteRules(&json) { rule in
                rule["fromIds"] = ["other_area"]
                rule["toIds"] = ["another_area"]
            }
        }
        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: disconnectedService,
            originMatch: originMatch,
            destinationMatch: destMatch,
            now: self.now
        )

        #expect(reason == .outsideZone(.disconnected))
    }

    @Test func `Evaluate trip delegates to evaluateRules for connecting rules`() throws {
        // Set up service with area distances so endpoint IDs can be matched
        let service = try self.charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            var areas = references["serviceAreas"] as! [[String: Any]]
            for i in 0..<areas.count {
                if (areas[i]["id"] as? String) == "CC_charlevoix_county" {
                    areas[i]["distanceToArea"] = 0.0
                } else if (areas[i]["id"] as? String) == "CC_petoskey" {
                    areas[i]["distanceToArea"] = 0.0
                }
            }
            references["serviceAreas"] = areas
            body["references"] = references
            json["data"] = body
        }
        let originMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)
        let destMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)

        let travelDate = ServiceDate("2026-03-10")!
        let eligibleNow = self.instant("2026-03-10T16:00:00Z")

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originMatch: originMatch,
            destinationMatch: destMatch,
            travelDate: travelDate,
            now: eligibleNow
        )

        if case .eligible(let cutoff) = reason {
            #expect(cutoff == self.instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .eligible, got \(reason)")
        }
    }

    // MARK: - evaluateTrip (with coordinates) Tests

    @Test func `Evaluate trip with coordinates missing both returns missingEndpoint both`() throws {
        let service = try self.charlevoix("CC_CC1")
        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: nil,
            destinationCoordinate: nil,
            originInside: nil,
            destinationInside: nil,
            now: self.now
        )

        #expect(reason == .missingEndpoint(.both))
    }

    @Test func `Evaluate trip with origin coordinate missing returns missingEndpoint origin`() throws {
        let service = try self.charlevoix("CC_CC1")
        let destCoord = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: nil,
            destinationCoordinate: destCoord,
            originInside: nil,
            destinationInside: true,
            now: self.now
        )

        #expect(reason == .missingEndpoint(.origin))
    }

    @Test func `Evaluate trip with destination coordinate missing returns missingEndpoint destination`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originCoord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: originCoord,
            destinationCoordinate: nil,
            originInside: true,
            destinationInside: nil,
            now: self.now
        )

        #expect(reason == .missingEndpoint(.destination))
    }

    @Test func `Evaluate trip with originInside false returns outsideZone originOutside`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originCoord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let destCoord = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: originCoord,
            destinationCoordinate: destCoord,
            originInside: false,
            destinationInside: true,
            now: self.now
        )

        #expect(reason == .outsideZone(.originOutside))
    }

    @Test func `Evaluate trip with destinationInside false returns outsideZone destinationOutside`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originCoord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let destCoord = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: originCoord,
            destinationCoordinate: destCoord,
            originInside: true,
            destinationInside: false,
            now: self.now
        )

        #expect(reason == .outsideZone(.destinationOutside))
    }

    @Test func `Evaluate trip with connectsZones false returns outsideZone disconnected`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originCoord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let destCoord = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: originCoord,
            destinationCoordinate: destCoord,
            originInside: true,
            destinationInside: true,
            connectsZones: false,
            now: self.now
        )

        #expect(reason == .outsideZone(.disconnected))
    }

    @Test func `Evaluate trip with valid coordinates delegates to evaluateService`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originCoord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let destCoord = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)
        let travelDate = ServiceDate("2026-03-10")!
        let eligibleNow = self.instant("2026-03-10T16:00:00Z")

        let reason = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: originCoord,
            destinationCoordinate: destCoord,
            originInside: true,
            destinationInside: true,
            connectsZones: true,
            travelDate: travelDate,
            now: eligibleNow
        )

        if case .eligible(let cutoff) = reason {
            #expect(cutoff == self.instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .eligible, got \(reason)")
        }
    }

    // MARK: - evaluatePoint Tests

    @Test func `Evaluate point with missing coordinate returns missingEndpoint origin`() throws {
        let service = try self.charlevoix("CC_CC1")
        let reason = OnDemandEligibilityEvaluator.evaluatePoint(
            service: service,
            coordinate: nil,
            isInside: nil,
            now: self.now
        )

        #expect(reason == .missingEndpoint(.origin))
    }

    @Test func `Evaluate point with isInside false returns outsideZone pointOutside`() throws {
        let service = try self.charlevoix("CC_CC1")
        let coord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)

        let reason = OnDemandEligibilityEvaluator.evaluatePoint(
            service: service,
            coordinate: coord,
            isInside: false,
            now: self.now
        )

        #expect(reason == .outsideZone(.pointOutside))
    }

    @Test func `Evaluate point with valid coordinate delegates to evaluateService`() throws {
        let service = try self.charlevoix("CC_CC1")
        let coord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let travelDate = ServiceDate("2026-03-10")!
        let eligibleNow = self.instant("2026-03-10T16:00:00Z")

        let reason = OnDemandEligibilityEvaluator.evaluatePoint(
            service: service,
            coordinate: coord,
            isInside: true,
            travelDate: travelDate,
            now: eligibleNow
        )

        if case .eligible(let cutoff) = reason {
            #expect(cutoff == self.instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .eligible, got \(reason)")
        }
    }
}