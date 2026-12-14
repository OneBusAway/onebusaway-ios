//
//  OnDemandEligibilityReasonTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct OnDemandEligibilityReasonTests {

    private let now = ISO8601DateFormatter().date(from: "2026-03-10T16:00:00Z")!

    // MARK: - Eligible Cases

    @Test func `Eligible without cutoff returns correct explanation and isEligible`() {
        let reason = OnDemandEligibilityReason.eligible(cutoff: nil)

        #expect(reason.isEligible == true)
        #expect(reason.domainExplanation == "Eligible for booking.")
    }

    @Test func `Eligible with cutoff returns correct explanation and isEligible`() {
        let reason = OnDemandEligibilityReason.eligible(cutoff: now)

        #expect(reason.isEligible == true)
        #expect(reason.domainExplanation == "Eligible for booking until \(now).")
    }

    // MARK: - Too Early Cases

    @Test func `Too early returns correct explanation and is not eligible`() {
        let reason = OnDemandEligibilityReason.tooEarly(openInstant: now)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Booking has not opened yet. Opens at \(now).")
    }

    // MARK: - Too Late Cases

    @Test func `Too late returns correct explanation and is not eligible`() {
        let reason = OnDemandEligibilityReason.tooLate(cutoffInstant: now)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Booking deadline passed at \(now).")
    }

    // MARK: - Outside Zone Cases

    @Test func `Outside zone origin outside returns correct explanation`() {
        let reason = OnDemandEligibilityReason.outsideZone(.originOutside)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Trip origin is outside the service area.")
    }

    @Test func `Outside zone destination outside returns correct explanation`() {
        let reason = OnDemandEligibilityReason.outsideZone(.destinationOutside)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Trip destination is outside the service area.")
    }

    @Test func `Outside zone disconnected returns correct explanation`() {
        let reason = OnDemandEligibilityReason.outsideZone(.disconnected)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Service does not operate between the specified origin and destination zones.")
    }

    @Test func `Outside zone point outside returns correct explanation`() {
        let reason = OnDemandEligibilityReason.outsideZone(.pointOutside)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Specified location is outside the service area.")
    }

    // MARK: - Missing Endpoint Cases

    @Test func `Missing endpoint origin returns correct explanation`() {
        let reason = OnDemandEligibilityReason.missingEndpoint(.origin)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Missing trip origin endpoint.")
    }

    @Test func `Missing endpoint destination returns correct explanation`() {
        let reason = OnDemandEligibilityReason.missingEndpoint(.destination)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Missing trip destination endpoint.")
    }

    @Test func `Missing endpoint both returns correct explanation`() {
        let reason = OnDemandEligibilityReason.missingEndpoint(.both)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Missing trip origin and destination endpoints.")
    }

    // MARK: - Unavailable Cases

    @Test func `Unavailable missing timezone returns correct explanation`() {
        let reason = OnDemandEligibilityReason.unavailable(.missingTimeZone)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Service is unavailable: agency time zone is unknown.")
    }

    @Test func `Unavailable no service on date returns correct explanation`() {
        let date = ServiceDate("2026-03-15")!
        let reason = OnDemandEligibilityReason.unavailable(.noServiceOnDate(date))

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Service is unavailable: no service scheduled on \(date).")
    }

    @Test func `Unavailable service ended returns correct explanation`() {
        let reason = OnDemandEligibilityReason.unavailable(.serviceEnded)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Service is unavailable: calendar service period has ended.")
    }

    @Test func `Unavailable certification required returns correct explanation`() {
        let reason = OnDemandEligibilityReason.unavailable(.certificationRequired)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Service requires rider eligibility certification.")
    }

    @Test func `Unavailable unresolved booking rule returns correct explanation`() {
        let reason = OnDemandEligibilityReason.unavailable(.unresolvedBookingRule)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Service is unavailable: booking rules could not be resolved.")
    }

    @Test func `Unavailable no rules returns correct explanation`() {
        let reason = OnDemandEligibilityReason.unavailable(.noRules)

        #expect(reason.isEligible == false)
        #expect(reason.domainExplanation == "Service is unavailable: no service rules defined.")
    }

    // MARK: - Hashable & Sendable Conformance

    @Test func `All cases are hashable and equatable`() {
        let reasons: [OnDemandEligibilityReason] = [
            .eligible(cutoff: nil),
            .eligible(cutoff: now),
            .tooEarly(openInstant: now),
            .tooLate(cutoffInstant: now),
            .outsideZone(.originOutside),
            .outsideZone(.destinationOutside),
            .outsideZone(.disconnected),
            .outsideZone(.pointOutside),
            .missingEndpoint(.origin),
            .missingEndpoint(.destination),
            .missingEndpoint(.both),
            .unavailable(.missingTimeZone),
            .unavailable(.noServiceOnDate(ServiceDate("2026-03-15")!)),
            .unavailable(.serviceEnded),
            .unavailable(.certificationRequired),
            .unavailable(.unresolvedBookingRule),
            .unavailable(.noRules)
        ]

        // Test hashable by inserting into a set
        let set = Set(reasons)
        #expect(set.count == reasons.count)

        // Test equatable
        #expect(reasons[0] == .eligible(cutoff: nil))
        #expect(reasons[1] != reasons[0])
    }

    // MARK: - CustomStringConvertible

    @Test func `Description matches domainExplanation`() {
        let reason = OnDemandEligibilityReason.eligible(cutoff: now)
        #expect(reason.description == reason.domainExplanation)
    }

    // MARK: - Nested Enum Tests

    @Test func `EndpointType cases are hashable`() {
        let types: [OnDemandEligibilityReason.EndpointType] = [.origin, .destination, .both]
        let set = Set(types)
        #expect(set.count == 3)
    }

    @Test func `ZoneFailure cases are hashable`() {
        let failures: [OnDemandEligibilityReason.ZoneFailure] = [.originOutside, .destinationOutside, .disconnected, .pointOutside]
        let set = Set(failures)
        #expect(set.count == 4)
    }

    @Test func `UnavailableReason cases are hashable`() {
        let date = ServiceDate("2026-03-15")!
        let reasons: [OnDemandEligibilityReason.UnavailableReason] = [
            .missingTimeZone,
            .noServiceOnDate(date),
            .serviceEnded,
            .certificationRequired,
            .unresolvedBookingRule,
            .noRules
        ]
        let set = Set(reasons)
        #expect(set.count == 6)
    }
}