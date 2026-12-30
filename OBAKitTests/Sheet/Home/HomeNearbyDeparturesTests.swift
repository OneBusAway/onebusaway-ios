//
//  HomeNearbyDeparturesTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// The home sheet's Nearby section lists departures rather than stop names:
/// what leaves, where to, and when.
@Suite(.serialized)
@MainActor
struct HomeNearbyDeparturesTests {

    private func stops() throws -> [Stop] {
        Array(try Fixtures.loadSomeStops().prefix(3))
    }

    private func upcoming() throws -> [ArrivalDeparture] {
        try StopArrivalsFixture.upcoming().arrivalsAndDepartures
    }

    // MARK: - Rows

    @Test func `A stop whose arrivals have not loaded shows as a stop`() throws {
        let stops = try stops()

        let rows = HomeNearbyDepartures.rows(stops: stops, arrivals: [:], excluding: [])

        #expect(rows == stops.map { .stop($0) })
    }

    @Test func `A loaded stop lists its soonest departure per route and headsign`() throws {
        let stop = try #require(try stops().first)
        let departures = try upcoming()

        let rows = HomeNearbyDepartures.rows(
            stops: [stop],
            arrivals: [stop.id: departures],
            excluding: [],
            limit: 100,
            perStopLimit: 100
        )

        let listed = rows.compactMap(\.departure)
        #expect(listed.count == rows.count)
        #expect(!listed.isEmpty)
        // One per route and headsign.
        let keys = listed.map { TripBookmarkKey(arrivalDeparture: $0.arrivalDeparture) }
        #expect(Set(keys).count == keys.count)
        #expect(Set(keys) == Set(departures.map(TripBookmarkKey.init(arrivalDeparture:))))
        // Each is its key's soonest, and they run soonest first.
        for row in listed {
            let key = TripBookmarkKey(arrivalDeparture: row.arrivalDeparture)
            let soonest = departures
                .filter { TripBookmarkKey(arrivalDeparture: $0) == key }
                .map(\.arrivalDepartureDate)
                .min()
            #expect(row.arrivalDeparture.arrivalDepartureDate == soonest)
        }
        let dates = listed.map(\.arrivalDeparture.arrivalDepartureDate)
        #expect(dates == dates.sorted())
        #expect(listed.allSatisfy { $0.stop.id == stop.id })
    }

    /// A departed bus is no answer to "what leaves near me now".
    @Test func `Past departures are left out`() throws {
        let stop = try #require(try stops().first)
        // The fixture as recorded: every time in it is years ago.
        let past = try StopArrivalsFixture.load().arrivalsAndDepartures
        #expect(!past.isEmpty)

        let rows = HomeNearbyDepartures.rows(stops: [stop], arrivals: [stop.id: past], excluding: [])

        #expect(rows == [.stop(stop)])
    }

    /// The Bookmarks cards above already show these.
    @Test func `A departure a bookmark card shows is not listed again`() throws {
        let stop = try #require(try stops().first)
        let departures = try upcoming()
        let bookmarked = TripBookmarkKey(arrivalDeparture: try #require(departures.first))

        let rows = HomeNearbyDepartures.rows(
            stops: [stop],
            arrivals: [stop.id: departures],
            excluding: [bookmarked],
            limit: 100,
            perStopLimit: 100
        )

        let keys = rows.compactMap(\.departure).map { TripBookmarkKey(arrivalDeparture: $0.arrivalDeparture) }
        #expect(!keys.contains(bookmarked))
    }

    /// Late at night, or everything bookmarked: the section still leads somewhere.
    @Test func `With no departures to list, loaded stops show as stops`() throws {
        let stops = try stops()
        let arrivals = Dictionary(uniqueKeysWithValues: stops.map { ($0.id, [ArrivalDeparture]()) })

        let rows = HomeNearbyDepartures.rows(stops: stops, arrivals: arrivals, excluding: [])

        #expect(rows == stops.map { .stop($0) })
    }

    @Test func `One stop cannot fill the section`() throws {
        let stops = try stops()
        let departures = try upcoming()
        let arrivals = Dictionary(uniqueKeysWithValues: stops.map { ($0.id, departures) })

        let rows = HomeNearbyDepartures.rows(stops: stops, arrivals: arrivals, excluding: [], limit: 4, perStopLimit: 2)

        #expect(rows.count == 4)
        #expect(rows.compactMap(\.departure).map(\.stop.id).sorted() == [stops[0].id, stops[0].id, stops[1].id, stops[1].id].sorted())
    }

    /// Sorted by stop, a later bus at the nearest stop was listed over a sooner
    /// one at the next, and the rows reshuffled as the map's center moved.
    @Test func `Departures are listed soonest first, whatever the stops' order`() throws {
        let stops = try stops()
        let departures = try upcoming()
        let arrivals = [stops[0].id: Array(departures.suffix(3)), stops[1].id: Array(departures.prefix(3))]

        let rows = HomeNearbyDepartures.rows(stops: Array(stops.prefix(2)), arrivals: arrivals, excluding: [], limit: 4, perStopLimit: 2)
        let reversed = HomeNearbyDepartures.rows(stops: Array(stops.prefix(2)).reversed(), arrivals: arrivals, excluding: [], limit: 4, perStopLimit: 2)

        let dates = rows.compactMap(\.departure).map(\.arrivalDeparture.arrivalDepartureDate)
        #expect(!dates.isEmpty)
        #expect(dates == dates.sorted())
        #expect(rows == reversed)
    }

    @Test func `Unloaded stops follow the departures`() throws {
        let stops = try stops()
        let rows = HomeNearbyDepartures.rows(stops: stops, arrivals: [stops[1].id: try upcoming()], excluding: [], limit: 4, perStopLimit: 2)

        #expect(rows.count == 4)
        #expect(rows.prefix(2).allSatisfy { $0.departure != nil })
        #expect(Array(rows.suffix(2)) == [.stop(stops[0]), .stop(stops[2])])
    }

    @Test func `Rows have distinct identities`() throws {
        let stops = try stops()
        let departures = try upcoming()

        let rows = HomeNearbyDepartures.rows(
            stops: stops,
            arrivals: [stops[0].id: departures, stops[1].id: departures],
            excluding: [],
            limit: 100,
            perStopLimit: 100
        )

        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    // MARK: - Loading

    private final class FetchLog {
        var stopIDs: [StopID] = []
    }

    private func makeModel(
        log: FetchLog,
        departures: [ArrivalDeparture],
        failing: Bool = false
    ) -> HomeNearbyDeparturesSectionModel {
        HomeNearbyDeparturesSectionModel(
            fetch: { stopID in
                log.stopIDs.append(stopID)
                if failing { throw URLError(.notConnectedToInternet) }
                return departures
            },
            excludedKeys: { [] }
        )
    }

    /// Through the loader the bookmarks use, skipping the URL cache while
    /// vehicle estimation is on.
    @Test func `A stop's arrivals are fetched with the realtime cache policy`() async throws {
        let suiteName = "HomeNearbyDeparturesTests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let dataLoader = MockDataLoader(testName: "HomeNearbyDeparturesTests")
        dataLoader.mock(data: Fixtures.loadData(file: "arrivals-and-departures-for-stop-1_75414.json")) { request in
            request.url?.path.contains("/api/where/arrivals-and-departures-for-stop/1_75414") ?? false
        }
        let configuration = APIServiceConfiguration(baseURL: try #require(URL(string: "https://www.example.com")), apiKey: "test", uuid: "test", appVersion: "1", regionIdentifier: 1)
        let service = RESTAPIService(configuration, dataLoader: dataLoader)

        for estimatesVehicles in [false, true] {
            userDefaults.set(estimatesVehicles, forKey: FeatureFlags.estimatesVehiclePositionsKey)
            let arrivals = try await HomeNearbyDeparturesSectionModel.fetchArrivals(stopID: "1_75414", using: service, userDefaults: userDefaults)
            #expect(arrivals.isEmpty == false)
        }

        #expect(dataLoader.recordedRequests.map(\.cachePolicy) == [.useProtocolCachePolicy, .reloadIgnoringLocalCacheData])
    }

    @Test func `Fetches the nearest stops only, and only while visible`() async throws {
        let all = Array(try Fixtures.loadSomeStops().prefix(6))
        let log = FetchLog()
        let model = makeModel(log: log, departures: try upcoming())
        model.stops = all

        // Hidden: the collapsed sheet, another tab, or a sheet stacked over it.
        #expect(model.loadIfNeeded() == nil)
        #expect(model.loadTask == nil)
        #expect(log.stopIDs.isEmpty)
        #expect(model.rows == all.prefix(HomeNearbyDepartures.stopLimit).map { .stop($0) })

        model.isVisible = true
        await model.loadTask?.value

        #expect(log.stopIDs.sorted() == all.prefix(HomeNearbyDepartures.stopLimit).map(\.id).sorted())
        #expect(model.rows.contains { $0.departure != nil })
    }

    @Test func `A second load inside the staleness window fetches nothing`() async throws {
        let stops = try stops()
        let log = FetchLog()
        let model = makeModel(log: log, departures: try upcoming())
        model.stops = stops
        model.isVisible = true
        await model.loadTask?.value
        let start = Date()
        let fetched = log.stopIDs.count
        #expect(fetched == stops.count)

        #expect(model.loadIfNeeded(now: start.addingTimeInterval(10)) == nil)
        #expect(log.stopIDs.count == fetched)

        await model.loadIfNeeded(now: start.addingTimeInterval(31))?.value
        #expect(log.stopIDs.count == fetched * 2)
    }

    /// The sheet moving the map's center reorders the nearest stops by distance;
    /// with the same stops, the rows stay put.
    @Test func `The same stops in a new order leave the rows alone`() async throws {
        let stops = try stops()
        let model = makeModel(log: FetchLog(), departures: try upcoming())
        model.stops = stops
        model.isVisible = true
        await model.loadTask?.value
        let before = model.rows

        model.stops = stops.reversed()

        #expect(model.rows == before)
    }

    /// Each poll rebuilds the rows from the same arrivals, which count from now
    /// whenever they're asked, so a row has to remember the minutes it showed.
    @Test func `The rows change once a countdown has moved`() async throws {
        let model = makeModel(log: FetchLog(), departures: try upcoming())
        model.stops = Array(try stops().prefix(1))
        model.isVisible = true
        await model.loadTask?.value
        let now = Date()
        model.rebuildRows(now: now)
        let shown = model.rows.map(\.id)
        try #require(model.rows.contains { $0.departure != nil })
        let changes = ObservedChangeCounter { _ = model.rows }

        model.rebuildRows(now: now)
        #expect(changes.count == 0)

        model.rebuildRows(now: now.addingTimeInterval(60))
        #expect(changes.count == 1)
        #expect(model.rows.map(\.id) == shown)
    }

    /// Panning the map brings new stops in; the ones already loaded are kept.
    @Test func `Only a newly nearby stop is fetched`() async throws {
        let all = Array(try Fixtures.loadSomeStops().prefix(4))
        let log = FetchLog()
        let model = makeModel(log: log, departures: try upcoming())
        model.stops = Array(all.prefix(3))
        model.isVisible = true
        await model.loadTask?.value
        log.stopIDs.removeAll()

        model.stops = [all[3], all[0], all[1]]
        await model.loadTask?.value

        #expect(log.stopIDs == [all[3].id])
    }

    /// A failed fetch is not "no departures": the stop stays a plain stop row
    /// and is tried again on the next activation.
    @Test func `A failed fetch is retried rather than held as fresh`() async throws {
        let stops = Array(try stops().prefix(1))
        let log = FetchLog()
        let model = makeModel(log: log, departures: [], failing: true)
        model.stops = stops
        model.isVisible = true
        await model.loadTask?.value

        #expect(model.rows == stops.map { .stop($0) })
        await model.loadIfNeeded()?.value
        #expect(log.stopIDs.count == 2)
    }

    /// Offline, the rows would otherwise count old predictions down as live.
    @Test func `Arrivals that can't be refreshed are dropped once they're old`() async throws {
        let stops = Array(try stops().prefix(1))
        let departures = try upcoming()
        var failing = false
        let model = HomeNearbyDeparturesSectionModel(
            fetch: { _ in
                if failing { throw URLError(.notConnectedToInternet) }
                return departures
            },
            excludedKeys: { [] }
        )
        model.stops = stops
        model.isVisible = true
        await model.loadTask?.value
        let loaded = model.rows
        #expect(loaded.contains { $0.departure != nil })

        failing = true
        // Stale, but not yet old: kept.
        await model.loadIfNeeded(now: Date().addingTimeInterval(60))?.value
        #expect(model.rows == loaded)

        await model.loadIfNeeded(now: Date().addingTimeInterval(HomeNearbyDeparturesSectionModel.dropAfter + 5))?.value
        #expect(model.rows == stops.map { .stop($0) })
    }

    // MARK: - Extended Row Equality & Boundary Invariants

    @Test func `Rebuilding rows with newly excluded bookmarks updates row presentation`() async throws {
        let stop = try #require(try stops().first)
        let departures = try upcoming()
        let firstKey = TripBookmarkKey(arrivalDeparture: try #require(departures.first))

        var excluded: Set<TripBookmarkKey> = []
        let model = HomeNearbyDeparturesSectionModel(
            fetch: { _ in departures },
            excludedKeys: { excluded }
        )
        model.stops = [stop]
        model.isVisible = true
        await model.loadTask?.value

        let initialKeys = model.rows.compactMap(\.departure).map { TripBookmarkKey(arrivalDeparture: $0.arrivalDeparture) }
        #expect(initialKeys.contains(firstKey))

        excluded = [firstKey]
        model.rebuildRows()

        let updatedKeys = model.rows.compactMap(\.departure).map { TripBookmarkKey(arrivalDeparture: $0.arrivalDeparture) }
        #expect(!updatedKeys.contains(firstKey))
    }

    @Test func `Empty stops array results in empty rows`() throws {
        let rows = HomeNearbyDepartures.rows(stops: [], arrivals: [:], excluding: [])
        #expect(rows.isEmpty)
    }
}
