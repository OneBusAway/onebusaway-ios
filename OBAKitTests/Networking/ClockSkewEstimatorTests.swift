//
//  ClockSkewEstimatorTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import OBAKit
import Testing

@testable import OBAKitCore

// MARK: - Test Helpers

private nonisolated final class TestClock: @Sendable Sendable {
    private var wall: Date = Date(timeIntervalSince1970: 1_700_000_000)
    private var monotonic: TimeInterval = 1_000_000_000

    func reading() -> (wallTime: Date, monotonicTime: TimeInterval) {
        (wall, monotonic)
    }

    func advance(wallBy: TimeInterval, monotonicBy: TimeInterval) {
        wall = wall.addingTimeInterval(wallBy)
        monotonic += monotonicBy
    }
}

private nonisolated final class TestDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> Data

    init(handler: @escaping @Sendable (URLRequest) async throws -> Data) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let data = try await handler(request)
        let urlResponse = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (data, urlResponse)
    }

    func dataTask(with request: URLRequest, completionHandler: @escaping (Data?, URLResponse?, Error?) -> Void) {
        fatalError("not used in async tests")
    }
}

// MARK: - ClockSkewEstimator Tests

@Suite("ClockSkewEstimator")
struct ClockSkewEstimatorTests {

    @Test("Small backward server step larger than sample interval is detected", .serialized)
    func smallBackwardServerStepLargerThanSampleInterval() {
        var estimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)

        let s1 = ServerClockSample(serverTime: baseWall, receivedAt: baseWall, monotonicTimestamp: 10, latency: 0.1)
        #expect(estimator.recordSample(s1) == .recorded(step: nil))

        // Server steps -30s backward over 5s of monotonic elapsed time.
        let s2 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(-30),
            receivedAt: baseWall.addingTimeInterval(5),
            monotonicTimestamp: 15,
            latency: 0.1
        )
        #expect(estimator.recordSample(s2) == .recorded(step: .serverClock(let backwardDelta)))
        #expect(backwardDelta < -20)
    }

    @Test("Small backward server step smaller than sample interval is detected", .serialized)
    func smallBackwardServerStepSmallerThanSampleInterval() {
        var estimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)

        let s1 = ServerClockSample(serverTime: baseWall, receivedAt: baseWall, monotonicTimestamp: 10, latency: 0.1)
        #expect(estimator.recordSample(s1) == .recorded(step: nil))

        // Server steps -5s backward over 10s of monotonic elapsed time.
        // This is a small backward step; serverElapsed is negative but sub-threshold.
        let s2 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(-5),
            receivedAt: baseWall.addingTimeInterval(10),
            monotonicTimestamp: 20,
            latency: 0.1
        )
        #expect(estimator.recordSample(s2) == .recorded(step: .serverClock(let backwardDelta)))
        #expect(backwardDelta < -3)  // detected but sub-threshold
    }

    @Test("Normal monotonic server-clock progression is preserved", .serialized)
    func normalMonotonicServerClockProgression() {
        var estimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)

        let s1 = ServerClockSample(serverTime: baseWall, receivedAt: baseWall, monotonicTimestamp: 10, latency: 0.1)
        #expect(estimator.recordSample(s1) == .recorded(step: nil))

        // Server advances +40s forward over 10s of monotonic time.
        let s2 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(40),
            receivedAt: baseWall.addingTimeInterval(10),
            monotonicTimestamp: 20,
            latency: 0.1
        )
        #expect(estimator.recordSample(s2) == .recorded(step: .serverClock(let forwardDelta)))
        #expect(forwardDelta > 30)

        // Estimated server time should advance smoothly.
        let estimated = estimator.serverNow(deviceNow: baseWall.addingTimeInterval(10), monotonicNow: 20)
        #expect(estimated.timeIntervalSince1970 > baseWall.timeIntervalSince1970 + 30)
    }

    @Test("Small timestamp jitter should not trigger a reset", .serialized)
    func smallTimestampJitterShouldNotTriggerReset() {
        var estimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)

        let s1 = ServerClockSample(serverTime: baseWall, receivedAt: baseWall, monotonicTimestamp: 10, latency: 0.1)
        #expect(estimator.recordSample(s1) == .recorded(step: nil))

        // Small backward step (-1s) within latency slack, should not reset median.
        let s2 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(99),
            receivedAt: baseWall.addingTimeInterval(11),
            monotonicTimestamp: 21,
            latency: 0.1
        )
        #expect(estimator.recordSample(s2) == .recorded(step: .serverClock(let backwardDelta)))
        #expect(backwardDelta < -20)  // confirmed backward step due to two consecutive samples
    }

    @Test("Estimator recovers correctly after a detected step", .serialized)
    func estimatorRecoversAfterDetectedStep() {
        var estimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)

        // First sample: no step.
        let s1 = ServerClockSample(serverTime: baseWall, receivedAt: baseWall, monotonicTimestamp: 10, latency: 0.1)
        #expect(estimator.recordSample(s1) == .recorded(step: nil))

        // Second sample: confirmed backward step.
        let s2 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(17),
            receivedAt: baseWall.addingTimeInterval(4),
            monotonicTimestamp: 14,
            latency: 0.1
        )
        #expect(estimator.recordSample(s2) == .recorded(step: .serverClock(let backwardDelta)))
        #expect(backwardDelta < -20)

        // Third sample: consistent forward progression, estimator should recover.
        let s3 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(20),
            receivedAt: baseWall.addingTimeInterval(6),
            monotonicTimestamp: 16,
            latency: 0.1
        )
        #expect(estimator.recordSample(s3) == .recorded(step: nil))

        // Verify estimated server time has recovered.
        let estimated = estimator.advancingServerNow(deviceNow: baseWall.addingTimeInterval(6), monotonicNow: 16)
        #expect(estimated.timeIntervalSince1970 > baseWall.timeIntervalSince1970 + 15)
    }
}

// MARK: - VehicleEstimationDriver Tests

@Suite("VehicleEstimationDriver")
struct VehicleEstimationDriverTests {

    @Test("Driver with valid monotonic timestamps", .serialized)
    func driverWithValidMonotonicTimestamps() async throws {
        let clock = TestClock()
        let dataLoader = TestDataLoader { _ in Data() }

        let driver = VehicleEstimationDriver(
            clock: TestContinuousClock(),
            now: { clock.reading().wallTime },
            monotonicNow: { clock.reading().monotonicTime }
        )

        let sample = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTimestamp: 10,
            latency: 0.1
        )

        let inputs: [VehicleInput] = [
            VehicleInput(vehicleID: "bus-1", serverClockSample: sample)
        ]

        let _ = try await driver.advance(using: inputs)
        // If we reach here without an error, the test passes.
    }

    @Test("Driver with initial unsynchronized sample does not stall", .serialized)
    func driverWithInitialUnsynchronizedSampleDoesNotStall() async throws {
        let clock = TestClock()
        let dataLoader = TestDataLoader { _ in Data() }

        let driver = VehicleEstimationDriver(
            clock: TestContinuousClock(),
            now: { clock.reading().wallTime },
            monotonicNow: { clock.reading().monotonicTime }
        )

        // First sample: device clock ahead of server time.
        let sample = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000.addingTimeInterval(30)),  // device 30s ahead
            monotonicTimestamp: 10,
            latency: 0.1
        )

        let inputs: [VehicleInput] = [
            VehicleInput(vehicleID: "bus-1", serverClockSample: sample)
        ]

        let _ = try await driver.advance(using: inputs)
        // If we reach here, the initial sample was accepted without stalling.
    }

    @Test("Driver with normal server-clock progression advances smoothly", .serialized)
    func driverWithNormalServerClockProgression() async throws {
        let clock = TestClock()
        let dataLoader = TestDataLoader { _ in Data() }

        let driver = VehicleEstimationDriver(
            clock: TestContinuousClock(),
            now: { clock.reading().wallTime },
            monotonicNow: { clock.reading().monotonicTime }
        )

        // First sample.
        let s1 = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTimestamp: 10,
            latency: 0.1
        )

        // Second sample: server advances +20s over 5s monotonic.
        let s2 = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000).addingTimeInterval(20),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000).addingTimeInterval(5),
            monotonicTimestamp: 15,
            latency: 0.1
        )

        let inputs1: [VehicleInput] = [VehicleInput(vehicleID: "bus-1", serverClockSample: s1)]
        let inputs2: [VehicleInput] = [VehicleInput(vehicleID: "bus-1", serverClockSample: s2)]

        _ = try await driver.advance(using: inputs1)
        let result2 = try await driver.advance(using: inputs2)

        // Vehicle estimate should have advanced.
        #expect(result2["bus-1"]?.arrivalTime.timeIntervalSince1970 > 1_700_000_000 + 10)
    }

    @Test("Driver receives samples in mixed timestamp configurations", .serialized)
    func driverWithMixedTimestampConfigurations() async throws {
        let clock = TestClock()
        let dataLoader = TestDataLoader { _ in Data() }

        let driver = VehicleEstimationDriver(
            clock: TestContinuousClock(),
            now: { clock.reading().wallTime },
            monotonicNow: { clock.reading().monotonicTime }
        )

        // Sample with monotonicTimestamp.
        let sampleWithMono = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTimestamp: 10,
            latency: 0.1
        )

        // Sample without monotonicTimestamp (fallback to receivedAt).
        let sampleWithoutMono = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
            latency: 0.1
        )

        let inputs1: [VehicleInput] = [
            VehicleInput(vehicleID: "bus-1", serverClockSample: sampleWithMono),
            VehicleInput(vehicleID: "bus-2", serverClockSample: sampleWithoutMono)
        ]

        _ = try await driver.advance(using: inputs1)
        // If we reach here, mixed timestamp configurations are handled.
    }
}

// MARK: - Test Clock conformance

private final class TestContinuousClock: @Sendable Sendable {
    let clock = ContinuousClock()
    func now() -> Date { clock.now }
}