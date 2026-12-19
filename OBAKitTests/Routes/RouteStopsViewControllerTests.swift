//
//  RouteStopsViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// The header and row mapping that `RouteStopsViewController` renders, asserted
/// without a view host — the UIKit counterpart of `RouteStopsSheetViewTests`.
@MainActor
@Suite(.serialized)
final class RouteStopsViewControllerTests: OBATestCase {

    private let queue = OperationQueue()
    private var window: UIWindow?

    isolated deinit {
        queue.cancelAllOperations()
        window?.rootViewController = nil
        window?.isHidden = true
    }

    /// Puget Sound, whose server has schedule-for-route.
    private func makeApplication() -> Application {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.onUnmatchedRequest = MockDataLoader.throwOnUnmatchedRequest
        dataLoader.mock(data: Fixtures.loadData(file: "schedule-for-route_1_100223.json")) { request in
            request.url?.path.contains("/schedule-for-route/") ?? false
        }
        return buildApplication(queue: queue, dataLoader: dataLoader)
    }

    private func loadRoute44() throws -> StopsForRoute {
        try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
    }

    private func sections(_ stopsForRoute: StopsForRoute, application: Application) -> [OBAListViewSection] {
        RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)
            .items(for: OBAListView())
    }

    private func unresolvedStopsForRoute(routeID: String = "missing_route") throws -> StopsForRoute {
        try Fixtures.dictionaryToModel(
            type: StopsForRoute.self,
            dictionary: [
                "routeId": routeID,
                "polylines": [],
                "stopIds": ["missing_stop"],
                "stopGroupings": []
            ]
        )
    }

    // MARK: - Schedule

    @Test func `Schedule comes first, above the stops`() throws {
        let sections = sections(try loadRoute44(), application: makeApplication())

        #expect(sections.map(\.id) == ["schedule", "stops"])
        let titles = sections.first?.contents.compactMap { $0.as(OBAListRowView.DefaultViewModel.self)?.title }
        #expect(titles == [.string(Strings.schedule)])
    }

    /// OBA 2.0.x has no schedule-for-route, and a route sheet has no stop to fall
    /// back to. San Diego's fixture server reports 2.0.
    @Test func `Schedule is hidden on a server without route schedules`() throws {
        let application = makeApplication()
        application.regionsService.currentRegion = try #require(application.regionsService.find(id: 11))

        #expect(sections(try loadRoute44(), application: application).map(\.id) == ["stops"])
    }

    /// The panel sheet shows its empty state instead of a list here.
    @Test func `Schedule is hidden when the route has no stops`() throws {
        let sections = sections(try unresolvedStopsForRoute(), application: makeApplication())

        #expect(sections.map(\.id) == ["stops"])
    }

    @Test func `Schedule opens the route's own schedule`() async throws {
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: try loadRoute44(), delegate: nil)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.isHidden = false
        self.window = window

        let row = try #require(
            controller.items(for: OBAListView()).first?.contents.first?.as(OBAListRowView.DefaultViewModel.self)
        )
        row.onSelectAction?(row)

        var presented = controller.presentedViewController
        for _ in 0..<20 where presented == nil {
            try await Task.sleep(for: .milliseconds(50))
            presented = controller.presentedViewController
        }
        let routeID = (presented as? ScheduleForRouteViewController)?.routeID
        #expect(routeID == "1_44")
    }

    // MARK: - Header and stops

    /// `StopsForRoute.route` and `.stops` are filled in by `HasReferences`; an
    /// unresolved payload must render a blank header and no rows, not trap.
    @Test func `Unresolved route renders no header and no rows`() throws {
        let stopsForRoute = try unresolvedStopsForRoute()

        let rows = RouteStopsViewController.rows(for: stopsForRoute) { _ in }

        #expect(RouteStopsViewController.title(for: stopsForRoute) == "")
        #expect(RouteStopsViewController.subtitle(for: stopsForRoute) == nil)
        #expect(rows.isEmpty)
    }

    @Test func `Resolved route renders its short name, agency, and stops`() throws {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(
            type: StopsForRoute.self,
            fileName: "stops_for_route_1_44.json"
        )

        #expect(RouteStopsViewController.title(for: stopsForRoute) == "44")
        #expect(RouteStopsViewController.subtitle(for: stopsForRoute) == "Metro Transit")

        let rows = RouteStopsViewController.rows(for: stopsForRoute) { _ in }
        #expect(rows.count == (stopsForRoute.stops ?? []).count)
        #expect(!rows.isEmpty)
    }

    /// A resolved route whose agency reference is missing has no subtitle. Reading
    /// `Route.agency` as a non-optional would trap here.
    @Test func `Route without an agency renders no subtitle`() throws {
        let stopsForRoute = try unresolvedStopsForRoute(routeID: "route_without_agency")
        let references = try Fixtures.dictionaryToModel(
            type: References.self,
            dictionary: [
                "routes": [[
                    "agencyId": "missing_agency",
                    "id": "route_without_agency",
                    "shortName": "44",
                    "type": 3
                ]]
            ]
        )

        stopsForRoute.loadReferences(references, regionIdentifier: nil)

        #expect(RouteStopsViewController.title(for: stopsForRoute) == "44")
        #expect(RouteStopsViewController.subtitle(for: stopsForRoute) == nil)
    }

    /// Washington State Ferries routes have no short name. The header shows the long
    /// name, and the agency under it rather than the same name twice.
    @Test func `A route with no short name is titled by its long name`() throws {
        let stopsForRoute = try unresolvedStopsForRoute(routeID: "95_2116")
        let references = try Fixtures.dictionaryToModel(
            type: References.self,
            dictionary: [
                "agencies": [[
                    "id": "95", "name": "Washington State Ferries", "lang": "en", "phone": "",
                    "privateService": false, "timezone": "America/Los_Angeles", "url": "https://wsdot.wa.gov/ferries"
                ]],
                "routes": [[
                    "agencyId": "95",
                    "id": "95_2116",
                    "shortName": "",
                    "longName": "Tahlequah - Point Defiance",
                    "type": 4
                ]]
            ]
        )

        stopsForRoute.loadReferences(references, regionIdentifier: nil)

        #expect(RouteStopsViewController.title(for: stopsForRoute) == "Tahlequah - Point Defiance")
        #expect(RouteStopsViewController.subtitle(for: stopsForRoute) == "Washington State Ferries")
    }
}
