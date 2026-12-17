//
//  VehicleFix.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// One real-time position report: where the vehicle was, and when.
public struct VehicleFix: Sendable {
    public let tripID: String
    public let vehicleID: String?
    /// When the vehicle was at `coordinate`, by the AVL clock.
    public let fixTime: Date
    public let coordinate: CLLocationCoordinate2D
    /// Seconds late (positive) or early, as the server judged it.
    public let scheduleDeviation: TimeInterval

    public init(tripID: String, vehicleID: String?, fixTime: Date, coordinate: CLLocationCoordinate2D, scheduleDeviation: TimeInterval) {
        self.tripID = tripID
        self.vehicleID = vehicleID
        self.fixTime = fixTime
        self.coordinate = coordinate
        self.scheduleDeviation = scheduleDeviation
    }

    /// The fix a status reports for `tripID`, or `nil` when it can't anchor an estimate.
    ///
    /// - The location is `lastKnownLocation`, the raw GPS fix. Not `position`: on the
    ///   Java server that is the *schedule's* location at the fix time, which can be
    ///   hundreds of meters from the bus.
    /// - The time is `lastLocationUpdateTime`, falling back to `lastUpdateTime`. Never
    ///   `lastKnownLocation.timestamp`, which is when the response was decoded.
    /// - The status must be for `tripID`. A bus still finishing the previous trip of its
    ///   block reports distances on that trip's shape, not this one's.
    /// - Scheduled-only (`predicted == false`) and canceled trips have no live position.
    public init?(tripStatus: TripStatus, tripID: String) {
        guard
            tripStatus.isRealTime,
            tripStatus.statusModifier != .canceled,
            tripStatus.activeTripID == tripID,
            let coordinate = tripStatus.lastKnownLocation?.coordinate,
            CLLocationCoordinate2DIsValid(coordinate),
            !coordinate.isNullIsland
        else { return nil }

        let fixTime: Date
        if tripStatus.lastLocationUpdateTime > 0 {
            fixTime = Date(timeIntervalSince1970: TimeInterval(tripStatus.lastLocationUpdateTime) / 1000)
        } else if let lastUpdate = tripStatus.lastUpdate, lastUpdate.timeIntervalSince1970 > 0 {
            fixTime = lastUpdate
        } else {
            return nil
        }

        self.init(
            tripID: tripID,
            vehicleID: tripStatus.vehicleID,
            fixTime: fixTime,
            coordinate: coordinate,
            scheduleDeviation: tripStatus.scheduleDeviation
        )
    }
}

/// The device clock's offset from the server's, from recent responses.
///
/// Fix ages are measured as server time minus fix time; the device only has its
/// own clock, so it subtracts this offset. A median over a few samples, so one
/// slow response does not swing it. When samples carry monotonic timestamps,
/// skew tracking also filters out-of-order responses and detects NTP steps so
/// wall-clock adjustments do not cause backward clock jumps.
public struct ClockSkewEstimator: Sendable {
    static let defaultNTPStepThreshold: TimeInterval = 5.0

    private let capacity: Int
    private let ntpStepThreshold: TimeInterval
    private var offsets: [TimeInterval] = []
    private var monotonicOffsets: [TimeInterval] = []
    private(set) var lastAcceptedSample: ServerClockSample?
    private var pendingBackwardSample: ServerClockSample?
    private var lastEmittedServerNow: Date?
    private(set) var lastConfirmedBackwardPredecessor: ServerClockSample?

    public init(capacity: Int = 5) {
        self.init(capacity: capacity, ntpStepThreshold: Self.defaultNTPStepThreshold)
    }

    init(capacity: Int = 5, ntpStepThreshold: TimeInterval = ClockSkewEstimator.defaultNTPStepThreshold) {
        self.capacity = max(capacity, 1)
        self.ntpStepThreshold = max(ntpStepThreshold, 0)
    }

    public mutating func record(_ sample: ServerClockSample) {
        _ = recordSample(sample)
    }

    @discardableResult
    mutating func recordSample(_ sample: ServerClockSample) -> ClockSampleRecordOutcome {
        lastConfirmedBackwardPredecessor = nil
        if let predecessor = sample.confirmedBackwardPredecessor,
           let monotonic = sample.monotonicTimestamp,
           let predecessorMonotonic = predecessor.monotonicTimestamp {
            return adoptConfirmedBackwardStep(
                sample,
                monotonic: monotonic,
                predecessor: predecessor,
                predecessorMonotonic: predecessorMonotonic
            )
        }
        guard let monotonic = sample.monotonicTimestamp else {
            let wasEmpty = offsets.isEmpty && monotonicOffsets.isEmpty
            appendOffset(sample.deviceOffset, to: &offsets)
            if wasEmpty {
                lastEmittedServerNow = nil
            }
            return .recorded(step: nil)
        }
        return recordMonotonicSample(sample, monotonic: monotonic)
    }

    /// Seconds the device clock runs ahead of the server's. Zero with no samples.
    public var deviceOffset: TimeInterval {
        Self.median(of: offsets) ?? 0
    }

    /// Seconds the monotonic clock runs ahead of the server's epoch time, if monotonic samples exist.
    var monotonicOffset: TimeInterval? {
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
    public mutating func advancingServerNow(deviceNow: Date, monotonicNow: TimeInterval? = nil) -> Date {
        let candidate = serverNow(deviceNow: deviceNow, monotonicNow: monotonicNow)
        guard !offsets.isEmpty || !monotonicOffsets.isEmpty else { return candidate }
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
            lastEmittedServerNow = nil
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

        if serverElapsed < 0 || serverStep < -(ntpStepThreshold + latencySlack) {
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
            lastConfirmedBackwardPredecessor = pending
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

    private mutating func adoptConfirmedBackwardStep(
        _ sample: ServerClockSample,
        monotonic: TimeInterval,
        predecessor: ServerClockSamplePredecessor,
        predecessorMonotonic: TimeInterval
    ) -> ClockSampleRecordOutcome {
        let previous = lastAcceptedSample
        if let previous, let previousMonotonic = previous.monotonicTimestamp, monotonic < previousMonotonic {
            return .rejectedOutOfOrder
        }

        let monotonicOffset = monotonic - sample.serverTime.timeIntervalSince1970
        let predecessorMonoOffset = predecessorMonotonic - predecessor.serverTime.timeIntervalSince1970
        offsets = []
        monotonicOffsets = []
        appendOffset(predecessor.deviceOffset, to: &offsets)
        appendOffset(sample.deviceOffset, to: &offsets)
        appendOffset(predecessorMonoOffset, to: &monotonicOffsets)
        appendOffset(monotonicOffset, to: &monotonicOffsets)
        lastAcceptedSample = sample
        pendingBackwardSample = nil
        lastEmittedServerNow = nil

        var step: ClockStepKind?
        if let previous, let previousMonotonic = previous.monotonicTimestamp {
            let elapsed = monotonic - previousMonotonic
            step = .serverClock(delta: sample.serverTime.timeIntervalSince(previous.serverTime) - elapsed)
        }
        return .recorded(step: step)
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
