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

@Suite(.serialized)
final class OnDemandEligibilityEvaluatorTests: OBATestCase {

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

    // MARK: - Missing Endpoint Tests

    @Test func `Evaluate trip with missing origin returns missingEndpoint`() throws {
        let service = try self.charlevoix("CC_CC1")
        let coord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: nil,
            destinationCoordinate: coord,
            originInside: nil,
            destinationInside: true,
            now: self.now
        )
        #expect(result == .missingEndpoint(.origin))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate trip with missing destination returns missingEndpoint`() throws {
        let service = try self.charlevoix("CC_CC1")
        let coord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: coord,
            destinationCoordinate: nil,
            originInside: true,
            destinationInside: nil,
            now: self.now
        )
        #expect(result == .missingEndpoint(.destination))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate point with missing coordinate returns missingEndpoint`() throws {
        let service = try self.charlevoix("CC_CC1")

        let result = OnDemandEligibilityEvaluator.evaluatePoint(
            service: service,
            coordinate: nil,
            isInside: nil,
            now: self.now
        )
        #expect(result == .missingEndpoint(.origin))
    }

    // MARK: - Zone Failure Tests

    @Test func `Evaluate trip with origin outside zone returns outsideZone`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originCoord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let destCoord = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: originCoord,
            destinationCoordinate: destCoord,
            originInside: false,
            destinationInside: true,
            now: self.now
        )
        #expect(result == .outsideZone(.originOutside))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate trip with destination outside zone returns outsideZone`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originCoord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let destCoord = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: originCoord,
            destinationCoordinate: destCoord,
            originInside: true,
            destinationInside: false,
            now: self.now
        )
        #expect(result == .outsideZone(.destinationOutside))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate trip with disconnected zones returns outsideZone disconnected`() throws {
        let service = try self.charlevoix("CC_CC1")
        let originCoord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        let destCoord = CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1)

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: originCoord,
            destinationCoordinate: destCoord,
            originInside: true,
            destinationInside: true,
            connectsZones: false,
            now: self.now
        )
        #expect(result == .outsideZone(.disconnected))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate point outside zone returns outsideZone`() throws {
        let service = try self.charlevoix("CC_CC1")
        let coord = CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)

        let result = OnDemandEligibilityEvaluator.evaluatePoint(
            service: service,
            coordinate: coord,
            isInside: false,
            now: self.now
        )
        #expect(result == .outsideZone(.pointOutside))
        #expect(!result.isEligible)
    }

    // MARK: - Timezone & Calendar Tests

    @Test func `Evaluate service with missing timezone returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1")
        let result = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: nil, now: self.now)
        #expect(result == .unavailable(.missingTimeZone))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate service with certification required returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            var list = (json["data"] as! [String: Any])["list"] as! [[String: Any]]
            list[0]["eligibility"] = ["requirement": "certificationRequired", "infoUrl": NSNull()]
            var data = json["data"] as! [String: Any]
            data["list"] = list
            json["data"] = data
        }
        let result = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, now: self.now)
        #expect(result == .unavailable(.certificationRequired))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate service with empty rules returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            var body = json["data"] as! [String: Any]
            if var list = body["list"] as? [[String: Any]] {
                list[0]["rules"] = []
                body["list"] = list
            }
            json["data"] = body
        }
        let result = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, now: self.now)
        #expect(result == .unavailable(.noRules))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate service with no usable calendar returns unavailable unresolvedBookingRule`() throws {
        let service = try self.charlevoix("CC_CC1") { json in
            // Remove all calendars to make them unusable
            var body = json["data"] as! [String: Any]
            var references = body["references"] as! [String: Any]
            references["calendars"] = []
            body["references"] = references
            json["data"] = body
        }
        let result = OnDemandEligibilityEvaluator.evaluateService(service: service, timeZone: self.detroit, now: self.now)
        #expect(result == .unavailable(.unresolvedBookingRule))
        #expect(!result.isEligible)
    }

    // MARK: - Service Date & Cutoff Tests

    @Test func `Evaluate trip with eligible travel date returns eligible`() throws {
        let service = try self.charlevoix("CC_CC1")
        let travelDate = ServiceDate("2026-03-10")!
        let eligibleNow = self.instant("2026-03-10T16:00:00Z")

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2),
            destinationCoordinate: CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1),
            originInside: true,
            destinationInside: true,
            connectsZones: true,
            travelDate: travelDate,
            now: eligibleNow
        )
        if case .eligible(let cutoff) = result {
            #expect(cutoff == self.instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .eligible, got \(result)")
        }
    }

    @Test func `Evaluate trip with expired cutoff returns tooLate`() throws {
        let service = try self.charlevoix("CC_CC1")
        let travelDate = ServiceDate("2026-03-10")!
        let lateNow = self.instant("2026-03-10T20:00:00Z")

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2),
            destinationCoordinate: CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1),
            originInside: true,
            destinationInside: true,
            connectsZones: true,
            travelDate: travelDate,
            now: lateNow
        )
        #expect(result == .tooLate(cutoffInstant: self.instant("2026-03-10T19:10:00Z")))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate trip with advance booking not yet open returns tooEarly`() throws {
        let service = try self.alexandria { json in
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
        let travelDate = ServiceDate("2026-03-16")! // Monday
        let earlyNow = self.instant("2026-03-14T19:00:00Z") // Saturday

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2),
            destinationCoordinate: CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1),
            originInside: true,
            destinationInside: true,
            connectsZones: true,
            travelDate: travelDate,
            now: earlyNow
        )
        if case .tooEarly = result {
            #expect(!result.isEligible)
        } else {
            Issue.record("Expected .tooEarly, got \(result)")
        }
    }

    // MARK: - Service Date Inactive/Expired Tests

    @Test func `Evaluate trip with inactive service date returns unavailable`() throws {
        let service = try self.charlevoix("CC_CC1")
        let sunday = ServiceDate("2026-03-15")!
        let eligibleNow = self.instant("2026-03-10T16:00:00Z")

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2),
            destinationCoordinate: CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1),
            originInside: true,
            destinationInside: true,
            connectsZones: true,
            travelDate: sunday,
            now: eligibleNow
        )
        #expect(result == .unavailable(.noServiceOnDate(sunday)))
        #expect(!result.isEligible)
    }

    @Test func `Evaluate trip with expired service date returns unavailable serviceEnded`() throws {
        let service = try self.charlevoix("CC_CC1")
        let expired = ServiceDate("2030-01-01")!
        let eligibleNow = self.instant("2026-03-10T16:00:00Z")

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originCoordinate: CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2),
            destinationCoordinate: CLLocationCoordinate2D(latitude: 45.4, longitude: -85.1),
            originInside: true,
            destinationInside: true,
            connectsZones: true,
            travelDate: expired,
            now: eligibleNow
        )
        #expect(result == .unavailable(.serviceEnded))
        #expect(!result.isEligible)
    }

    // MARK: - evaluateRules via ServiceMatch

    @Test func `Evaluate rules with no connecting rules returns outsideZone disconnected`() throws {
        // Create a service with rules that don't connect the matching areas
        let service = try self.charlevoix("CC_CC1") { json in
            self.rewriteRules(&json) { rule in
                rule["fromIds"] = ["other_area"]
                rule["toIds"] = ["another_area"]
            }
        }
        let originMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)
        let destMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originMatch: originMatch,
            destinationMatch: destMatch,
            now: self.now
        )
        #expect(result == .outsideZone(.disconnected))
    }

    @Test func `Evaluate rules delegates to evaluateRules for connecting rules`() throws {
        // Set up a service with areas that have distanceToArea = 0
        let service = try self.charlevoix("CC_CC1") { json in
            self.rewriteReferences(&json, "serviceAreas") { area in
                if area["id"] as? String == "CC_charlevoix_county" {
                    area["distanceToArea"] = 0.0
                }
            }
        }
        let originMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)
        let destMatch = OnDemandServiceMatch(service: service, matchReason: .areaContainsPoint, distanceToArea: 0.0, nearestPointOnBoundary: nil, availability: .unknown)

        let travelDate = ServiceDate("2026-03-10")!
        let eligibleNow = self.instant("2026-03-10T16:00:00Z")

        let result = OnDemandEligibilityEvaluator.evaluateTrip(
            service: service,
            originMatch: originMatch,
            destinationMatch: destMatch,
            travelDate: travelDate,
            now: eligibleNow
        )
        if case .eligible(let cutoff) = result {
            #expect(cutoff == self.instant("2026-03-10T19:10:00Z"))
        } else {
            Issue.record("Expected .eligible, got \(result)")
        }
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
}