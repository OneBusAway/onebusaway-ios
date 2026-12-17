//
//  ClockSkewEstimator.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

public enum ClockSampleRecordOutcome {
    case recorded(step: ClockStep?)
    case rejectedOutOfOrder
}

public enum ClockStep {
    case none
    case serverClock(delta: TimeInterval)
    case deviceClock(delta: TimeInterval)
}

public struct ClockSkewEstimator: Sendable {
    public static let defaultNTPStepThreshold: TimeInterval = 5.0

    private let capacity: Int
    private let ntpStepThreshold: TimeInterval

    private var offsets: [TimeInterval] = []
    private var monotonicOffsets: [TimeInterval] = []
    private var lastAcceptedSample: ServerClockSample?
    private var pendingBackwardSample: ServerClockSample?
    private var lastEmittedServerNow: Date?
    private(set) var serverStepGeneration: Int = 0

    private let recordingLock = NSLock()

    public init(capacity: Int = 5) {
        self.init(capacity: capacity, ntpStepThreshold: ClockSkewEstimator.defaultNTPStepThreshold)
    }

    public init(capacity: Int = 5, ntpStepThreshold: TimeInterval = ClockSkewEstimator.defaultNTPStepThreshold) {
        self.capacity = max(capacity, 1)
        self.ntpStepThreshold = max(ntpStepThreshold, 0)
    }

    public mutating func record(_ sample: ServerClockSample) {
        recordingLock.lock()
        defer { recordingLock.unlock() }
        _ = recordSample(sample)
    }

    @discardableResult
    mutating func recordSample(_ sample: ServerClockSample) -> ClockSampleRecordOutcome {
        recordingLock.lock()
        defer { recordingLock.unlock() }
        guard let monotonic = sample.monotonicTimestamp else {
            appendOffset(sample.deviceOffset, to: &offsets)
            return .recorded(step: nil)
        }
        return recordMonotonicSample(sample, monotonic: monotonic)
    }

    /// Seconds the device clock runs ahead of the server's. Zero with no samples.
    public var deviceOffset: TimeInterval {
        Self.median(of: offsets) ?? 0
    }

    /// Seconds the monotonic clock runs ahead of the server's epoch time, if monotonic samples exist.
    public var monotonicOffset: TimeInterval? {
        Self.median(of: monotonicOffsets)
    }

    /// Estimates the current server time. Uses monotonic skew when `monotonicNow` is provided
    /// and monotonic samples have been recorded, otherwise falls back to `deviceNow - deviceOffset`.
    public func serverNow(deviceNow: Date, monotonicNow: TimeInterval? = nil) -> Date {
        if let monotonicNow, let monotonicOffset {
            return Date(timeIntervalSince1970: monotonicNow - monotonicOffset)
        }
        return deviceNow - deviceOffset
    }

    /// Estimates current server time without retreating backward across minor median jitter
    /// or device wall-clock steps, re-anchoring only on a confirmed backward server clock step.
    /// Does not latch `lastEmittedServerNow` from an unsynchronized device clock before a
    /// valid server sample has been recorded, preventing initial estimation stalls.
    public mutating func advancingServerNow(deviceNow: Date, monotonicNow: TimeInterval? = nil) -> Date {
        let candidate = serverNow(deviceNow: deviceNow, monotonicNow: monotonicNow)
        // Only apply never-go-backwards clamp after at least one sample has been recorded.
        // Before synchronization, return the raw candidate to avoid freezing the estimate.
        guard lastAcceptedSample != nil else {
            lastEmittedServerNow = nil
            return candidate
        }
        let resolved = lastEmittedServerNow.map { max(candidate, $0) } ?? candidate
        lastEmittedServerNow = resolved
        return resolved
    }

    private mutating func recordMonotonicSample(_ sample: ServerClockSample, monotonic: TimeInterval) -> ClockSampleRecordOutcome {
        let monotonicOffset = monotonic - sample.serverTime.timeIntervalSince1970
        let wallOffset = sample.deviceOffset

        guard let last = lastAcceptedSample, let lastMonotonic = last.monotonicTimestamp else {
            lastAcceptedSample = sample
            pendingBackwardSample = nil
            appendOffset(wallOffset, to: &offsets)
            appendOffset(monotonicOffset, to: &monotonicOffsets)
            return .recorded(step: nil)
        }

        if monotonic < lastMonotonic {
            return .rejectedOutOfOrder
        }

        if let reqStart = sample.requestStartedAt,
           let lastReqStart = last.requestStartedAt,
           reqStart < lastReqStart,
           sample.serverTime <= last.serverTime {
            return .rejectedOutOfOrder
        }

        let monotonicElapsed = monotonic - lastMonotonic
        let wallElapsed = sample.receivedAt.timeIntervalSince(last.receivedAt)
        let serverElapsed = sample.serverTime.timeIntervalSince(last.serverTime)
        let wallStep = wallElapsed - monotonicElapsed
        let serverStep = serverElapsed - monotonicElapsed
        let latencySlack = max(sample.latency, last.latency)

        // Detect backward server-time discontinuities independently of the sign of
        // serverElapsed. A backward step can produce a positive serverElapsed when
        // monotonic time advances more than the server step, so we check serverStep
        // directly to catch all cases.
        if serverElapsed < 0 || serverStep < 0 {
            return handleBackwardServerTime(
                sample: sample,
                monotonicOffset: monotonicOffset,
                serverStep: serverStep,
                latencySlack: latencySlack
            )
        }

        pendingBackwardSample = nil

        if serverStep > ntpStepThreshold + latencySlack {
            offsets = [wallOffset]
            monotonicOffsets = [monotonicOffset]
            lastAcceptedSample = sample
            return .recorded(step: .serverClock(delta: serverStep))
        }

        if abs(wallStep) > ntpStepThreshold {
            // Device wall clock jumped (NTP or manual adjustment): reset wall-clock offsets
            // immediately while keeping monotonic skew uninterrupted.
            offsets = [wallOffset]
            appendOffset(monotonicOffset, to: &monotonicOffsets)
            lastAcceptedSample = sample
            return .recorded(step: .deviceClock(delta: wallStep))
        }

        appendOffset(wallOffset, to: &offsets)
        appendOffset(monotonicOffset, to: &monotonicOffsets)
        lastAcceptedSample = sample
        return .recorded(step: nil)
    }

    private mutating func handleBackwardServerTime(
        sample: ServerClockSample,
        monotonicOffset: TimeInterval,
        serverStep: TimeInterval,
        latencySlack: TimeInterval
    ) -> ClockSampleRecordOutcome {
        // Sub-threshold negative server deltas (such as whole-second HTTP `Age` rounding
        // or minor cache skew) are filtered without resetting the median window.
        guard serverStep < -(ntpStepThreshold + latencySlack) else {
            pendingBackwardSample = nil
            return .rejectedOutOfOrder
        }

        if let pending = pendingBackwardSample,
           let pendingMonotonic = pending.monotonicTimestamp,
           isConsistent(sample, following: pending) {
            let pendingMonoOffset = pendingMonotonic - pending.serverTime.timeIntervalSince1970
            offsets = []
            monotonicOffsets = []
            appendOffset(pending.deviceOffset, to: &offsets)
            appendOffset(sample.deviceOffset, to: &offsets)
            appendOffset(pendingMonoOffset, to: &monotonicOffsets)
            appendOffset(monotonicOffset, to: &monotonicOffsets)
            lastAcceptedSample = sample
            pendingBackwardSample = nil
            lastEmittedServerNow = nil
            serverStepGeneration += 1
            return .recorded(step: .serverClock(delta: serverStep))
        }

        if let pending = pendingBackwardSample {
            if isCandidateSuccessor(sample, to: pending) {
                pendingBackwardSample = sample
            }
        } else {
            pendingBackwardSample = sample
        }
        return .rejectedOutOfOrder
    }

    private func isConsistent(_ sample: ServerClockSample, following pending: ServerClockSample) -> Bool {
        guard let mono = sample.monotonicTimestamp, let pendingMono = pending.monotonicTimestamp else {
            return false
        }
        let monoDelta = mono - pendingMono
        guard monoDelta > 0 else { return false }

        if let reqStart = sample.requestStartedAt,
           let pendingReqStart = pending.requestStartedAt,
           reqStart < pendingReqStart {
            return false
        }

        let serverDelta = sample.serverTime.timeIntervalSince(pending.serverTime)
        guard serverDelta >= 0 else { return false }

        let slack = ntpStepThreshold + max(sample.latency, pending.latency)
        return abs(serverDelta - monoDelta) <= slack
    }

    private func isCandidateSuccessor(_ sample: ServerClockSample, to pending: ServerClockSample) -> Bool {
        guard let mono = sample.monotonicTimestamp, let pendingMono = pending.monotonicTimestamp else {
            return false
        }
        guard mono >= pendingMono else { return false }
        if let reqStart = sample.requestStartedAt,
           let pendingReqStart = pending.requestStartedAt,
           reqStart < pendingReqStart {
            return false
        }
        return true
    }

    private func appendOffset(_ offset: TimeInterval, to buffer: inout [TimeInterval]) {
        buffer.append(offset)
        if buffer.count > capacity {
            buffer.removeFirst(buffer.count - capacity)
        }
    }

    private static func median(of values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

// MARK: - Equatable conformance for ClockSampleRecordOutcome

public func == (lhs: ClockSampleRecordOutcome, rhs: ClockSampleRecordOutcome) -> Bool {
    switch (lhs, rhs) {
    case (.recorded(let lhsStep), .recorded(let rhsStep)):
        return lhsStep == rhsStep
    case (.rejectedOutOfOrder, .rejectedOutOfOrder):
        return true
    default:
        return false
    }
}

public func == (lhs: ClockStep, rhs: ClockStep) -> Bool {
    if case .none = lhs, .none = rhs { return true }
    if case .serverClock(let lhsDelta)? = lhs, case .serverClock(let rhsDelta)? = rhs {
        return lhsDelta == rhsDelta
    }
    if case .deviceClock(let lhsDelta)? = lhs, case .deviceClock(let rhsDelta)? = rhs {
        return lhsDelta == rhsDelta
    }
    return false
}

// MARK: - Equatable conformance for ServerClockSample

public extension ServerClockSample {
    static func == (lhs: ServerClockSample, rhs: ServerClockSample) -> Bool {
        lhs.serverTime == rhs.serverTime
        && lhs.receivedAt == rhs.receivedAt
        && lhs.monotonicTimestamp == rhs.monotonicTimestamp
        && lhs.latency == rhs.latency
        && lhs.requestStartedAt == rhs.requestStartedAt
    }
}