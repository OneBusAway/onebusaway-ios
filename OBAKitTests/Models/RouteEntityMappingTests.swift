//
//  RouteEntityMappingTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Testing
@testable import OBAKit
@testable import OBAKitCore

@Suite(.serialized)
final class RouteEntityMappingTests: OBATestCase {

    override init() async throws {
        try await super.init()
    }

    // MARK: - Helpers

    static func makeRoute(id: RouteID, shortName: String, longName: String? = nil, description: String? = nil, agencyName: String? = nil, region: Int? = nil) throws -> Route {
        var dictionary: [String: Any] = ["agencyId": "1", "id": id, "shortName": shortName, "type": 3]
        dictionary["longName"] = longName
        dictionary["description"] = description
        dictionary["regionIdentifier"] = region
        if let agencyName {
            dictionary["agency"] = ["id": "1", "name": agencyName, "lang": "en", "phone": "", "privateService": false, "timezone": "America/Los_Angeles", "url": "https://example.com"]
        }
        return try JSONDecoder().decode(Route.self, from: JSONSerialization.data(withJSONObject: dictionary))
    }

    private func makeStop(id: StopID, regionIdentifier: Int, routes: [Route]? = nil) -> Stop {
        let stop = Stop(id: id, name: "Stop \(id)", code: "", location: CLLocation(latitude: 47.6097, longitude: -122.3422), regionIdentifier: regionIdentifier)
        stop.routes = routes
        return stop
    }

    /// Its arrival is route 1_100447, short name 49.
    private func makeTripBookmark(stop: Stop, regionIdentifier: Int) throws -> Bookmark {
        let stopArrivals = try Fixtures.loadRESTAPIPayload(
            type: StopArrivals.self,
            fileName: "arrivals-and-departures-for-stop-1_10914.json"
        )
        let arrivalDeparture = try #require(stopArrivals.arrivalsAndDepartures.first)
        let bookmark = Bookmark(name: "49 to Downtown", regionIdentifier: regionIdentifier, arrivalDeparture: arrivalDeparture, stop: stop)
        try #require(bookmark.isTripBookmark)
        try #require(bookmark.routeID == "1_100447")
        return bookmark
    }

    private func entity(_ routeID: RouteID, shortName: String? = nil, name: String? = nil, summary: String? = nil) -> RouteEntity {
        RouteEntity(regionID: 1, routeID: routeID, name: name ?? shortName, shortName: shortName, summary: summary, agencyName: nil)
    }

    // MARK: - Identifier

    /// Saved shortcuts store this string, so its format is a contract. Change
    /// it and this fails.
    @Test func `Route entity id is the region, then the route`() {
        #expect(RouteEntityMapping.identifier(regionID: 1, routeID: "1_100479") == "region_1_route_1_100479")
    }

    /// Splitting at the last `_route_`, or reading the region as anything but
    /// a whole integer, breaks one of these. A stop's id is not a route's.
    @Test(arguments: [
        ("region_1_route_1_100479", RouteDestination(regionID: 1, routeID: "1_100479")),
        ("region_1500_route_40_route_7", RouteDestination(regionID: 1500, routeID: "40_route_7")),
        ("region_1_stop_1_75403", nil),
        ("foo", nil),
        ("region_x_route_1", nil),
        ("region_1_route_", nil),
        ("region__route_1", nil)
    ])
    func `A route entity id parses back to its region and route`(identifier: String, expected: RouteDestination?) {
        let destination = RouteEntityMapping.destination(fromIdentifier: identifier)
        #expect(destination == expected)

        if let destination {
            #expect(RouteEntityMapping.identifier(regionID: destination.regionID, routeID: destination.routeID) == identifier)
        }
    }

    // MARK: - Entity

    @Test func `A route's entity shows its short name, then where it goes and its agency`() throws {
        let route = try Self.makeRoute(id: "1_44", shortName: "44", longName: "Ballard - Montlake", agencyName: "Metro Transit")

        let entity = RouteEntityMapping.entity(for: route, regionID: 1)

        #expect(entity.id == "region_1_route_1_44")
        #expect(entity.title == "44")
        #expect(entity.subtitle == "Ballard - Montlake · Metro Transit")
        #expect(entity.destination == RouteDestination(regionID: 1, routeID: "1_44"))
    }

    /// King County Metro puts where a route goes in its description.
    @Test func `A route with no long name says where it goes from its description`() throws {
        let route = try Self.makeRoute(id: "1_44", shortName: "44", longName: "", description: "ballard/montlake")

        #expect(RouteEntityMapping.entity(for: route, regionID: 1).subtitle == "ballard/montlake")
    }

    /// Washington State Ferries leave the short name empty; the long name is
    /// then the title, and isn't repeated below it.
    @Test func `A route with no short name is titled with its long name, once`() throws {
        let route = try Self.makeRoute(id: "95_73", shortName: "", longName: "Seattle - Bainbridge Island", agencyName: "Washington State Ferries")

        let entity = RouteEntityMapping.entity(for: route, regionID: 1)

        #expect(entity.title == "Seattle - Bainbridge Island")
        #expect(entity.shortName == nil)
        #expect(entity.subtitle == "Washington State Ferries")
    }

    @Test func `A route the app has no copy of is titled with its id`() {
        let entity = RouteEntity(regionID: 1, routeID: "1_100479", name: nil, shortName: nil, summary: nil, agencyName: nil)

        #expect(entity.title == "Route 1_100479")
        #expect(entity.subtitle == nil)
    }

    // MARK: - Matching

    /// Matching the short name anywhere would add 14.
    @Test func `A short name matches from its start only, ignoring case and diacritics`() {
        let entities = [entity("1_4", shortName: "4"), entity("1_14", shortName: "14"), entity("1_44", shortName: "44"), entity("2_z", shortName: "Ż1")]

        #expect(RouteEntityMapping.matching("4", in: entities).map(\.routeID) == ["1_4", "1_44"])
        #expect(RouteEntityMapping.matching("z1", in: entities).map(\.routeID) == ["2_z"])
    }

    @Test func `Where a route goes, and a name with no short name, match anywhere, ignoring case and diacritics`() {
        let entities = [
            entity("1_e", shortName: "E Line", summary: "Aurora Ave N"),
            entity("95_73", name: "Seattle - Bainbridge Island"),
            entity("2_7", shortName: "7", summary: "Plac Wolności - Dworzec")
        ]

        #expect(RouteEntityMapping.matching("aurora", in: entities).map(\.routeID) == ["1_e"])
        #expect(RouteEntityMapping.matching("BAINBRIDGE", in: entities).map(\.routeID) == ["95_73"])
        #expect(RouteEntityMapping.matching("wolnosci", in: entities).map(\.routeID) == ["2_7"])
    }

    @Test func `Digits from an Arabic keyboard match a route's name from its start`() {
        let entities = [entity("1_4", shortName: "4"), entity("1_14", shortName: "14"), entity("1_44", shortName: "44")]

        #expect(RouteEntityMapping.matching("٤", in: entities).map(\.routeID) == ["1_4", "1_44"])
        #expect(RouteEntityMapping.matching("٤٤", in: entities).map(\.routeID) == ["1_44"])
    }

    /// Every word has to match, so the 44 to Tacoma and the 8 stay out.
    @Test func `Several words match a route's name and where it goes, in any order`() {
        let entities = [
            entity("1_44", shortName: "44", summary: "Ballard - Montlake"),
            entity("3_44", shortName: "44", summary: "Tacoma"),
            entity("1_8", shortName: "8", summary: "Ballard")
        ]

        #expect(RouteEntityMapping.matching("44 ballard", in: entities).map(\.routeID) == ["1_44"])
        #expect(RouteEntityMapping.matching("montlake  ballard", in: entities).map(\.routeID) == ["1_44"])
        #expect(RouteEntityMapping.match("ballard 44", entities[0]) == .name)
        #expect(RouteEntityMapping.match("montlake ballard", entities[0]) == .place)
        #expect(RouteEntityMapping.match("ballard - m", entities[0]) == .place)
        #expect(RouteEntityMapping.match("44 fremont", entities[0]) == nil)
    }

    /// Sound Transit's Link says "Link light rail" for where it goes, which holds the whole query.
    @Test func `A route named by one of the words counts as found by name in either order`() {
        let link = entity("40_1", shortName: "Link", summary: "Link light rail")

        #expect(RouteEntityMapping.match("link light", link) == .name)
        #expect(RouteEntityMapping.match("light link", link) == .name)
        #expect(RouteEntityMapping.match("light rail", link) == .place)
    }

    @Test func `Search returns at most twenty routes`() {
        let entities = (0..<25).map { entity("1_7\($0)", shortName: "7\($0)") }

        #expect(RouteEntityMapping.matching("7", in: entities).count == RouteEntityMapping.searchResultLimit)
    }

    // MARK: - Suggested

    /// The bookmark's route also sits in the cache; it comes first, once.
    /// Sorting by id would put 1_10 before 1_2; dropping the region filter
    /// adds the region-2 bookmark.
    @Test func `Suggested routes are trip bookmarks first, then cached routes by name, each once, that region only`() throws {
        let stop = makeStop(id: "1_10914", regionIdentifier: 1)
        let bookmarks = [
            Bookmark(name: "Home", regionIdentifier: 1, stop: stop),
            try makeTripBookmark(stop: stop, regionIdentifier: 1),
            try makeTripBookmark(stop: makeStop(id: "1_10914", regionIdentifier: 2), regionIdentifier: 2)
        ]
        let cached = [
            try Self.makeRoute(id: "1_10", shortName: "10"),
            try Self.makeRoute(id: "1_100447", shortName: "49"),
            try Self.makeRoute(id: "1_2", shortName: "2")
        ]

        let suggested = RouteEntityMapping.suggested(riderRoutes: RiderRoutes(bookmarks: bookmarks), cachedRoutes: cached, regionID: 1)

        #expect(suggested.map(\.id) == ["region_1_route_1_100447", "region_1_route_1_2", "region_1_route_1_10"])
        #expect(suggested.map(\.title) == ["49", "2", "10"])
    }

    /// The lists overlap, so a route taken from the wrong one, or twice, shows.
    /// Region 2's are left out.
    @Test func `Suggested routes are the saved ones by name, then trip bookmarks, recent ones, and the rest, each once`() throws {
        let saved = try [("1_44", "44", 1), ("1_8", "8", 1), ("2_1", "1", 2)].map { try SavedRoutesStoreTests.makeSavedRoute($0.0, region: $0.2, shortName: $0.1) }
        let bookmark = try makeTripBookmark(stop: makeStop(id: "1_10914", regionIdentifier: 1), regionIdentifier: 1)
        let recent = try [("1_9", "9", 1), ("1_100447", "49", 1), ("1_5", "5", 1), ("1_8", "8", 1), ("2_3", "3", 2)].map { try Self.makeRoute(id: $0.0, shortName: $0.1, region: $0.2) }
        let cached = try [("1_2", "2"), ("1_9", "9"), ("1_100447", "49"), ("1_44", "44")].map { try Self.makeRoute(id: $0.0, shortName: $0.1) }

        let riderRoutes = RiderRoutes(saved: saved, bookmarks: [bookmark], recent: recent)
        let suggested = RouteEntityMapping.suggested(riderRoutes: riderRoutes, cachedRoutes: cached, regionID: 1)

        #expect(suggested.map(\.title) == ["8", "44", "49", "9", "5", "2"])
    }

    @Test func `No current region suggests nothing`() throws {
        let cached = [try Self.makeRoute(id: "1_2", shortName: "2")]

        #expect(RouteEntityMapping.suggested(riderRoutes: RiderRoutes(), cachedRoutes: cached, regionID: nil).isEmpty)
    }

    /// The bookmarked stop's copy of the route carries what the bookmark
    /// itself doesn't keep.
    @Test func `A trip bookmark's route takes its names from the bookmarked stop where it can`() throws {
        let route = try Self.makeRoute(id: "1_100447", shortName: "49", description: "CBD-Cap Hill-U Dist", agencyName: "Metro Transit")
        let withRoute = try makeTripBookmark(stop: makeStop(id: "1_10914", regionIdentifier: 1, routes: [route]), regionIdentifier: 1)
        let without = try makeTripBookmark(stop: makeStop(id: "1_10914", regionIdentifier: 1), regionIdentifier: 1)

        #expect(RouteEntityMapping.entity(for: withRoute)?.subtitle == "CBD-Cap Hill-U Dist · Metro Transit")
        #expect(RouteEntityMapping.entity(for: without)?.title == "49")
        #expect(RouteEntityMapping.entity(for: without)?.subtitle == nil)
        #expect(RouteEntityMapping.entity(for: Bookmark(name: "Home", regionIdentifier: 1, stop: makeStop(id: "1_1", regionIdentifier: 1))) == nil)
    }

    // MARK: - Ids

    /// Cached first, then a bookmark in any region, then a fallback; an id
    /// that doesn't parse is dropped and the order kept.
    @Test func `An id resolves from the cache, then a trip bookmark, then a fallback`() throws {
        let cachedRoute = try Self.makeRoute(id: "1_44", shortName: "44", description: "ballard/montlake")
        let bookmark = try makeTripBookmark(stop: makeStop(id: "1_10914", regionIdentifier: 2), regionIdentifier: 2)
        var lookedUp = [RouteDestination]()

        let entities = RouteEntityMapping.entities(
            forIdentifiers: ["region_1_route_1_unknown", "garbage", "region_2_route_1_100447", "region_1_route_1_44"],
            riderRoutes: RiderRoutes(bookmarks: [bookmark])
        ) { destination in
            lookedUp.append(destination)
            return destination == RouteDestination(regionID: 1, routeID: "1_44") ? cachedRoute : nil
        }

        #expect(entities.map(\.id) == ["region_1_route_1_unknown", "region_2_route_1_100447", "region_1_route_1_44"])
        #expect(entities.map(\.title) == ["Route 1_unknown", "49", "44"])
        #expect(entities.last?.subtitle == "ballard/montlake")
        #expect(lookedUp.count == 3)
    }

    /// The trip bookmark kept only the short name, so the saved copy answers
    /// first. The region 2 id proves a route is looked for in its own region.
    @Test func `An id of a saved or recent route resolves to its stored copy`() throws {
        let saved = SavedRoute(regionIdentifier: 1, route: try Self.makeRoute(id: "1_100447", shortName: "49", longName: "Capitol Hill"))
        let recent = try Self.makeRoute(id: "1_44", shortName: "44", longName: "Ballard", region: 1)
        let bookmark = try makeTripBookmark(stop: makeStop(id: "1_10914", regionIdentifier: 1), regionIdentifier: 1)

        let entities = RouteEntityMapping.entities(
            forIdentifiers: ["region_1_route_1_44", "region_1_route_1_100447", "region_2_route_1_44", "region_2_route_1_100447"],
            riderRoutes: RiderRoutes(saved: [saved], bookmarks: [bookmark], recent: [recent])
        ) { _ in nil }

        #expect(entities.map(\.title) == ["44", "49", "Route 1_44", "Route 1_100447"])
        #expect(entities.map(\.subtitle) == ["Ballard", "Capitol Hill", nil, nil])
    }
}
