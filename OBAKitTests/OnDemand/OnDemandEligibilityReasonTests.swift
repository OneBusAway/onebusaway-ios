//
//  OnDemandEligibilityReasonTests.swift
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
final class OnDemandEligibilityReasonTests: OBATestCase {

    private let now = ISO8601DateFormatter().date(from: "2026-03-10T16:00:00Z")!
    private let detroit = TimeZone(identifier: "America/Detroit")!

    private func instant(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    // MARK: - isEligible

    @Test func `Eligible cases report isEligible true`() {
        #expect(OnDemandEligibilityReason.eligible(cutoff: nil).isEligible)
        #expect(OnDemandEligibilityReason.eligible(cutoff: now).isEligible)
    }

    @Test func `Unavailable cases report isEligible false`() {
        #expect(!OnDemandEligibilityReason.unavailable(.missingTimeZone).isEligible)
        #expect(!OnDemandEligibilityReason.unavailable(.certificationRequired).isEligible)
        #expect(!OnDemandEligibilityReason.unavailable(.noServiceOnDate(ServiceDate("2026-03-15")!)).isEligible)
        #expect(!OnDemandEligibilityReason.unavailable(.serviceEnded).isEligible)
        #expect(!OnDemandEligibilityReason.unavailable(.noRules).isEligible)
        #expect(!OnDemandEligibilityReason.unavailable(.unresolvedBookingRule).isEligible)
    }

    @Test func `OutsideZone cases report isEligible false`() {
        #expect(!OnDemandEligibilityReason.outsideZone(.originOutside).isEligible)
        #expect(!OnDemandEligibilityReason.outsideZone(.destinationOutside).isEligible)
        #expect(!OnDemandEligibilityReason.outsideZone(.disconnected).isEligible)
        #expect(!OnDemandEligibilityReason.outsideZone(.pointOutside).isEligible)
    }

    @Test func `MissingEndpoint cases report isEligible false`() {
        #expect(!OnDemandEligibilityReason.missingEndpoint(.origin).isEligible)
        #expect(!OnDemandEligibilityReason.missingEndpoint(.destination).isEligible)
        #expect(!OnDemandEligibilityReason.missingEndpoint(.both).isEligible)
    }

    @Test func `TooEarly and TooLate report isEligible false`() {
        #expect(!OnDemandEligibilityReason.tooEarly(openInstant: now).isEligible)
        #expect(!OnDemandEligibilityReason.tooLate(cutoffInstant: now).isEligible)
    }

    // MARK: - domainExplanation

    @Test func `Domain explanation contains expected keywords`() {
        let detroitTZ = detroit

        // Eligible
        let eligibleNoCutoff = OnDemandEligibilityReason.eligible(cutoff: nil)
        #expect(eligibleNoCutoff.domainExplanation.contains("eligible"))

        let eligibleWithCutoff = OnDemandEligibilityReason.eligible(cutoff: now)
        #expect(eligibleWithCutoff.domainExplanation.contains("eligible"))

        // Unavailable
        #expect(OnDemandEligibilityReason.unavailable(.missingTimeZone).domainExplanation.contains("time zone"))
        #expect(OnDemandEligibilityReason.unavailable(.certificationRequired).domainExplanation.contains("certification"))
        #expect(OnDemandEligibilityReason.unavailable(.noServiceOnDate(ServiceDate("2026-03-15")!)).domainExplanation.contains("no service"))
        #expect(OnDemandEligibilityReason.unavailable(.serviceEnded).domainExplanation.contains("ended"))
        #expect(OnDemandEligibilityReason.unavailable(.noRules).domainExplanation.contains("no rules"))
        #expect(OnDemandEligibilityReason.unavailable(.unresolvedBookingRule).domainExplanation.contains("booking rule"))

        // OutsideZone
        #expect(OnDemandEligibilityReason.outsideZone(.originOutside).domainExplanation.contains("origin"))
        #expect(OnDemandEligibilityReason.outsideZone(.destinationOutside).domainExplanation.contains("destination"))
        #expect(OnDemandEligibilityReason.outsideZone(.disconnected).domainExplanation.contains("operate between"))
        #expect(OnDemandEligibilityReason.outsideZone(.pointOutside).domainExplanation.contains("outside"))

        // MissingEndpoint
        #expect(OnDemandEligibilityReason.missingEndpoint(.origin).domainExplanation.contains("origin"))
        #expect(OnDemandEligibilityReason.missingEndpoint(.destination).domainExplanation.contains("destination"))
        #expect(OnDemandEligibilityReason.missingEndpoint(.both).domainExplanation.contains("origin") && OnDemandEligibilityReason.missingEndpoint(.both).domainExplanation.contains("destination"))

        // TooEarly/TooLate
        #expect(OnDemandEligibilityReason.tooEarly(openInstant: now).domainExplanation.contains("not open"))
        #expect(OnDemandEligibilityReason.tooLate(cutoffInstant: now).domainExplanation.contains("deadline passed"))
    }

    // MARK: - description

    @Test func `Description is non-empty for all cases`() {
        let allCases: [OnDemandEligibilityReason] = [
            .eligible(cutoff: nil),
            .eligible(cutoff: now),
            .unavailable(.missingTimeZone),
            .unavailable(.certificationRequired),
            .unavailable(.noServiceOnDate(ServiceDate("2026-03-15")!)),
            .unavailable(.serviceEnded),
            .unavailable(.noRules),
            .unavailable(.unresolvedBookingRule),
            .outsideZone(.originOutside),
            .outsideZone(.destinationOutside),
            .outsideZone(.disconnected),
            .outsideZone(.pointOutside),
            .missingEndpoint(.origin),
            .missingEndpoint(.destination),
            .missingEndpoint(.both),
            .tooEarly(openInstant: now),
            .tooLate(cutoffInstant: now)
        ]

        for reason in allCases {
            #expect(!reason.description.isEmpty, "Description should not be empty for \(reason)")
        }
    }

    // MARK: - Hashable / Equatable

    @Test func `Equality works for all cases`() {
        #expect(OnDemandEligibilityReason.eligible(cutoff: nil) == .eligible(cutoff: nil))
        #expect(OnDemandEligibilityReason.eligible(cutoff: now) == .eligible(cutoff: now))
        #expect(OnDemandEligibilityReason.eligible(cutoff: nil) != .eligible(cutoff: now))

        #expect(OnDemandEligibilityReason.unavailable(.missingTimeZone) == .unavailable(.missingTimeZone))
        #expect(OnDemandEligibilityReason.unavailable(.certificationRequired) != .unavailable(.missingTimeZone))

        #expect(OnDemandEligibilityReason.outsideZone(.originOutside) == .outsideZone(.originOutside))
        #expect(OnDemandEligibilityReason.outsideZone(.originOutside) != .outsideZone(.destinationOutside))

        #expect(OnDemandEligibilityReason.missingEndpoint(.origin) == .missingEndpoint(.origin))
        #expect(OnDemandEligibilityReason.missingEndpoint(.origin) != .missingEndpoint(.destination))

        #expect(OnDemandEligibilityReason.tooEarly(openInstant: now) == .tooEarly(openInstant: now))
        #expect(OnDemandEligibilityReason.tooLate(cutoffInstant: now) == .tooLate(cutoffInstant: now))
    }

    @Test func `Hashable conformance allows use in sets and as dictionary keys`() {
        let reason1 = OnDemandEligibilityReason.eligible(cutoff: now)
        let reason2 = OnDemandEligibilityReason.unavailable(.missingTimeZone)
        let reason3 = OnDemandEligibilityReason.outsideZone(.disconnected)

        var set = Set<OnDemandEligibilityReason>()
        set.insert(reason1)
        set.insert(reason2)
        set.insert(reason3)
        #expect(set.count == 3)

        var dict = [OnDemandEligibilityReason: String]()
        dict[reason1] = "eligible"
        dict[reason2] = "unavailable"
        dict[reason3] = "disconnected"
        #expect(dict.count == 3)
        #expect(dict[reason1] == "eligible")
    }

    // MARK: - Nested enum cases

    @Test func `OutsideZoneReason all cases are distinct`() {
        let cases: [OnDemandEligibilityReason.OutsideZoneReason] = [
            .originOutside,
            .destinationOutside,
            .disconnected,
            .pointOutside
        ]
        for i in 0..<cases.count {
            for j in i+1..<cases.count {
                #expect(cases[i] != cases[j])
            }
        }
    }

    @Test func `MissingEndpointReason all cases are distinct`() {
        let cases: [OnDemandEligibilityReason.MissingEndpointReason] = [
            .origin,
            .destination,
            .both
        ]
        for i in 0..<cases.count {
            for j in i+1..<cases.count {
                #expect(cases[i] != cases[j])
            }
        }
    }

    @Test func `UnavailableReason all cases are distinct`() {
        let cases: [OnDemandEligibilityReason.UnavailableReason] = [
            .missingTimeZone,
            .certificationRequired,
            .noServiceOnDate(ServiceDate("2026-03-15")!),
            .serviceEnded,
            .noRules,
            .unresolvedBookingRule
        ]
        for i in 0..<cases.count {
            for j in i+1..<cases.count {
                #expect(cases[i] != cases[j])
            }
        }
    }
}