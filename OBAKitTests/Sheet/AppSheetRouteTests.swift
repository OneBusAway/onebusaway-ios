//
//  AppSheetRouteTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Testing
import MapKit
import SwiftUI
@testable import OBAKit
@testable import OBAKitCore

/// Pure-enum tests for `AppSheetRoute`: stable identifiers,
/// stacking preference, and per-detent configuration.
@MainActor
@Suite(.serialized)
final class AppSheetRouteTests {

    /// A trip route carried by an arrival. `Fixtures.tripConvertible` loads no
    /// references, so `trip` is nil on it — which is what keeps these tests honest
    /// that the route's identity never reads through it.
    private func tripRoute(tripID: String = "t", stopID: String = "stop_1") throws -> AppSheetRoute {
        .tripDetails(try Fixtures.tripConvertible(stopID: stopID, tripID: tripID))
    }

    // MARK: - Identifiers

    @Test func `Id is stable for caseless routes`() {
        #expect(AppSheetRoute.home.id == "home")
        #expect(AppSheetRoute.search.id == "search")
        #expect(AppSheetRoute.nearbyAll.id == "nearbyAll")
        #expect(AppSheetRoute.recentStopsAll.id == "recentStopsAll")
        #expect(AppSheetRoute.bookmarksAll.id == "bookmarksAll")
        #expect(AppSheetRoute.more.id == "more")
        #expect(AppSheetRoute.settings.id == "settings")
    }

    @Test func `Id embeds associated values`() throws {
        #expect(AppSheetRoute.stopDetails(stopID: "1_75403").id == "stopDetails-1_75403")
        #expect(try tripRoute(tripID: "trip_42").id == "tripDetails-trip_42")
        #expect(AppSheetRoute.transitAlert(alertID: "alert_99").id == "transitAlert-alert_99")
    }

    @Test func `Id differs between instances of same case`() {
        let a = AppSheetRoute.stopDetails(stopID: "1_75403")
        let b = AppSheetRoute.stopDetails(stopID: "1_75404")
        #expect(a.id != b.id)
    }

    /// A stop opened from a trip carries the rider's transfer context, but it's
    /// still the same sheet as the stop opened from anywhere else: that is how
    /// `SheetCoordinator.open` finds a copy already open, and how a sheet's map
    /// drawing finds its own route rebuilt from the stop ID.
    @Test func `Stop details identity ignores the transfer context`() {
        let context = TransferContext(
            arrivalTime: Date(timeIntervalSince1970: 1_700_000_600),
            fromRouteShortName: "10",
            fromTripHeadsign: "Downtown Seattle",
            fromTripID: "1_40989208"
        )
        let withContext = AppSheetRoute.stopDetails(stopID: "1_75403", transferContext: context)
        let plain = AppSheetRoute.stopDetails(stopID: "1_75403")

        #expect(withContext.id == "stopDetails-1_75403")
        #expect(withContext == plain)
        #expect(withContext.hashValue == plain.hashValue)
    }

    /// A refresh hands over a freshly fetched arrival, and a rider can reach the
    /// same trip from a different stop's row. Both have to
    /// produce the route already on screen, or a repeat push can't be recognized.
    @Test func `Trip details id is stable across arrivals for the same trip`() throws {
        let first = try tripRoute(tripID: "1_18196913", stopID: "stop_1")
        let later = try tripRoute(tripID: "1_18196913", stopID: "stop_2")

        #expect(first.id == "tripDetails-1_18196913")
        #expect(later.id == first.id)
    }

    @Test func `Trip details id differs across trips`() throws {
        let a = try tripRoute(tripID: "1_18196913")
        let b = try tripRoute(tripID: "1_18196851")

        #expect(a.id != b.id)
    }

    /// A trip suggestion carries an arrival and a vehicle tap carries a vehicle status. The
    /// identity is the trip's, so the same trip opened either way is one route.
    @Test func `Trip details id is the trip's whichever model carried it`() throws {
        let vehicle = try Fixtures.loadRESTAPIPayload(type: VehicleStatus.self, fileName: "api_where_vehicle_1_4351.json")
        let vehicleConvertible = try #require(TripConvertible(vehicleStatus: vehicle))
        let fromVehicle = AppSheetRoute.tripDetails(vehicleConvertible)

        let tripDetails = try Fixtures.loadRESTAPIPayload(type: TripDetails.self, fileName: "trip_details_1_18196913.json")
        let fromTripDetails = AppSheetRoute.tripDetails(TripConvertible(tripDetails: tripDetails))

        let vehiclesTripFromArrival = try tripRoute(tripID: "1_47649081")
        let detailsTripFromArrival = try tripRoute(tripID: "1_18196913")

        #expect(fromVehicle.id == "tripDetails-1_47649081")
        #expect(fromVehicle == vehiclesTripFromArrival)
        #expect(fromTripDetails.id == "tripDetails-1_18196913")
        #expect(fromTripDetails == detailsTripFromArrival)
    }

    // MARK: - Stacking preference

    @Test func `Prefers stacking base layer routes`() {
        #expect(AppSheetRoute.home.prefersStacking == false)
        #expect(AppSheetRoute.search.prefersStacking == false)
    }

    @Test func `Prefers stacking stacked layer routes`() throws {
        #expect(AppSheetRoute.stopDetails(stopID: "1").prefersStacking == true)
        #expect(AppSheetRoute.tripPlanner(TripPlannerRequest()).prefersStacking == true)
        #expect(try tripRoute().prefersStacking == true)
        #expect(AppSheetRoute.transitAlert(alertID: "a").prefersStacking == true)
        #expect(AppSheetRoute.more.prefersStacking == true)
        #expect(AppSheetRoute.nearbyAll.prefersStacking == true)
        #expect(AppSheetRoute.recentStopsAll.prefersStacking == true)
        #expect(AppSheetRoute.bookmarksAll.prefersStacking == true)
        #expect(AppSheetRoute.settings.prefersStacking == true)
    }

    // MARK: - Detent configuration

    @Test func `Home detent starts at small and offers all three`() {
        let config = AppSheetRoute.home.detentConfiguration
        #expect(config.detents == [.custom(HomeCollapsedDetent.self), .medium, AppSheetRoute.largeDetent])
        #expect(config.initialDetent == .custom(HomeCollapsedDetent.self))
        #expect(config.showDragIndicator == true)
        #expect(config.isDismissDisabled == true)
    }

    @Test func `Home detent flips to full screen at large detent`() {
        // `upThrough:` isn't honored with custom `.height` detents, so the home
        // route flips background interaction to `.disabled` only when parked at
        // `largeDetent` via `fullScreenDetent`.
        let config = AppSheetRoute.home.detentConfiguration
        #expect(config.fullScreenDetent == AppSheetRoute.largeDetent)
    }

    @Test func `Search detent is full large and dismiss disabled`() {
        let config = AppSheetRoute.search.detentConfiguration
        #expect(config.detents == [.large])
        #expect(config.initialDetent == .large)
        #expect(config.isDismissDisabled == true)
        #expect(config.fullScreenDetent == nil)
    }

    @Test func `Stacked all list routes share large and allow dismiss`() {
        // These all-list routes are stacked sheets, so the OS owns dismissal
        // and `isDismissDisabled` must be `false` for `dismissStackedLayer` to
        // stay in sync with the drag-down gesture.
        for route in [AppSheetRoute.nearbyAll, .recentStopsAll, .bookmarksAll] {
            let config = route.detentConfiguration
            #expect(config.detents == [.large])
            #expect(config.initialDetent == .large)
            #expect(config.isDismissDisabled == false)
            #expect(config.fullScreenDetent == nil)
        }
    }

    /// Opens at `.medium`, not `.large`: the panel's map draws the stop's routes and
    /// the vehicles arriving on them behind the sheet, which a full-height sheet would
    /// cover. The map stays interactive up through `.medium`, as it does under a trip.
    @Test func `Stop details opens at medium over the panel's map`() {
        let config = AppSheetRoute.stopDetails(stopID: "1").detentConfiguration
        #expect(config.detents == [AppSheetRoute.stopCollapsedDetent, .medium, .large])
        #expect(config.initialDetent == .medium)
        #expect(config.fullScreenDetent == nil)
        // Not `Equatable`; the descriptions differ for `.disabled`, which is what
        // left the map untouchable behind this sheet before.
        #expect(String(describing: config.backgroundInteraction)
            == String(describing: PresentationBackgroundInteraction.enabled(upThrough: .medium)))
        #expect(String(describing: config.backgroundInteraction)
            != String(describing: PresentationBackgroundInteraction.disabled))
    }

    /// A swipe down collapses the stop sheet rather than closing it; only its
    /// Close button closes it (#1751). The collapsed detent is the measured
    /// `StopCollapsedDetent`, so the rider gets the map back without losing the stop.
    @Test func `Stop details collapses rather than dismissing`() {
        let config = AppSheetRoute.stopDetails(stopID: "1").detentConfiguration
        #expect(config.isDismissDisabled == true)
        #expect(config.detents.contains(.custom(StopCollapsedDetent.self)))
        #expect(AppSheetRoute.stopCollapsedDetent == .custom(StopCollapsedDetent.self))
    }

    /// Opens at `.medium`, not `.large`: the planner draws its route on the map behind
    /// it, and a full-height sheet would cover the answer. `.medium` is also the rung
    /// the sheet returns to when OTPKit's directions sheet opens over it.
    @Test func `Trip planner opens at medium and includes tip rung`() {
        let config = AppSheetRoute.tripPlanner(TripPlannerRequest()).detentConfiguration
        #expect(config.detents == [.height(AppSheetRoute.tripPlannerTipHeight), .medium, .large])
        #expect(config.initialDetent == .medium)
        #expect(config.detents.contains(config.initialDetent))
        #expect(config.isDismissDisabled == false)
        #expect(config.fullScreenDetent == nil)
    }

    /// Opens at `.medium`, not `.large`: the trip page has no map of its own and
    /// sits over the panel's, which a full-height sheet would cover.
    @Test func `Trip details opens at medium over the panel's map`() throws {
        let config = try tripRoute().detentConfiguration
        #expect(config.detents == [.medium, .large])
        #expect(config.initialDetent == .medium)
        #expect(config.isDismissDisabled == false)
        #expect(config.fullScreenDetent == nil)
    }

    @Test func `Stacked detail routes share large start and allow dismiss`() throws {
        let routes: [AppSheetRoute] = [
            .transitAlert(alertID: "a"),
            .more,
            .settings
        ]

        for route in routes {
            let config = route.detentConfiguration
            #expect(config.detents == [.medium, .large])
            #expect(config.initialDetent == .large)
            #expect(config.isDismissDisabled == false)
            #expect(config.fullScreenDetent == nil)
        }
    }

    // MARK: - Sheet background

    /// Detail pages get a sheet's default background before iOS 26, `systemBackground`,
    /// so nothing changes there or in light mode; in dark mode on iOS 26 it is what
    /// keeps the map's glass from washing them out.
    @Test func `Detail pages get the plain background`() throws {
        let routes: [AppSheetRoute] = [
            .stopDetails(stopID: "1"), try tripRoute(),
            .transitAlert(alertID: "a"), .rentalDetail(rentalID: "bike_7"), .rentalCluster(memberIDs: ["bike_7", "bike_8"]),
            .mapItem(MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))),
            .settings
        ]
        for route in routes {
            #expect(route.sheetBackground == .plain, "\(route.id)")
        }
    }

    /// The sheets built on grouped lists.
    @Test func `List and index sheets get the grouped background`() {
        for route: AppSheetRoute in [.home, .search, .nearbyAll, .recentStopsAll, .bookmarksAll, .tripPlanner(TripPlannerRequest()), .more] {
            #expect(route.sheetBackground == .grouped, "\(route.id)")
        }
    }

    /// `MapSheetView.mapSheetBackground()` draws its own.
    @Test func `Map settings draws its own background`() {
        #expect(AppSheetRoute.mapSettings.sheetBackground == .custom)
    }

    @Test func `Each background has its colour`() {
        #expect(SheetBackground.grouped.opaqueColor == .searchSheetBackground)
        #expect(SheetBackground.plain.opaqueColor == Color(uiColor: .systemBackground))
        #expect(SheetBackground.custom.opaqueColor == nil)
    }

    @Test func `Drag indicator visibility follows dismiss lock unless explicitly enabled`() throws {
        let trip = try tripRoute()
        let dismissibleRoutes: [AppSheetRoute] = [
            .nearbyAll, .recentStopsAll, .bookmarksAll,
            .tripPlanner(TripPlannerRequest()), trip,
            .transitAlert(alertID: "a"),
            .more, .settings
        ]
        for route in dismissibleRoutes {
            #expect(route.detentConfiguration.showDragIndicator == true)
        }

        // Home is dismiss-disabled but explicitly enables its grabber across its three detents.
        #expect(AppSheetRoute.home.detentConfiguration.showDragIndicator == true)

        // Dismiss-locked routes without an explicit override hide the grabber.
        #expect(AppSheetRoute.search.detentConfiguration.showDragIndicator == false)
        // Stop details remains resizable between its collapsed, medium, and large detents.
        #expect(AppSheetRoute.stopDetails(stopID: "1").detentConfiguration.showDragIndicator == true)
    }

    @Test func `Large detent is fractioned just below full screen`() {
        #expect(AppSheetRoute.largeDetent == .fraction(0.99))
    }

    @Test func `Home collapsed height estimate is the search row and the chips`() {
        // The first-frame estimate, before the header is measured; see
        // `HomeTabsTests`.
        #expect(AppSheetRoute.homeCollapsedHeight == 135)
    }

    // MARK: - SheetDetentConfiguration defaults & drag indicator visibility

    @Test func `Sheet detent configuration applies defaults for optional fields`() {
        let dismissible = SheetDetentConfiguration(
            detents: [.medium],
            initialDetent: .medium,
            isDismissDisabled: false
        )
        #expect(dismissible.showDragIndicator == true)
        #expect(dismissible.fullScreenDetent == nil)
        #expect(dismissible.dragIndicatorVisibility(interactiveDismissDisabled: false) == .visible)

        let dismissLocked = SheetDetentConfiguration(
            detents: [.medium, .large],
            initialDetent: .medium,
            isDismissDisabled: true
        )
        #expect(dismissLocked.showDragIndicator == false)
        #expect(dismissLocked.dragIndicatorVisibility(interactiveDismissDisabled: true) == .hidden)
        #expect(dismissLocked.dragIndicatorVisibility(interactiveDismissDisabled: false) == .hidden)

        // Covered stacked sheet hides drag indicator even if route itself allows dismiss.
        #expect(dismissible.dragIndicatorVisibility(interactiveDismissDisabled: true) == .hidden)

        // Explicit override preserves visible grabber even when dismiss is disabled.
        let explicitVisible = SheetDetentConfiguration(
            detents: [.medium, .large],
            initialDetent: .medium,
            showDragIndicator: true,
            isDismissDisabled: true
        )
        #expect(explicitVisible.showDragIndicator == true)
        #expect(explicitVisible.dragIndicatorVisibility(interactiveDismissDisabled: true) == .visible)

        // Explicit false hides grabber even when dismiss is enabled.
        let explicitHidden = SheetDetentConfiguration(
            detents: [.medium, .large],
            initialDetent: .medium,
            showDragIndicator: false,
            isDismissDisabled: false
        )
        #expect(explicitHidden.showDragIndicator == false)
        #expect(explicitHidden.dragIndicatorVisibility(interactiveDismissDisabled: false) == .hidden)
    }

    // MARK: - fullScreenDetent override

    /// The home config flips background interaction to `.disabled` at
    /// `largeDetent` — the regression guard for the previously-dead override.
    /// The override predicate is the testable surface here;
    /// `PresentationBackgroundInteraction` is opaque and can't be compared
    /// directly, so the modifier itself stays out of the test.
    @Test func `Should disable background for full screen home at large detent is true`() {
        let config = AppSheetRoute.home.detentConfiguration
        #expect(config.shouldDisableBackgroundForFullScreen(at: AppSheetRoute.largeDetent) == true)
    }

    @Test func `Should disable background for full screen home below large detent is false`() {
        let config = AppSheetRoute.home.detentConfiguration
        #expect(config.shouldDisableBackgroundForFullScreen(at: .medium) == false)
        #expect(config.shouldDisableBackgroundForFullScreen(at: AppSheetRoute.homeCollapsedDetent) == false)
    }

    @Test func `Should disable background for full screen is false when full screen detent not configured`() {
        // `.search` does not set `fullScreenDetent`, so the predicate must
        // return `false` regardless of the current detent.
        let config = AppSheetRoute.search.detentConfiguration
        #expect(config.shouldDisableBackgroundForFullScreen(at: .large) == false)
        #expect(config.shouldDisableBackgroundForFullScreen(at: .medium) == false)
    }

    // MARK: - Hashable / Equatable

    @Test func `Equality same case same associated value are equal`() {
        #expect(AppSheetRoute.stopDetails(stopID: "1_1") == AppSheetRoute.stopDetails(stopID: "1_1"))
    }

    @Test func `Equality different associated values are not equal`() throws {
        #expect(AppSheetRoute.stopDetails(stopID: "1_1") != AppSheetRoute.stopDetails(stopID: "1_2"))
        #expect(AppSheetRoute.tripSuggestions([suggestionCandidate("a")]) != AppSheetRoute.tripSuggestions([suggestionCandidate("b")]))
    }

    @Test func `Hash consistency for value equal routes`() throws {
        let sheetRoute1 = AppSheetRoute.tripSuggestions([suggestionCandidate("r1")])
        let sheetRoute2 = AppSheetRoute.tripSuggestions([suggestionCandidate("r1")])
        // Two separately built candidates for the same vehicle should hash to the same value
        #expect(sheetRoute1.hashValue == sheetRoute2.hashValue)
    }

    // MARK: - TripPlannerRequest

    @Test func `TripPlannerRequest with equal fields are equal and hash equally`() {
        let req1 = TripPlannerRequest()
        let req2 = TripPlannerRequest()
        #expect(req1 == req2)
        #expect(req1.hashValue == req2.hashValue)
    }

    /// The rental entry point's payload: two vehicles are two different trips.
    @Test func `TripPlannerRequest compares and hashes its origin`() {
        func item(_ lat: Double) -> MKMapItem {
            MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: -122.3)))
        }
        #expect(TripPlannerRequest(origin: item(47.6)) == TripPlannerRequest(origin: item(47.6)))
        #expect(TripPlannerRequest(origin: item(47.6)).hashValue == TripPlannerRequest(origin: item(47.6)).hashValue)
        #expect(TripPlannerRequest(origin: item(47.6)) != TripPlannerRequest(origin: item(47.7)))
        #expect(TripPlannerRequest(origin: item(47.6)) != TripPlannerRequest())
        // Same coordinate as origin or as destination is not the same trip.
        #expect(TripPlannerRequest(origin: item(47.6)) != TripPlannerRequest(destination: item(47.6)))
    }

    @Test func `Trip planner analytics key flags an origin without leaking it`() {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6123456, longitude: -122.3456789)))
        let route = AppSheetRoute.tripPlanner(TripPlannerRequest(origin: item, transportMode: .bikeRental))

        #expect(route.id == "tripPlanner_origin_transportMode")
        #expect(!route.id.contains("47."))
    }

    @Test func `TripPlannerRequest with different coordinates are unequal`() {
        let coord1 = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)
        let coord2 = CLLocationCoordinate2D(latitude: 47.7, longitude: -122.4)
        let req1 = TripPlannerRequest(viaPoint: coord1)
        let req2 = TripPlannerRequest(viaPoint: coord2)
        #expect(req1 != req2)
    }

    @Test func `Trip planner analytics key differs between destination, via-point, and empty requests`() {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        let coord = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)

        let destinationRequest = AppSheetRoute.tripPlanner(TripPlannerRequest(destination: item))
        let viaPointRequest = AppSheetRoute.tripPlanner(TripPlannerRequest(viaPoint: coord))
        let emptyRequest = AppSheetRoute.tripPlanner(TripPlannerRequest())

        #expect(destinationRequest.id == "tripPlanner_destination")
        #expect(viaPointRequest.id == "tripPlanner_viaPoint")
        #expect(emptyRequest.id == "tripPlanner_blank")

        // Verify IDs differ
        #expect(destinationRequest.id != viaPointRequest.id)
        #expect(destinationRequest.id != emptyRequest.id)
        #expect(viaPointRequest.id != emptyRequest.id)
    }

    @Test func `Trip planner analytics key contains no coordinate digits`() {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6123456, longitude: -122.3456789)))
        let coord = CLLocationCoordinate2D(latitude: 47.6123456, longitude: -122.3456789)

        let destinationRequest = AppSheetRoute.tripPlanner(TripPlannerRequest(destination: item))
        let viaPointRequest = AppSheetRoute.tripPlanner(TripPlannerRequest(viaPoint: coord))

        // Analytics keys should not contain coordinate numbers (privacy guard)
        #expect(!destinationRequest.id.contains("47."))
        #expect(!destinationRequest.id.contains("122."))
        #expect(!viaPointRequest.id.contains("47."))
        #expect(!viaPointRequest.id.contains("122."))
    }

    @Test func `Map settings route has a stable id`() {
        #expect(AppSheetRoute.mapSettings.id == "mapSettings")
    }

    /// Stacked so the home sheet peeks beneath, matching every other detail
    /// destination. It has no Close of its own to fall back on, so it leaves
    /// dismissal to the drag-down gesture.
    @Test func `Map settings route stacks and allows dismissal`() {
        #expect(AppSheetRoute.mapSettings.prefersStacking)
        #expect(AppSheetRoute.mapSettings.detentConfiguration.isDismissDisabled == false)
    }

    /// Opens at `.medium` so the map stays visible behind the basemap tiles —
    /// picking a basemap you cannot see is a guess.
    @Test func `Map settings route opens at medium`() {
        let config = AppSheetRoute.mapSettings.detentConfiguration
        #expect(config.initialDetent == .medium)
        #expect(config.detents == [.medium, .large])
    }

    @Test func `Rental routes embed their associated values`() {
        #expect(AppSheetRoute.rentalDetail(rentalID: "bike_7").id == "rentalDetail-bike_7")
    }

    /// The cluster route's id is the cluster's own id, so an open sheet and the
    /// marker that opened it agree on identity across a camera move.
    @Test func `Rental cluster id is order independent`() {
        let a = AppSheetRoute.rentalCluster(memberIDs: ["a", "b", "c"])
        let b = AppSheetRoute.rentalCluster(memberIDs: ["c", "b", "a"])

        #expect(a.id == b.id)
    }

    @Test func `Rental cluster id changes with membership`() {
        let a = AppSheetRoute.rentalCluster(memberIDs: ["a", "b", "c"])
        let b = AppSheetRoute.rentalCluster(memberIDs: ["a", "b"])

        #expect(a.id != b.id)
    }

    @Test func `Rental routes stack and allow dismissal`() {
        for route in [
            AppSheetRoute.rentalDetail(rentalID: "bike_7"),
            AppSheetRoute.rentalCluster(memberIDs: ["a", "b"])
        ] {
            #expect(route.prefersStacking)
            #expect(route.detentConfiguration.isDismissDisabled == false)
            #expect(route.detentConfiguration.initialDetent == .medium)
        }
    }

    // MARK: - Search result routes

    @Test func `Id embeds map item coordinates`() {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)))
        #expect(AppSheetRoute.mapItem(item).id == "mapItem-47.6--122.3")
    }

    @Test func `Id embeds the route id for route stops`() throws {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        #expect(AppSheetRoute.routeStops(stopsForRoute).id == "routeStops-\(stopsForRoute.id)")
    }

    @Test func `Id embeds the query and type for search results`() {
        let request = SearchRequest(query: "44", type: .route)
        let response = SearchResponse(request: request, results: [], boundingRegion: nil, error: nil)
        #expect(AppSheetRoute.searchResults(response).id == "searchResults-\(SearchType.route.rawValue)-44")
    }

    @Test func `Id embeds nearby stops coordinates`() {
        let coordinate = CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3)
        #expect(AppSheetRoute.nearbyStops(coordinate: coordinate).id == "nearbyStops-47.6--122.3")
    }

    @Test func `Search result routes prefer stacking`() throws {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 1, longitude: 2)))
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        let response = SearchResponse(request: SearchRequest(query: "q", type: .route), results: [], boundingRegion: nil, error: nil)

        #expect(AppSheetRoute.mapItem(item).prefersStacking == true)
        #expect(AppSheetRoute.routeStops(stopsForRoute).prefersStacking == true)
        #expect(AppSheetRoute.searchResults(response).prefersStacking == true)
        #expect(AppSheetRoute.nearbyStops(coordinate: CLLocationCoordinate2D(latitude: 1, longitude: 2)).prefersStacking == true)
    }

    @Test func `Map item route offers only the medium detent`() {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 1, longitude: 2)))
        let config = AppSheetRoute.mapItem(item).detentConfiguration

        #expect(config.detents == [.medium])
        #expect(config.initialDetent == .medium)
    }

    @Test func `Route stops route opens at medium so the polyline stays visible`() throws {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        let config = AppSheetRoute.routeStops(stopsForRoute).detentConfiguration

        #expect(config.detents == [.medium, .large])
        #expect(config.initialDetent == .medium)
    }

    /// These sheets leave dismissal to the drag-down gesture, which
    /// `dismissStackedLayer` keeps in sync with `stackedEntries`; only a route
    /// with its own Close, like the stop sheet, may lock it.
    @Test func `Stacked search routes allow interactive dismissal`() throws {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: 1, longitude: 2)))
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
        let response = SearchResponse(request: SearchRequest(query: "q", type: .route), results: [], boundingRegion: nil, error: nil)

        #expect(AppSheetRoute.mapItem(item).detentConfiguration.isDismissDisabled == false)
        #expect(AppSheetRoute.routeStops(stopsForRoute).detentConfiguration.isDismissDisabled == false)
        #expect(AppSheetRoute.searchResults(response).detentConfiguration.isDismissDisabled == false)
        #expect(AppSheetRoute.nearbyStops(coordinate: CLLocationCoordinate2D(latitude: 1, longitude: 2)).detentConfiguration.isDismissDisabled == false)
    }

    @Test func `Trip details id with destinationStopID includes destination suffix`() throws {
        let bare = try tripRoute(tripID: "trip_42", stopID: "stop_1")
        let withDest = AppSheetRoute.tripDetails(try Fixtures.tripConvertible(stopID: "stop_1", tripID: "trip_42"), destinationStopID: "dest_99")
        #expect(bare.id == "tripDetails-trip_42")
        #expect(withDest.id == "tripDetails-trip_42-dest_99")
        #expect(bare.id != withDest.id)
    }

    @Test func `OnDemandService and OnDemandPicker embed service and payload identifiers`() throws {
        let services = try Fixtures.loadRESTAPIPayload(
            type: [OnDemandService].self,
            fileName: "ondemand_services_for_agency_charlevoix.json"
        )
        let service = try #require(services.first)

        let routeService = AppSheetRoute.onDemandService(service)
        #expect(routeService.id == "onDemandService-\(service.id)")

        let request = OnDemandPickerRequest(
            matches: [],
            scope: .insideOnly,
            source: .rider,
            coordinate: CLLocationCoordinate2D(latitude: 45.3, longitude: -85.2)
        )
        let payload = OnDemandPickerPayload(request: request, locality: nil)
        let routePicker = AppSheetRoute.onDemandPicker(payload)
        #expect(routePicker.id == "onDemandPicker-\(payload.id)")
    }

    // MARK: - Stop Details Accessors

    @Test func `isStopDetails identifies stop details routes`() {
        let stop = AppSheetRoute.stopDetails(stopID: "1_75403")
        #expect(stop.isStopDetails)

        #expect(!AppSheetRoute.home.isStopDetails)
        #expect(!AppSheetRoute.search.isStopDetails)
    }

    // MARK: - Trip suggestions

    private func suggestionCandidate(_ id: String) -> TripSuggestionCandidate {
        TripSuggestionCandidate(
            id: id, tripID: "trip_\(id)", vehicleID: id, routeShortName: "10", headsign: nil,
            routeType: .bus, agencyName: nil, routeColor: nil, routeTextColor: nil, serviceDate: nil,
            sighting: VehicleSighting(coordinate: CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3), fixTime: Date(), heading: nil),
            arrivalDeparture: nil
        )
    }

    @Test func `Choose a Bus is a stacked medium sheet keyed on its vehicles`() {
        let route = AppSheetRoute.tripSuggestions([suggestionCandidate("1_4521"), suggestionCandidate("1_3807")])
        #expect(route.id == "tripSuggestions-1_4521_1_3807")
        #expect(route.prefersStacking)
        #expect(route.detentConfiguration.detents == [.medium, .large])
        #expect(route.detentConfiguration.initialDetent == .medium)
        #expect(route.sheetBackground == .plain)
    }

    // MARK: - Exhaustiveness guard

    /// Adding a new `AppSheetRoute` case must fail to compile here, forcing
    /// the author to extend the id / stacking / detent tests above.
    private func exhaustivenessGuard(_ route: AppSheetRoute) {
        switch route {
        case .home, .search, .nearbyAll, .recentStopsAll, .bookmarksAll,
             .stopDetails, .tripPlanner, .tripDetails,
             .tripSuggestions, .transitAlert, .more, .settings, .mapSettings,
             .rentalDetail, .rentalCluster, .onDemandService, .onDemandPicker,
             .searchResults, .mapItem, .routeStops, .nearbyStops:
            break
        }
    }
}
