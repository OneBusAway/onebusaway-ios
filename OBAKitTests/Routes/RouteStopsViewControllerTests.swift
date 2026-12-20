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

/// The classic layout's route stop list, read back from the hosted SwiftUI list
/// it shows: rows are counted on the `List`'s collection view, and taps are driven
/// through the closures the controller hands that list.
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

    private final class RecordingModalDelegate: NSObject, ModalDelegate {
        var dismissed: [UIViewController] = []

        func dismissModalController(_ controller: UIViewController) {
            dismissed.append(controller)
        }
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

    /// Puts `controller` on screen, where SwiftUI builds the list.
    private func host(_ controller: UIViewController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        controller.view.layoutIfNeeded()
    }

    /// Rows per section of the hosted `List`, or none when no list is on screen.
    /// Read from its collection view: SwiftUI's accessibility elements only exist
    /// while the simulator's accessibility runtime is on.
    private func listRows(in controller: UIViewController) -> [Int] {
        guard let collectionView = controller.view.nearestDescendantScrollView() as? UICollectionView else { return [] }
        collectionView.layoutIfNeeded()
        return (0..<collectionView.numberOfSections).map { collectionView.numberOfItems(inSection: $0) }
    }

    // MARK: - Schedule

    @Test func `Schedule comes first, above the stops`() async throws {
        let stopsForRoute = try loadRoute44()
        let stopCount = try #require(stopsForRoute.stops?.count)
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)

        await poll(until: { self.listRows(in: controller) == [1, stopCount] }, "The list never showed a Schedule row above the stops")
        #expect(listRows(in: controller) == [1, stopCount])
    }

    /// OBA 2.0.x has no schedule-for-route, and a route sheet has no stop to fall
    /// back to. San Diego's fixture server reports 2.0.
    @Test func `Schedule is hidden on a server without route schedules`() async throws {
        let application = makeApplication()
        application.regionsService.currentRegion = try #require(application.regionsService.find(id: 11))
        let stopsForRoute = try loadRoute44()
        let stopCount = try #require(stopsForRoute.stops?.count)
        let controller = RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)

        await poll(until: { self.listRows(in: controller) == [stopCount] }, "The list never showed the stops alone")
        #expect(listRows(in: controller) == [stopCount])
    }

    /// An empty state takes the list's place, Schedule row and all, as in the panel.
    @Test func `A route with no stops shows no list`() async throws {
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: try unresolvedStopsForRoute(), delegate: nil)
        host(controller)
        try await Task.sleep(for: .milliseconds(300))

        #expect(listRows(in: controller).isEmpty)
    }

    @Test func `Schedule opens the route's own schedule`() async throws {
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: try loadRoute44(), delegate: nil)
        host(controller)

        controller.hostingController.rootView.onShowSchedule("1_44")

        await poll(until: { controller.presentedViewController != nil }, "Schedule presented nothing")
        let routeID = (controller.presentedViewController as? ScheduleForRouteViewController)?.routeID
        #expect(routeID == "1_44")
    }

    // MARK: - Actions

    /// In the classic layout the panel sits in the map's navigation stack, which the
    /// stop page is pushed onto.
    @Test func `Tapping a stop opens its stop page`() throws {
        let stopsForRoute = try loadRoute44()
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: stopsForRoute, delegate: nil)
        let navigation = UINavigationController(rootViewController: controller)
        let row = try #require(RouteStopsRow.rows(from: stopsForRoute).last)

        controller.hostingController.rootView.onSelectStop(row)

        #expect(navigation.viewControllers.count == 2)
        let stopPage = try #require(navigation.viewControllers.last as? StopPageViewController)
        #expect(stopPage.viewModel.stopID == row.stopID)
    }

    @Test func `Close asks the delegate to dismiss the panel`() throws {
        let delegate = RecordingModalDelegate()
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: try loadRoute44(), delegate: delegate)

        controller.hostingController.rootView.onClose()

        #expect(delegate.dismissed.count == 1)
        #expect(delegate.dismissed.first === controller)
    }

    // MARK: - Header and stops

    /// `StopsForRoute.route` and `.stops` are filled in by `HasReferences`; an
    /// unresolved payload must render a blank header and no rows, not trap.
    @Test func `Unresolved route renders no header and no rows`() throws {
        let stopsForRoute = try unresolvedStopsForRoute()

        #expect(RouteStopsView.title(for: stopsForRoute) == "")
        #expect(RouteStopsView.subtitle(for: stopsForRoute) == nil)
        #expect(RouteStopsRow.rows(from: stopsForRoute).isEmpty)
    }

    @Test func `Resolved route renders its short name, agency, and stops`() throws {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(
            type: StopsForRoute.self,
            fileName: "stops_for_route_1_44.json"
        )

        #expect(RouteStopsView.title(for: stopsForRoute) == "44")
        #expect(RouteStopsView.subtitle(for: stopsForRoute) == "Metro Transit")

        let rows = RouteStopsRow.rows(from: stopsForRoute)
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

        #expect(RouteStopsView.title(for: stopsForRoute) == "44")
        #expect(RouteStopsView.subtitle(for: stopsForRoute) == nil)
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

        #expect(RouteStopsView.title(for: stopsForRoute) == "Tahlequah - Point Defiance")
        #expect(RouteStopsView.subtitle(for: stopsForRoute) == "Washington State Ferries")
    }
}
