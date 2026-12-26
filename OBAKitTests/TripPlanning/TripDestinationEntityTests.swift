//
//  TripDestinationEntityTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import Synchronization
import Testing
@testable import OBAKit
@testable import OBAKitCore

/// Answers place searches from a fixed list, and records what it was asked.
nonisolated private final class FakePlaceSearch: TripPlaceSearching {
    let places: [TripPlace]
    let failure: (any Error)?
    let queries = Mutex<[String]>([])

    init(places: [TripPlace] = [], failure: (any Error)? = nil) {
        self.places = places
        self.failure = failure
    }

    func places(matching query: String, near searchRegion: MKCoordinateRegion) async throws -> [TripPlace] {
        queries.withLock { $0.append(query) }
        if let failure {
            throw failure
        }
        return places
    }
}

/// Plan Trip's destinations: their ids, which saved shortcuts keep, what the
/// picker offers, and what search finds.
@Suite(.serialized)
final class TripDestinationEntityTests: OBATestCase {

    /// Puget Sound, as the fixtures and `buildApplication` know it.
    private static let regionID = 1

    private static let pikePlace = TripPlace(name: "Pike Place Market", address: "85 Pike St, Seattle, WA", latitude: 47.609_421, longitude: -122.342_19)
    private static let portland = TripPlace(name: "Pioneer Courthouse Square", address: "Portland, OR", latitude: 45.518_9, longitude: -122.679_3)

    private func makeStop(id: StopID, name: String, code: String = "", regionID: Int = TripDestinationEntityTests.regionID) -> Stop {
        Stop(id: id, name: name, code: code, location: CLLocation(latitude: 47.6097, longitude: -122.3422), regionIdentifier: regionID)
    }

    private func makeTripBookmark(name: String, stop: Stop) throws -> Bookmark {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(type: StopArrivals.self, fileName: "arrivals-and-departures-for-stop-1_10914.json")
        let arrivalDeparture = try #require(stopArrivals.arrivalsAndDepartures.first)
        let bookmark = Bookmark(name: name, regionIdentifier: stop.regionIdentifier ?? Self.regionID, arrivalDeparture: arrivalDeparture, stop: stop)
        try #require(bookmark.isTripBookmark)
        return bookmark
    }

    private func makeQuery(_ search: FakePlaceSearch = FakePlaceSearch(), region: Region? = Fixtures.pugetSoundRegion) -> TripDestinationEntityQuery {
        userDefaults.set(Self.regionID, forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)
        ResolvedRegionStore(userDefaults: userDefaults).write(region)
        let suite = userDefaultsSuiteName
        return TripDestinationEntityQuery(userDefaultsProvider: { UserDefaults(suiteName: suite) }, placeSearch: search)
    }

    // MARK: - Ids

    /// Saved shortcuts keep only the id, so a place has to come back whole
    /// from it, whatever its name holds.
    @Test(arguments: [
        TripDestination.place(regionID: 1, name: "Pike Place Market", coordinate: .init(latitude: 47.609421, longitude: -122.34219)),
        TripDestination.place(regionID: -42, name: "Café_Ümlaut, 1st & Pine 50%", coordinate: .init(latitude: -33.8688, longitude: 151.2093)),
        TripDestination.place(regionID: 7, name: "東京駅", coordinate: .init(latitude: 35.681236, longitude: 139.767125))
    ])
    func `A place comes back whole from its id`(place: TripDestination) {
        let id = TripDestinationMapping.identifier(for: place)

        #expect(TripDestinationMapping.place(fromIdentifier: id) == place)
        let entities = TripDestinationMapping.entities(forIdentifiers: [id], bookmarks: [], recentStops: [])
        #expect(entities.map(\.destination) == [place])
    }

    @Test func `A stop comes back from its id, titled with its bookmark`() {
        let stop = makeStop(id: "1_75403", name: "3rd Ave & Pine St", code: "75403")
        let bookmark = Bookmark(name: "Home", regionIdentifier: Self.regionID, stop: stop)
        let suggested = TripDestinationMapping.suggested(bookmarks: [bookmark], recentStops: [], regionID: Self.regionID)

        let resolved = TripDestinationMapping.entities(forIdentifiers: suggested.map(\.id), bookmarks: [bookmark], recentStops: [])

        #expect(suggested.map(\.id) == ["stop_region_1_stop_1_75403"])
        #expect(resolved.map(\.id) == suggested.map(\.id))
        #expect(resolved.map(\.destination) == suggested.map(\.destination))
        #expect(resolved.map(\.title) == ["Home"])
    }

    /// The app keeps no copy of it, so `Application` looks it up.
    @Test func `A stop the app has no copy of resolves without a name or coordinate`() {
        let resolved = TripDestinationMapping.entities(forIdentifiers: ["stop_region_1_stop_1_999"], bookmarks: [], recentStops: [])

        #expect(resolved.map(\.destination) == [.stop(regionID: 1, stopID: "1_999", name: nil, coordinate: nil)])
        #expect(resolved.map(\.title) == ["Stop 1_999"])
    }

    @Test func `An id that names neither a stop nor a place is dropped`() {
        let ids = [
            "nonsense",
            "stop_garbage",
            "place_1_abc_-122.3_Name",
            "place_1_47.6_-122.3_",
            "place_1_95.0_0.0_North%20of%20the%20pole",
            "place_x_47.6_-122.3_Name",
            "place_1_47.6"
        ]

        #expect(TripDestinationMapping.entities(forIdentifiers: ids, bookmarks: [], recentStops: []).isEmpty)
    }

    // MARK: - Suggestions

    @Test func `Suggestions list bookmarked stops, then recent ones, once each, from the current region only`() throws {
        let home = makeStop(id: "1_1", name: "Home Stop")
        let tripStop = makeStop(id: "1_2", name: "Trip Stop")
        let recent = makeStop(id: "1_3", name: "Recent Stop")
        let elsewhere = makeStop(id: "2_1", name: "Elsewhere", regionID: 2)
        let bookmarks = [
            Bookmark(name: "Home", regionIdentifier: Self.regionID, stop: home),
            try makeTripBookmark(name: "Route 44 to Ballard", stop: tripStop),
            Bookmark(name: "Away", regionIdentifier: 2, stop: elsewhere)
        ]

        let suggested = TripDestinationMapping.suggested(bookmarks: bookmarks, recentStops: [recent, home, elsewhere], regionID: Self.regionID)

        #expect(suggested.map(\.id) == ["stop_region_1_stop_1_1", "stop_region_1_stop_1_2", "stop_region_1_stop_1_3"])
        // A trip bookmark's name is a route's, so its stop goes by the stop's name.
        #expect(suggested.map(\.title) == ["Home", "Trip Stop", "Recent Stop"])
        #expect(suggested.first?.subtitle == "Home Stop")
    }

    @Test func `With no current region, nothing is suggested`() {
        let stop = makeStop(id: "1_1", name: "Home Stop")

        #expect(TripDestinationMapping.suggested(bookmarks: [Bookmark(name: "Home", regionIdentifier: 1, stop: stop)], recentStops: [stop], regionID: nil).isEmpty)
    }

    /// The trip bookmark comes first in the store, but the rider named the
    /// stop with the other one.
    @Test func `A stop with a stop bookmark and a trip bookmark is titled with the stop bookmark`() throws {
        let stop = makeStop(id: "1_1", name: "Pine St")
        let bookmarks = [
            try makeTripBookmark(name: "Route 44 to Ballard", stop: stop),
            Bookmark(name: "Work", regionIdentifier: Self.regionID, stop: stop)
        ]

        let suggested = TripDestinationMapping.suggested(bookmarks: bookmarks, recentStops: [], regionID: Self.regionID)

        #expect(suggested.map(\.title) == ["Work"])
    }

    /// The planner shows the stop the way Directions to Here does, never the
    /// bookmark's name.
    @Test func `The planner gets the stop's own title and coordinate`() throws {
        let stop = try #require(Fixtures.loadSomeStops().first)
        let bookmark = Bookmark(name: "Campus", regionIdentifier: Self.regionID, stop: stop)

        let entity = try #require(TripDestinationMapping.suggested(bookmarks: [bookmark], recentStops: [], regionID: Self.regionID).first)

        let coordinate = TripDestination.Coordinate(latitude: stop.location.coordinate.latitude, longitude: stop.location.coordinate.longitude)
        #expect(entity.destination == .stop(regionID: Self.regionID, stopID: stop.id, name: Formatters.formattedTitle(stop: stop), coordinate: coordinate))
        #expect(entity.title == "Campus")
    }

    // MARK: - Search

    @Test func `Search matches bookmark names, stop names ignoring diacritics, and codes from their start`() {
        let home = makeStop(id: "1_1", name: "3rd Ave & Pine St", code: "75403")
        let polish = makeStop(id: "1_2", name: "Plac Grunwaldzki Żabikowo", code: "1234")
        let other = makeStop(id: "1_3", name: "Broadway", code: "99075")
        let entities = TripDestinationMapping.suggested(
            bookmarks: [Bookmark(name: "Home", regionIdentifier: Self.regionID, stop: home)],
            recentStops: [polish, other],
            regionID: Self.regionID
        )

        #expect(TripDestinationMapping.matching("home", in: entities).map(\.title) == ["Home"])
        #expect(TripDestinationMapping.matching("pine", in: entities).map(\.title) == ["Home"])
        #expect(TripDestinationMapping.matching("zabikowo", in: entities).map(\.title) == ["Plac Grunwaldzki Żabikowo"])
        #expect(TripDestinationMapping.matching("754", in: entities).map(\.title) == ["Home"])
        #expect(TripDestinationMapping.matching("075", in: entities).isEmpty)
    }

    /// Places come after the rider's own stops, and one outside the region
    /// can't be planned to.
    @Test func `Search adds places inside the region after the rider's stops`() async throws {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        store.recentStops = [makeStop(id: "1_1", name: "Pike St & 1st Ave")]
        let search = FakePlaceSearch(places: [Self.pikePlace, Self.portland])

        let results = try await makeQuery(search).entities(matching: "Pike")

        #expect(results.map(\.title) == ["Pike St & 1st Ave", "Pike Place Market"])
        #expect(results.last?.subtitle == "85 Pike St, Seattle, WA")
        #expect(results.last?.destination == .place(regionID: Self.regionID, name: "Pike Place Market", coordinate: .init(latitude: 47.609_421, longitude: -122.342_19)))
        #expect(search.queries.withLock { $0 } == ["Pike"])
    }

    @Test func `Duplicate place hits do not crowd other destinations out of Shortcuts`() async throws {
        let repeated = Array(repeating: Self.pikePlace, count: TripDestinationMapping.placeResultLimit)
        let other = TripPlace(name: "Pike Street", address: nil, latitude: 47.61, longitude: -122.34)
        let search = FakePlaceSearch(places: repeated + [other])

        let results = try await makeQuery(search).entities(matching: "Pike")

        #expect(results.map(\.title) == [Self.pikePlace.name, other.name])
        #expect(Set(results.map(\.id)).count == results.count)
    }

    @Test func `A one-letter query searches stops only`() async throws {
        let search = FakePlaceSearch(places: [Self.pikePlace])

        let results = try await makeQuery(search).entities(matching: " P ")

        #expect(results.isEmpty)
        #expect(search.queries.withLock { $0 }.isEmpty)
    }

    @Test func `Without a current region, search finds stops only`() async throws {
        let search = FakePlaceSearch(places: [Self.pikePlace])
        let query = makeQuery(search, region: nil)
        userDefaults.removeObject(forKey: RegionsService.currentRegionIdentifierUserDefaultsKey)

        let results = try await query.entities(matching: "Pike")

        #expect(results.isEmpty)
        #expect(search.queries.withLock { $0 }.isEmpty)
    }

    @Test func `A failed place search still offers the rider's stops`() async throws {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        store.recentStops = [makeStop(id: "1_1", name: "Pike St & 1st Ave")]
        let search = FakePlaceSearch(failure: URLError(.notConnectedToInternet))

        let results = try await makeQuery(search).entities(matching: "Pike")

        #expect(results.map(\.title) == ["Pike St & 1st Ave"])
    }

    @Test func `The query reads the app group's bookmarks and region`() async throws {
        let store = UserDefaultsStore(userDefaults: userDefaults)
        store.bookmarks = [Bookmark(name: "Home", regionIdentifier: Self.regionID, stop: makeStop(id: "1_1", name: "Pine St"))]
        let query = makeQuery()

        #expect(try await query.suggestedEntities().map(\.title) == ["Home"])
        #expect(try await query.entities(for: ["stop_region_1_stop_1_1"]).map(\.title) == ["Home"])
        #expect(try await TripDestinationEntityQuery(userDefaultsProvider: { nil }, placeSearch: FakePlaceSearch()).suggestedEntities().isEmpty)
    }
}
