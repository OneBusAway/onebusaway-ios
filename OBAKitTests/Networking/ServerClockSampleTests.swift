//
//  ServerClockSampleTests.swift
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
final class ServerClockSampleTests: OBATestCase {

    // MARK: - Initialization Tests

    @Test func `Init with server time and received time stores both`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_005)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.serverTime == serverTime)
        #expect(sample.receivedAt == receivedAt)
    }

    @Test func `Init with same server and received time stores both`() {
        let now = Date()

        let sample = ServerClockSample(serverTime: now, receivedAt: now)

        #expect(sample.serverTime == now)
        #expect(sample.receivedAt == now)
    }

    // MARK: - deviceOffset Tests

    @Test func `deviceOffset returns positive when device clock ahead of server`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_010) // Device 10s ahead

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.deviceOffset == 10.0)
    }

    @Test func `deviceOffset returns negative when device clock behind server`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_010)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000) // Device 10s behind

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.deviceOffset == -10.0)
    }

    @Test func `deviceOffset returns zero when clocks synchronized`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let sample = ServerClockSample(serverTime: now, receivedAt: now)

        #expect(sample.deviceOffset == 0.0)
    }

    @Test func `deviceOffset with fractional seconds`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000.5)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000.0)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.deviceOffset == -0.5)
    }

    // MARK: - Equatable Tests

    @Test func `Equal samples with same times are equal`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_005)

        let sample1 = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)
        let sample2 = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample1 == sample2)
    }

    @Test func `Samples with different server times are not equal`() {
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_005)

        let sample1 = ServerClockSample(serverTime: Date(timeIntervalSince1970: 1_700_000_000), receivedAt: receivedAt)
        let sample2 = ServerClockSample(serverTime: Date(timeIntervalSince1970: 1_700_000_010), receivedAt: receivedAt)

        #expect(sample1 != sample2)
    }

    @Test func `Samples with different received times are not equal`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000)

        let sample1 = ServerClockSample(serverTime: serverTime, receivedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let sample2 = ServerClockSample(serverTime: serverTime, receivedAt: Date(timeIntervalSince1970: 1_700_000_010))

        #expect(sample1 != sample2)
    }

    // MARK: - Sendable Tests

    @Test func `Can be sent across isolation boundaries`() async {
        let sample = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_005)
        )

        let result = await Task.detached {
            sample.deviceOffset
        }.value

        #expect(result == 5.0)
    }

    // MARK: - Edge Cases

    @Test func `deviceOffset with very large time difference`() {
        let serverTime = Date(timeIntervalSince1970: 1_800_000_000) // Year 2027
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000) // Year 2023

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.deviceOffset == -100_000_000.0) // Device ~3 years behind
    }

    @Test func `deviceOffset with negative timestamps (pre-1970)`() {
        let serverTime = Date(timeIntervalSince1970: -1000)
        let receivedAt = Date(timeIntervalSince1970: -2000)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.deviceOffset == -1000.0)
    }

    // MARK: - Precision Tests

    @Test func `deviceOffset preserves nanosecond precision`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000.123_456_789)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000.000_000_000)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(abs(sample.deviceOffset - (-0.123_456_789)) < 0.000_001)
    }
}