//
//  OpenRouteTests.swift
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

/// `Application`'s half of Open Route: the request, the region check, and
/// finding the route. Showing it is `ViewRouter.showRouteOnMap`, which
/// `ViewRouterTests` covers on both layouts.
@Suite(.serialized)
final class OpenRouteTests: OBATestCase {

    private static let otherRegionMessage = "This route is in a different region than the one you're using, so it can't be opened."

    private func makeApplication(_ dataLoader: MockDataLoader) -> Application {
        buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
    }

    private func stubStopsForRoute(_ dataLoader: MockDataLoader, data: Data = Fixtures.loadData(file: "stops_for_route_1_44.json")) {
        dataLoader.mock(data: data) { request in
            request.url?.path.contains("/api/where/stops-for-route/1_44") ?? false
        }
    }

    /// Open Route reaches `Application` only through this notification. Here
    /// the app has no root UI yet, so the route is held for it. Remove the
    /// observer and nothing is held.
    @Test func `An Open Route request is held until the app can show it`() async {
        let application = makeApplication(MockDataLoader(testName: name))

        OpenRouteRequest.post(RouteDestination(regionID: 1, routeID: "1_44"))

        await poll(until: { application.pendingRouteDestination != nil }, "Open Route request was never handled")
        #expect(application.pendingRouteDestination == RouteDestination(regionID: 1, routeID: "1_44"))
    }

    /// Looked up against this region's API, it would open the wrong route or
    /// none. Drop the region check and it is held, to be opened here.
    @Test func `A route from another region is dropped, and the rider told why`() async throws {
        let application = makeApplication(MockDataLoader(testName: name))
        let analytics = try #require(application.analytics as? AnalyticsMock)

        application.queueOrOpenRoute(RouteDestination(regionID: 999, routeID: "999_44"))

        #expect(application.pendingRouteDestination == nil)
        await poll(until: { analytics.reportedErrors.contains { $0.localizedDescription == Self.otherRegionMessage } }, "The rider was never told")
    }

    /// A cold launch, or onboarding, holds the route before a region has
    /// loaded, and the region that loads can be another. Drop the message from
    /// the drain and the rider is told nothing.
    @Test func `A held route from another region is dropped when drained, and the rider told why`() async throws {
        let application = makeApplication(MockDataLoader(testName: name))
        let analytics = try #require(application.analytics as? AnalyticsMock)
        application.pendingRouteDestination = RouteDestination(regionID: 999, routeID: "999_44")

        application.drainPendingRoute(isUIReady: true)

        let pending = application.pendingRouteDestination
        let opening = application.routeOpening
        #expect(pending == nil)
        #expect(opening == nil)
        await poll(until: { analytics.reportedErrors.contains { $0.localizedDescription == Self.otherRegionMessage } }, "The rider was never told")
    }

    /// Left held, the older route would open over this one at the next drain.
    /// The loader answers no request, so this route's lookup fails instead of
    /// showing it in the test host's window.
    @Test func `A route opened at once clears an older held one, so the drain opens nothing`() async throws {
        let application = makeApplication(MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest))
        application.pendingRouteDestination = RouteDestination(regionID: 1, routeID: "1_old")

        application.queueOrOpenRoute(RouteDestination(regionID: 1, routeID: "1_44"), isUIReady: true)
        let opening = try #require(application.routeOpening)
        let pending = application.pendingRouteDestination
        #expect(pending == nil)

        application.drainPendingRoute(isUIReady: true)

        let afterDrain = application.routeOpening
        #expect(afterDrain == opening)
        await opening.value
    }

    /// The rider asked for something else, so the older route must not open
    /// once it loads. Cancel it only when a newer route opens and a refused one
    /// leaves it running.
    @Test(.timeLimit(.minutes(1)))
    func `A newer route refused for another region stops an older one still loading`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(hangs: { $0.url?.path.contains("/api/where/stops-for-route/1_44") ?? false })
        let application = makeApplication(dataLoader)
        application.queueOrOpenRoute(RouteDestination(regionID: 1, routeID: "1_44"), isUIReady: true)
        let older = try #require(application.routeOpening)
        await poll(until: { dataLoader.recordedRequestURLs.contains { $0.path.contains("/api/where/stops-for-route/1_44") } }, "The older route lookup never started")

        application.queueOrOpenRoute(RouteDestination(regionID: 999, routeID: "999_44"), isUIReady: true)

        let cancelled = older.isCancelled
        try #require(cancelled, "The older lookup is still running, so its route can still open")
        await older.value
    }

    /// A rider who closes search doesn't want the route they had picked in it.
    @Test(.timeLimit(.minutes(1)))
    func `Cancelling a route stops it, loading or held, but not a newer one`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.mock(hangs: { $0.url?.path.contains("/api/where/stops-for-route/") ?? false })
        let application = makeApplication(dataLoader)
        let picked = RouteDestination(regionID: 1, routeID: "1_44")
        let newer = RouteDestination(regionID: 1, routeID: "1_8")

        application.queueOrOpenRoute(newer, isUIReady: true)
        let opening = try #require(application.routeOpening)
        application.cancelOpeningRoute(picked)
        #expect(!opening.isCancelled)
        application.cancelOpeningRoute(newer)
        #expect(opening.isCancelled)
        await opening.value

        application.queueOrOpenRoute(newer, isUIReady: false)
        application.cancelOpeningRoute(picked)
        #expect(application.pendingRouteDestination == newer)
        application.cancelOpeningRoute(newer)
        #expect(application.pendingRouteDestination == nil)
    }

    /// The rider asked for something else, so an older route still held for
    /// the UI must be dropped too. Clear `pendingRouteDestination` only when a
    /// route opens and the next drain opens the stale route instead.
    @Test func `A newer route refused for another region clears an older held one, so the drain opens nothing`() async throws {
        let dataLoader = MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest)
        let application = makeApplication(dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)

        application.queueOrOpenRoute(RouteDestination(regionID: 1, routeID: "1_old"), isUIReady: false)
        let held = application.pendingRouteDestination
        #expect(held == RouteDestination(regionID: 1, routeID: "1_old"))

        application.queueOrOpenRoute(RouteDestination(regionID: 999, routeID: "999_44"), isUIReady: false)

        let pending = application.pendingRouteDestination
        #expect(pending == nil)
        await poll(until: { analytics.reportedErrors.contains { $0.localizedDescription == Self.otherRegionMessage } }, "The rider was never told")

        application.drainPendingRoute(isUIReady: true)

        let opening = application.routeOpening
        #expect(opening == nil)
        #expect(!dataLoader.recordedRequestURLs.contains { $0.path.contains("/api/where/stops-for-route/") })
    }

    /// A region sync caches every route, so opening one costs no request. Skip
    /// the cache and the request this loader doesn't answer fails the lookup.
    @Test func `A cached route opens without a request`() async throws {
        let application = makeApplication(MockDataLoader(testName: name, onUnmatchedRequest: MockDataLoader.throwOnUnmatchedRequest))
        let cache = try #require(application.stopCacheRepository)
        let stop = Stop(id: "1_10914", name: "15th Ave NE", code: "", location: CLLocation(latitude: 47.65, longitude: -122.31), regionIdentifier: 1)
        stop.routes = [try RouteEntityMappingTests.makeRoute(id: "1_44", shortName: "44", description: "cached")]
        cache.saveStops([stop], regionId: 1)

        let route = await application.resolveRoute(RouteDestination(regionID: 1, routeID: "1_44"))

        #expect(route?.routeDescription == "cached")
    }

    @Test func `An uncached route is loaded with stops-for-route`() async {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForRoute(dataLoader)
        let application = makeApplication(dataLoader)

        let route = await application.resolveRoute(RouteDestination(regionID: 1, routeID: "1_44"))

        #expect(route?.id == "1_44")
        #expect(route?.routeDescription == "ballard/montlake")
    }

    @Test func `A route that fails to load opens nothing, and says so`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        stubStopsForRoute(dataLoader, data: Data("not json".utf8))
        let application = makeApplication(dataLoader)
        let analytics = try #require(application.analytics as? AnalyticsMock)
        let errorsBefore = analytics.reportedErrors.count

        let route = await application.resolveRoute(RouteDestination(regionID: 1, routeID: "1_44"))

        #expect(route == nil)
        #expect(analytics.reportedErrors.count > errorsBefore)
    }
}
