//
//  SavedRouteDeparturesTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

private typealias Town = SavedRouteTown

/// Which stops a saved route's row picks.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
final class SavedRouteStopTests: OBATestCase {

    private func route(_ ways: [Town.Way]) throws -> StopsForRoute {
        try decode(Town.stopsForRoute("1_44", ways))
    }

    private func decode(_ data: Data) throws -> StopsForRoute {
        try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<StopsForRoute>.self, from: data).entry
    }

    private func ids(_ stops: [SavedRouteStop]) -> [StopID] { stops.map(\.stop.id) }

    @Test func `Each direction gives its nearest stop, in the route's order`() throws {
        let stops = SavedRouteStop.nearest(on: try route(Town.route44), to: Town.location(east: 0))

        #expect(ids(stops) == ["1_w2", "1_e3"])
        #expect(stops.map(\.directionName) == ["Ballard", "Montlake"])
        #expect(stops.map { ($0.distance / 10).rounded() * 10 } == [300, 250])
    }

    /// Nobody can board at the last stop. A loop's list doesn't end where the loop does.
    @Test func `The last stop is never chosen, except on a loop`() throws {
        let atTheEnd = Town.location(east: -1_500)
        #expect(ids(SavedRouteStop.nearest(on: try route(Town.route44), to: atTheEnd)) == ["1_w3", "1_e1"])

        let poles = Town.route44[0].poles
        let loop = try route([Town.Way(direction: "0", name: "Loop", poles: poles + [poles[0]])])
        #expect(ids(SavedRouteStop.nearest(on: loop, to: atTheEnd)) == ["1_w4"])
        #expect(ids(SavedRouteStop.nearest(on: loop, to: Town.location(east: 900))) == ["1_w1"])

        // Passing a stop twice on the way doesn't make it a loop.
        let detour = try route([Town.Way(direction: "0", name: "Detour", poles: [poles[0], poles[1], poles[2], poles[1], poles[3]])])
        #expect(ids(SavedRouteStop.nearest(on: detour, to: atTheEnd)) == ["1_w3"])
    }

    /// The westbound stops at 300 and -600 are equally far from -150.
    @Test func `A chosen stop stays until another is 50 meters nearer`() throws {
        let route = try route([Town.route44[0]])
        let current = SavedRouteStop.nearest(on: route, to: Town.location(east: 0))
        #expect(ids(current) == ["1_w2"])

        #expect(ids(SavedRouteStop.nearest(on: route, to: Town.location(east: -170), keeping: current)) == ["1_w2"])
        #expect(ids(SavedRouteStop.nearest(on: route, to: Town.location(east: -170))) == ["1_w3"])
        #expect(ids(SavedRouteStop.nearest(on: route, to: Town.location(east: -180), keeping: current)) == ["1_w3"])
    }

    @Test func `A direction more than 2 kilometers away is left out`() throws {
        let route = try route(Town.route44)

        #expect(ids(SavedRouteStop.nearest(on: route, to: Town.location(east: 2_800))) == ["1_w1"])
        #expect(ids(SavedRouteStop.nearest(on: route, to: Town.location(east: 2_910))) == [])
    }

    @Test func `A route without directions gives one stop, and one with three gives the nearest two`() throws {
        let ungrouped = try decode(Town.stopsForRoute("1_44", [Town.route44[0]], isGrouped: false))
        let only = SavedRouteStop.nearest(on: ungrouped, to: Town.location(east: 0))
        #expect(ids(only) == ["1_w2"])
        #expect(only.first?.directionID == nil)

        let branch = Town.Way(direction: "2", name: "Phinney", poles: [Town.Pole(id: "1_p1", east: 1_000), Town.Pole(id: "1_p2", east: 5_000)])
        let threeWays = try route([branch] + Town.route44)
        #expect(ids(SavedRouteStop.nearest(on: threeWays, to: Town.location(east: 0))) == ["1_w2", "1_e3"])
    }
}

/// An app in Puget Sound on `SavedRouteTown`'s street.
@MainActor
class SavedRouteTestCase: OBATestCase {
    fileprivate let start = Date()
    fileprivate let clock = TestClock()
    fileprivate var server: SavedRouteServer!
    fileprivate var application: Application!

    /// The rider stands at the corner, unless `fix` says otherwise, and the
    /// server knows route 44.
    fileprivate func buildApplication(fix: CLLocation? = nil, savedArrivals: SavedArrivalsStore? = nil) throws {
        let rest = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        server = SavedRouteServer(rest)
        server.set("route 1_44", .success(try Town.stopsForRoute("1_44", Town.route44)))
        application = buildApplication(queue: OperationQueue(), dataLoader: rest, transport: server, savedArrivals: savedArrivals)
        try move(to: fix ?? Town.location(east: 0, at: start))
    }

    fileprivate func locationManager() throws -> MockAuthorizedLocationManager {
        try #require(application.locationService.locationManager as? MockAuthorizedLocationManager)
    }

    fileprivate func move(to location: CLLocation) throws {
        try locationManager().location = location
    }

    fileprivate func setPermission(_ status: CLAuthorizationStatus) throws {
        let manager = try locationManager()
        manager.authorizationStatus = status
        manager.delegate?.locationManagerDidChangeAuthorization?(CLLocationManager())
    }

    @discardableResult
    fileprivate func save(_ id: RouteID = "1_44") throws -> SavedRoute {
        let savedRoute = try SavedRoutesStoreTests.makeSavedRoute(id)
        application.userDataStore.add(savedRoute: savedRoute)
        return savedRoute
    }

    fileprivate func bookmark(_ stopID: StopID) throws {
        let data = try Town.stopsForRoute("1_44", Town.route44)
        let stop = try #require(try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<StopsForRoute>.self, from: data).entry.stops.first { $0.id == stopID })
        application.userDataStore.add(Bookmark(name: "Home", regionIdentifier: pugetSoundRegionIdentifier, stop: stop), to: nil)
    }

    fileprivate func depart(from stopID: StopID, _ list: [Town.Departure]) throws {
        server.set("stop \(stopID)", .success(try Town.arrivals(at: stopID, list, start: start)))
    }

    /// Both directions of route 44, leaving in 10 and 20 minutes.
    fileprivate func departBothWays() throws {
        try depart(from: "1_w2", [Town.Departure(direction: "0", minutes: 10.5)])
        try depart(from: "1_e3", [Town.Departure(direction: "1", headsign: "Montlake", minutes: 20.5)])
    }

    fileprivate func times(_ content: SavedRouteContent?) -> [[String]] {
        (content?.lines ?? []).map { $0.times.map(\.text) }
    }
}

/// What the saved routes' rows show, and what it costs to load.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
final class SavedRouteDeparturesTests: SavedRouteTestCase {

    private final class Delegate: NSObject, BookmarkDataDelegate {
        nonisolated func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader) {}
    }

    private var now = Date()
    private let policy = NetworkPathPolicy()
    private let bookmarkDelegate = Delegate()
    private var bookmarkLoader: BookmarkDataLoader!
    private var departures: SavedRouteDepartures!

    isolated deinit {
        departures?.stop()
    }

    // MARK: - Helpers

    private func build(fix: CLLocation? = nil, savedArrivals: SavedArrivalsStore? = nil) throws {
        try buildApplication(fix: fix, savedArrivals: savedArrivals)
        now = start
        bookmarkLoader = BookmarkDataLoader(application: application, delegate: bookmarkDelegate, autoRefreshes: false)
        departures = SavedRouteDepartures(
            application: application,
            bookmarkLoader: bookmarkLoader,
            networkPathPolicy: policy,
            clock: clock,
            // Weak, not unowned: a load still in flight when its test ends reads
            // the clock once the server answers, after the suite has gone.
            now: { [weak self] in self?.now ?? Date() }
        )
    }

    /// Starts polling and returns once the first load is done.
    private func load() async {
        departures.start()
        await poll(until: { !departures.isLoading })
        await clock.waitForSleepers(count: 1)
    }

    private func content(_ savedRoute: SavedRoute, after minutes: Double = 0) -> SavedRouteContent? {
        departures.content(for: savedRoute, at: start.addingTimeInterval(minutes * 60))
    }

    // MARK: - The row

    @Test func `Each direction shows where it's headed, its nearest stop and its next departure`() async throws {
        try build()
        let route = try save()
        try depart(from: "1_w2", [Town.Departure(direction: "0", minutes: 25.5), Town.Departure(direction: "0", minutes: 10.5)])
        try depart(from: "1_e3", [Town.Departure(routeID: "1_8", direction: "1", minutes: 5.5), Town.Departure(direction: "1", headsign: "Montlake", minutes: 20.5)])

        await load()

        let content = try #require(content(route))
        #expect(content.lines.map(\.headsign) == ["Ballard", "Montlake"])
        #expect(content.lines.map(\.placeText) == ["Pole 1_w2 · 4 min walk", "Pole 1_e3 · 3 min walk"])
        #expect(times(content) == [["10m"], ["20m"]])
        #expect(content.lines.allSatisfy { $0.statusText == nil })
        #expect(content.statusText == nil && content.savedText == nil)
    }

    /// The same data, one minute later: a row must not wait for new departures.
    @Test func `A minute later the same departures show and speak a minute less`() async throws {
        try build()
        let route = try save()
        try departBothWays()
        await load()

        #expect(times(content(route)) == [["10m"], ["20m"]])
        #expect(times(content(route, after: 1)) == [["9m"], ["19m"]])
        #expect(content(route)?.spokenText == "Ballard, Pole 1_w2, 4 min walk, Arrives in 10 min, arrives on time. Montlake, Pole 1_e3, 3 min walk, Arrives in 20 min, arrives on time")
        #expect(content(route, after: 1)?.spokenText == "Ballard, Pole 1_w2, 4 min walk, Arrives in 9 min, arrives on time. Montlake, Pole 1_e3, 3 min walk, Arrives in 19 min, arrives on time")
        // Four minutes on foot, so three minutes away is too late.
        #expect(content(route, after: 6)?.lines.first?.times.map(\.isMissed) == [false])
        #expect(content(route, after: 7)?.lines.first?.times.map(\.isMissed) == [true])
        #expect(content(route, after: 11)?.lines.first?.statusText == "No upcoming departures")
    }

    @Test func `A departure the rider can't reach is marked, and the first they can reach follows`() async throws {
        try build()
        let route = try save()
        try depart(from: "1_w2", [2.5, 3.5, 9.5, 15.5].map { Town.Departure(direction: "0", minutes: $0) })
        try depart(from: "1_e3", [Town.Departure(direction: "1", headsign: "Montlake", minutes: 1.5)])

        await load()

        let lines = try #require(content(route)).lines
        #expect(lines.map { $0.times.map(\.text) } == [["2m", "9m"], ["1m"]])
        #expect(lines.map { $0.times.map(\.isMissed) } == [[true, false], [true]])
        #expect(lines.last?.spokenText.contains(Strings.likelyMissedOnFoot) == true)
        #expect(lines.first?.times.last?.spokenText.contains(Strings.likelyMissedOnFoot) == false)
    }

    /// A trip that turns back early runs the same direction. One that only lets
    /// riders off can't be boarded.
    @Test func `The line names the departure's own headsign and skips a drop-off only one`() async throws {
        try build()
        let route = try save()
        try depart(from: "1_w2", [
            Town.Departure(direction: "0", minutes: 6.5, departureEnabled: false),
            Town.Departure(direction: "0", headsign: "Fremont", minutes: 8.5)
        ])
        try depart(from: "1_e3", [])

        await load()

        let lines = try #require(content(route)).lines
        #expect(lines.map(\.headsign) == ["Fremont", "Montlake"])
        #expect(lines.map { $0.times.map(\.text) } == [["8m"], []])
        #expect(lines.map(\.statusText) == [nil, "No upcoming departures"])
    }

    /// Both directions leave from one pole, and its trips don't say which way they run.
    @Test func `A trip whose direction can't be told is left out without claiming there are none`() async throws {
        try build()
        let route = try save()
        let shared = Town.Pole(id: "1_x", east: 100)
        server.set("route 1_44", .success(try Town.stopsForRoute("1_44", [
            Town.Way(direction: "0", name: "Ballard", poles: [shared, Town.Pole(id: "1_w4", east: -1_500)]),
            Town.Way(direction: "1", name: "Montlake", poles: [shared, Town.Pole(id: "1_e4", east: 900)])
        ])))
        try depart(from: "1_x", [Town.Departure(direction: nil, minutes: 6.5), Town.Departure(direction: "1", headsign: "Montlake", minutes: 8.5)])

        await load()

        let lines = try #require(content(route)).lines
        #expect(lines.map { $0.times.map(\.text) } == [[], ["8m"]])
        #expect(lines.map(\.statusText) == [nil, nil])
        #expect(server.requests == ["route 1_44", "stop 1_x"])
    }

    // MARK: - Loading, failed, offline

    @Test func `The row says it's loading, first the route's stops and then its departures`() async throws {
        try build()
        let route = try save()
        try departBothWays()
        server.hold("route 1_44", "stop 1_w2")

        departures.start()
        await poll(until: { server.waiting == ["route 1_44"] })
        #expect(content(route)?.statusText == "Loading...")
        #expect(content(route)?.lines.isEmpty == true)

        server.answer()
        await poll(until: { server.waiting == ["stop 1_w2"] })
        #expect(content(route)?.statusText == nil)
        #expect(content(route)?.lines.first?.statusText == "Loading...")

        server.answer()
        await clock.waitForSleepers(count: 1)
        #expect(times(content(route)) == [["10m"], ["20m"]])
    }

    @Test func `Times outlive one failed refresh, then give way to the failure, and come back`() async throws {
        try build()
        let route = try save()
        try departBothWays()
        await load()

        server.set("stop 1_w2", .failure(URLError(.badServerResponse)))
        now = start.addingTimeInterval(30)
        await departures.refreshAndWait()
        #expect(departures.lastRefreshFailed)
        #expect(times(content(route)) == [["10m"], ["20m"]])

        now = start.addingTimeInterval(121)
        await departures.refreshAndWait()
        #expect(times(content(route)) == [[], ["20m"]])
        #expect(content(route)?.lines.first?.statusText == "Couldn't load arrival times")

        try departBothWays()
        await departures.refreshAndWait()
        #expect(!departures.lastRefreshFailed)
        #expect(times(content(route)) == [["10m"], ["20m"]])
    }

    enum LastVisit: CaseIterable { case loaded, failed, bookmarked }

    /// Predictions from ten minutes ago aren't live any more, whoever loaded them.
    @Test(arguments: LastVisit.allCases)
    func `Coming back to the list after a while doesn't show the old times`(lastVisit: LastVisit) async throws {
        try build()
        let route = try save()
        try departBothWays()
        if lastVisit == .bookmarked {
            try bookmark("1_w2")
            await bookmarkLoader.loadDataAndWait()
        }
        await load()
        if lastVisit == .failed {
            server.set("stop 1_w2", .failure(URLError(.badServerResponse)))
            await departures.refreshAndWait()
        }
        #expect(times(content(route)) == [["10m"], ["20m"]])
        departures.stop()

        now = start.addingTimeInterval(600)
        server.hold("stop 1_w2", "stop 1_e3")
        departures.start()
        await poll(until: { server.waiting.count == (lastVisit == .bookmarked ? 1 : 2) })

        let westbound = lastVisit == .failed ? "Couldn't load arrival times" : "Loading..."
        #expect(content(route)?.lines.map(\.statusText) == [westbound, "Loading..."])
        departures.stop()
        server.release()
    }

    @Test func `A route whose stops can't be loaded says so, and the next refresh tries again`() async throws {
        try build()
        let route = try save()
        let stops = try Town.stopsForRoute("1_44", Town.route44)
        server.set("route 1_44", .failure(URLError(.notConnectedToInternet)))
        await load()
        #expect(content(route)?.statusText == "Couldn't load arrival times")

        server.set("route 1_44", .success(stops))
        try departBothWays()
        await departures.refreshAndWait()
        #expect(times(content(route)) == [["10m"], ["20m"]])
    }

    /// Saved departures that have left leave only the saved line: "No upcoming
    /// departures" would claim more than saved data can.
    @Test func `Offline shows the saved departures, and never asks for a timetable`() async throws {
        try build(savedArrivals: makeSavedArrivalsStore())
        let route = try save()
        try departBothWays()
        await load()

        for stopID in ["1_w2", "1_e3"] {
            server.set("stop \(stopID)", .failure(URLError(.notConnectedToInternet)))
        }
        await departures.refreshAndWait()

        #expect(times(content(route)) == [["10m"], ["20m"]])
        #expect(content(route)?.savedText?.hasPrefix("Offline, saved") == true)
        #expect(content(route, after: 15)?.lines.map(\.headsign) == ["Montlake"])
        #expect(content(route, after: 25)?.lines.isEmpty == true)
        #expect(content(route, after: 25)?.statusText == nil)
        #expect(content(route, after: 25)?.spokenText.hasPrefix("Offline, saved") == true)
        #expect(!server.requests.contains { $0.hasPrefix("timetable") })
    }

    // MARK: - Where the rider is

    enum BadFix: CaseIterable { case none, coarse, old, denied }

    /// The row stays as it was before it had times, and nothing is asked for.
    @Test(arguments: BadFix.allCases)
    func `Times need a usable location, and go with the permission for one`(badFix: BadFix) async throws {
        switch badFix {
        case .none: try build(fix: Town.location(east: 0, at: start, accuracy: -1))
        case .coarse: try build(fix: Town.location(east: 0, at: start.addingTimeInterval(-61), accuracy: 3_000))
        case .old: try build(fix: Town.location(east: 0, at: start.addingTimeInterval(-301)))
        case .denied:
            try build()
            try setPermission(.denied)
        }
        let route = try save()
        try departBothWays()

        await load()

        #expect(server.requests == [])
        #expect(content(route) == nil)

        try setPermission(.authorizedWhenInUse)
        try move(to: Town.location(east: 0, at: start))
        departures.locationChanged()
        await poll(until: { times(content(route)) == [["10m"], ["20m"]] })
        await clock.waitForSleepers(count: 1)

        try setPermission(.denied)
        departures.locationChanged()
        #expect(content(route) == nil)
        server.forgetRequests()
        await departures.refreshAndWait()
        #expect(server.requests == [])
    }

    @Test func `Losing the permission during a refresh clears the rows at once and ends it`() async throws {
        try build()
        try saveRoutes(5)
        await load()
        let route = try #require(application.savedRoutes.routes.first)
        #expect(times(content(route)) == [["10m"], ["10m"]])

        for n in 1...5 { server.hold("stop 1_w_\(n)", "stop 1_e_\(n)") }
        let refresh = Task { await departures.refreshAndWait() }
        await poll(until: { server.waiting.count == 4 })
        server.forgetRequests()
        try setPermission(.denied)
        departures.locationChanged()
        #expect(content(route) == nil)

        server.release()
        await refresh.value
        #expect(server.requests == [])

        try setPermission(.authorizedWhenInUse)
        try move(to: Town.location(east: 0, at: start))
        departures.locationChanged()
        await poll(until: { times(content(route)) == [["10m"], ["10m"]] })
        await clock.waitForSleepers(count: 1)
    }

    /// Fixes arrive every second, and only a refresh acts on them. One that's
    /// over two minutes newer means the rider was away from the app.
    @Test func `A new fix asks for nothing, unless the one in use is old`() async throws {
        try build()
        try save()
        try departBothWays()
        await load()
        server.forgetRequests()

        try move(to: Town.location(east: -600, at: start.addingTimeInterval(100)))
        departures.locationChanged()
        await clock.waitForSleepers(count: 1)
        #expect(server.requests == [])

        now = start.addingTimeInterval(125)
        try move(to: Town.location(east: -600, at: now))
        departures.locationChanged()
        await poll(until: { Set(server.requests) == ["stop 1_w3", "stop 1_e2"] })
    }

    /// Until a stop answers, nothing may stand beside its name: not the last
    /// stop's times, and on the way back not its own from the first visit.
    @Test func `Moving to another stop drops the old stop's times at once`() async throws {
        try build()
        let route = try save()
        try departBothWays()
        await load()
        #expect(times(content(route)).first == ["10m"])

        server.hold("stop 1_w2", "stop 1_w3")
        func visit(east: Double, seconds: Double, stopID: StopID) async throws {
            try move(to: Town.location(east: east, at: start.addingTimeInterval(seconds)))
            now = start.addingTimeInterval(seconds)
            let refresh = Task { await departures.refreshAndWait() }
            await poll(until: { server.waiting == ["stop \(stopID)"] })

            let line = try #require(content(route)?.lines.first)
            #expect(line.stopName == "Pole \(stopID)")
            #expect(line.times.isEmpty)
            #expect(line.statusText == "Loading...")

            server.answer(with: try Town.arrivals(at: stopID, [Town.Departure(direction: "0", minutes: 15.5)], start: start))
            await refresh.value
            #expect(content(route)?.lines.first?.times.map(\.text) == ["15m"])
        }
        try await visit(east: -600, seconds: 20, stopID: "1_w3")
        try await visit(east: 0, seconds: 40, stopID: "1_w2")
    }

    // MARK: - Requests

    /// Each route has its own two stops, and route `n` is `n` meters further off.
    private func saveRoutes(_ count: Int) throws {
        for n in 1...count {
            let id = "1_r\(n)"
            let ways = [
                Town.Way(direction: "0", name: "West", poles: [Town.Pole(id: "1_w_\(n)", east: Double(100 + n)), Town.Pole(id: "1_wz\(n)", east: -5_000)]),
                Town.Way(direction: "1", name: "East", poles: [Town.Pole(id: "1_e_\(n)", east: Double(100 + n)), Town.Pole(id: "1_ez\(n)", east: 5_000)])
            ]
            server.set("route \(id)", .success(try Town.stopsForRoute(id, ways)))
            try depart(from: "1_w_\(n)", [Town.Departure(routeID: id, direction: "0", minutes: 10.5)])
            try depart(from: "1_e_\(n)", [Town.Departure(routeID: id, direction: "1", minutes: 10.5)])
            try save(id)
        }
    }

    /// Two stops a route, never more than 16. Where a route stops is asked once.
    @Test(arguments: [(1, 2), (5, 10), (15, 16)])
    func `A refresh asks about two stops a route, up to 16`(routes: Int, stops: Int) async throws {
        try build()
        try saveRoutes(routes)

        await load()
        #expect(server.requests.filter { $0.hasPrefix("route") }.count == routes)
        #expect(server.requests.filter { $0.hasPrefix("stop") }.count == stops)

        server.forgetRequests()
        await departures.refreshAndWait()
        let nearest = (1...(stops / 2)).flatMap { ["stop 1_w_\($0)", "stop 1_e_\($0)"] }
        #expect(server.requests.sorted() == nearest.sorted())
        #expect(application.savedRoutes.routes.filter { times(content($0)) == [["10m"], ["10m"]] }.count == stops / 2)
        #expect(application.savedRoutes.routes.filter { content($0) == nil }.count == routes - stops / 2)
    }

    /// Starts a first load that knows every route's stops except the nearest's.
    private func startWithoutNearest(count: Int) async throws -> (nearest: SavedRoute, others: [SavedRoute]) {
        try build(fix: Town.location(east: 300, at: start))
        try saveRoutes(count - 1)
        let others = application.savedRoutes.routes
        let nearest = try save()
        try departBothWays()
        try bookmark("1_w2")
        await bookmarkLoader.loadDataAndWait()

        server.hold("route 1_44")
        departures.start()
        await poll(until: { application.savedRoutes.stopsForRoutes.count == count - 1 })
        return (nearest, others)
    }

    private func areLoaded(_ routes: [SavedRoute]) -> Bool {
        routes.allSatisfy { times(content($0)) == [["10m"], ["10m"]] }
    }

    /// Eight routes fit in the limit, so none waits for another. With nine, who
    /// gets left out is only known once the last one's stops are.
    @Test(arguments: [8, 9])
    func `The nearest route gets its times on the first load, even when it answers last`(count: Int) async throws {
        let (nearest, others) = try await startWithoutNearest(count: count)
        if count == 8 {
            await poll(until: { areLoaded(others) })
        } else {
            await poll(until: { others.allSatisfy { content($0)?.statusText == "Loading..." } })
        }

        server.answer()
        await poll(until: { !departures.isLoading })
        #expect(times(content(nearest)) == [["10m"], ["20m"]])
        #expect(others.filter { content($0) == nil }.map(\.route.id) == (count == 9 ? ["1_r1"] : []))
        #expect(server.requests.filter { $0.hasPrefix("stop") }.count == 16)
    }

    /// It takes its place by distance on the refresh after it answers.
    @Test func `One route of nine that doesn't answer keeps the others waiting for three seconds`() async throws {
        let (nearest, others) = try await startWithoutNearest(count: 9)
        await clock.waitForSleepers(count: 1)
        clock.advance(bySeconds: 3)
        await poll(until: { areLoaded(others) })
        #expect(content(nearest)?.statusText == "Loading...")

        server.answer()
        await poll(until: { !departures.isLoading })
        #expect(areLoaded(others) && content(nearest) == nil)
        await departures.refreshAndWait()
        #expect(times(content(nearest)) == [["10m"], ["20m"]])
    }

    @Test func `At most four requests run at once`() async throws {
        try build()
        try saveRoutes(5)
        await load()
        let stops = (1...5).flatMap { ["stop 1_w_\($0)", "stop 1_e_\($0)"] }
        for stop in stops { server.hold(stop) }

        let refresh = Task { await departures.refreshAndWait() }
        for answered in 0..<stops.count {
            let expected = min(4, stops.count - answered)
            await poll(until: { server.waiting.count == expected })
            for _ in 0..<20 { await Task.yield() }
            #expect(server.waiting.count == expected)
            server.answer()
        }
        await refresh.value
    }

    /// The routes that waited for the nearest one ask for their times while it
    /// still hasn't answered.
    @Test func `A route that doesn't answer counts as one of the four requests`() async throws {
        let (_, others) = try await startWithoutNearest(count: 9)
        for n in 1...8 { server.hold("stop 1_w_\(n)", "stop 1_e_\(n)") }
        await clock.waitForSleepers(count: 1)
        clock.advance(bySeconds: 3)

        await poll(until: { server.waiting.count >= 4 })
        for _ in 0..<20 { await Task.yield() }
        #expect(server.waiting.count == 4)

        server.release()
        await poll(until: { !departures.isLoading })
        #expect(areLoaded(others))
    }

    @Test func `Stopping while routes wait for the nearest one doesn't leave them loading`() async throws {
        let (_, others) = try await startWithoutNearest(count: 9)
        await poll(until: { others.allSatisfy { content($0)?.statusText == "Loading..." } })

        departures.stop()
        #expect(others.allSatisfy { content($0) == nil })

        server.release()
        for _ in 0..<20 { await Task.yield() }
        #expect(others.allSatisfy { content($0) == nil })
        // The bookmark's own.
        #expect(server.requests.filter { $0.hasPrefix("stop") } == ["stop 1_w2"])
    }

    @Test func `Two routes at one stop share its request`() async throws {
        try build()
        let route44 = try save()
        let route43 = try save("1_43")
        server.set("route 1_43", .success(try Town.stopsForRoute("1_43", [Town.route44[0]])))
        try departBothWays()
        try depart(from: "1_w2", [Town.Departure(direction: "0", minutes: 10.5), Town.Departure(routeID: "1_43", direction: "0", headsign: "Downtown", minutes: 12.5)])

        await load()

        #expect(server.requests.filter { $0.hasPrefix("stop") }.sorted() == ["stop 1_e3", "stop 1_w2"])
        #expect(times(content(route44)) == [["10m"], ["20m"]])
        #expect(times(content(route43)) == [["12m"]])
    }

    // MARK: - Polling

    /// Cellular counts as normal, as it does for the phone's other lists of
    /// departures. Only Low Data Mode doubles the wait.
    @Test(arguments: [
        (NetworkPathConstraints(isExpensive: false), 30.0), (NetworkPathConstraints(isExpensive: true), 30.0), (NetworkPathConstraints(isConstrained: true), 60.0)
    ])
    func `Refreshes come every 30 seconds, and every 60 in Low Data Mode`(constraints: NetworkPathConstraints, seconds: Double) async throws {
        try build()
        policy.updateConstraints(constraints)
        try save()
        try departBothWays()
        await load()
        server.forgetRequests()

        clock.advance(bySeconds: seconds - 1)
        for _ in 0..<20 { await Task.yield() }
        #expect(server.requests == [])

        clock.advance(bySeconds: 1)
        await poll(until: { server.requests.count == 2 })
        await clock.waitForSleepers(count: 1)
    }
}

/// The saved routes' departures as part of a Bookmarks list: what they share
/// with its bookmarks, and when they stop.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
final class SavedRouteListTests: SavedRouteTestCase {

    private var viewModel: BookmarksViewModel!

    private func build() throws -> SavedRoute {
        try buildApplication()
        try departBothWays()
        viewModel = BookmarksViewModel(application: application, clock: clock)
        return try save()
    }

    private func shownTimes(_ route: SavedRoute) -> [[String]] {
        times(viewModel.savedRouteDepartures.content(for: route, at: start))
    }

    private func stopRequests() -> [String] {
        server.requests.filter { $0.hasPrefix("stop") }.sorted()
    }

    /// The westbound stop is bookmarked, so the bookmark's own refresh is the
    /// only one that asks about it.
    @Test func `A bookmarked stop isn't asked about twice, and a refresh waits for both`() async throws {
        let route = try build()
        try bookmark("1_w2")

        viewModel.start()
        await poll(until: { shownTimes(route) == [["10m"], ["20m"]] })
        #expect(stopRequests() == ["stop 1_e3", "stop 1_w2"])

        // The bookmark's new departures reach the route's row too.
        try depart(from: "1_w2", [Town.Departure(direction: "0", minutes: 11.5)])
        server.forgetRequests()
        await viewModel.refreshAndWait()
        #expect(stopRequests() == ["stop 1_e3", "stop 1_w2"])
        #expect(shownTimes(route) == [["11m"], ["20m"]])
        #expect(!viewModel.lastRefreshHadError)

        server.set("stop 1_e3", .failure(URLError(.badServerResponse)))
        await viewModel.refreshAndWait()
        #expect(viewModel.lastRefreshHadError)
    }

    enum Retirement: CaseIterable { case listClosed, sectionCollapsed, regionChanged }

    /// The server answers a retired load twice: with nothing after it, and later
    /// than the load that replaced it.
    @Test(arguments: Retirement.allCases)
    func `A load that was retired can't write its result later`(retirement: Retirement) async throws {
        let route = try build()
        func setShown(_ isShown: Bool) {
            switch retirement {
            case .listClosed: isShown ? viewModel.start() : viewModel.deactivate()
            case .sectionCollapsed: viewModel.toggleSectionCollapsed(BookmarksViewModel.savedRoutesSectionID)
            case .regionChanged: application.regionsService.currentRegion = isShown ? Fixtures.pugetSoundRegion : Fixtures.tampaRegion
            }
        }
        func answer(at index: Int, minutes: Double) async throws {
            server.answer(at: index, with: try Town.arrivals(at: "1_w2", [Town.Departure(direction: "0", minutes: minutes)], start: start))
            for _ in 0..<50 { await Task.yield() }
        }
        server.hold("stop 1_w2")
        viewModel.start()
        await poll(until: { server.waiting.count == 1 })
        setShown(false)
        setShown(true)
        await poll(until: { server.waiting.count == 2 })

        setShown(false)
        try await answer(at: 1, minutes: 5.5)
        #expect((shownTimes(route).first ?? []).isEmpty)

        setShown(true)
        await poll(until: { server.waiting.count == 2 })
        try await answer(at: 1, minutes: 9.5)
        await poll(until: { shownTimes(route).first == ["9m"] })
        try await answer(at: 0, minutes: 5.5)
        #expect(shownTimes(route).first == ["9m"])
    }

    /// A cancelled request ends in an error too, but nothing failed.
    @Test func `A load cut short by a refresh doesn't say it failed`() async throws {
        let route = try build()
        server.hold("stop 1_w2")
        viewModel.start()
        await poll(until: { server.waiting.count == 1 })
        let refresh = Task { await viewModel.refreshAndWait() }
        await poll(until: { server.waiting.count == 2 })

        server.set("stop 1_w2", .failure(URLError(.cancelled)))
        server.answer()
        for _ in 0..<50 { await Task.yield() }
        #expect(viewModel.savedRouteDepartures.content(for: route, at: start)?.lines.first?.statusText == "Loading...")

        try departBothWays()
        server.answer()
        await refresh.value
        #expect(shownTimes(route) == [["10m"], ["20m"]])
        #expect(!viewModel.lastRefreshHadError)
    }

    @Test func `Collapsing the Routes section stops its polling, and expanding it loads at once`() async throws {
        _ = try build()
        viewModel.start()
        await clock.waitForSleepers(count: 1)

        viewModel.toggleSectionCollapsed(BookmarksViewModel.savedRoutesSectionID)
        await clock.waitForSleepers(count: 0)
        server.forgetRequests()
        await viewModel.refreshAndWait()
        #expect(server.requests == [])

        viewModel.toggleSectionCollapsed(BookmarksViewModel.savedRoutesSectionID)
        await clock.waitForSleepers(count: 1)
        #expect(stopRequests() == ["stop 1_e3", "stop 1_w2"])
    }

    /// Nothing tells the list to stop here: it's only let go.
    @Test func `Nothing keeps polling once the list is gone`() async throws {
        _ = try build()
        viewModel.start()
        await clock.waitForSleepers(count: 1)
        server.forgetRequests()

        weak var departures = viewModel.savedRouteDepartures
        viewModel = nil
        await clock.waitForSleepers(count: 0)
        clock.advance(bySeconds: 300)
        for _ in 0..<50 { await Task.yield() }

        #expect(departures == nil)
        #expect(server.requests == [])
    }
}
