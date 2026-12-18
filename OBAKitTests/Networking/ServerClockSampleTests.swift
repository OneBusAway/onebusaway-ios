//
//  ServerClockSampleTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Synchronization
import Testing
@testable import OBAKit
@testable import OBAKitCore

// swiftlint:disable force_cast

/// A REST response says what time the server thought it was. Vehicle position
/// estimation compares that with the device clock to correct for skew, so a cached
/// response must count the time it spent in the cache (`Age`), while monotonic
/// skew tracking prevents backward jumps from out-of-order replies or wall-clock steps.
@Suite(.serialized)
final class ServerClockSampleTests: OBATestCase {
    let tripID = "1_18196913"
    lazy var tripDetailsURL = URL(string: "https://www.example.com/api/where/trip-details/\(tripID).json")!

    /// `currentTime` in `trip_details_1_18196913.json`.
    let fixtureServerTime = Date(timeIntervalSince1970: 1343587067.230)

    var dataLoader: MockDataLoader { restService.dataLoader as! MockDataLoader }

    @Test func `A fresh response samples the envelope's current time`() async throws {
        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"))
        let before = Date()

        let response = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        let sample = try #require(response.serverClock)
        #expect(abs(sample.serverTime.timeIntervalSince(fixtureServerTime)) < 0.001)
        #expect(sample.receivedAt >= before)
        #expect(sample.receivedAt <= Date())
        #expect(sample.monotonicTimestamp != nil)
        #expect(sample.latency >= 0)
    }

    @Test func `A cached response's server time is advanced by its Age`() async throws {
        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"), headers: ["Age": "12"])

        let response = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        let sample = try #require(response.serverClock)
        #expect(abs(sample.serverTime.timeIntervalSince(fixtureServerTime) - 12) < 0.001)
    }

    @Test func `A malformed Age is ignored`() async throws {
        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"), headers: ["Age": "soon"])

        let response = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        let sample = try #require(response.serverClock)
        #expect(abs(sample.serverTime.timeIntervalSince(fixtureServerTime)) < 0.001)
    }

    @Test func `Requests use the protocol cache policy unless told otherwise`() async throws {
        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"))

        _ = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)
        _ = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil, cachePolicy: .reloadIgnoringLocalCacheData)

        let policies = dataLoader.recordedRequests.filter { $0.url?.path == tripDetailsURL.path }.map(\.cachePolicy)
        #expect(policies == [.useProtocolCachePolicy, .reloadIgnoringLocalCacheData])
    }

    @Test func `CoreRESTAPIResponse withServerClock stamps immutably`() throws {
        let data = Fixtures.loadData(file: "current_time.json")
        let original = try JSONDecoder.RESTDecoder().decode(CoreRESTAPIResponse.self, from: data)
        #expect(original.serverClock == nil)

        let sample = ServerClockSample(serverTime: fixtureServerTime, receivedAt: fixtureServerTime.addingTimeInterval(2))
        let stamped = original.withServerClock(sample)

        #expect(original.serverClock == nil)
        #expect(stamped.serverClock == sample)
        #expect(stamped.code == original.code)
        #expect(stamped.currentTime == original.currentTime)
        #expect(stamped.text == original.text)
        #expect(stamped.version == original.version)

        let cleared = stamped.withServerClock(nil)
        #expect(stamped.serverClock == sample)
        #expect(cleared.serverClock == nil)
    }

    @Test func `RESTAPIResponse withServerClock stamps immutably without mutating original`() throws {
        let data = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let original = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<TripDetails>.self, from: data)
        #expect(original.serverClock == nil)

        let sample = ServerClockSample(serverTime: fixtureServerTime, receivedAt: fixtureServerTime.addingTimeInterval(5))
        let stamped = original.withServerClock(sample)

        #expect(original.serverClock == nil)
        #expect(stamped.serverClock == sample)
        #expect(stamped.code == original.code)
        #expect(stamped.currentTime == original.currentTime)
        #expect(stamped.text == original.text)
        #expect(stamped.version == original.version)
        #expect(stamped.limitExceeded == original.limitExceeded)
        #expect(stamped.outOfRange == original.outOfRange)
        #expect(stamped.references === original.references)
        #expect(stamped.entry.tripID == original.entry.tripID)
        #expect(stamped.list.tripID == original.list.tripID)
    }

    @Test func `CoreRESTAPIResponse and RESTAPIResponse support concurrent cross-actor reads`() async throws {
        let coreData = Fixtures.loadData(file: "current_time.json")
        let coreResponse = try JSONDecoder.RESTDecoder().decode(CoreRESTAPIResponse.self, from: coreData)
            .withServerClock(ServerClockSample(serverTime: fixtureServerTime, receivedAt: fixtureServerTime.addingTimeInterval(1)))

        dataLoader.mock(url: tripDetailsURL, with: Fixtures.loadData(file: "trip_details_1_18196913.json"), headers: ["Age": "4"])
        let tripResponse = try await restService.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        let reader = CrossActorResponseReader()
        let results = await withTaskGroup(of: ConcurrentReadResult.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    let coreSnapshot = await reader.readCore(coreResponse)
                    let tripSnapshot = await reader.readPayload(tripResponse)
                    return ConcurrentReadResult(
                        code: coreSnapshot.code,
                        currentTime: coreSnapshot.currentTime,
                        serverTime: tripSnapshot.serverTime?.timeIntervalSince1970,
                        tripID: tripSnapshot.payload.tripID
                    )
                }
            }

            var collected: [ConcurrentReadResult] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        #expect(results.count == 16)
        for result in results {
            #expect(result.code == 200)
            #expect(result.currentTime == 1343587068277)
            #expect(abs((result.serverTime ?? 0) - (fixtureServerTime.timeIntervalSince1970 + 4)) < 0.001)
            #expect(result.tripID == tripID)
        }
    }

    @Test func `Generic RESTAPIResponse preserves Sendable conformance across payload types`() async throws {
        let stopsData = Fixtures.loadData(file: "stops_for_location_seattle.json")
        let stopsResponse = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<[Stop]>.self, from: stopsData)

        let shapeData = Fixtures.loadData(file: "shape_1_20010002.json")
        let shapeResponse = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<PolylineEntity>.self, from: shapeData)

        let stopsForRouteData = Fixtures.loadData(file: "stops-for-route-1_100002.json")
        let stopsForRouteResponse = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<StopsForRoute>.self, from: stopsForRouteData)

        let reader = CrossActorResponseReader()
        let stops = await reader.readPayload(stopsResponse).payload
        let shape = await reader.readPayload(shapeResponse).payload
        let stopsForRoute = await reader.readPayload(stopsForRouteResponse).payload

        #expect(stops.count == 26)
        #expect(!shape.points.isEmpty)
        #expect(stopsForRoute.routeID == "1_100002")
    }

    // MARK: - Negative Latency Clamping

    @Test func `Negative latency and negative Age header clamp cleanly to zero`() {
        let received = Date(timeIntervalSince1970: 1_800_000_000)
        let direct = ServerClockSample(
            serverTime: received.addingTimeInterval(-2),
            receivedAt: received,
            monotonicTimestamp: 100,
            latency: -3.5
        )
        #expect(direct.latency == 0)

        let envelopeSample = ServerClockSample(
            currentTime: 1_800_000_000_000,
            age: "-12",
            receivedAt: received,
            monotonicTimestamp: 100,
            latency: -0.75
        )
        #expect(envelopeSample?.serverTime == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(envelopeSample?.latency == 0)
    }

    @Test func `APIService clamps negative latency when monotonic clock moves backward mid-request`() async throws {
        let baseData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let clock = DeterministicClockFixture(
            wallTime: Date(timeIntervalSince1970: 1_343_587_068),
            monotonicTime: 500
        )
        let tracker = ServerClockTracker(clock: { clock.reading() })
        let loader = SequencedClockDataLoader { _ in
            // Simulate a non-monotonic step backward in the clock fixture mid-request.
            clock.advance(wallBy: -10, monotonicBy: -5)
            return try Self.tripDetailsPayload(from: baseData, currentTimeMs: 1_343_587_067_230)
        }
        let service = makeTrackedRESTService(dataLoader: loader, tracker: tracker)

        let response = try await service.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)
        let sample = try #require(response.serverClock)
        #expect(sample.latency == 0)
        #expect(sample.monotonicTimestamp == 495)
    }

    @Test func `APIService measures positive monotonic latency even when wall clock steps backward mid-request`() async throws {
        let baseData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let clock = DeterministicClockFixture(
            wallTime: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTime: 100
        )
        let tracker = ServerClockTracker(clock: { clock.reading() })
        let loader = SequencedClockDataLoader { _ in
            // Wall clock jumps backward 30s during the request while 1.5s of monotonic time elapses.
            clock.advance(wallBy: -30, monotonicBy: 1.5)
            return try Self.tripDetailsPayload(from: baseData, currentTimeMs: 1_700_000_000_000)
        }
        let service = makeTrackedRESTService(dataLoader: loader, tracker: tracker)

        let response = try await service.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)
        let sample = try #require(response.serverClock)
        #expect(abs(sample.latency - 1.5) < 0.0001)
    }

    // MARK: - Out-of-Order Response Filtering

    @Test func `Out-of-order overlapping responses from APIService are filtered without backward clock jumps`() async throws {
        let baseData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let clock = DeterministicClockFixture(
            wallTime: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTime: 100
        )
        let tracker = ServerClockTracker(clock: { clock.reading() })
        let gate = OutOfOrderGate()

        let loader = SequencedClockDataLoader { request in
            let path = request.url?.path ?? ""
            if path.contains("slow-trip") {
                // Request 1 starts at mono=100, then waits until Request 2 completes.
                gate.signalSlowStarted()
                await gate.waitForFastCompleted()
                clock.advance(wallBy: 2, monotonicBy: 2)
                return try Self.tripDetailsPayload(from: baseData, currentTimeMs: 1_700_000_000_000)
            } else {
                // Request 2 starts at mono=105 and finishes at mono=106 with newer server time.
                clock.advance(wallBy: 1, monotonicBy: 1)
                return try Self.tripDetailsPayload(from: baseData, currentTimeMs: 1_700_000_005_000)
            }
        }
        let service = makeTrackedRESTService(dataLoader: loader, tracker: tracker)

        async let slowCall = service.getTrip(tripID: "slow-trip", vehicleID: nil, serviceDate: nil)
        await gate.waitForSlowStarted()

        // Advance clock to start Request 2 after Request 1 is already in flight.
        clock.advance(wallBy: 5, monotonicBy: 5)
        let fastResponse = try await service.getTrip(tripID: "fast-trip", vehicleID: nil, serviceDate: nil)
        gate.signalFastCompleted()

        let slowResponse = try await slowCall

        #expect(fastResponse.serverClock?.serverTime == Date(timeIntervalSince1970: 1_700_000_005))
        #expect(slowResponse.serverClock == nil)
        #expect(tracker.rejectedOutOfOrderCount == 1)
        #expect(tracker.lastOutcome == .rejectedOutOfOrder)
        #expect(tracker.lastAcceptedSample?.serverTime == Date(timeIntervalSince1970: 1_700_000_005))

        // Tracked serverNow stays monotonic at 1_700_000_005 + (108 - 106) = 1_700_000_007, never jumping back to 000.
        let now = tracker.serverNow()
        #expect(abs(now.timeIntervalSince1970 - 1_700_000_007) < 0.001)
    }

    @Test func `Single stale sequential response and sub-threshold cache jitter do not trigger backward jump or false step`() {
        let clock = DeterministicClockFixture(
            wallTime: Date(timeIntervalSince1970: 1_700_000_100),
            monotonicTime: 200
        )
        let tracker = ServerClockTracker(ntpStepThreshold: 5.0, clock: { clock.reading() })

        let fresh = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_100),
            receivedAt: clock.reading().wallTime,
            monotonicTimestamp: clock.reading().monotonicTime,
            latency: 0.1
        )
        #expect(tracker.record(fresh) == .recorded(step: nil))

        // Two consecutive cached responses slightly behind `fresh` (sub-second Age rounding jitter)
        // must be filtered without falsely declaring a server NTP step.
        clock.advance(wallBy: 0.2, monotonicBy: 0.2)
        let jitter1 = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_099.4),
            receivedAt: clock.reading().wallTime,
            monotonicTimestamp: clock.reading().monotonicTime,
            latency: 0.1
        )
        #expect(tracker.record(jitter1) == .rejectedOutOfOrder)

        clock.advance(wallBy: 0.3, monotonicBy: 0.3)
        let jitter2 = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_099.7),
            receivedAt: clock.reading().wallTime,
            monotonicTimestamp: clock.reading().monotonicTime,
            latency: 0.1
        )
        #expect(tracker.record(jitter2) == .rejectedOutOfOrder)
        #expect(tracker.detectedStepCount == 0)
        #expect(tracker.lastAcceptedSample == fresh)

        // Single large stale response (-10s) is also rejected without jumping backward.
        clock.advance(wallBy: 4.5, monotonicBy: 4.5)
        let stale = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_090),
            receivedAt: clock.reading().wallTime,
            monotonicTimestamp: clock.reading().monotonicTime,
            latency: 0.2
        )
        #expect(tracker.record(stale) == .rejectedOutOfOrder)
        #expect(tracker.lastAcceptedSample == fresh)
        #expect(abs(tracker.serverNow().timeIntervalSince1970 - 1_700_000_105) < 0.001)
    }

    // MARK: - Large NTP Step Detection & Monotonic Skew Tracking

    @Test func `Large backward device wall-clock NTP step is detected without backward serverNow jump`() async throws {
        let baseData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let clock = DeterministicClockFixture(
            wallTime: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTime: 100
        )
        let tracker = ServerClockTracker(ntpStepThreshold: 5.0, clock: { clock.reading() })
        let stepMs = SyncCounter(1_700_000_000_000)

        let loader = SequencedClockDataLoader { _ in
            clock.advance(wallBy: 0.2, monotonicBy: 0.2)
            return try Self.tripDetailsPayload(from: baseData, currentTimeMs: stepMs.get())
        }
        let service = makeTrackedRESTService(dataLoader: loader, tracker: tracker)

        // Poll 1: device wall == server (offset 0.2), monotonic == 100.2
        _ = try await service.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)
        #expect(abs(tracker.deviceOffset - 0.2) < 0.001)
        let serverNowBeforeStep = tracker.serverNow()

        // Device NTP steps wall clock BACKWARD by 60 seconds while 10s of monotonic time passes.
        clock.advance(wallBy: -50, monotonicBy: 10)
        // Even before the next network response arrives, serverNow() uses monotonic skew and never jumps backward.
        let serverNowDuringStep = tracker.serverNow()
        #expect(serverNowDuringStep >= serverNowBeforeStep)
        #expect(abs(serverNowDuringStep.timeIntervalSince1970 - 1_700_000_010.0) < 0.001)

        // Poll 2: server has advanced +10.2s, while device wall clock is ~60s behind.
        stepMs.set(1_700_000_010_200)
        _ = try await service.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)

        #expect(tracker.detectedStepCount == 1)
        guard case .recorded(.deviceClock(let delta))? = tracker.lastOutcome else {
            Issue.record("Expected deviceClock step outcome, got \(String(describing: tracker.lastOutcome))")
            return
        }
        #expect(abs(delta - (-60.0)) < 0.001)
        // Wall-clock deviceOffset re-anchors immediately to -60s instead of averaging with pre-step samples.
        #expect(abs(tracker.deviceOffset - (-59.8)) < 0.001)
        // Monotonic serverNow remains continuous and smooth.
        #expect(tracker.serverNow() >= serverNowDuringStep)
    }

    @Test func `Large forward device wall-clock NTP step is detected and resets stale wall offsets`() {
        let clock = DeterministicClockFixture(
            wallTime: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTime: 10
        )
        let tracker = ServerClockTracker(ntpStepThreshold: 5.0, clock: { clock.reading() })

        let s1 = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_000),
            receivedAt: clock.reading().wallTime,
            monotonicTimestamp: clock.reading().monotonicTime,
            latency: 0.05
        )
        #expect(tracker.record(s1) == .recorded(step: nil))

        // Device clock jumps +120s ahead over 5s of monotonic elapsed time.
        clock.advance(wallBy: 125, monotonicBy: 5)
        let s2 = ServerClockSample(
            serverTime: Date(timeIntervalSince1970: 1_700_000_005),
            receivedAt: clock.reading().wallTime,
            monotonicTimestamp: clock.reading().monotonicTime,
            latency: 0.05
        )
        let outcome = tracker.record(s2)
        guard case .recorded(.deviceClock(let delta)) = outcome else {
            Issue.record("Expected deviceClock step, got \(outcome)")
            return
        }
        #expect(abs(delta - 120) < 0.001)
        #expect(abs(tracker.deviceOffset - 120) < 0.001)
        #expect(abs(tracker.serverNow().timeIntervalSince1970 - 1_700_000_005) < 0.001)
    }

    @Test func `Large forward and confirmed backward server NTP steps are detected cleanly`() {
        var estimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)

        let s1 = ServerClockSample(serverTime: baseWall, receivedAt: baseWall, monotonicTimestamp: 10, latency: 0.1)
        #expect(estimator.recordSample(s1) == .recorded(step: nil))

        // Server steps +40s forward over 2s of monotonic time.
        let s2 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(42),
            receivedAt: baseWall.addingTimeInterval(2),
            monotonicTimestamp: 12,
            latency: 0.1
        )
        guard case .recorded(.serverClock(let forwardDelta)) = estimator.recordSample(s2) else {
            Issue.record("Expected forward serverClock step")
            return
        }
        #expect(abs(forwardDelta - 40) < 0.001)
        #expect(abs(estimator.advancingServerNow(deviceNow: baseWall.addingTimeInterval(2), monotonicNow: 12).timeIntervalSince1970 - (baseWall.timeIntervalSince1970 + 42)) < 0.001)

        // Single backward sample (-25s) is rejected as potential out-of-order.
        let b1 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(17),
            receivedAt: baseWall.addingTimeInterval(4),
            monotonicTimestamp: 14,
            latency: 0.1
        )
        #expect(estimator.recordSample(b1) == .rejectedOutOfOrder)

        // Second consecutive consistent sample (+2s later on both monotonic and server clocks) confirms backward step.
        let b2 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(19),
            receivedAt: baseWall.addingTimeInterval(6),
            monotonicTimestamp: 16,
            latency: 0.1
        )
        guard case .recorded(.serverClock(let backwardDelta)) = estimator.recordSample(b2) else {
            Issue.record("Expected confirmed backward serverClock step")
            return
        }
        #expect(backwardDelta < -20)
        #expect(abs(estimator.advancingServerNow(deviceNow: baseWall.addingTimeInterval(6), monotonicNow: 16).timeIntervalSince1970 - (baseWall.timeIntervalSince1970 + 19)) < 0.001)
    }

    @Test func `Advancing before the first sample does not stall the first sample's correction`() {
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)
        let deviceNow = baseWall.addingTimeInterval(30)

        var monotonicEstimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        #expect(monotonicEstimator.advancingServerNow(deviceNow: deviceNow, monotonicNow: 100) == deviceNow)
        let monotonicSample = ServerClockSample(
            serverTime: baseWall,
            receivedAt: deviceNow,
            monotonicTimestamp: 100,
            latency: 0.1
        )
        #expect(monotonicEstimator.recordSample(monotonicSample) == .recorded(step: nil))
        #expect(abs(monotonicEstimator.advancingServerNow(deviceNow: deviceNow, monotonicNow: 100).timeIntervalSince(baseWall)) < 0.001)

        var wallEstimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        #expect(wallEstimator.advancingServerNow(deviceNow: deviceNow) == deviceNow)
        wallEstimator.record(ServerClockSample(serverTime: baseWall, receivedAt: deviceNow))
        #expect(abs(wallEstimator.advancingServerNow(deviceNow: deviceNow).timeIntervalSince(baseWall)) < 0.001)
    }

    @Test func `First monotonic sample preserves an existing wall-clock emission anchor`() {
        var estimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)

        estimator.record(ServerClockSample(serverTime: baseWall, receivedAt: baseWall))
        let emitted = estimator.advancingServerNow(deviceNow: baseWall.addingTimeInterval(10))
        #expect(emitted == baseWall.addingTimeInterval(10))

        let firstMonotonic = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(9),
            receivedAt: baseWall.addingTimeInterval(11),
            monotonicTimestamp: 111,
            latency: 0.1
        )
        #expect(estimator.recordSample(firstMonotonic) == .recorded(step: nil))
        let clamped = estimator.advancingServerNow(deviceNow: baseWall.addingTimeInterval(11), monotonicNow: 111)
        #expect(clamped == emitted)
        let caughtUp = estimator.advancingServerNow(deviceNow: baseWall.addingTimeInterval(13), monotonicNow: 113)
        #expect(abs(caughtUp.timeIntervalSince1970 - (baseWall.timeIntervalSince1970 + 11)) < 0.001)
    }

    @Test func `Backward server step smaller than the gap between samples is detected and resets offsets`() {
        var estimator = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        let baseWall = Date(timeIntervalSince1970: 1_700_000_000)

        let s1 = ServerClockSample(serverTime: baseWall, receivedAt: baseWall, monotonicTimestamp: 10, latency: 0.1)
        #expect(estimator.recordSample(s1) == .recorded(step: nil))
        #expect(abs(estimator.deviceOffset) < 0.001)

        // 20s pass on the device while the server advances only 12s: an 8s backward step
        // that leaves serverElapsed positive.
        let b1 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(12),
            receivedAt: baseWall.addingTimeInterval(20),
            monotonicTimestamp: 30,
            latency: 0.1
        )
        #expect(estimator.recordSample(b1) == .rejectedOutOfOrder)
        #expect(abs(estimator.deviceOffset) < 0.001)

        let b2 = ServerClockSample(
            serverTime: baseWall.addingTimeInterval(14),
            receivedAt: baseWall.addingTimeInterval(22),
            monotonicTimestamp: 32,
            latency: 0.1
        )
        guard case .recorded(.serverClock(let delta)) = estimator.recordSample(b2) else {
            Issue.record("Expected confirmed backward serverClock step")
            return
        }
        #expect(abs(delta + 8) < 0.001)
        #expect(abs(estimator.deviceOffset - 8) < 0.001)
        let resolved = estimator.advancingServerNow(deviceNow: baseWall.addingTimeInterval(22), monotonicNow: 32)
        #expect(abs(resolved.timeIntervalSince1970 - (baseWall.timeIntervalSince1970 + 14)) < 0.001)
    }

    @Test func `Latency measures only the successful attempt and excludes retry backoff`() async throws {
        let baseData = Fixtures.loadData(file: "trip_details_1_18196913.json")
        let clock = DeterministicClockFixture(
            wallTime: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTime: 100
        )
        let tracker = ServerClockTracker(clock: { clock.reading() })
        let attempts = SyncCounter(0)
        let loader = SequencedClockDataLoader { _ in
            if attempts.increment() == 1 {
                clock.advance(wallBy: 4, monotonicBy: 4)
                throw URLError(.timedOut)
            }
            clock.advance(wallBy: 0.25, monotonicBy: 0.25)
            return try Self.tripDetailsPayload(from: baseData, currentTimeMs: 1_700_000_000_000)
        }
        let service = makeTrackedRESTService(
            dataLoader: loader,
            tracker: tracker,
            retryPolicy: RetryPolicy(maxAttempts: 2, initialDelay: 0, maxDelay: 0, jitter: false)
        )

        let response = try await service.getTrip(tripID: tripID, vehicleID: nil, serviceDate: nil)
        let sample = try #require(response.serverClock)
        #expect(attempts.get() == 2)
        #expect(abs(sample.latency - 0.25) < 0.0001)
    }

    @Test func `Confirmed backward step carries its predecessor to downstream estimators`() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = DeterministicClockFixture(wallTime: base, monotonicTime: 100)
        let tracker = ServerClockTracker(ntpStepThreshold: 5.0, clock: { clock.reading() })

        let first = try #require(tracker.recordResponse(currentTime: 1_700_000_000_000, age: "0", requestStartedAt: nil))
        #expect(first.outcome == .recorded(step: nil))

        clock.advance(wallBy: 20, monotonicBy: 20)
        let pending = tracker.recordResponse(currentTime: 1_700_000_012_000, age: "0", requestStartedAt: nil)
        #expect(pending?.outcome == .rejectedOutOfOrder)

        clock.advance(wallBy: 10, monotonicBy: 10)
        let confirming = try #require(tracker.recordResponse(currentTime: 1_700_000_022_000, age: "0", requestStartedAt: nil))
        guard case .recorded(.serverClock(let trackerDelta)) = confirming.outcome else {
            Issue.record("Expected confirmed backward serverClock step")
            return
        }
        #expect(abs(trackerDelta + 8) < 0.001)

        let predecessor = try #require(confirming.sample.confirmedBackwardPredecessor)
        #expect(predecessor.serverTime == base.addingTimeInterval(12))
        #expect(predecessor.monotonicTimestamp == 120)

        var downstream = ClockSkewEstimator(capacity: 5, ntpStepThreshold: 5.0)
        #expect(downstream.recordSample(first.sample) == .recorded(step: nil))
        guard case .recorded(.serverClock(let downstreamDelta)) = downstream.recordSample(confirming.sample) else {
            Issue.record("Expected downstream estimator to adopt the confirmed backward step")
            return
        }
        #expect(abs(downstreamDelta + 8) < 0.001)
        #expect(abs(downstream.deviceOffset - 8) < 0.001)
        let resolved = downstream.advancingServerNow(deviceNow: base.addingTimeInterval(30), monotonicNow: 130)
        #expect(abs(resolved.timeIntervalSince1970 - (base.timeIntervalSince1970 + 22)) < 0.001)
    }

    @Test func `Concurrent response recording reads distinct increasing clocks under one lock`() async {
        let clock = DeterministicClockFixture(
            wallTime: Date(timeIntervalSince1970: 1_700_000_000),
            monotonicTime: 100
        )
        let reads = SyncCounter(0)
        let firstRead = DispatchSemaphore(value: 0)
        let secondFinished = DispatchSemaphore(value: 0)
        let tracker = ServerClockTracker(clock: {
            let readNumber = reads.increment()
            let reading = clock.advanceAndRead(wallBy: 0.01, monotonicBy: 0.01)
            if readNumber == 1 {
                firstRead.signal()
                // If the clock were read before taking the tracker's lock, the
                // second response could read a later timestamp and record first.
                // With the read under the lock, it cannot proceed until this times out.
                _ = secondFinished.wait(timeout: .now() + 0.25)
            }
            return reading
        })

        let outcomes = await withTaskGroup(of: ClockSampleRecordOutcome?.self) { group in
            group.addTask {
                let result = tracker.recordResponse(currentTime: 1_700_000_000_000, age: "0", requestStartedAt: nil)
                secondFinished.signal()
                return result?.outcome
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    firstRead.wait()
                    continuation.resume()
                }
            }
            group.addTask {
                let result = tracker.recordResponse(currentTime: 1_700_000_000_000, age: "0", requestStartedAt: nil)
                secondFinished.signal()
                return result?.outcome
            }
            var collected: [ClockSampleRecordOutcome?] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }

        #expect(outcomes.count == 2)
        #expect(outcomes.allSatisfy { $0 == .recorded(step: nil) })
        #expect(reads.get() == 2)
        #expect(tracker.rejectedOutOfOrderCount == 0)
        #expect(tracker.lastOutcome == .recorded(step: nil))
        let lastMonotonic = tracker.lastAcceptedSample?.monotonicTimestamp ?? 0
        #expect(abs(lastMonotonic - 100.02) < 0.001)
    }

    // MARK: - Helpers

    private func makeTrackedRESTService(
        dataLoader: URLDataLoader,
        tracker: ServerClockTracker,
        retryPolicy: RetryPolicy = .disabled
    ) -> RESTAPIService {
        let config = APIServiceConfiguration(
            baseURL: baseURL,
            apiKey: apiKey,
            uuid: uuid,
            appVersion: appVersion,
            regionIdentifier: pugetSoundRegionIdentifier
        )
        return RESTAPIService(
            config,
            dataLoader: dataLoader,
            onDemandSupport: OnDemandSupport(),
            retryPolicy: retryPolicy,
            serverClockTracker: tracker
        )
    }

    private nonisolated static func tripDetailsPayload(from baseData: Data, currentTimeMs: Int64) throws -> Data {
        var json = try JSONSerialization.jsonObject(with: baseData) as! [String: Any]
        json["currentTime"] = currentTimeMs
        return try JSONSerialization.data(withJSONObject: json)
    }
}

private nonisolated final class DeterministicClockFixture: Sendable {
    private let state: Mutex<ServerClockReading>

    init(wallTime: Date, monotonicTime: TimeInterval) {
        self.state = Mutex(ServerClockReading(wallTime: wallTime, monotonicTime: monotonicTime))
    }

    func reading() -> ServerClockReading {
        state.withLock { $0 }
    }

    func advance(wallBy: TimeInterval, monotonicBy: TimeInterval) {
        state.withLock { current in
            current = ServerClockReading(
                wallTime: current.wallTime.addingTimeInterval(wallBy),
                monotonicTime: current.monotonicTime + monotonicBy
            )
        }
    }

    func advanceAndRead(wallBy: TimeInterval, monotonicBy: TimeInterval) -> ServerClockReading {
        state.withLock { current in
            current = ServerClockReading(
                wallTime: current.wallTime.addingTimeInterval(wallBy),
                monotonicTime: current.monotonicTime + monotonicBy
            )
            return current
        }
    }
}

private nonisolated final class SyncCounter: Sendable {
    private let value: Mutex<Int64>

    init(_ initial: Int64) {
        self.value = Mutex(initial)
    }

    func get() -> Int64 { value.withLock { $0 } }
    func set(_ next: Int64) { value.withLock { $0 = next } }
    func increment() -> Int64 { value.withLock { $0 += 1; return $0 } }
}

private nonisolated final class OutOfOrderGate: Sendable {
    private struct State: Sendable {
        var slowStarted = false
        var slowStartWaiters: [CheckedContinuation<Void, Never>] = []
        var fastCompleted = false
        var fastWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func signalSlowStarted() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.slowStarted = true
            let w = s.slowStartWaiters
            s.slowStartWaiters.removeAll()
            return w
        }
        waiters.forEach { $0.resume() }
    }

    func waitForSlowStarted() async {
        await withCheckedContinuation { cont in
            let resumeNow = state.withLock { s -> Bool in
                if s.slowStarted { return true }
                s.slowStartWaiters.append(cont)
                return false
            }
            if resumeNow { cont.resume() }
        }
    }

    func signalFastCompleted() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.fastCompleted = true
            let w = s.fastWaiters
            s.fastWaiters.removeAll()
            return w
        }
        waiters.forEach { $0.resume() }
    }

    func waitForFastCompleted() async {
        await withCheckedContinuation { cont in
            let resumeNow = state.withLock { s -> Bool in
                if s.fastCompleted { return true }
                s.fastWaiters.append(cont)
                return false
            }
            if resumeNow { cont.resume() }
        }
    }
}

private nonisolated final class SequencedClockDataLoader: NSObject, URLDataLoader, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> Data

    init(handler: @escaping @Sendable (URLRequest) async throws -> Data) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let data = try await handler(request)
        let url = try #require(request.url ?? URL(string: "https://www.example.com"))
        let response = try #require(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ))
        return (data, response)
    }
}

private struct CoreSnapshot: Sendable {
    let code: Int
    let currentTime: Int64?
    let serverTime: Date?
}

private struct PayloadSnapshot<T: Sendable>: Sendable {
    let payload: T
    let serverTime: Date?
}

private struct ConcurrentReadResult: Sendable {
    let code: Int
    let currentTime: Int64?
    let serverTime: TimeInterval?
    let tripID: String
}

private actor CrossActorResponseReader {
    func readCore(_ response: CoreRESTAPIResponse) -> CoreSnapshot {
        CoreSnapshot(code: response.code, currentTime: response.currentTime, serverTime: response.serverClock?.serverTime)
    }

    func readPayload<T: Decodable & Sendable>(_ response: RESTAPIResponse<T>) -> PayloadSnapshot<T> {
        PayloadSnapshot(payload: response.entry, serverTime: response.serverClock?.serverTime)
    }
}
