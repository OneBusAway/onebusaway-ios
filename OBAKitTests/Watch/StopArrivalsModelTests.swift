//
//  StopArrivalsModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKitCore

@Suite(.serialized)
struct StopArrivalsModelTests {

    private func makeStop() -> Stop {
        Stop(
            id: "1_100",
            name: "3rd & Pike",
            direction: "S",
            location: CLLocation(latitude: 47.6097, longitude: -122.3378)
        )
    }

    private func makeArrival() throws -> ArrivalDeparture {
        try Fixtures.loadRESTAPIPayload(
            type: ArrivalDeparture.self,
            fileName: "arrival-and-departure-for-stop-1_11420.json"
        )
    }

    @Test @MainActor func `Initial phase is loading`() {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)

        #expect(model.phase == .loading)
    }

    @Test @MainActor func `Missing API service transitions to failed immediately`() {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)

        model.startPolling()

        if case .failed(let message) = model.phase {
            #expect(message == Strings.noTransitRegion)
        } else {
            Issue.record("Expected failed phase when API service is nil, got \(model.phase)")
        }
    }

    @Test @MainActor func `Successful fetch with arrivals transitions to loaded`() throws {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)
        let arrival = try makeArrival()

        model.apply(.success([arrival]))

        if case .loaded(let arrivals, _, let stale) = model.phase {
            #expect(arrivals.count == 1)
            #expect(stale == false)
        } else {
            Issue.record("Expected loaded phase, got \(model.phase)")
        }
    }

    @Test @MainActor func `Successful fetch with empty arrivals transitions to empty`() {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)

        model.apply(.success([]))

        if case .empty = model.phase {
            // Success
        } else {
            Issue.record("Expected empty phase, got \(model.phase)")
        }
    }

    @Test @MainActor func `Offline network error transitions to offline phase`() {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)
        let offlineError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)

        model.apply(.failure(offlineError))

        #expect(model.phase == .offline)
    }

    @Test @MainActor func `Other error transitions to failed phase with message`() {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)
        let serverError = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse, userInfo: [NSLocalizedDescriptionKey: "Server 500"])

        model.apply(.failure(serverError))

        if case .failed(let message) = model.phase {
            #expect(message == "Server 500")
        } else {
            Issue.record("Expected failed phase, got \(model.phase)")
        }
    }

    @Test @MainActor func `Failure when loaded preserves arrivals and marks stale`() throws {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)
        let arrival = try makeArrival()

        model.apply(.success([arrival]))

        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        model.apply(.failure(error))

        if case .loaded(let arrivals, _, let stale) = model.phase {
            #expect(arrivals.count == 1)
            #expect(stale == true)
        } else {
            Issue.record("Expected loaded(stale: true), got \(model.phase)")
        }
    }

    @Test @MainActor func `Failure on an already stale list still advances lastRefreshOutcome`() throws {
        let model = StopArrivalsModel(stop: makeStop(), apiService: nil)
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)

        model.apply(.success([try makeArrival()]))
        model.apply(.failure(error))
        let stalePhase = model.phase
        let firstFailure = try #require(model.lastRefreshOutcome)

        // The phase doesn't change, so only the outcome can tell the view this refresh failed.
        model.apply(.failure(error))

        #expect(model.phase == stalePhase)
        let secondFailure = try #require(model.lastRefreshOutcome)
        #expect(secondFailure.id != firstFailure.id)
        #expect(secondFailure.succeeded == false)
    }

    @Test @MainActor func `Recovery after stale loaded phase restores fresh loaded state`() throws {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)
        let arrival = try makeArrival()

        model.apply(.success([arrival]))
        model.apply(.failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))

        if case .loaded(_, _, let stale) = model.phase {
            #expect(stale == true)
        } else {
            Issue.record("Expected stale loaded phase")
        }

        // Subsequent poll succeeds
        model.apply(.success([arrival]))

        if case .loaded(let arrivals, _, let stale) = model.phase {
            #expect(arrivals.count == 1)
            #expect(stale == false)
        } else {
            Issue.record("Expected fresh loaded(stale: false) after recovery, got \(model.phase)")
        }
    }

    @Test @MainActor func `Recovery from offline to empty when poll returns no arrivals`() {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)

        model.apply(.failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)))
        #expect(model.phase == .offline)

        model.apply(.success([]))

        if case .empty = model.phase {
            // Success
        } else {
            Issue.record("Expected empty phase after recovering from offline, got \(model.phase)")
        }
    }

    @Test @MainActor func `Non-offline error while in empty phase leaves phase unchanged`() {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)

        model.apply(.success([]))
        if case .empty = model.phase {
            // expected
        } else {
            Issue.record("Expected empty phase")
        }

        // Server 500 error while in empty phase does not transition to offline or wipe empty state
        let serverError = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse)
        model.apply(.failure(serverError))

        if case .empty = model.phase {
            // expected to remain in empty
        } else {
            Issue.record("Expected empty phase to be preserved on non-offline failure, got \(model.phase)")
        }
    }

    @Test @MainActor func `Offline failure when empty transitions to offline`() {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)

        model.apply(.success([]))
        if case .empty = model.phase {
            // expected
        } else {
            Issue.record("Expected empty phase")
        }

        let offlineError = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
        model.apply(.failure(offlineError))

        #expect(model.phase == .offline)
    }

    @Test @MainActor func `Retry transitions to loading and restarts polling`() throws {
        let stop = makeStop()
        let service = RESTAPIService.standalone(
            region: Fixtures.pugetSoundRegion,
            apiKey: "key",
            appVersion: "1.0",
            uuid: "uuid"
        )
        let model = StopArrivalsModel(stop: stop, apiService: service)
        let arrival = try makeArrival()

        model.apply(.success([arrival]))
        #expect(model.phase != .loading)

        model.retry()
        defer { model.stopPolling() }

        #expect(model.phase == .loading)
    }

    @Test @MainActor func `Retry without API service ends in failed`() throws {
        let stop = makeStop()
        let model = StopArrivalsModel(stop: stop, apiService: nil)
        let arrival = try makeArrival()

        model.apply(.success([arrival]))
        #expect(model.phase != .loading)

        model.retry()

        if case .failed(let message) = model.phase {
            #expect(message == Strings.noTransitRegion)
        } else {
            Issue.record("Expected failed after retry with nil apiService")
        }
    }

    // MARK: - Trip bookmark screen

    /// The 44 to Ballard trip bookmark at `makeStop()`.
    private let ballardKey = TripBookmarkKey(stopID: "1_100", routeShortName: "44", routeID: "1_44", tripHeadsign: "Ballard")

    /// A departure from `makeStop()`, `minutes` from now (negative: gone).
    private func makeDeparture(route: String, headsign: String, tripID: String, minutes: Double) -> ArrivalDeparture {
        let date = Date().addingTimeInterval(minutes * 60)
        return ArrivalDeparture(
            routeID: "1_\(route)",
            routeShortName: route,
            scheduledArrival: date,
            scheduledDeparture: date,
            serviceDate: date,
            stopID: "1_100",
            tripHeadsign: headsign,
            tripID: tripID
        )
    }

    /// Three routes at the stop, one of them both ways, in no order.
    private func makeMixedDepartures() -> [ArrivalDeparture] {
        [
            makeDeparture(route: "44", headsign: "Ballard", tripID: "44_ballard_later", minutes: 20),
            makeDeparture(route: "31", headsign: "Fremont", tripID: "31_fremont", minutes: 3),
            makeDeparture(route: "44", headsign: "UW", tripID: "44_uw", minutes: 4),
            makeDeparture(route: "44", headsign: "Ballard", tripID: "44_ballard_next", minutes: 6),
            makeDeparture(route: "40", headsign: "Northgate", tripID: "40_northgate", minutes: 9)
        ]
    }

    /// The trip IDs a loaded phase shows, and whether they're stale. `nil`
    /// unless loaded. Strings only, so a failing expectation never has to
    /// describe an `ArrivalDeparture`.
    private func loadedTripIDs(_ model: StopArrivalsModel) -> (tripIDs: [String], stale: Bool)? {
        guard case .loaded(let arrivals, _, let stale) = model.phase else { return nil }
        return (arrivals.map(\.tripID), stale)
    }

    @Test @MainActor func `A trip key keeps only that trip's departures, soonest first`() throws {
        let model = StopArrivalsModel(stop: makeStop(), tripKey: ballardKey, apiService: nil)

        model.apply(.success(makeMixedDepartures()))

        let loaded = try #require(loadedTripIDs(model))
        #expect(loaded.tripIDs == ["44_ballard_next", "44_ballard_later"])
        #expect(loaded.stale == false)
    }

    @Test @MainActor func `A trip key whose trip has no departures is empty, not an empty list`() {
        let model = StopArrivalsModel(stop: makeStop(), tripKey: ballardKey, apiService: nil)
        let otherRoutes = makeMixedDepartures().filter { $0.routeShortName != "44" }

        model.apply(.success(otherRoutes))

        let isEmpty = if case .empty = model.phase { true } else { false }
        #expect(isEmpty)
    }

    /// Stop bookmarks and the plain stop screen: the answer as it came, in
    /// its order, gone departures included.
    @Test @MainActor func `Without a trip key every departure is shown as it came`() throws {
        let model = StopArrivalsModel(stop: makeStop(), apiService: nil)
        let departures = makeMixedDepartures() + [makeDeparture(route: "31", headsign: "Fremont", tripID: "31_gone", minutes: -3)]
        let expected = departures.map(\.tripID)

        model.apply(.success(departures))

        let loaded = try #require(loadedTripIDs(model))
        #expect(loaded.tripIDs == expected)
    }

    @Test @MainActor func `A failure after a trip key's load keeps its departures, marked stale`() throws {
        let model = StopArrivalsModel(stop: makeStop(), tripKey: ballardKey, apiService: nil)

        model.apply(.success(makeMixedDepartures()))
        model.apply(.failure(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))

        let loaded = try #require(loadedTripIDs(model))
        #expect(loaded.tripIDs == ["44_ballard_next", "44_ballard_later"])
        #expect(loaded.stale == true)
    }

    @Test @MainActor func `Saved fallback filters live and scheduled departures by tripKey`() throws {
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        let model = StopArrivalsModel(stop: makeStop(), tripKey: ballardKey, apiService: nil, now: { baseDate })

        let mixedLive = [
            ArrivalDeparture(
                routeID: "1_44",
                routeShortName: "44",
                scheduledArrival: baseDate.addingTimeInterval(600),
                scheduledDeparture: baseDate.addingTimeInterval(600),
                serviceDate: baseDate,
                stopID: "1_100",
                tripHeadsign: "Ballard",
                tripID: "44_ballard_live"
            ),
            ArrivalDeparture(
                routeID: "1_40",
                routeShortName: "40",
                scheduledArrival: baseDate.addingTimeInterval(300),
                scheduledDeparture: baseDate.addingTimeInterval(300),
                serviceDate: baseDate,
                stopID: "1_100",
                tripHeadsign: "Northgate",
                tripID: "40_northgate_live"
            )
        ]
        let matchingScheduled = ScheduledDeparture(
            tripID: "44_ballard_sched",
            routeID: "1_44",
            tripHeadsign: "Ballard",
            route: nil,
            date: baseDate.addingTimeInterval(1800)
        )
        let otherScheduled = ScheduledDeparture(
            tripID: "40_northgate_sched",
            routeID: "1_40",
            tripHeadsign: "Northgate",
            route: nil,
            date: baseDate.addingTimeInterval(1200)
        )

        // 1. Live fallback contains both routes -> only route 44 Ballard appears.
        let liveFallback = SavedArrivalsFallback(
            arrivals: mixedLive,
            savedAt: baseDate,
            scheduledDepartures: [otherScheduled, matchingScheduled],
            timetableHeadsigns: [:],
            scheduleDate: baseDate,
            underlyingError: URLError(.notConnectedToInternet)
        )
        model.apply(.failure(liveFallback))

        let loadedLive = try #require(loadedTripIDs(model))
        #expect(loadedLive.tripIDs == ["44_ballard_live"])
        #expect(loadedLive.stale == true)
        #expect(model.scheduledDepartures.isEmpty)

        // 2. Live fallback only has route 40, while timetable has both -> live is empty and scheduled shows only route 44.
        let otherRouteLiveOnly = SavedArrivalsFallback(
            arrivals: [mixedLive[1]],
            savedAt: baseDate,
            scheduledDepartures: [otherScheduled, matchingScheduled],
            timetableHeadsigns: [:],
            scheduleDate: baseDate,
            underlyingError: URLError(.notConnectedToInternet)
        )
        model.apply(.failure(otherRouteLiveOnly))

        let loadedScheduled = try #require(loadedTripIDs(model))
        #expect(loadedScheduled.tripIDs.isEmpty)
        #expect(loadedScheduled.stale == true)
        #expect(model.scheduledDepartures.map(\.tripID) == ["44_ballard_sched"])

        // 3. Neither live nor scheduled matches tripKey -> offline, never shows another route.
        let unmatchedFallback = SavedArrivalsFallback(
            arrivals: [mixedLive[1]],
            savedAt: baseDate,
            scheduledDepartures: [otherScheduled],
            timetableHeadsigns: [:],
            scheduleDate: baseDate,
            underlyingError: URLError(.notConnectedToInternet)
        )
        model.apply(.failure(unmatchedFallback))

        #expect(model.phase == .offline)
        #expect(model.scheduledDepartures.isEmpty)
    }
}

// MARK: - End-to-end wiring tests (issue #1917)

/// Exercises the model→poller→coordinator path through the model's public
/// API, with a mocked service and a TestClock. The poller tests cannot reach
/// this wiring: they drive the poller (and the coordinator) directly.
@Suite(.serialized)
final class StopArrivalsModelWiringTests: OBATestCase {

    private let arrivalsPath = "/api/where/arrivals-and-departures-for-stop"

    /// Thread-safe request counter; matchers run off-main.
    private nonisolated final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var _requests = 0
        private var waiters: [(id: UUID, count: Int, continuation: CheckedContinuation<Void, Never>)] = []

        var requests: Int { lock.withLock { _requests } }

        func record() {
            let toResume = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                _requests += 1
                let count = _requests
                var due: [CheckedContinuation<Void, Never>] = []
                waiters.removeAll { waiter in
                    if count >= waiter.count {
                        due.append(waiter.continuation)
                        return true
                    }
                    return false
                }
                return due
            }
            for waiter in toResume {
                waiter.resume()
            }
        }

        /// Suspends until `requests` reaches `target`. Returns immediately if
        /// already met. Cancellation-aware: if the waiting test is cancelled
        /// (e.g. by a `@Test` time limit), the wait returns instead of
        /// suspending forever in the checked continuation — otherwise the
        /// test body (and its deferred `stopPolling()`) would never run and
        /// the test run would hang. Callers reach a throwing suspension (or
        /// return) promptly after this returns.
        func waitForRequests(count target: Int) async {
            if Task.isCancelled { return }
            let alreadyMet = lock.withLock { _requests >= target }
            if alreadyMet { return }

            let waiterID = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let shouldResume = lock.withLock { () -> Bool in
                        // Checked under the same lock as registration: a
                        // cancel landing between the entry check and this
                        // point must not leave a waiter nobody resumes.
                        if Task.isCancelled || _requests >= target {
                            return true
                        }
                        waiters.append((id: waiterID, count: target, continuation: continuation))
                        return false
                    }
                    if shouldResume {
                        continuation.resume()
                    }
                }
            } onCancel: {
                // Removal under the lock is the handoff: record() removes
                // due waiters the same way, so the continuation is resumed
                // exactly once, by whichever side claims it first.
                let toResume = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return nil }
                    return waiters.remove(at: index).continuation
                }
                toResume?.resume()
            }
        }
    }

    /// Thread-safe counter for `onCoordinatorCreated` observations: each
    /// `arrivals(for:)` call creates exactly one coordinator.
    private nonisolated final class CoordinatorCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var _count = 0

        var count: Int { lock.withLock { _count } }

        func increment() {
            lock.withLock { _count += 1 }
        }
    }

    private func mockArrivals(_ dataLoader: MockDataLoader, gate: Gate) {
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { [arrivalsPath] request in
            guard request.url?.path.contains(arrivalsPath) == true else { return false }
            gate.record()
            return true
        }
    }

    private func makeModel(dataLoader: MockDataLoader, clock: TestClock, poller: StopArrivalsPoller = StopArrivalsPoller()) -> StopArrivalsModel {
        let service = buildRESTService(dataLoader: dataLoader)
        return StopArrivalsModel(
            stop: Stop(
                id: "1_75414",
                name: "3rd & Pike",
                direction: "S",
                location: CLLocation(latitude: 47.6097, longitude: -122.3378)
            ),
            apiService: service,
            interval: .seconds(30),
            poller: poller,
            clock: clock
        )
    }

    /// Waits until the model has applied a fetch and reached `.empty`. The
    /// request gate fires when the request is issued, before the response
    /// reaches the model, so asserting the phase right after `waitForRequests`
    /// can read `.loading` and fail a correct wiring. Polls with a bound so a
    /// missing response still fails the test instead of hanging it.
    /// Note: every arrival in the fixture is in the past, so the model is
    /// already `.empty` once the first fetch lands — in these tests this
    /// mainly confirms a fetch was applied, and the request count is the
    /// real assertion.
    private func waitForEmptyPhase(_ model: StopArrivalsModel) async throws {
        for _ in 0..<400 {
            if case .empty = model.phase {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Expected empty phase, got \(model.phase)")
    }

    @Test(.timeLimit(.minutes(1))) func `setScenePhase background pauses polling and active resumes with an immediate fetch`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        mockArrivals(dataLoader, gate: gate)
        let clock = TestClock()
        let model = makeModel(dataLoader: dataLoader, clock: clock)
        defer { model.stopPolling() }

        // 1. First fetch on start.
        model.startPolling()
        await gate.waitForRequests(count: 1)
        try await waitForEmptyPhase(model)
        await clock.waitForSleepers(count: 1)

        // 2. Background: the poller leaves its sleep and parks in
        // waitUntilActive. Advancing the clock while backgrounded must
        // not fetch.
        model.setScenePhase(.background)
        await clock.waitForSleepers(count: 0)
        clock.advance(by: .seconds(90))
        #expect(gate.requests == 1)

        // 3. Foreground: immediate fetch, no timer wait.
        model.setScenePhase(.active)
        await gate.waitForRequests(count: 2)
        try await waitForEmptyPhase(model)
    }

    @Test(.timeLimit(.minutes(1))) func `triggerRefresh triggers an immediate fetch without waiting for the timer`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        mockArrivals(dataLoader, gate: gate)
        let clock = TestClock()
        let model = makeModel(dataLoader: dataLoader, clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await gate.waitForRequests(count: 1)
        await clock.waitForSleepers(count: 1)

        // No clock advance: the refresh alone must fetch. This exercises
        // the model's refresh stream through the poller to the coordinator —
        // the poller test calls coordinator.triggerRefresh() directly, so
        // this path was untested.
        model.triggerRefresh()
        await gate.waitForRequests(count: 2)
        try await waitForEmptyPhase(model)
    }

    @Test(.timeLimit(.minutes(1))) func `retry while polling refreshes in place without waiting for the timer`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        mockArrivals(dataLoader, gate: gate)
        let clock = TestClock()
        // Count the coordinators the poller actually creates: retry() must
        // refresh in place, so the count stays one. A stop/start retry
        // would create a second coordinator (and still issue request 2
        // promptly), so the request count alone cannot tell them apart.
        let coordinatorCount = CoordinatorCounter()
        var poller = StopArrivalsPoller()
        poller.onCoordinatorCreated = { _ in coordinatorCount.increment() }
        let model = makeModel(dataLoader: dataLoader, clock: clock, poller: poller)
        defer { model.stopPolling() }

        model.startPolling()
        await gate.waitForRequests(count: 1)
        await clock.waitForSleepers(count: 1)
        #expect(coordinatorCount.count == 1)

        // retry() while polling refreshes in place: a prompt re-fetch with
        // no clock advance and no poll restart.
        model.retry()
        await gate.waitForRequests(count: 2)
        try await waitForEmptyPhase(model)
        #expect(coordinatorCount.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func `startPolling while backgrounded begins paused and fetches on foregrounding`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        mockArrivals(dataLoader, gate: gate)
        let clock = TestClock()
        // Observe the coordinator the poller itself creates from the model's
        // remembered phase, so the test can wait for the poller to reach its
        // background wait instead of guessing with a fixed sleep: if the
        // poller had not started yet, "no request, no sleeper" would pass
        // vacuously. The coordinator must come from the poller, not the test:
        // a test-built coordinator would bypass the `initialScenePhase`
        // seeding this test exists to cover.
        let (coordinatorStream, coordinatorContinuation) = AsyncStream<PollerCoordinator>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var poller = StopArrivalsPoller()
        poller.onCoordinatorCreated = { coordinator in coordinatorContinuation.yield(coordinator) }
        let model = makeModel(dataLoader: dataLoader, clock: clock, poller: poller)
        defer { model.stopPolling() }

        // Remember the phase before polling starts: the poll must replay
        // it and begin paused instead of fetching once while backgrounded.
        model.setScenePhase(.background)

        model.startPolling()

        // The coordinator the poller actually created, from the model's
        // remembered phase.
        var coordinatorIterator = coordinatorStream.makeAsyncIterator()
        guard let coordinator = await coordinatorIterator.next() else {
            Issue.record("Expected the poller to create a coordinator")
            return
        }

        // The seeding itself: the coordinator must have been created
        // backgrounded. This is what fails if startPolling() stops passing
        // the remembered phase — the wait below alone cannot prove it,
        // because the replayed phase could park the coordinator first.
        #expect(await coordinator.initialForeground == false)

        // The poller has reached its background wait: it started, and it is
        // parked instead of fetching. If the replay were missing it would
        // have fetched immediately and parked in a clock sleep instead —
        // neither must have happened.
        await coordinator.waitForWaiters(count: 1)
        #expect(gate.requests == 0)
        #expect(await clock.sleeperCount == 0)

        model.setScenePhase(.active)
        await gate.waitForRequests(count: 1)
        try await waitForEmptyPhase(model)
    }

    @Test(.timeLimit(.minutes(1))) func `restarting polling creates fresh streams so triggerRefresh still works`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        mockArrivals(dataLoader, gate: gate)
        let clock = TestClock()
        let model = makeModel(dataLoader: dataLoader, clock: clock)
        defer { model.stopPolling() }

        // 1. First poll: initial fetch, then settle into sleep.
        model.startPolling()
        await gate.waitForRequests(count: 1)
        await clock.waitForSleepers(count: 1)

        // 2. Stop, then start again: a fresh poll with fresh streams.
        model.stopPolling()
        await clock.waitForSleepers(count: 0)

        model.startPolling()
        await gate.waitForRequests(count: 2)
        await clock.waitForSleepers(count: 1)

        // 3. A refresh on the restarted poll must be delivered: the
        // streams are fresh, not the cancelled ones from the first poll.
        model.triggerRefresh()
        await gate.waitForRequests(count: 3)
        try await waitForEmptyPhase(model)
    }

    /// The stop screen's provider is a closure over `host.apiService`, which is
    /// nil until a region is known. Restarting the poll must consult it again,
    /// not reuse a nil captured at init; the view calls `stopPolling()` +
    /// `startPolling()` on a region change for exactly this reason.
    @Test(.timeLimit(.minutes(1))) func `startPolling consults the provider again so a region that appears later is picked up`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        mockArrivals(dataLoader, gate: gate)
        let clock = TestClock()
        let service = buildRESTService(dataLoader: dataLoader)
        var providerCalls = 0
        let model = StopArrivalsModel(
            stop: Stop(
                id: "1_75414",
                name: "3rd & Pike",
                direction: "S",
                location: CLLocation(latitude: 47.6097, longitude: -122.3378)
            ),
            apiServiceProvider: {
                providerCalls += 1
                return providerCalls == 1 ? nil : service
            },
            interval: .seconds(30),
            poller: StopArrivalsPoller(),
            clock: clock
        )
        defer { model.stopPolling() }

        // First start: no region yet, so the screen shows the failed phase.
        model.startPolling()
        #expect(providerCalls == 1)
        if case .failed = model.phase {
            // Expected.
        } else {
            Issue.record("Expected failed phase before a region exists, got \(model.phase)")
        }

        // Region appears: restarting must pick up the service.
        model.stopPolling()
        model.startPolling()
        #expect(providerCalls == 2)

        await gate.waitForRequests(count: 1)
        await clock.waitForSleepers(count: 1)
    }

    @Test(.timeLimit(.minutes(1))) func `restarting while backgrounded swaps the provider and fetches from the new server on foregrounding`() async throws {
        let firstLoader = MockDataLoader(testName: "\(name)-first")
        let secondLoader = MockDataLoader(testName: "\(name)-second")
        let firstGate = Gate()
        let secondGate = Gate()
        mockArrivals(firstLoader, gate: firstGate)
        mockArrivals(secondLoader, gate: secondGate)

        let firstService = buildRESTService(dataLoader: firstLoader)
        let secondService = buildRESTService(dataLoader: secondLoader)
        var currentService = firstService

        let clock = TestClock()
        let (coordinatorStream, coordinatorContinuation) = AsyncStream<PollerCoordinator>.makeStream(bufferingPolicy: .bufferingNewest(2))
        var poller = StopArrivalsPoller()
        poller.onCoordinatorCreated = { coordinator in coordinatorContinuation.yield(coordinator) }

        let model = StopArrivalsModel(
            stop: Stop(
                id: "1_75414",
                name: "3rd & Pike",
                direction: "S",
                location: CLLocation(latitude: 47.6097, longitude: -122.3378)
            ),
            apiServiceProvider: { currentService },
            interval: .seconds(30),
            poller: poller,
            clock: clock
        )
        defer { model.stopPolling() }

        var coordinatorIterator = coordinatorStream.makeAsyncIterator()

        // 1. Poll starts active on the first region's service.
        model.startPolling()
        _ = await coordinatorIterator.next()
        await firstGate.waitForRequests(count: 1)
        await clock.waitForSleepers(count: 1)

        // 2. Scene moves off `.active` (e.g. wrist-down `.inactive` / `.background`):
        // the poll pauses while keeping `pollTask` alive.
        model.setScenePhase(.background)

        // 3. A region change swaps the provider and restarts polling while paused.
        currentService = secondService
        model.stopPolling()
        await clock.waitForSleepers(count: 0)
        model.startPolling()

        guard let restartedCoordinator = await coordinatorIterator.next() else {
            Issue.record("Expected restarted poller coordinator")
            return
        }
        #expect(await restartedCoordinator.initialForeground == false)
        await restartedCoordinator.waitForWaiters(count: 1)
        #expect(firstGate.requests == 1)
        #expect(secondGate.requests == 0)

        // 4. Returning to active resumes on the new region's service, not the old one.
        model.setScenePhase(.active)
        await secondGate.waitForRequests(count: 1)
        #expect(firstGate.requests == 1)
        await clock.waitForSleepers(count: 1)
    }

    // MARK: - Power-Aware Cadence & Error Backoff

    private nonisolated final class PowerAndNetworkController: @unchecked Sendable {
        private let lock = NSLock()
        private var _isLowPower = false
        private var _shouldFail = false
        private var _powerReads = 0

        var isLowPower: Bool {
            get { lock.withLock { _isLowPower } }
            set { lock.withLock { _isLowPower = newValue } }
        }

        var shouldFail: Bool {
            get { lock.withLock { _shouldFail } }
            set { lock.withLock { _shouldFail = newValue } }
        }

        var powerReads: Int {
            lock.withLock { _powerReads }
        }

        func readPowerState() -> Bool {
            lock.withLock {
                _powerReads += 1
                return _isLowPower
            }
        }

        func waitForPowerReads(atLeast target: Int) async {
            while powerReads < target && !Task.isCancelled {
                await Task.yield()
            }
        }
    }

    @Test func `cadence policy scales from 30s to 120s for low power or flapping and backs off exponentially`() {
        let policy = StopPollingCadencePolicy.standard

        #expect(policy.interval(isLowPower: false, isFlapping: false, consecutiveErrors: 0) == .seconds(30))
        #expect(policy.interval(isLowPower: true, isFlapping: false, consecutiveErrors: 0) == .seconds(120))
        #expect(policy.interval(isLowPower: false, isFlapping: true, consecutiveErrors: 0) == .seconds(120))

        // Exponential backoff: 60s -> 120s -> 240s -> capped at 240s
        #expect(policy.interval(isLowPower: false, isFlapping: false, consecutiveErrors: 1) == .seconds(60))
        #expect(policy.interval(isLowPower: false, isFlapping: false, consecutiveErrors: 2) == .seconds(120))
        #expect(policy.interval(isLowPower: false, isFlapping: false, consecutiveErrors: 3) == .seconds(240))
        #expect(policy.interval(isLowPower: false, isFlapping: false, consecutiveErrors: 5) == .seconds(240))

        // Low power floor holds at >= 120s on first error too
        #expect(policy.interval(isLowPower: true, isFlapping: false, consecutiveErrors: 1) == .seconds(120))
        #expect(policy.interval(isLowPower: true, isFlapping: false, consecutiveErrors: 3) == .seconds(240))
    }

    @Test(.timeLimit(.minutes(1))) func `low power mode notification adjusts polling interval between 30s and 120s`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        mockArrivals(dataLoader, gate: gate)
        let clock = TestClock()
        let controller = PowerAndNetworkController()
        let center = NotificationCenter()

        let model = StopArrivalsModel(
            stop: Stop(
                id: "1_75414",
                name: "3rd & Pike",
                direction: "S",
                location: CLLocation(latitude: 47.6097, longitude: -122.3378)
            ),
            apiService: buildRESTService(dataLoader: dataLoader),
            cadencePolicy: .standard,
            clock: clock,
            powerStateProvider: { controller.readPowerState() },
            notificationCenter: center
        )
        defer { model.stopPolling() }

        // Initial fetch starts in normal 30s cadence (1 read at coordinator init + 1 read entering sleep).
        model.startPolling()
        await gate.waitForRequests(count: 1)
        await controller.waitForPowerReads(atLeast: 2)
        await clock.waitForSleepers(count: 1)

        // Advance 10s into the 30s sleep, then enable Low Power Mode via notification.
        // Wait until both the notification and the recomputed sleep loop read power state (reads 3 and 4)
        // and the new 120s sleeper is parked before advancing past the old 30s deadline.
        clock.advance(by: .seconds(10))
        let readsBeforeEnable = controller.powerReads
        controller.isLowPower = true
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        await controller.waitForPowerReads(atLeast: readsBeforeEnable + 2)
        await clock.waitForSleepers(count: 1)

        // Advancing 30s more (40s total) must keep the 120s sleeper parked instead of waking early.
        clock.advance(by: .seconds(30))
        #expect(await clock.sleeperCount == 1)
        #expect(gate.requests == 1)

        // Disable Low Power Mode past 30s elapsed -> polls immediately.
        controller.isLowPower = false
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        await gate.waitForRequests(count: 2)
        await clock.waitForSleepers(count: 1)

        // Enabling Low Power Mode while parked enforces a full 120s delay before request 3.
        let readsBeforeSecondEnable = controller.powerReads
        controller.isLowPower = true
        center.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
        await controller.waitForPowerReads(atLeast: readsBeforeSecondEnable + 2)
        await clock.waitForSleepers(count: 1)

        clock.advance(by: .seconds(119))
        #expect(await clock.sleeperCount == 1)
        #expect(gate.requests == 2)
        clock.advance(by: .seconds(1))
        await gate.waitForRequests(count: 3)
    }

    @Test(.timeLimit(.minutes(1))) func `consecutive errors back off exponentially and reset on recovery`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        let controller = PowerAndNetworkController()
        controller.shouldFail = true

        let successBody = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")
        dataLoader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.notConnectedToInternet)
        ) { [arrivalsPath] request in
            guard request.url?.path.contains(arrivalsPath) == true, controller.shouldFail else { return false }
            gate.record()
            return true
        })
        dataLoader.mock(data: successBody) { [arrivalsPath] request in
            guard request.url?.path.contains(arrivalsPath) == true, !controller.shouldFail else { return false }
            gate.record()
            return true
        }

        let clock = TestClock()
        let model = StopArrivalsModel(
            stop: Stop(
                id: "1_75414",
                name: "3rd & Pike",
                direction: "S",
                location: CLLocation(latitude: 47.6097, longitude: -122.3378)
            ),
            apiService: buildRESTService(dataLoader: dataLoader),
            cadencePolicy: .standard,
            clock: clock,
            powerStateProvider: { false }
        )
        defer { model.stopPolling() }

        // Error 1 -> 60s backoff
        model.startPolling()
        await gate.waitForRequests(count: 1)
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(59))
        #expect(await clock.sleeperCount == 1)
        #expect(gate.requests == 1)
        clock.advance(by: .seconds(1))

        // Error 2 -> 120s backoff
        await gate.waitForRequests(count: 2)
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(119))
        #expect(await clock.sleeperCount == 1)
        #expect(gate.requests == 2)
        clock.advance(by: .seconds(1))

        // Error 3 -> 240s backoff, then recover on request 4
        await gate.waitForRequests(count: 3)
        await clock.waitForSleepers(count: 1)
        controller.shouldFail = false
        clock.advance(by: .seconds(239))
        #expect(await clock.sleeperCount == 1)
        #expect(gate.requests == 3)
        clock.advance(by: .seconds(1))

        // Recovery resets cadence back to 30s
        await gate.waitForRequests(count: 4)
        await clock.waitForSleepers(count: 1)
        clock.advance(by: .seconds(29))
        #expect(await clock.sleeperCount == 1)
        #expect(gate.requests == 4)
        clock.advance(by: .seconds(1))
        await gate.waitForRequests(count: 5)
    }

    @Test(.timeLimit(.minutes(1))) func `flapping network throttles polling interval to 120s`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        let gate = Gate()
        let controller = PowerAndNetworkController()
        let successBody = Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")

        dataLoader.mock(response: MockDataResponse(
            data: nil,
            urlResponse: nil,
            error: URLError(.timedOut)
        ) { [arrivalsPath] request in
            guard request.url?.path.contains(arrivalsPath) == true, controller.shouldFail else { return false }
            gate.record()
            return true
        })
        dataLoader.mock(data: successBody) { [arrivalsPath] request in
            guard request.url?.path.contains(arrivalsPath) == true, !controller.shouldFail else { return false }
            gate.record()
            return true
        }

        let clock = TestClock()
        let model = StopArrivalsModel(
            stop: Stop(
                id: "1_75414",
                name: "3rd & Pike",
                direction: "S",
                location: CLLocation(latitude: 47.6097, longitude: -122.3378)
            ),
            apiService: buildRESTService(dataLoader: dataLoader),
            cadencePolicy: .standard,
            clock: clock,
            powerStateProvider: { false }
        )
        defer { model.stopPolling() }

        // 1. Success -> 30s
        controller.shouldFail = false
        model.startPolling()
        await gate.waitForRequests(count: 1)
        await clock.waitForSleepers(count: 1)

        // 2. Failure (transition #1) -> 60s
        controller.shouldFail = true
        clock.advance(by: .seconds(30))
        await gate.waitForRequests(count: 2)
        await clock.waitForSleepers(count: 1)

        // 3. Success (transition #2 -> flapping detected) -> throttled to 120s even though last request succeeded!
        controller.shouldFail = false
        clock.advance(by: .seconds(60))
        await gate.waitForRequests(count: 3)
        await clock.waitForSleepers(count: 1)

        clock.advance(by: .seconds(30))
        #expect(await clock.sleeperCount == 1)
        #expect(gate.requests == 3)
        clock.advance(by: .seconds(89))
        #expect(await clock.sleeperCount == 1)
        #expect(gate.requests == 3)
        clock.advance(by: .seconds(1))
        await gate.waitForRequests(count: 4)
    }

    @Test func `nearby cadence policy keeps offline interval precedence over low power`() {
        let policy = NearbyPollingCadencePolicy(
            activeInterval: .seconds(60),
            lowPowerInterval: .seconds(180),
            offlineInterval: .seconds(45)
        )
        #expect(policy.interval(isLowPower: true, isOffline: true) == .seconds(45))
        #expect(policy.interval(isLowPower: true, isOffline: false) == .seconds(180))
    }
}
