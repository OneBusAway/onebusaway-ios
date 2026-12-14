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

    // MARK: - offset Tests

    @Test func `Offset returns positive when device clock behind server`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_010)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000) // Device 10s behind

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.offset == 10.0)
    }

    @Test func `Offset returns negative when device clock ahead of server`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_010) // Device 10s ahead

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.offset == -10.0)
    }

    @Test func `Offset returns zero when clocks synchronized`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let sample = ServerClockSample(serverTime: now, receivedAt: now)

        #expect(sample.offset == 0.0)
    }

    @Test func `Offset with fractional seconds`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000.5)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000.0)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.offset == 0.5)
    }

    // MARK: - roundTripLatency Tests

    @Test func `RoundTripLatency returns positive value`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_001)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.roundTripLatency >= 0)
    }

    @Test func `RoundTripLatency equals 2 * abs(offset) for symmetric latency`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_010)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.roundTripLatency == 2 * abs(sample.offset))
    }

    // MARK: - adjustDeviceTime Tests

    @Test func `AdjustDeviceTime adds offset to device time`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_010)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000) // Device 10s behind
        let deviceTime = Date(timeIntervalSince1970: 1_700_000_050)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)
        let adjusted = sample.adjustDeviceTime(deviceTime)

        #expect(adjusted == deviceTime.addingTimeInterval(10.0))
    }

    @Test func `AdjustDeviceTime subtracts offset when device ahead`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_010) // Device 10s ahead
        let deviceTime = Date(timeIntervalSince1970: 1_700_000_050)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)
        let adjusted = sample.adjustDeviceTime(deviceTime)

        #expect(adjusted == deviceTime.addingTimeInterval(-10.0))
    }

    @Test func `AdjustDeviceTime returns same time when synchronized`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let deviceTime = Date(timeIntervalSince1970: 1_700_000_050)

        let sample = ServerClockSample(serverTime: now, receivedAt: now)
        let adjusted = sample.adjustDeviceTime(deviceTime)

        #expect(adjusted == deviceTime)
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

    // MARK: - Hashable Tests

    @Test func `Equal samples have equal hash values`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_005)

        let sample1 = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)
        let sample2 = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample1.hashValue == sample2.hashValue)
    }

    @Test func `Can be used as dictionary key`() {
        let sample = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_005)
        )

        var dict: [ServerClockSample: String] = [:]
        dict[sample] = "test"

        #expect(dict[sample] == "test")
    }

    @Test func `Can be used in set`() {
        let sample1 = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_005)
        )
        let sample2 = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_010),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_015)
        )

        var set = Set<ServerClockSample>()
        set.insert(sample1)
        set.insert(sample2)

        #expect(set.count == 2)
        #expect(set.contains(sample1))
        #expect(set.contains(sample2))
    }

    // MARK: - Sendable Tests

    @Test func `Can be sent across isolation boundaries`() async {
        let sample = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_005)
        )

        let result = await Task.detached {
            sample.offset
        }.value

        #expect(result == 5.0)
    }

    // MARK: - Edge Cases

    @Test func `Offset with very large time difference`() {
        let serverTime = Date(timeIntervalSince1970: 1_800_000_000) // Year 2027
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000) // Year 2023

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.offset == 100_000_000.0) // ~3 years
    }

    @Test func `AdjustDeviceTime with distant future device time`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_010)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let deviceTime = Date(timeIntervalSince1970: 2_000_000_000) // Year 2033

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)
        let adjusted = sample.adjustDeviceTime(deviceTime)

        #expect(adjusted == deviceTime.addingTimeInterval(10.0))
    }

    @Test func `AdjustDeviceTime with distant past device time`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_010)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let deviceTime = Date(timeIntervalSince1970: 1_000_000_000) // Year 2001

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)
        let adjusted = sample.adjustDeviceTime(deviceTime)

        #expect(adjusted == deviceTime.addingTimeInterval(10.0))
    }

    @Test func `Offset with negative timestamps (pre-1970)`() {
        let serverTime = Date(timeIntervalSince1970: -1000)
        let receivedAt = Date(timeIntervalSince1970: -2000)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(sample.offset == 1000.0)
    }

    // MARK: - Precision Tests

    @Test func `Offset preserves nanosecond precision`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000.123_456_789)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000.000_000_000)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)

        #expect(abs(sample.offset - 0.123_456_789) < 0.000_001)
    }

    @Test func `AdjustDeviceTime preserves nanosecond precision`() {
        let serverTime = Date(timeIntervalSince1970: 1_700_000_000.5)
        let receivedAt = Date(timeIntervalSince1970: 1_700_000_000.0)
        let deviceTime = Date(timeIntervalSince1970: 1_700_000_100.25)

        let sample = ServerClockSample(serverTime: serverTime, receivedAt: receivedAt)
        let adjusted = sample.adjustDeviceTime(deviceTime)

        #expect(abs(adjusted.timeIntervalSince1970 - 1_700_000_100.75) < 0.000_001)
    }
}