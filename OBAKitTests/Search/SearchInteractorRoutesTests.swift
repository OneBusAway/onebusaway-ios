//
//  SearchInteractorRoutesTests.swift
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
@testable import OBAKit
@testable import OBAKitCore

/// The search list's routes, in Puget Sound (region 1).
@MainActor
@Suite(.serialized)
final class SearchInteractorRoutesTests: OBATestCase {

    private var application: Application!
    private var interactor: SearchInteractor!
    /// `SearchInteractor` holds its delegate weakly, so the suite keeps it alive.
    private var delegate = SpyDelegate()
    private var store: UserDataStore { application.userDataStore }

    private final class SpyDelegate: NSObject, SearchDelegate {
        var shownRoutes: [RouteDestination] = []
        var clearRequests = 0
        var offersSearchScopes = true
        func performSearch(request: SearchRequest) { }
        func showMapItem(_ mapItem: MKMapItem) { }
        func searchInteractor(_ searchInteractor: SearchInteractor, showStop stop: Stop) { }
        func searchInteractor(_ searchInteractor: SearchInteractor, showRoute destination: RouteDestination) {
            shownRoutes.append(destination)
        }
        func searchInteractorClearRecentSearches(_ searchInteractor: SearchInteractor) { }
        func searchInteractorClearRecentRoutes(_ searchInteractor: SearchInteractor) { clearRequests += 1 }
        var isVehicleSearchAvailable: Bool { false }
    }

    override init() async throws {
        try await super.init()
        application = buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name))
        interactor = SearchInteractor(application: application, delegate: delegate)
    }

    // MARK: - Helpers

    private func route(_ id: RouteID, _ shortName: String, longName: String? = nil, region: Int = 1) throws -> Route {
        try RouteEntityMappingTests.makeRoute(id: id, shortName: shortName, longName: longName, region: region)
    }

    private func bookmark(_ route: Route) {
        store.add(savedRoute: SavedRoute(regionIdentifier: route.regionIdentifier ?? 1, route: route))
    }

    /// Each section's id with its rows' titles.
    private var listed: [String] {
        interactor.sections.map { section in
            "\(section.id.rawValue): \(section.content.map { $0.title ?? "" }.joined(separator: ", "))"
        }
    }

    /// Caches `routes` as a region sync does: as the routes of a stop.
    private func cache(_ routes: [Route], region: Int = 1) throws {
        let stop = Stop(id: "\(region)_stop", name: "Stop", code: "", location: CLLocation(latitude: 47.6, longitude: -122.3), regionIdentifier: region)
        stop.routes = routes
        try #require(application.stopCacheRepository).saveStops([stop], regionId: region)
    }

    private func waitForRegionRoutes() async {
        await poll(until: { self.interactor.sections.contains { $0.id == .regionRoutes } }, "The region's routes never came")
    }

    private func addRecentPlace() {
        let place = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        place.name = "Pike Place Market"
        store.addRecentMapItem(place)
    }

    // MARK: - Nothing typed

    /// 1_44 is both, so it's listed once. Tampa's two routes aren't listed.
    @Test func `The Routes scope lists the region's bookmarked routes by name, then its other recent ones, newest first`() throws {
        for route in [try route("1_44", "44"), try route("1_8", "8"), try route("0_5", "5", region: 0)] {
            bookmark(route)
        }
        for route in [try route("1_10", "10"), try route("1_44", "44"), try route("0_6", "6", region: 0), try route("1_2", "2")] {
            store.addRecentRoute(route)
        }

        interactor.searchModeObjects(text: "", scope: .routes)

        #expect(listed == ["bookmarkedRoutes: 8, 44", "recentRoutes: 2, 10, Clear Recent Routes"])
        let ids = interactor.sections.flatMap(\.content).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    /// Deleting the bookmark of a route that was also recent brings it back below.
    @Test func `Deleting a bookmarked route updates the list while it's up`() async throws {
        bookmark(try route("1_44", "44"))
        bookmark(try route("1_8", "8"))
        store.addRecentRoute(try route("1_44", "44"))
        interactor.searchModeObjects(text: "", scope: .routes)
        try #require(listed == ["bookmarkedRoutes: 8, 44"])

        store.delete(savedRoute: SavedRoute(regionIdentifier: 1, route: try route("1_44", "44")))
        await poll(until: { self.listed == ["bookmarkedRoutes: 8", "recentRoutes: 44, Clear Recent Routes"] }, "The list still shows the deleted bookmark")

        interactor.searchModeObjects(text: "8", scope: .routes)
        store.delete(savedRoute: SavedRoute(regionIdentifier: 1, route: try route("1_8", "8")))
        await poll(until: { self.interactor.sections.map(\.id) == [.quickSearch] }, "The search still finds the deleted bookmark")
    }

    /// Without scope tags there's one empty page, and no other place to clear the
    /// recent routes from.
    @Test(arguments: [(true, [String]()), (false, ["bookmarkedRoutes: 8", "recentRoutes: 44, Clear Recent Routes"])])
    func `The All page lists routes only where there are no scope tags`(offersScopes: Bool, routes: [String]) throws {
        delegate.offersSearchScopes = offersScopes
        addRecentPlace()
        bookmark(try route("1_8", "8"))
        store.addRecentRoute(try route("1_44", "44"))

        interactor.searchModeObjects(text: "")
        #expect(listed == ["recentMapItems: Pike Place Market, Clear Recent Searches"] + routes)

        interactor.searchModeObjects(text: "", scope: .stops)
        #expect(interactor.sections.isEmpty)
    }

    /// Both clear rows are of one kind, so only their titles tell them apart.
    @Test func `Every row on the page with recent places and routes has its own id`() throws {
        delegate.offersSearchScopes = false
        addRecentPlace()
        bookmark(try route("1_44", "44"))
        store.addRecentRoute(try route("1_44", "44"))
        store.addRecentRoute(try route("1_8", "8"))

        interactor.searchModeObjects(text: "")

        #expect(listed == [
            "recentMapItems: Pike Place Market, Clear Recent Searches",
            "bookmarkedRoutes: 44",
            "recentRoutes: 8, Clear Recent Routes"
        ])
        let ids = interactor.sections.flatMap(\.content).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    // MARK: - Typed

    /// Both clear rows are gone: a search shows some of the recent routes, and
    /// clearing would delete them all.
    @Test func `Typing finds bookmarked then recent routes, above the stops`() throws {
        bookmark(try route("1_44", "44"))
        bookmark(try route("1_14", "14"))
        store.addRecentRoute(try route("1_40", "40"))
        store.addRecentRoute(try route("1_8", "8"))
        let stop = Stop(id: "1_1", name: "4th Ave & Pike St", code: "1", location: CLLocation(latitude: 47.6, longitude: -122.3), regionIdentifier: 1)
        store.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        interactor.searchModeObjects(text: "4")
        #expect(interactor.sections.map(\.id) == [.quickSearch, .bookmarkedRoutes, .recentRoutes, .recentStops])
        #expect(listed.dropFirst() == ["bookmarkedRoutes: 44", "recentRoutes: 40", "recentStops: 4th Ave & Pike St"])

        interactor.searchModeObjects(text: "4", scope: .routes)
        #expect(listed.dropFirst() == ["bookmarkedRoutes: 44", "recentRoutes: 40"])

        for scope in [SearchScope.stops, .places] {
            interactor.searchModeObjects(text: "4", scope: scope)
            #expect(!interactor.sections.contains { $0.id == .bookmarkedRoutes || $0.id == .recentRoutes })
        }
    }

    @Test func `Typing finds a route by where it goes`() throws {
        bookmark(try route("1_44", "44", longName: "Ballard - Montlake"))
        store.addRecentRoute(try route("95_73", "", longName: "Seattle - Bainbridge Island"))

        interactor.searchModeObjects(text: "montlake", scope: .routes)
        #expect(listed.dropFirst() == ["bookmarkedRoutes: 44"])

        interactor.searchModeObjects(text: "bainbridge", scope: .routes)
        #expect(listed.dropFirst() == ["recentRoutes: Seattle - Bainbridge Island"])
    }

    // MARK: - The region's other routes

    /// The cache holds the bookmarked and the recent route too, and Tampa's 4.
    @Test func `Typing also finds the region's other routes, each route once`() async throws {
        bookmark(try route("1_44", "44"))
        store.addRecentRoute(try route("1_40", "40"))
        try cache([
            try route("1_44", "44"), try route("1_40", "40"), try route("1_45", "45"), try route("1_4", "4"),
            try route("1_14", "14"), try route("1_8", "8", longName: "Ballard - 45th St")
        ])
        try cache([try route("0_4", "4", region: 0)], region: 0)

        interactor.searchModeObjects(text: "4", scope: .routes)
        await waitForRegionRoutes()
        #expect(listed.dropFirst() == ["bookmarkedRoutes: 44", "recentRoutes: 40", "regionRoutes: 4, 45, 8"])

        // Loaded by now, so the next key shows them at once.
        interactor.searchModeObjects(text: "45", scope: .routes)
        #expect(listed.dropFirst() == ["regionRoutes: 45, 8"])

        for scope in [SearchScope.stops, .places] {
            interactor.searchModeObjects(text: "4", scope: scope)
            #expect(!interactor.sections.contains { $0.id == .regionRoutes })
        }
        interactor.searchModeObjects(text: "", scope: .routes)
        #expect(listed == ["bookmarkedRoutes: 44", "recentRoutes: 40, Clear Recent Routes"])
    }

    /// Below them come stops and places, which more routes would push off screen.
    @Test func `The All page lists five of the region's routes, above the stops, and the Routes scope twenty`() async throws {
        try cache(try (70..<95).map { try route("1_\($0)", "7\($0)") })
        let stop = Stop(id: "1_1", name: "7th Ave & Pike St", code: "1", location: CLLocation(latitude: 47.6, longitude: -122.3), regionIdentifier: 1)
        store.addRecentStop(stop, region: Fixtures.pugetSoundRegion)

        interactor.searchModeObjects(text: "7")
        await waitForRegionRoutes()
        #expect(interactor.sections.prefix(3).map(\.id) == [.quickSearch, .regionRoutes, .recentStops])
        #expect(listed[1] == "regionRoutes: 770, 771, 772, 773, 774")

        interactor.searchModeObjects(text: "7", scope: .routes)
        #expect(interactor.sections.last?.content.count == 20)
    }

    /// The bookmark was saved without the route's long name, so it can't match "ballard".
    @Test func `A bookmarked or recent route that doesn't match itself is still found in the region`() async throws {
        bookmark(try route("1_44", "44"))
        store.addRecentRoute(try route("1_40", "40"))
        try cache([try route("1_44", "44", longName: "Ballard - Montlake"), try route("1_40", "40", longName: "Northgate - Ballard")])

        interactor.searchModeObjects(text: "ballard", scope: .routes)
        await waitForRegionRoutes()
        #expect(listed.dropFirst() == ["regionRoutes: 40, 44"])
    }

    @Test func `Routes that a sync adds are found without clearing the search`() async throws {
        try cache([try route("1_44", "44")])
        interactor.searchModeObjects(text: "4", scope: .routes)
        await waitForRegionRoutes()

        try cache([try route("1_44", "44"), try route("1_45", "45")])
        application.regionStopSyncWroteStops(regionID: 1)
        interactor.searchModeObjects(text: "4", scope: .routes)
        await poll(until: { self.listed.last == "regionRoutes: 44, 45" }, "The synced route never came")
    }

    @Test func `One of the region's routes asks for that route`() async throws {
        try cache([try route("1_44", "44", longName: "Ballard - Montlake")])
        interactor.searchModeObjects(text: "44 ballard", scope: .routes)
        await waitForRegionRoutes()

        let row = try #require(interactor.sections.last?.content.first)
        row.action?()

        #expect(delegate.shownRoutes == [RouteDestination(regionID: 1, routeID: "1_44")])
        #expect(row.subtitle == "Ballard - Montlake")
    }

    // MARK: - Rows

    @Test func `A route's row asks for that route, and the last row asks to clear the recent ones`() throws {
        bookmark(try route("1_8", "8"))
        store.addRecentRoute(try route("1_44", "44", longName: "Ballard - Montlake"))
        interactor.searchModeObjects(text: "", scope: .routes)
        let rows = interactor.sections.flatMap(\.content)
        try #require(rows.count == 3)

        rows[0].action?()
        rows[1].action?()
        let shown = delegate.shownRoutes
        #expect(shown == [RouteDestination(regionID: 1, routeID: "1_8"), RouteDestination(regionID: 1, routeID: "1_44")])
        #expect(rows[1].subtitle == "Ballard - Montlake")
        // Search stays up while the route loads.
        #expect(!rows[1].dismissesSearchPresentation)
        #expect(delegate.clearRequests == 0)

        rows[2].action?()
        #expect(delegate.clearRequests == 1)
        #expect(delegate.shownRoutes.count == 2)
    }
}
