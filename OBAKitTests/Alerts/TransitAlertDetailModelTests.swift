//
//  TransitAlertDetailModelTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// An alert with whatever periods and routes a test gives it.
private struct RoutedAlert: TransitAlertViewModel {
    var periods: [TransitAlertActivePeriod] = []
    var routeIDs: Set<RouteID> = []
    var routes: Set<Route> = []

    func title(forLocale locale: Locale) -> String? { "Holiday service" }
    func body(forLocale locale: Locale) -> String? { "Trains run on a Sunday schedule." }
    func url(forLocale locale: Locale) -> URL? { URL(string: "https://www.soundtransit.org/holiday-service") }

    var activePeriods: [TransitAlertActivePeriod] { periods }
    var informedRouteIDs: Set<RouteID> { routeIDs }
    var affectedRoutes: Set<Route> { routes }
}

/// Stands in for the app's route cache.
@MainActor
private final class RouteCacheSpy {
    var routes: [Route] = []
    private(set) var requestedIDs: [[RouteID]] = []

    func routes(_ routeIDs: [RouteID]) -> [Route] {
        requestedIDs.append(routeIDs)
        return routes.filter { routeIDs.contains($0.id) }
    }
}

/// Stands in for the server's routes-for-agency call.
@MainActor
private final class RouteLoaderSpy {
    var routesByAgency: [String: [Route]] = [:]
    var failingAgencies: Set<String> = []
    private(set) var requestedAgencies: [String] = []

    func load(_ agencyID: String) async throws -> [Route] {
        requestedAgencies.append(agencyID)
        if failingAgencies.contains(agencyID) {
            throw URLError(.notConnectedToInternet)
        }
        return routesByAgency[agencyID] ?? []
    }
}

@Suite(.serialized)
@MainActor
struct TransitAlertDetailModelTests {

    private let pacific = TimeZone(identifier: "America/Los_Angeles")!
    private let tuesday = Date(timeIntervalSince1970: 1_797_973_500)  // Tue, Dec 22, 1:05 PM PST

    private func route(_ id: RouteID, _ shortName: String, longName: String? = nil) throws -> Route {
        var dictionary: [String: Any] = ["agencyId": "40", "id": id, "shortName": shortName, "type": 0]
        if let longName {
            dictionary["longName"] = longName
        }
        return try Fixtures.dictionaryToModel(type: Route.self, dictionary: dictionary)
    }

    private func makeModel(_ alert: TransitAlertViewModel, cache: RouteCacheSpy? = nil, loader: RouteLoaderSpy?) -> TransitAlertDetailModel {
        var cachedRoutes: TransitAlertDetailModel.CachedRoutes?
        if let cache {
            cachedRoutes = { routeIDs in cache.routes(routeIDs) }
        }
        var routeLoader: TransitAlertDetailModel.RouteLoader?
        if let loader {
            routeLoader = { agencyID in try await loader.load(agencyID) }
        }
        return TransitAlertDetailModel(
            alert: alert,
            locale: Locale(identifier: "en_US"),
            timeframe: TransitAlertTimeframe(timeZone: pacific, locale: Locale(identifier: "en_US"), deviceTimeZone: pacific),
            now: tuesday,
            cachedRoutes: cachedRoutes,
            routeLoader: routeLoader
        )
    }

    /// Route names as the page lists them, bound to a local so a failure prints strings.
    private func names(_ model: TransitAlertDetailModel) -> [String] {
        model.routes.map(TransitAlertDetailModel.displayName(of:))
    }

    // MARK: - Text and timeframe

    @Test func `The page carries the alert's text, link and timeframe`() throws {
        let christmas = try #require(TransitAlertActivePeriod(
            start: Date(timeIntervalSince1970: 1_798_110_000),
            end: Date(timeIntervalSince1970: 1_798_282_800)
        ))
        let model = makeModel(RoutedAlert(periods: [christmas]), loader: nil)

        #expect(model.content.title == "Holiday service")
        #expect(model.content.body == "Trains run on a Sunday schedule.")
        #expect(model.content.destinationURL == URL(string: "https://www.soundtransit.org/holiday-service"))

        let timeframe = model.timeframe
        #expect(timeframe.count == 1)
        #expect(timeframe.first?.contains("Dec 24") == true)
        #expect(timeframe.first?.contains("Dec 26") == true)
    }

    @Test func `An alert that gives no time has no timeframe`() {
        #expect(makeModel(RoutedAlert(), loader: nil).timeframe.isEmpty)
    }

    // MARK: - Routes

    @Test func `Routes the response described show at once, in route number order`() throws {
        let alert = RoutedAlert(
            routeIDs: ["40_10", "40_2", "40_TLINE", "40_100479"],
            routes: [try route("40_10", "10"), try route("40_2", "2"), try route("40_TLINE", "T Line"), try route("40_100479", "1 Line")]
        )
        let model = makeModel(alert, loader: nil)

        let shown = names(model)
        #expect(shown == ["1 Line", "2", "10", "T Line"])
    }

    @Test func `Routes missing from the response load from their agency, once`() async throws {
        let oneLine = try route("40_100479", "1 Line")
        let twoLine = try route("40_2LINE", "2 Line")
        let loader = RouteLoaderSpy()
        loader.routesByAgency["40"] = [oneLine, twoLine, try route("40_TLINE", "T Line"), try route("40_3LINE", "3 Line")]

        let alert = RoutedAlert(routeIDs: ["40_100479", "40_2LINE", "40_TLINE"], routes: [oneLine, twoLine])
        let model = makeModel(alert, loader: loader)

        let before = names(model)
        #expect(before == ["1 Line", "2 Line"])

        await model.loadUnresolvedRoutes()
        let after = names(model)
        #expect(after == ["1 Line", "2 Line", "T Line"], "The agency's other routes stay off the page")

        await model.loadUnresolvedRoutes()
        let requested = loader.requestedAgencies
        #expect(requested == ["40"])
    }

    @Test func `Each agency with a missing route is asked once, and only those agencies`() async throws {
        let loader = RouteLoaderSpy()
        let alert = RoutedAlert(
            routeIDs: ["1_100", "1_200", "40_TLINE", "29_500"],
            routes: [try route("29_500", "500")]
        )
        let model = makeModel(alert, loader: loader)

        await model.loadUnresolvedRoutes()

        let requested = loader.requestedAgencies
        #expect(requested == ["1", "40"])
    }

    @Test func `REST alert routes use the supplied agency ID containing an underscore`() async throws {
        let alert = try Fixtures.dictionaryToModel(type: ServiceAlert.self, dictionary: [
            "id": "notice-a", "creationTime": 0, "reason": "other", "severity": "normal",
            "activeWindows": [], "publicationWindows": [], "consequences": [],
            "allAffects": [
                ["agencyId": "CITY_TRANSIT", "routeId": "CITY_TRANSIT_11"],
                ["agencyId": "CITY_TRANSIT", "routeId": "CITY_TRANSIT_12_loop"],
                ["routeId": "40_2LINE"]
            ]
        ])
        let loader = RouteLoaderSpy()
        loader.routesByAgency["CITY_TRANSIT"] = [try route("CITY_TRANSIT_11", "11"), try route("CITY_TRANSIT_12_loop", "12")]
        loader.routesByAgency["40"] = [try route("40_2LINE", "2 Line")]
        let model = makeModel(alert, loader: loader)

        await model.loadUnresolvedRoutes()

        #expect(loader.requestedAgencies == ["40", "CITY_TRANSIT"])
        #expect(names(model) == ["2 Line", "11", "12"])
    }

    @Test func `Nothing is requested when the response described every route`() async throws {
        let loader = RouteLoaderSpy()
        let alert = RoutedAlert(routeIDs: ["40_2LINE"], routes: [try route("40_2LINE", "2 Line")])
        let model = makeModel(alert, loader: loader)

        await model.loadUnresolvedRoutes()

        let requested = loader.requestedAgencies
        #expect(requested.isEmpty)
    }

    @Test func `A failed request keeps the routes already shown`() async throws {
        let loader = RouteLoaderSpy()
        loader.failingAgencies = ["40"]
        let alert = RoutedAlert(routeIDs: ["40_100479", "40_TLINE"], routes: [try route("40_100479", "1 Line")])
        let model = makeModel(alert, loader: loader)

        await model.loadUnresolvedRoutes()

        let shown = names(model)
        #expect(shown == ["1 Line"])
    }

    @Test func `A route its agency doesn't list stays off the page`() async throws {
        let loader = RouteLoaderSpy()
        loader.routesByAgency["40"] = [try route("40_TLINE", "T Line")]
        let model = makeModel(RoutedAlert(routeIDs: ["40_TLINE", "40_RETIRED"]), loader: loader)

        await model.loadUnresolvedRoutes()

        let shown = names(model)
        #expect(shown == ["T Line"])
    }

    @Test func `Without a region to ask, the routes the response described are all there is`() async throws {
        let model = makeModel(RoutedAlert(routeIDs: ["40_2LINE", "40_TLINE"], routes: [try route("40_2LINE", "2 Line")]), loader: nil)

        await model.loadUnresolvedRoutes()

        let shown = names(model)
        #expect(shown == ["2 Line"])
    }

    @Test func `An alert from the regional feed gets every route from its agency`() async throws {
        let agencies = try Fixtures.loadRESTAPIPayload(type: [AgencyWithCoverage].self, fileName: "agencies_with_coverage.json")
        let soundTransit = try #require(agencies.first { $0.agencyID == "40" })

        var alert = TransitRealtime_Alert()
        alert.informedEntity = ["TLINE", "100479", "2LINE"].map { routeID in
            var selector = TransitRealtime_EntitySelector()
            selector.agencyID = "40"
            selector.routeID = routeID
            return selector
        }
        var citySelector = TransitRealtime_EntitySelector()
        citySelector.agencyID = "CITY_TRANSIT"
        citySelector.routeID = "11"
        alert.informedEntity.append(citySelector)
        var feedEntity = TransitRealtime_FeedEntity()
        feedEntity.id = "40_21696"
        feedEntity.alert = alert
        let agencyAlert = try AgencyAlert(feedEntity: feedEntity, agency: soundTransit)

        let loader = RouteLoaderSpy()
        loader.routesByAgency["40"] = [try route("40_TLINE", "T Line"), try route("40_100479", "1 Line"), try route("40_2LINE", "2 Line")]
        loader.routesByAgency["CITY_TRANSIT"] = [try route("CITY_TRANSIT_11", "11")]
        let model = makeModel(agencyAlert, loader: loader)
        #expect(model.routes.isEmpty)

        await model.loadUnresolvedRoutes()

        let shown = names(model)
        #expect(shown == ["1 Line", "2 Line", "11", "T Line"])
        #expect(loader.requestedAgencies == ["40", "CITY_TRANSIT"])
    }

    // MARK: - Route cache

    @Test func `Routes the cache has show without a request`() async throws {
        let cache = RouteCacheSpy()
        cache.routes = [try route("40_TLINE", "T Line"), try route("40_3LINE", "3 Line")]
        let loader = RouteLoaderSpy()
        let alert = RoutedAlert(routeIDs: ["40_100479", "40_TLINE"], routes: [try route("40_100479", "1 Line")])
        let model = makeModel(alert, cache: cache, loader: loader)

        await model.loadUnresolvedRoutes()

        let shown = names(model)
        #expect(shown == ["1 Line", "T Line"])
        let asked = cache.requestedIDs
        #expect(asked == [["40_TLINE"]], "The cache is asked only for routes the response left out")
        let requested = loader.requestedAgencies
        #expect(requested.isEmpty)
    }

    @Test func `Only agencies with routes the cache lacks are requested`() async throws {
        let cache = RouteCacheSpy()
        cache.routes = [try route("40_TLINE", "T Line")]
        let loader = RouteLoaderSpy()
        loader.routesByAgency["1"] = [try route("1_100", "100"), try route("1_200", "200")]
        loader.routesByAgency["40"] = [try route("40_TLINE", "T Line")]
        let model = makeModel(RoutedAlert(routeIDs: ["40_TLINE", "1_100"]), cache: cache, loader: loader)

        await model.loadUnresolvedRoutes()

        let shown = names(model)
        #expect(shown == ["100", "T Line"])
        let requested = loader.requestedAgencies
        #expect(requested == ["1"])
    }

    @Test func `Routes the cache doesn't have still load from their agency`() async throws {
        let cache = RouteCacheSpy()
        let loader = RouteLoaderSpy()
        loader.routesByAgency["40"] = [try route("40_TLINE", "T Line")]
        let model = makeModel(RoutedAlert(routeIDs: ["40_TLINE"]), cache: cache, loader: loader)

        await model.loadUnresolvedRoutes()

        let shown = names(model)
        #expect(shown == ["T Line"])
        let asked = cache.requestedIDs
        #expect(asked == [["40_TLINE"]])
        let requested = loader.requestedAgencies
        #expect(requested == ["40"])
    }

    @Test func `A route ID's agency is everything before its first underscore`() {
        #expect(TransitAlertDetailModel.agencyID(of: "40_TLINE") == "40")
        #expect(TransitAlertDetailModel.agencyID(of: "1_100_A") == "1")
        #expect(TransitAlertDetailModel.agencyID(of: "TLINE") == nil)
        #expect(TransitAlertDetailModel.agencyID(of: "_TLINE") == nil)
    }

    @Test func `A route with no short name goes by its long name`() throws {
        let tacoma = try route("40_TLINE", "", longName: "Tacoma Dome - St Joseph")
        #expect(TransitAlertDetailModel.displayName(of: tacoma) == "Tacoma Dome - St Joseph")
    }
}

// MARK: - Hosting

/// How the UIKit paths host the page: pushed with the back button, or presented
/// with a Close button.
@Suite(.serialized)
@MainActor
final class TransitAlertPageHostingTests: OBATestCase {

    private func makeApplication() -> Application {
        buildApplication(queue: OperationQueue(), dataLoader: MockDataLoader(testName: name))
    }

    @Test func `A pushed page leaves closing to the back button`() {
        let controller = TransitAlertDetailView.makePushedController(alert: RoutedAlert(), application: makeApplication())

        #expect(controller.rootView.onClose == nil)
        #expect(controller.title == Strings.serviceAlert)
    }

    @Test(.timeLimit(.minutes(1)))
    func `A presented page's Close button dismisses it`() async throws {
        let root = UIViewController()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        let controller = TransitAlertDetailView.makePresentedController(alert: RoutedAlert(), application: makeApplication())
        root.present(controller, animated: false)
        #expect(root.presentedViewController === controller)

        let onClose = try #require(controller.rootView.onClose)
        onClose()

        while root.presentedViewController != nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(root.presentedViewController == nil)
    }

    @Test func `A presented page is freed once released`() {
        let application = makeApplication()
        weak var weakController: UIHostingController<TransitAlertDetailView>?

        autoreleasepool {
            let controller = TransitAlertDetailView.makePresentedController(alert: RoutedAlert(), application: application)
            weakController = controller
            _ = controller.view
        }

        #expect(weakController == nil, "The Close button must not keep its page alive")
    }
}
