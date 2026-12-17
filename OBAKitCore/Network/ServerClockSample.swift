//
//  ServerClockSample.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization

/// A paired wall-clock and monotonic timestamp reading from the device.
struct ServerClockReading: Sendable, Equatable {
    let wallTime: Date
    let monotonicTime: TimeInterval

    static func current() -> ServerClockReading {
        ServerClockReading(
            wallTime: Date(),
            monotonicTime: ServerClockSample.currentMonotonicTimestamp
        )
    }
}

private enum MonotonicClockEpoch {
    static let start = ContinuousClock.now
}

/// What kind of clock discontinuity `ClockSkewEstimator` / `ServerClockTracker` observed.
enum ClockStepKind: Sendable, Equatable {
    case deviceClock(delta: TimeInterval)
    case serverClock(delta: TimeInterval)
}

/// Outcome of recording a `ServerClockSample` into monotonic skew tracking.
enum ClockSampleRecordOutcome: Sendable, Equatable {
    case recorded(step: ClockStepKind?)
    case rejectedOutOfOrder
}

/// Internal protocol allowing `APIService+GetData` to feed a service's monotonic clock tracker
/// without exposing internal tracking state in the public `APIService` protocol.
protocol ServerClockTrackable: Sendable {
    nonisolated var serverClockTracker: ServerClockTracker { get }
}

/// The first sample of a confirmed backward server-clock step, carried on the
/// confirming sample so downstream estimators can adopt the correction.
struct ServerClockSamplePredecessor: Sendable, Equatable {
    let serverTime: Date
    let receivedAt: Date
    let monotonicTimestamp: TimeInterval?

    init(_ sample: ServerClockSample) {
        self.serverTime = sample.serverTime
        self.receivedAt = sample.receivedAt
        self.monotonicTimestamp = sample.monotonicTimestamp
    }

    var deviceOffset: TimeInterval {
        receivedAt.timeIntervalSince(serverTime)
    }
}

/// What time the server thought it was, paired with when the device received the
/// answer. Vehicle position estimation measures how old a fix is against the
/// device clock, and uses these to correct that clock for skew.
public struct ServerClockSample: Sendable, Equatable {
    /// Monotonic seconds elapsed since the process clock epoch, immune to wall-clock adjustments.
    public static var currentMonotonicTimestamp: TimeInterval {
        let elapsed = MonotonicClockEpoch.start.duration(to: ContinuousClock.now)
        let (seconds, attoseconds) = elapsed.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }

    /// The envelope's `currentTime`, advanced by the response's `Age` header: a
    /// response served from a cache was generated that long before it arrived.
    /// maglev marks its realtime endpoints `max-age=30`.
    public let serverTime: Date

    /// Device time when the response arrived.
    public let receivedAt: Date

    /// Monotonic device timestamp (in seconds) when the response arrived, if captured.
    /// Immune to NTP or manual wall-clock adjustments.
    public let monotonicTimestamp: TimeInterval?

    /// Request round-trip latency in seconds, clamped to non-negative values.
    public let latency: TimeInterval

    /// Monotonic device timestamp (in seconds) when the request started, if captured.
    let requestStartedAt: TimeInterval?

    /// The first sample of a backward server-clock step that this sample confirmed.
    /// Downstream estimators use it to adopt the correction without waiting for
    /// another response.
    let confirmedBackwardPredecessor: ServerClockSamplePredecessor?

    public init(
        serverTime: Date,
        receivedAt: Date,
        monotonicTimestamp: TimeInterval? = nil,
        latency: TimeInterval = 0
    ) {
        self.init(
            serverTime: serverTime,
            receivedAt: receivedAt,
            monotonicTimestamp: monotonicTimestamp,
            latency: latency,
            requestStartedAt: nil
        )
    }

    init(
        serverTime: Date,
        receivedAt: Date,
        monotonicTimestamp: TimeInterval?,
        latency: TimeInterval,
        requestStartedAt: TimeInterval?,
        confirmedBackwardPredecessor: ServerClockSamplePredecessor? = nil
    ) {
        self.serverTime = serverTime
        self.receivedAt = receivedAt
        self.monotonicTimestamp = monotonicTimestamp
        self.latency = max(latency, 0)
        self.requestStartedAt = requestStartedAt
        self.confirmedBackwardPredecessor = confirmedBackwardPredecessor
    }

    /// - Parameters:
    ///   - currentTime: The envelope's epoch milliseconds. `nil` or `0` yields no sample.
    ///   - age: The `Age` header, in whole seconds. Absent or malformed counts as zero.
    ///   - receivedAt: Device wall-clock time when the response arrived.
    ///   - monotonicTimestamp: Optional monotonic device timestamp when the response arrived.
    ///   - latency: Request round-trip latency in seconds; negative values clamp to zero.
    public init?(
        currentTime: Int64?,
        age: String?,
        receivedAt: Date,
        monotonicTimestamp: TimeInterval? = nil,
        latency: TimeInterval = 0
    ) {
        self.init(
            currentTime: currentTime,
            age: age,
            receivedAt: receivedAt,
            monotonicTimestamp: monotonicTimestamp,
            latency: latency,
            requestStartedAt: nil
        )
    }

    init?(
        currentTime: Int64?,
        age: String?,
        receivedAt: Date,
        monotonicTimestamp: TimeInterval?,
        latency: TimeInterval,
        requestStartedAt: TimeInterval?
    ) {
        guard let currentTime, currentTime > 0 else { return nil }
        let ageSeconds = age.flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }.map { max($0, 0) } ?? 0
        self.serverTime = Date(timeIntervalSince1970: TimeInterval(currentTime) / 1000 + ageSeconds)
        self.receivedAt = receivedAt
        self.monotonicTimestamp = monotonicTimestamp
        self.latency = max(latency, 0)
        self.requestStartedAt = requestStartedAt
        self.confirmedBackwardPredecessor = nil
    }

    /// Returns a copy carrying the earlier sample that confirmed the same backward
    /// server-clock step with this one.
    func withConfirmedBackwardPredecessor(_ predecessor: ServerClockSample) -> ServerClockSample {
        ServerClockSample(
            serverTime: serverTime,
            receivedAt: receivedAt,
            monotonicTimestamp: monotonicTimestamp,
            latency: latency,
            requestStartedAt: requestStartedAt,
            confirmedBackwardPredecessor: ServerClockSamplePredecessor(predecessor)
        )
    }

    /// `receivedAt − serverTime`: positive when the device clock runs ahead of the server's.
    public var deviceOffset: TimeInterval {
        receivedAt.timeIntervalSince(serverTime)
    }
}

/// Thread-safe monotonic server clock and skew tracker used by `APIService` implementations.
/// Filters out-of-order responses, detects large NTP/device wall-clock steps, and guarantees
/// monotonic `serverNow()` estimates across device clock adjustments.
final class ServerClockTracker: Sendable {
    private struct State: Sendable {
        var estimator: ClockSkewEstimator
        var lastOutcome: ClockSampleRecordOutcome?
        var rejectedOutOfOrderCount: Int = 0
        var detectedStepCount: Int = 0
    }

    private let state: Mutex<State>
    private let clock: @Sendable () -> ServerClockReading

    init(
        capacity: Int = 5,
        ntpStepThreshold: TimeInterval = ClockSkewEstimator.defaultNTPStepThreshold,
        clock: @escaping @Sendable () -> ServerClockReading = { ServerClockReading.current() }
    ) {
        self.state = Mutex(State(estimator: ClockSkewEstimator(capacity: capacity, ntpStepThreshold: ntpStepThreshold)))
        self.clock = clock
    }

    func readClock() -> ServerClockReading {
        clock()
    }

    @discardableResult
    func record(_ sample: ServerClockSample) -> ClockSampleRecordOutcome {
        state.withLock { state in
            recordLocked(sample, state: &state)
        }
    }

    /// Reads the tracker's clock and records the response sample under the same lock,
    /// so concurrent responses are timestamped and admitted in a single order.
    func recordResponse(
        currentTime: Int64?,
        age: String?,
        requestStartedAt: ServerClockReading?
    ) -> (sample: ServerClockSample, outcome: ClockSampleRecordOutcome)? {
        state.withLock { state -> (sample: ServerClockSample, outcome: ClockSampleRecordOutcome)? in
            let received = clock()
            let rawLatency = requestStartedAt.map { received.monotonicTime - $0.monotonicTime } ?? 0
            guard let sample = ServerClockSample(
                currentTime: currentTime,
                age: age,
                receivedAt: received.wallTime,
                monotonicTimestamp: received.monotonicTime,
                latency: max(rawLatency, 0),
                requestStartedAt: requestStartedAt?.monotonicTime
            ) else {
                return nil
            }
            let outcome = recordLocked(sample, state: &state)
            let delivered = state.estimator.lastConfirmedBackwardPredecessor.map {
                sample.withConfirmedBackwardPredecessor($0)
            } ?? sample
            return (delivered, outcome)
        }
    }

    private func recordLocked(_ sample: ServerClockSample, state: inout State) -> ClockSampleRecordOutcome {
        let outcome = state.estimator.recordSample(sample)
        state.lastOutcome = outcome
        switch outcome {
        case .rejectedOutOfOrder:
            state.rejectedOutOfOrderCount += 1
        case .recorded(let step):
            if step != nil {
                state.detectedStepCount += 1
            }
        }
        return outcome
    }

    /// Returns the estimated current server time, anchored to monotonic device time when
    /// available so device wall-clock adjustments cannot cause backward jumps.
    func serverNow() -> Date {
        let reading = clock()
        return state.withLock { state in
            state.estimator.advancingServerNow(
                deviceNow: reading.wallTime,
                monotonicNow: reading.monotonicTime
            )
        }
    }

    var lastAcceptedSample: ServerClockSample? {
        state.withLock { $0.estimator.lastAcceptedSample }
    }

    var deviceOffset: TimeInterval {
        state.withLock { $0.estimator.deviceOffset }
    }

    var monotonicOffset: TimeInterval? {
        state.withLock { $0.estimator.monotonicOffset }
    }

    var rejectedOutOfOrderCount: Int {
        state.withLock { $0.rejectedOutOfOrderCount }
    }

    var detectedStepCount: Int {
        state.withLock { $0.detectedStepCount }
    }

    var lastOutcome: ClockSampleRecordOutcome? {
        state.withLock { $0.lastOutcome }
    }
}
