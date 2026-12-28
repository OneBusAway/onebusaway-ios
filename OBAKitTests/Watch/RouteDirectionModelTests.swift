//
//  RouteDirectionModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import Testing
@testable import OBAKitCore

/// The watch route screen's model: what it polls and keeps, and which
/// departures it says the rider can still walk to.
@Suite(.serialized)
final class RouteDirectionModelTests: OBATestCase {

    /// Stands in for a request, and can hold its calls open. A held call ignores
    /// cancellation, as a result already on its way does.
    @MainActor
    private final class RequestStub<Input, Output> {
        var result: Result<Output, Error>
        var holdsCalls = false
        private(set) var inputs: [Input] = []
        private var held: [CheckedContinuation<Void, Never>] = []

        init(_ result: Result<Output, Error>) { self.result = result }

        func call(_ input: Input) async throws -> Output {
            inputs.append(input)
            let result = result
            if holdsCalls {
                await withCheckedContinuation { held.append($0) }
            }
            return try result.get()
        }

        func releaseOldestCall() {
            held.removeFirst().resume()
        }
    }

    private struct ArrivalsRequest {
        let stopIDs: [StopID]
        let origin: CLLocation
    }

    private typealias LoaderStub = RequestStub<ArrivalsRequest, [NearbyRouteDirection]>
    private typealias LocationStub = RequestStub<Void, CLLocation>

    @MainActor
    private final class RegionBox {
        var region: Region?
        init(_ region: Region?) { self.region = region }
    }

    /// Whole seconds, because the fixture's times are.
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let coordinate = CLLocationCoordinate2D(latitude: 47.6097, longitude: -122.3331)

    private let southbound = RouteDirectionKey(routeID: "1_10", direction: "id:0")
    private let northbound = RouteDirectionKey(routeID: "1_10", direction: "id:1")

    // MARK: - Helpers

    private func fix(age: TimeInterval = 0, accuracy: CLLocationAccuracy = 65) -> CLLocation {
        CLLocation(
            coordinate: coordinate,
            altitude: 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: -1,
            timestamp: now.addingTimeInterval(-age)
        )
    }

    /// A stop this many meters north of the fix, with departures this many
    /// seconds after `date`, or `now`. A departure's trip ID is that number.
    private func directionStop(_ id: StopID, meters: Double, departingIn seconds: [Int] = [600], after date: Date? = nil) throws -> RouteDirectionStop {
        let location = CLLocation(latitude: coordinate.latitude + meters / 111_180, longitude: coordinate.longitude)
        let departures = try seconds.map {
            let time = Int((date ?? now).timeIntervalSinceReferenceDate) + $0
            return try Fixtures.arrivalDeparture(scheduledArrival: time, scheduledDeparture: time, stopID: id, tripID: "\($0)")
        }
        return RouteDirectionStop(stop: Stop(id: id, name: id, location: location), distance: meters, departures: departures)
    }

    private func direction(_ key: RouteDirectionKey, stops: [RouteDirectionStop]) throws -> NearbyRouteDirection {
        NearbyRouteDirection(key: key, route: try Fixtures.createRoute(id: key.routeID), headsign: key.direction, stops: stops)
    }

    private func makeModel(
        _ direction: NearbyRouteDirection,
        opposite: NearbyRouteDirection? = nil,
        fix: CLLocation? = nil,
        loader: LoaderStub = LoaderStub(.success([])),
        location: LocationStub = LocationStub(.failure(LocationServiceError.notAuthorized)),
        region: RegionBox = RegionBox(nil),
        clock: TestClock = TestClock(),
        hasService: Bool = true,
        isLowPower: Bool = false
    ) -> RouteDirectionModel {
        let service = region.region.map { region in
            RESTAPIService.standalone(
                region: region,
                apiKey: apiKey,
                appVersion: appVersion,
                uuid: uuid,
                dataLoader: MockDataLoader(testName: name)
            )
        } ?? buildRESTService()
        return RouteDirectionModel(
            origin: fix ?? self.fix(),
            direction: direction,
            opposite: opposite,
            snapshotDate: now,
            apiService: hasService ? service : nil,
            currentRegion: { region.region },
            locationRequester: { try await location.call(()) },
            directionsLoader: { stops, origin, _ in
                try await loader.call(ArrivalsRequest(stopIDs: stops.map(\.id), origin: origin))
            },
            powerStateProvider: { isLowPower },
            clock: clock
        )
    }

    /// A model whose nearest stop is this far away and has these departures.
    private func makeModel(meters: Double, departingIn seconds: [Int] = [600], fix: CLLocation? = nil) throws -> RouteDirectionModel {
        makeModel(try direction(southbound, stops: [try directionStop("near", meters: meters, departingIn: seconds)]), fix: fix)
    }

    private func stopIDs(_ model: RouteDirectionModel) -> [StopID] {
        model.stops.map(\.id)
    }

    /// The nearest stop's departures, so a poll's result shows.
    private func tripIDs(_ model: RouteDirectionModel) -> [TripIdentifier] {
        model.departureRows(at: now).map(\.departure.tripID)
    }

    // MARK: - Polling

    @Test func `starts from the snapshot's three nearest stops`() throws {
        let stops = try ["a", "b", "c", "d"].map { try directionStop($0, meters: 100) }
        let model = makeModel(try direction(southbound, stops: stops))

        #expect(stopIDs(model) == ["a", "b", "c"])
        #expect(model.updatedAt == now)
        #expect(!model.stale)
    }

    @Test(.timeLimit(.minutes(1))) func `a poll replaces the snapshot`() async throws {
        let loader = LoaderStub(.success([]))
        let snapshot = try direction(southbound, stops: [try directionStop("a", meters: 100), try directionStop("b", meters: 200)])
        loader.result = .success([
            try direction(northbound, stops: [try directionStop("other way", meters: 50)]),
            try direction(southbound, stops: [try directionStop("b", meters: 200)])
        ])
        let clock = TestClock()
        let model = makeModel(snapshot, loader: loader, clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await clock.waitForSleepers(count: 1)

        #expect(loader.inputs.map(\.stopIDs) == [["a", "b"]])
        #expect(stopIDs(model) == ["b"])
        #expect(model.updatedAt != now)
        #expect(!model.stale)
    }

    @Test(.timeLimit(.minutes(1))) func `a poll that finds nothing for this direction empties the list`() async throws {
        let loader = LoaderStub(.success([]))
        loader.result = .success([try direction(northbound, stops: [try directionStop("other way", meters: 50)])])
        let clock = TestClock()
        let model = makeModel(try direction(southbound, stops: [try directionStop("a", meters: 100)]), loader: loader, clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await clock.waitForSleepers(count: 1)

        #expect(stopIDs(model).isEmpty)
        #expect(!model.stale)
    }

    @Test(.timeLimit(.minutes(1))) func `a failed poll keeps the list and marks it stale until one succeeds`() async throws {
        let loader = LoaderStub(.success([]))
        loader.result = .failure(URLError(.notConnectedToInternet))
        let clock = TestClock()
        let snapshot = try direction(southbound, stops: [try directionStop("a", meters: 100)])
        let model = makeModel(snapshot, loader: loader, clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await clock.waitForSleepers(count: 1)
        #expect(stopIDs(model) == ["a"])
        #expect(model.updatedAt == now)
        #expect(model.stale)

        loader.result = .success([snapshot])
        clock.advance(by: .seconds(29))
        #expect(clock.sleeperCount == 1)
        clock.advance(by: .seconds(1))
        await poll(until: { !model.stale }, "expected a good poll at 30 s")
        #expect(loader.inputs.count == 2)
    }

    @Test(.timeLimit(.minutes(1))) func `switching direction drops a result for the old one`() async throws {
        let loader = LoaderStub(.success([try direction(southbound, stops: [try directionStop("south", meters: 100, departingIn: [700])])]))
        loader.holdsCalls = true
        let south = try direction(southbound, stops: [try directionStop("south", meters: 100)])
        let north = try direction(northbound, stops: [try directionStop("north", meters: 150)])
        let clock = TestClock()
        let model = makeModel(south, opposite: north, loader: loader, clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { loader.inputs.count == 1 }, "expected a poll for the first direction")

        loader.result = .success([try direction(northbound, stops: [try directionStop("north", meters: 150, departingIn: [800])])])
        model.switchDirection()
        #expect(stopIDs(model) == ["north"])
        await poll(until: { loader.inputs.count == 2 }, "expected a poll for the other direction")
        #expect(loader.inputs.last?.stopIDs == ["north"])

        loader.releaseOldestCall()
        try await Task.sleep(for: .milliseconds(50))
        #expect(stopIDs(model) == ["north"])
        #expect(tripIDs(model) == ["600"])
        #expect(model.updatedAt == now)

        loader.releaseOldestCall()
        await clock.waitForSleepers(count: 1)
        #expect(tripIDs(model) == ["800"])
        let oppositeKey = model.opposite?.key
        #expect(oppositeKey == southbound)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func `leaving the region or changing its server stops polling and keeps the list as stale`(editServer: Bool) async throws {
        let loader = LoaderStub(.success([]))
        let snapshot = try direction(southbound, stops: [try directionStop("a", meters: 100)])
        loader.result = .success([snapshot])
        let clock = TestClock()
        let region = RegionBox(Fixtures.pugetSoundRegion)
        let model = makeModel(snapshot, loader: loader, region: region, clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await clock.waitForSleepers(count: 1)
        #expect(!model.stale)

        if editServer {
            region.region = Region(
                name: "Edited region",
                OBABaseURL: try #require(URL(string: "https://updated.example.com/")),
                coordinateRegion: MKCoordinateRegion(),
                contactEmail: "transit@example.com",
                regionIdentifier: Fixtures.pugetSoundRegion.regionIdentifier
            )
        } else {
            region.region = Fixtures.tampaRegion
        }
        clock.advance(by: .seconds(30))
        await poll(until: { model.stale }, "expected the list to go stale")

        #expect(loader.inputs.count == 1)
        #expect(clock.sleeperCount == 0)
        #expect(stopIDs(model) == ["a"])
    }

    @Test(.timeLimit(.minutes(1))) func `a result that lands after leaving the region is dropped`() async throws {
        let loader = LoaderStub(.success([]))
        loader.holdsCalls = true
        loader.result = .success([try direction(southbound, stops: [try directionStop("a", meters: 100, departingIn: [700])])])
        let region = RegionBox(Fixtures.pugetSoundRegion)
        let model = makeModel(try direction(southbound, stops: [try directionStop("a", meters: 100)]), loader: loader, region: region)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { loader.inputs.count == 1 }, "expected a poll")
        region.region = Fixtures.tampaRegion
        loader.releaseOldestCall()

        await poll(until: { model.stale }, "expected the list to go stale")
        #expect(tripIDs(model) == ["600"])
    }

    @Test(.timeLimit(.minutes(1))) func `stopPolling ends the cadence`() async throws {
        let loader = LoaderStub(.success([]))
        let clock = TestClock()
        let model = makeModel(try direction(southbound, stops: [try directionStop("a", meters: 100)]), loader: loader, clock: clock)

        model.startPolling()
        await clock.waitForSleepers(count: 1)
        model.stopPolling()
        await clock.waitForSleepers(count: 0)
        clock.advance(by: .seconds(60))
        try await Task.sleep(for: .milliseconds(50))

        #expect(loader.inputs.count == 1)
    }

    @Test func `without a service the snapshot is stale and nothing is requested`() throws {
        let loader = LoaderStub(.success([]))
        let model = makeModel(try direction(southbound, stops: [try directionStop("a", meters: 100)]), loader: loader, hasService: false)

        model.startPolling()

        #expect(model.stale)
        #expect(stopIDs(model) == ["a"])
        #expect(loader.inputs.isEmpty)
    }

    // MARK: - New fixes

    /// A fix this many meters north of the first one, dated from the real clock,
    /// which is what the model checks a fix's age against.
    private func currentFix(metersNorth: Double = 0, age: TimeInterval = 0, accuracy: CLLocationAccuracy = 65) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: coordinate.latitude + metersNorth / 111_180, longitude: coordinate.longitude),
            altitude: 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: -1,
            timestamp: Date().addingTimeInterval(-age)
        )
    }

    /// The distance to each stop, to the nearest ten meters.
    private func distances(_ stops: [RouteDirectionStop]) -> [Int] {
        stops.map { Int(($0.distance / 10).rounded()) * 10 }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(50.0, false, 0), (61, false, 1), (170, true, 0), (181, true, 1)])
    func `asks for a new fix once the old one is older than Nearby would let it get`(age: TimeInterval, isLowPower: Bool, requests: Int) async throws {
        let location = LocationStub(.failure(LocationServiceError.notAuthorized))
        let clock = TestClock()
        let snapshot = try direction(southbound, stops: [try directionStop("a", meters: 330)])
        let model = makeModel(snapshot, fix: currentFix(age: age), location: location, clock: clock, isLowPower: isLowPower)
        defer { model.stopPolling() }

        model.startPolling()
        await clock.waitForSleepers(count: 1)
        try await Task.sleep(for: .milliseconds(50))

        #expect(location.inputs.count == requests)
    }

    @Test(.timeLimit(.minutes(1))) func `departures don't wait for a slow fix, which isn't asked for twice`() async throws {
        let location = LocationStub(.success(currentFix()))
        location.holdsCalls = true
        let loader = LoaderStub(.success([try direction(southbound, stops: [try directionStop("a", meters: 330, departingIn: [700])])]))
        let clock = TestClock()
        let snapshot = try direction(southbound, stops: [try directionStop("a", meters: 330)])
        let model = makeModel(snapshot, fix: currentFix(age: 61), loader: loader, location: location, clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await clock.waitForSleepers(count: 1)
        #expect(tripIDs(model) == ["700"])
        #expect(!model.stale)

        for polls in 2...4 {
            clock.advance(by: .seconds(30))
            await poll(until: { loader.inputs.count == polls && clock.sleeperCount == 1 }, "expected poll \(polls)")
        }
        #expect(location.inputs.count == 1)
        location.releaseOldestCall()
    }

    @Test(.timeLimit(.minutes(1))) func `a failed fix changes nothing and isn't asked for again before Nearby would`() async throws {
        let location = LocationStub(.failure(LocationServiceError.notAuthorized))
        let snapshot = try direction(southbound, stops: [try directionStop("a", meters: 330)])
        let loader = LoaderStub(.success([snapshot]))
        let clock = TestClock()
        let model = makeModel(snapshot, fix: currentFix(age: 61), loader: loader, location: location, clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { location.inputs.count == 1 && clock.sleeperCount == 1 }, "expected a request")
        #expect(!model.stale)
        #expect(distances(model.stops) == [330])
        let minutes = try walkMinutes(model, at: Date())
        #expect(minutes == 4)

        clock.advance(by: .seconds(30))
        await poll(until: { loader.inputs.count == 2 && clock.sleeperCount == 1 }, "expected a second poll")
        #expect(location.inputs.count == 1)

        clock.advance(by: .seconds(30))
        await poll(until: { location.inputs.count == 2 }, "expected a request a minute after the first")
    }

    @Test(.timeLimit(.minutes(1))) func `coming back to the screen asks again right away`() async throws {
        let location = LocationStub(.failure(LocationServiceError.notAuthorized))
        let model = makeModel(try direction(southbound, stops: [try directionStop("a", meters: 330)]), fix: currentFix(age: 61), location: location)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { location.inputs.count == 1 }, "expected a request")
        model.stopPolling()
        model.startPolling()
        await poll(until: { location.inputs.count == 2 }, "expected another request")
    }

    @Test(.timeLimit(.minutes(1))) func `a new fix updates distances, walk times and rows together, in the same order`() async throws {
        let date = Date(timeIntervalSinceReferenceDate: Date().timeIntervalSinceReferenceDate.rounded(.down))
        // 3:30 is too soon for the four minute walk to "a", and enough for a three minute one.
        let snapshot = try direction(southbound, stops: [
            try directionStop("a", meters: 330, departingIn: [210], after: date),
            try directionStop("b", meters: 600, departingIn: [210], after: date)
        ])
        let opposite = try direction(northbound, stops: [try directionStop("c", meters: 700)])
        let loader = LoaderStub(.success([]))
        loader.holdsCalls = true
        let fix = currentFix(metersNorth: 500)
        let location = LocationStub(.success(fix))
        location.holdsCalls = true
        let model = makeModel(snapshot, opposite: opposite, fix: currentFix(age: 61), loader: loader, location: location)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { location.inputs.count == 1 }, "expected a request")
        #expect(distances(model.stops) == [330, 600])
        let missedBefore = model.departureRows(at: date).map(\.isMissed)
        #expect(missedBefore == [true])

        location.releaseOldestCall()
        await poll(until: { self.distances(model.stops) == [170, 100] }, "expected distances from the new fix")
        #expect(stopIDs(model) == ["a", "b"])
        let minutes = try walkMinutes(model, at: date)
        #expect(minutes == 3)
        let missedAfter = model.departureRows(at: date).map(\.isMissed)
        #expect(missedAfter == [false])

        // "a" slips out of reach after 30 s, "b", two minutes away, after 90.
        let offsets = model.walkChangeDates.dropFirst().map { $0.timeIntervalSince(date).rounded(.down) }
        #expect(model.walkChangeDates.first == fix.timestamp)
        #expect(offsets.prefix(2) == [31, 91])
        #expect(model.walkChangeDates.contains(fix.timestamp.addingTimeInterval(121)))
        #expect(model.walkChangeDates.last == date.addingTimeInterval(211))

        let shownKey = model.direction.key
        #expect(shownKey == southbound)
        #expect(distances(model.direction.stops) == [170, 100])
        #expect(distances(model.opposite?.stops ?? []) == [200])
    }

    @Test(.timeLimit(.minutes(1))) func `a poll after a new fix, or loading when it lands, is measured from it`() async throws {
        let snapshot = try direction(southbound, stops: [try directionStop("a", meters: 330), try directionStop("b", meters: 600)])
        // As the loader would return them from the new fix: nearest first.
        let loader = LoaderStub(.success([
            try direction(southbound, stops: [try directionStop("b", meters: 600, departingIn: [700]), try directionStop("a", meters: 330, departingIn: [700])])
        ]))
        loader.holdsCalls = true
        let fix = currentFix(metersNorth: 500)
        let clock = TestClock()
        let model = makeModel(snapshot, fix: currentFix(age: 61), loader: loader, location: LocationStub(.success(fix)), clock: clock)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { self.distances(model.stops) == [170, 100] && loader.inputs.count == 1 }, "expected the fix during the poll")
        loader.releaseOldestCall()
        await clock.waitForSleepers(count: 1)
        #expect(tripIDs(model) == ["700"])
        #expect(stopIDs(model) == ["a", "b"])
        #expect(distances(model.stops) == [170, 100])

        clock.advance(by: .seconds(30))
        await poll(until: { loader.inputs.count == 2 }, "expected a second poll")
        let polledFrom = loader.inputs.last?.origin.timestamp
        #expect(polledFrom == fix.timestamp)
        loader.releaseOldestCall()
    }

    /// Accuracy and age of a fix that must not replace a usable one 61 s old.
    @Test(.timeLimit(.minutes(1)), arguments: [(101.0, 0.0), (3000, 0), (-1, 0), (65, 90)])
    func `a coarse, invalid or cached fix doesn't replace a usable one`(accuracy: CLLocationAccuracy, age: TimeInterval) async throws {
        let location = LocationStub(.success(currentFix(metersNorth: 500, age: age, accuracy: accuracy)))
        let model = makeModel(try direction(southbound, stops: [try directionStop("a", meters: 330)]), fix: currentFix(age: 61), location: location)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { location.inputs.count == 1 }, "expected a request")
        try await Task.sleep(for: .milliseconds(50))

        #expect(distances(model.direction.stops) == [330])
        let walk = model.walk(to: model.direction.nearestStop.stop, at: Date())?.walkMinutes
        #expect(walk == 4)
    }

    @Test(.timeLimit(.minutes(1))) func `a fix that lands after switching direction is dropped, and the next one counts`() async throws {
        let location = LocationStub(.success(currentFix(metersNorth: 500)))
        location.holdsCalls = true
        let south = try direction(southbound, stops: [try directionStop("south", meters: 330)])
        let north = try direction(northbound, stops: [try directionStop("north", meters: 700)])
        let model = makeModel(south, opposite: north, fix: currentFix(age: 61), loader: LoaderStub(.success([north])), location: location)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { location.inputs.count == 1 }, "expected a request")
        location.result = .success(currentFix(metersNorth: 400))
        model.switchDirection()
        await poll(until: { location.inputs.count == 2 }, "expected a request for the other direction")

        location.releaseOldestCall()
        try await Task.sleep(for: .milliseconds(50))
        #expect(stopIDs(model) == ["north"])
        #expect(distances(model.stops) == [700])

        location.releaseOldestCall()
        await poll(until: { self.distances(model.stops) == [300] }, "expected the second fix")
        #expect(stopIDs(model) == ["north"])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func `a fix that lands after polling stopped or the region changed is dropped`(stops: Bool) async throws {
        let location = LocationStub(.success(currentFix(metersNorth: 500)))
        location.holdsCalls = true
        let region = RegionBox(Fixtures.pugetSoundRegion)
        let snapshot = try direction(southbound, stops: [try directionStop("a", meters: 330)])
        let model = makeModel(snapshot, fix: currentFix(age: 61), loader: LoaderStub(.success([snapshot])), location: location, region: region)
        defer { model.stopPolling() }

        model.startPolling()
        await poll(until: { location.inputs.count == 1 }, "expected a request")
        if stops {
            model.stopPolling()
        } else {
            region.region = Fixtures.tampaRegion
        }
        location.releaseOldestCall()
        try await Task.sleep(for: .milliseconds(50))

        #expect(stopIDs(model) == ["a"])
        #expect(distances(model.stops) == [330])
    }

    // MARK: - Walking to the stop

    /// The minutes of walking to the nearest stop, or `nil` without a walk time.
    private func walkMinutes(_ model: RouteDirectionModel, at date: Date) throws -> Int? {
        let nearest = try #require(model.stops.first)
        return model.walk(to: nearest.stop, at: date)?.walkMinutes
    }

    /// At 1.4 m/s four minutes are 336 meters.
    @Test(arguments: [(330.0, 4), (340.0, 5), (45.0, 1)])
    func `the walk is at the default speed and rounds up`(meters: Double, expected: Int) throws {
        let minutes = try walkMinutes(try makeModel(meters: meters), at: now)
        #expect(minutes == expected)
    }

    @Test func `no walk and nothing missed within 40 meters`() throws {
        let model = try makeModel(meters: 35, departingIn: [0])
        let minutes = try walkMinutes(model, at: now)
        #expect(minutes == nil)
        let missed = model.departureRows(at: now).map(\.isMissed)
        #expect(missed == [false])
    }

    @Test func `no walk and nothing missed once the fix is more than two minutes old`() throws {
        let model = try makeModel(meters: 330, departingIn: [150], fix: fix(age: 30))

        let limit = now.addingTimeInterval(90)
        let atLimit = try walkMinutes(model, at: limit)
        #expect(atLimit == 4)
        let missedAtLimit = model.departureRows(at: limit).map(\.isMissed)
        #expect(missedAtLimit == [true])

        let past = limit.addingTimeInterval(1)
        let pastLimit = try walkMinutes(model, at: past)
        #expect(pastLimit == nil)
        let missedPastLimit = model.departureRows(at: past).map(\.isMissed)
        #expect(missedPastLimit == [false])
    }

    @Test(arguments: [(100.0, 4), (101, nil), (3000, nil), (-1, nil)] as [(Double, Int?)])
    func `no walk from a fix less accurate than Nearby asks for`(accuracy: CLLocationAccuracy, expected: Int?) throws {
        let minutes = try walkMinutes(try makeModel(meters: 330, fix: fix(accuracy: accuracy)), at: now)
        #expect(minutes == expected)
    }

    @Test func `a departure is missed only when it leaves before the walk ends`() throws {
        // Four minutes on foot: 3:59 left is too few, 4:00 is just enough.
        let model = try makeModel(meters: 330, departingIn: [239, 240, 600])
        let missed = model.departureRows(at: now).map(\.isMissed)
        #expect(missed == [true, false, false])
    }

    @Test func `each stop has its own walk`() throws {
        let near = try directionStop("near", meters: 330, departingIn: [300])
        let far = try directionStop("far", meters: 600, departingIn: [300])
        let model = makeModel(try direction(southbound, stops: [near, far]))

        let missedNear = model.isMissed(near.departures[0], at: near.stop, now: now)
        #expect(!missedNear)
        let missedFar = model.isMissed(far.departures[0], at: far.stop, now: now)
        #expect(missedFar)
    }

    // MARK: - Rows

    @Test func `lists the next three departures`() throws {
        let model = try makeModel(meters: 330, departingIn: [60, 120, 300, 600])
        #expect(tripIDs(model) == ["60", "120", "300"])
    }

    @Test func `the last row is the first departure to catch when the next three leave too soon`() throws {
        let model = try makeModel(meters: 330, departingIn: [30, 60, 120, 180, 420, 600])
        #expect(tripIDs(model) == ["30", "60", "420"])
        let missed = model.departureRows(at: now).map(\.isMissed)
        #expect(missed == [true, true, false])
    }

    @Test func `the next three stay when nothing can be caught`() throws {
        let model = try makeModel(meters: 330, departingIn: [30, 60, 120, 180])
        #expect(tripIDs(model) == ["30", "60", "120"])
    }

    // MARK: - Between polls

    @Test func `Passed departures give up their rows before another poll succeeds`() throws {
        let model = try makeModel(meters: 35, departingIn: [10, 20, 30, 300])
        let later = now.addingTimeInterval(60)
        #expect(model.departureRows(at: later).map(\.departure.tripID) == ["300"])
        #expect(model.stopsWithUpcomingDepartures(at: now.addingTimeInterval(301)).isEmpty)
    }

    @Test func `the timeline has a date for each departure that slips out of reach, up to the fix's age limit`() throws {
        // Four minutes on foot, so these can be caught for 30 s, 60 s and 16 min more.
        let model = try makeModel(meters: 330, departingIn: [270, 300, 1200])
        let offsets = model.walkChangeDates.map { $0.timeIntervalSince(now) }
        #expect(offsets == [0, 31, 61, 121, 271, 301, 1201])

        let missedBefore = model.departureRows(at: now.addingTimeInterval(30)).map(\.isMissed)
        #expect(missedBefore == [false, false, false])
        let missedAfter = model.departureRows(at: now.addingTimeInterval(31)).map(\.isMissed)
        #expect(missedAfter == [true, false, false])
    }

    @Test func `the timeline always starts at or before the fix`() throws {
        let model = try makeModel(meters: 35, departingIn: [60])
        let offsets = model.walkChangeDates.map { $0.timeIntervalSince(now) }
        #expect(offsets == [0, 61, 121])
    }
}
