//
//  VehicleEstimationDriverTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class VehicleEstimationDriverTests {
    typealias F = EstimationFixtures

    /// The device clock, which the tests move by hand alongside `clock`.
    private final class DeviceClock {
        var now = EstimationFixtures.t0
        var monotonic: TimeInterval = 100
    }

    private let clock = TestClock()
    private let device = DeviceClock()
    private var isEnabled = true
    private var reduceMotion = false
    private let notificationCenter = NotificationCenter()
    private var published: [VehicleEstimate?] = []
    private lazy var driver: VehicleEstimationDriver = {
        let driver = VehicleEstimationDriver(
            isEnabled: { [unowned self] in isEnabled },
            reduceMotion: { [unowned self] in reduceMotion },
            clock: clock,
            now: { [unowned self] in device.now },
            monotonicNow: { [unowned self] in device.monotonic },
            notificationCenter: notificationCenter
        )
        driver.onEstimate = { [unowned self] in published.append($0) }
        return driver
    }()

    private func input(
        tripID: String = "trip",
        vehicleKey: String? = nil,
        vehicleID: String? = nil,
        fixes: [VehicleFix] = [F.fix(north: 200, at: 0)]
    ) -> VehicleEstimationDriver.Input {
        VehicleEstimationDriver.Input(
            vehicleKey: vehicleKey ?? tripID,
            tripID: tripID,
            vehicleID: vehicleID,
            shape: F.straightLine().coordinates,
            stopTimes: [F.stop(0, at: 0), F.stop(1000, at: 100)],
            serverTripLength: 1000,
            fixes: fixes
        )
    }

    /// Moves both clocks, then lets the tick that wakes run.
    private func advance(_ seconds: Int) async {
        let before = published.count
        device.now += TimeInterval(seconds)
        device.monotonic += TimeInterval(seconds)
        clock.advance(by: .seconds(seconds))
        await poll(until: { self.published.count > before }, "a tick should publish")
    }

    // MARK: -

    @Test func `An update publishes an estimate straight away`() {
        driver.update(input())
        let estimate = published.last??.distanceAlongShape
        expectClose(estimate, 200, within: 0.5)
        #expect(published.last??.shouldSnap == true)
    }

    @Test func `Turned off, it publishes nothing to draw`() {
        isEnabled = false
        driver.update(input())
        #expect(published.count == 1)
        #expect(published.last! == nil)
    }

    @Test func `Turning it off clears a drawn estimate`() {
        driver.update(input())
        isEnabled = false
        driver.update(input())
        #expect(published.last! == nil)
    }

    @Test func `Without a fix it can use, it publishes nothing to draw`() {
        driver.update(input(fixes: []))
        #expect(published.last! == nil)
    }

    @Test func `Once resumed it ticks every second`() async {
        driver.update(input())
        driver.resume()
        await poll(until: { self.clock.sleeperCount == 1 })
        await advance(1)
        expectClose(published.last??.distanceAlongShape, 210, within: 0.5)
        #expect(published.last??.shouldSnap == false)
        await advance(1)
        expectClose(published.last??.distanceAlongShape, 220, within: 0.5)
    }

    @Test func `Paused, it stops ticking`() async {
        driver.update(input())
        driver.resume()
        await poll(until: { self.clock.sleeperCount == 1 })
        driver.pause()
        await poll(until: { self.clock.sleeperCount == 0 }, "pausing should cancel the tick")
    }

    @Test func `It stops ticking in the background and starts again in the foreground`() async {
        driver.update(input())
        driver.resume()
        await poll(until: { self.clock.sleeperCount == 1 })
        notificationCenter.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await poll(until: { self.clock.sleeperCount == 0 })
        notificationCenter.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await poll(until: { self.clock.sleeperCount == 1 })
    }

    @Test func `A paused driver is not woken by the foreground`() async {
        driver.update(input())
        notificationCenter.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await spin(0.05)
        #expect(clock.sleeperCount == 0)
    }

    @Test func `With Reduce Motion on, the marker steps every ten seconds`() async {
        reduceMotion = true
        driver.update(input())
        driver.resume()
        let afterUpdate = published.count
        for _ in 0..<9 {
            await poll(until: { self.clock.sleeperCount == 1 })
            device.now += 1
            clock.advance(by: .seconds(1))
        }
        await poll(until: { self.clock.sleeperCount == 1 })
        #expect(published.count == afterUpdate)
        await advance(1)
        expectClose(published.last??.distanceAlongShape, 300, within: 0.5)
    }

    /// Shows the bus 300 m along, then reports it at 250 m: 50 m behind the marker.
    private func correctBehind() async {
        driver.update(input())
        driver.resume()
        await poll(until: { self.clock.sleeperCount == 1 })
        for _ in 0..<10 { await advance(1) }       // shown at 300
        driver.update(input(fixes: [F.fix(north: 250, at: 10)]))
    }

    /// Moves both clocks one rewind frame, then lets the frame that wakes run.
    private func advanceFrame() async {
        await poll(until: { self.clock.sleeperCount == 1 })
        let before = published.count
        let interval = TimeInterval(VehicleEstimationDriver.rewindFrameInterval.timeInterval)
        device.now += interval
        device.monotonic += interval
        clock.advance(by: VehicleEstimationDriver.rewindFrameInterval)
        await poll(until: { self.published.count > before }, "a frame should publish")
    }

    @Test func `A rewind ticks at frame rate until it lands, then once a second`() async throws {
        await correctBehind()
        #expect(published.last??.isRewinding == true)

        await advanceFrame()
        let first = try #require(published.last??.distanceAlongShape)
        #expect(first < 300)
        for _ in 0..<60 where published.last??.isRewinding == true {
            await advanceFrame()
        }
        #expect(published.last??.isRewinding == false)

        // Back to once a second: a frame's worth of time wakes nothing.
        let count = published.count
        await poll(until: { self.clock.sleeperCount == 1 })
        device.now += TimeInterval(VehicleEstimationDriver.rewindFrameInterval.timeInterval)
        clock.advance(by: VehicleEstimationDriver.rewindFrameInterval)
        await spin(0.05)
        #expect(published.count == count)
    }

    @Test func `With Reduce Motion on, a correction behind the marker jumps`() async {
        reduceMotion = true
        driver.update(input())
        driver.resume()
        for _ in 0..<10 {
            await poll(until: { self.clock.sleeperCount == 1 })
            device.now += 1
            clock.advance(by: .seconds(1))
        }
        await poll(until: { self.published.count == 2 })   // stepped to 300

        driver.update(input(fixes: [F.fix(north: 250, at: 10)]))

        #expect(published.last??.shouldSnap == true)
        #expect(published.last??.isRewinding == false)
        expectClose(published.last??.distanceAlongShape, 250, within: 1)
    }

    @Test func `A marker glides over one tick, or one frame while rewinding`() {
        let moving = TripMapFocusFixture.estimate(at: F.origin)
        var rewinding = moving
        rewinding.isRewinding = true
        #expect(VehicleEstimationDriver.glideDuration(for: moving) == 1)
        expectClose(VehicleEstimationDriver.glideDuration(for: rewinding), 0.033, within: 0.001)
    }

    @Test func `A new trip starts over with a snap`() {
        driver.update(input())
        device.now += 5
        driver.update(input(tripID: "other", fixes: [F.fix(north: 600, at: 5, tripID: "other")]))
        expectClose(published.last??.distanceAlongShape, 600, within: 0.5)
        #expect(published.last??.shouldSnap == true)
    }

    @Test func `A device clock running ahead is corrected`() {
        // The device is 30 s ahead of the server, so a fix the device thinks is 40 s
        // old is 10 s old.
        device.now = F.t0 + 40
        let sample = ServerClockSample(serverTime: F.t0 + 10, receivedAt: F.t0 + 40)
        driver.update(input(), serverClocks: [sample])
        expectClose(published.last??.fixAge, 10, within: 0.001)
    }

    @Test func `A poll with no clock sample does not stall the first monotonic sample`() {
        device.now = F.t0 + 30
        device.monotonic = 100
        driver.update(input(), serverClocks: [])
        expectClose(published.last??.fixAge, 30, within: 0.001)

        let sample = ServerClockSample(
            serverTime: F.t0,
            receivedAt: F.t0 + 30,
            monotonicTimestamp: 100,
            latency: 0.1
        )
        driver.update(input(), serverClocks: [sample])
        expectClose(published.last??.fixAge, 0, within: 0.001)
    }

    @Test func `A confirmed backward step is adopted on the next driver update`() {
        device.now = F.t0
        device.monotonic = 100
        let first = ServerClockSample(
            serverTime: F.t0,
            receivedAt: F.t0,
            monotonicTimestamp: 100,
            latency: 0.1
        )
        driver.update(input(), serverClocks: [first])
        expectClose(published.last??.fixAge, 0, within: 0.001)

        // The tracker withheld the first backward-step response and confirmed the
        // next one with its predecessor attached.
        device.now = F.t0 + 30
        device.monotonic = 130
        let predecessor = ServerClockSample(
            serverTime: F.t0 + 12,
            receivedAt: F.t0 + 20,
            monotonicTimestamp: 120,
            latency: 0.1
        )
        let confirmed = ServerClockSample(
            serverTime: F.t0 + 22,
            receivedAt: F.t0 + 30,
            monotonicTimestamp: 130,
            latency: 0.1
        ).withConfirmedBackwardPredecessor(predecessor)

        driver.update(input(), serverClocks: [confirmed])
        expectClose(published.last??.fixAge, 22, within: 0.001)
    }

    @Test func `Monotonic samples keep server time steady across a device wall-clock step`() {
        device.now = F.t0
        device.monotonic = 100
        let sample = ServerClockSample(
            serverTime: F.t0,
            receivedAt: F.t0,
            monotonicTimestamp: 100,
            latency: 0.1
        )
        driver.update(input(), serverClocks: [sample])
        expectClose(published.last??.fixAge, 0, within: 0.001)

        // The device wall clock jumps back 60 s while 10 s of monotonic time pass.
        device.now = F.t0 - 50
        device.monotonic = 110
        driver.update(input(), serverClocks: [])
        expectClose(published.last??.fixAge, 10, within: 0.001)
    }

    @Test func `Server clock samples sort wall-only and monotonic readings on one time base`() {
        let earlierWallOnly = ServerClockSample(serverTime: F.t0 - 4, receivedAt: F.t0 - 4)
        let monotonicSample = ServerClockSample(
            serverTime: F.t0,
            receivedAt: F.t0,
            monotonicTimestamp: 100,
            latency: 0.1
        )
        let laterWallOnly = ServerClockSample(serverTime: F.t0 + 2, receivedAt: F.t0 + 2)

        let ordered = VehicleEstimationDriver.orderedServerClocks(
            [laterWallOnly, monotonicSample, earlierWallOnly],
            deviceNow: F.t0,
            monotonicNow: 100
        )
        #expect(ordered == [earlierWallOnly, monotonicSample, laterWallOnly])
    }

    // MARK: - Several vehicles

    @Test func `Several vehicles are estimated at once, each by its key`() {
        var estimates: [String: VehicleEstimate] = [:]
        driver.onEstimates = { estimates = $0 }

        driver.update([
            input(tripID: "a", vehicleKey: "bus 1", fixes: [F.fix(north: 100, at: 0, vehicleID: "bus 1", tripID: "a")]),
            input(tripID: "b", vehicleKey: "bus 2", fixes: [F.fix(north: 500, at: 0, vehicleID: "bus 2", tripID: "b")])
        ])

        expectClose(estimates["bus 1"]?.distanceAlongShape, 100, within: 0.5)
        expectClose(estimates["bus 2"]?.distanceAlongShape, 500, within: 0.5)
    }

    @Test func `A vehicle left out of an update stops being estimated`() {
        var estimates: [String: VehicleEstimate] = [:]
        driver.onEstimates = { estimates = $0 }
        driver.update([
            input(tripID: "a", vehicleKey: "bus 1", fixes: [F.fix(north: 100, at: 0, vehicleID: "bus 1", tripID: "a")]),
            input(tripID: "b", vehicleKey: "bus 2", fixes: [F.fix(north: 500, at: 0, vehicleID: "bus 2", tripID: "b")])
        ])

        driver.update([input(tripID: "b", vehicleKey: "bus 2", fixes: [F.fix(north: 500, at: 0, vehicleID: "bus 2", tripID: "b")])])

        #expect(estimates["bus 1"] == nil)
        #expect(estimates["bus 2"] != nil)
    }

    @Test func `A vehicle keeps its history across updates`() {
        var estimates: [String: VehicleEstimate] = [:]
        driver.onEstimates = { estimates = $0 }
        driver.update([input(tripID: "a", vehicleKey: "bus 1", fixes: [F.fix(north: 100, at: 0, vehicleID: "bus 1", tripID: "a")])])
        device.now += 15
        driver.update([input(tripID: "a", vehicleKey: "bus 1", fixes: [F.fix(north: 100, at: 0, vehicleID: "bus 1", tripID: "a")])])
        // The same fix again: not a new vehicle, so no snap, and it has moved on.
        #expect(estimates["bus 1"]?.shouldSnap == false)
        expectClose(estimates["bus 1"]?.distanceAlongShape, 250, within: 0.5)
    }

    // MARK: - Mid-trip vehicle swap

    @Test func `Switching to a different vehicle with no fix drops the old estimate`() {
        driver.update(input(vehicleID: "bus A", fixes: [F.fix(north: 200, at: 0, vehicleID: "bus A")]))
        expectClose(published.last??.distanceAlongShape, 200, within: 0.5)

        device.now += 10
        driver.update(input(vehicleID: "bus B", fixes: []))
        #expect(published.last! == nil)

        // Once the new vehicle reports a fix, estimation starts fresh with a snap.
        device.now += 5
        driver.update(input(vehicleID: "bus B", fixes: [F.fix(north: 600, at: 15, vehicleID: "bus B")]))
        expectClose(published.last??.distanceAlongShape, 600, within: 0.5)
        #expect(published.last??.shouldSnap == true)
    }

    @Test func `The same vehicle with no fix keeps its estimate`() {
        driver.update(input(vehicleID: "bus A", fixes: [F.fix(north: 200, at: 0, vehicleID: "bus A")]))

        device.now += 10
        driver.update(input(vehicleID: "bus A", fixes: []))
        expectClose(published.last??.distanceAlongShape, 300, within: 0.5)
    }

    @Test func `A poll without a vehicle ID keeps the track, and a later swap still drops it`() {
        driver.update(input(vehicleID: "bus A", fixes: [F.fix(north: 200, at: 0, vehicleID: "bus A")]))

        device.now += 5
        driver.update(input(vehicleID: nil, fixes: []))
        expectClose(published.last??.distanceAlongShape, 250, within: 0.5)

        device.now += 5
        driver.update(input(vehicleID: "bus B", fixes: []))
        #expect(published.last! == nil)
    }

    @Test func `A stale fix from the previous vehicle does not seed the new vehicle's track`() {
        driver.update(input(vehicleID: "bus A", fixes: [F.fix(north: 200, at: 0, vehicleID: "bus A")]))

        device.now += 10
        // Simulates convertible.tripStatus switching to bus B (no fix) while
        // details?.status still carries bus A's fix.
        driver.update(input(vehicleID: "bus B", fixes: [F.fix(north: 200, at: 0, vehicleID: "bus A")]))
        #expect(published.last! == nil)
    }

    @Test func `A track whose first poll omitted vehicleID learns it from the fix and drops on swap`() {
        driver.update(input(vehicleID: nil, fixes: [F.fix(north: 200, at: 0, vehicleID: "bus A")]))
        expectClose(published.last??.distanceAlongShape, 200, within: 0.5)

        device.now += 10
        driver.update(input(vehicleID: "bus B", fixes: []))
        #expect(published.last! == nil)
    }
}

