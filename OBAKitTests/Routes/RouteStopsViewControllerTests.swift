//
//  RouteStopsViewControllerTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit
import SwiftUI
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
        Fixtures.stubTripsForRoute(dataLoader: dataLoader)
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

    /// Route 44 with its second direction cut down to five stops, so the two
    /// directions can be told apart by counting rows.
    private func loadRoute44WithShortReturn() throws -> StopsForRoute {
        try Fixtures.loadStopsForRoute { groups in
            let ids = groups[1]["stopIds"] as? [String] ?? []
            groups[1]["stopIds"] = Array(ids.prefix(5))
        }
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

    /// Route 44 has two directions of 32 stops, so the picker leads the list.
    @Test func `Schedule comes above the stops, under the direction picker`() async throws {
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: try loadRoute44(), delegate: nil)
        host(controller)

        await poll(until: { self.listRows(in: controller) == [1, 1, 32] }, "The list never showed the picker, Schedule, and one direction's stops")
        #expect(listRows(in: controller) == [1, 1, 32])
    }

    /// OBA 2.0.x has no schedule-for-route, and a route sheet has no stop to fall
    /// back to. San Diego's fixture server reports 2.0.
    @Test func `Schedule is hidden on a server without route schedules`() async throws {
        let application = makeApplication()
        application.regionsService.currentRegion = try #require(application.regionsService.find(id: 11))
        let controller = RouteStopsViewController(application: application, stopsForRoute: try loadRoute44(), delegate: nil)
        host(controller)

        await poll(until: { self.listRows(in: controller) == [1, 32] }, "The list never showed the picker and the stops alone")
        #expect(listRows(in: controller) == [1, 32])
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
        let row = try #require(RouteStopsRow.rows(from: stopsForRoute, directionID: nil).last)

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

    // MARK: - Directions

    @Test func `The list opens on the route's first direction`() throws {
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: try loadRoute44(), delegate: nil)

        #expect(controller.selectedDirectionID == 0)
        #expect(controller.hostingController.rootView.selectedDirectionID == 0)
    }

    @Test func `Picking a direction lists its stops`() async throws {
        let stopsForRoute = try loadRoute44WithShortReturn()
        let inbound = try #require(stopsForRoute.directions.last)
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)
        await poll(until: { self.listRows(in: controller) == [1, 1, 32] }, "The list never showed the first direction")

        controller.hostingController.rootView.onSelectDirection(inbound)

        #expect(controller.selectedDirectionID == 1)
        await poll(until: { self.listRows(in: controller) == [1, 1, 5] }, "The list never showed the direction that was picked")
        #expect(listRows(in: controller) == [1, 1, 5])
    }

    /// The classic map draws the searched route; the list tells it which direction.
    @Test func `Picking a direction draws it on the classic map`() throws {
        let application = makeApplication()
        let stopsForRoute = try loadRoute44()
        let inbound = try #require(stopsForRoute.directions.last)
        let inboundStopIDs = Set(inbound.stops.map(\.id))
        let inboundPolylines = inbound.polylines
        let manager = application.mapRegionManager
        manager.mapView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        manager.searchResponse = SearchResponse(
            request: SearchRequest(query: "44", type: .route),
            results: [stopsForRoute],
            boundingRegion: nil,
            error: nil
        )
        let controller = RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)

        controller.hostingController.rootView.onSelectDirection(inbound)

        let plottedStopIDs = Set(manager.mapView.annotations.compactMap { ($0 as? Stop)?.id })
        #expect(plottedStopIDs == inboundStopIDs)
        let overlays = manager.mapView.overlays
        #expect(overlays.count == inboundPolylines.count)
        let drawsInbound = overlays.allSatisfy { overlay in inboundPolylines.contains { $0 === overlay } }
        #expect(drawsInbound)
    }

    @Test func `A route with one direction has no picker`() async throws {
        let stopsForRoute = try Fixtures.loadStopsForRoute { groups in
            groups.removeLast()
        }
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)

        await poll(until: { self.listRows(in: controller) == [1, 32] }, "The list never showed Schedule and the one direction's stops")
        #expect(listRows(in: controller) == [1, 32])
    }

    /// Three directions do not fit a segmented control, so the picker is a menu
    /// behind a row of its own. It is still one row, above Schedule.
    @Test func `A route with three directions keeps its picker to one row`() async throws {
        let stopsForRoute = try Fixtures.loadStopsForRoute { groups in
            groups.append(groups[0])
        }
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)

        #expect(stopsForRoute.directions.count == 3)
        await poll(until: { self.listRows(in: controller) == [1, 1, 32] }, "The list never showed the picker, Schedule, and one direction's stops")
        #expect(listRows(in: controller) == [1, 1, 32])
    }

    @Test func `A route with no groupings lists every stop, with no picker`() async throws {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json") { entry in
            entry["stopGroupings"] = [[String: Any]]()
        }
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)

        #expect(controller.selectedDirectionID == nil)
        await poll(until: { self.listRows(in: controller) == [1, 63] }, "The list never showed Schedule and every stop")
        #expect(listRows(in: controller) == [1, 63])
    }

    // MARK: - The panel sheet

    /// Puts the map panel's sheet for a route on screen, in a window of its own
    /// that the caller keeps and hides.
    private func hostPanelSheet(_ sheet: RouteStopsSheetView) -> (host: UIViewController, window: UIWindow) {
        let coordinator = SheetCoordinatorReference(SheetCoordinator<AppSheetRoute>(root: .home))
        let host = UIHostingController(rootView: sheet.environmentObject(coordinator))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.isHidden = false
        host.view.layoutIfNeeded()
        return (host, window)
    }

    /// Both layouts show `RouteStopsView`, each holding the direction for its own
    /// map. They have to open on the same direction and follow a pick the same way.
    @Test func `The classic list and the panel sheet show the same direction`() async throws {
        let application = makeApplication()
        let stopsForRoute = try loadRoute44WithShortReturn()
        let inbound = try #require(stopsForRoute.directions.last)

        let displayModel = MapSearchDisplayModel()
        displayModel.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))
        let sheet = RouteStopsSheetView(stopsForRoute: stopsForRoute, displayModel: displayModel, application: application)
        let panel = hostPanelSheet(sheet)
        defer { panel.window.isHidden = true }
        let controller = RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)
        host(controller)

        #expect(sheet.selectedDirectionID == controller.selectedDirectionID)
        await poll(until: { self.listRows(in: controller) == [1, 1, 32] }, "The classic list never showed the first direction")
        await poll(until: { self.listRows(in: panel.host) == [1, 1, 32] }, "The panel sheet never showed the first direction")
        #expect(listRows(in: panel.host) == listRows(in: controller))

        controller.hostingController.rootView.onSelectDirection(inbound)
        sheet.select(inbound)

        #expect(controller.selectedDirectionID == 1)
        #expect(sheet.selectedDirectionID == 1)
        await poll(until: { self.listRows(in: controller) == [1, 1, 5] }, "The classic list never showed the picked direction")
        await poll(until: { self.listRows(in: panel.host) == [1, 1, 5] }, "The panel sheet never showed the picked direction")
        #expect(listRows(in: panel.host) == listRows(in: controller))
    }

    // MARK: - Saving the route

    /// The button that saves the route, from the title bar SwiftUI builds for a
    /// hosted page.
    private func saveButton(in controller: UIViewController) -> UIBarButtonItem? {
        func navigationController(in controller: UIViewController) -> UINavigationController? {
            (controller as? UINavigationController) ?? controller.children.lazy.compactMap(navigationController).first
        }
        let item = navigationController(in: controller)?.topViewController?.navigationItem
        return item?.trailingItemGroups.first?.barButtonItems.first
    }

    private func tap(_ button: UIBarButtonItem?) throws {
        let button = try #require(button)
        UIApplication.shared.sendAction(try #require(button.action), to: button.target, from: nil, for: nil)
    }

    /// The Bookmarks list and both layouts' pages read `Application.savedRoutes`.
    @Test func `The page's button and the saved routes list follow each other, on both layouts`() async throws {
        let application = makeApplication()
        let stopsForRoute = try loadRoute44()
        let sheet = RouteStopsSheetView(stopsForRoute: stopsForRoute, displayModel: MapSearchDisplayModel(), application: application)
        let panel = hostPanelSheet(sheet)
        defer { panel.window.isHidden = true }
        let classic = RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)
        host(classic)
        let titles = { [self.saveButton(in: classic)?.title, self.saveButton(in: panel.host)?.title] }
        await poll(until: { titles() == ["Add Bookmark", "Add Bookmark"] }, "The pages never offered to save the route")

        try tap(saveButton(in: classic))
        #expect(application.savedRoutes.routes.map(\.route.id) == ["1_44"])
        await poll(until: { titles() == ["Delete Bookmark", "Delete Bookmark"] }, "The buttons never showed the route as saved")

        // What a row's Delete does.
        application.savedRoutes.delete(try #require(application.savedRoutes.routes.first))
        await poll(until: { titles() == ["Add Bookmark", "Add Bookmark"] }, "The buttons still show a route deleted from the list")

        try tap(saveButton(in: panel.host))
        await poll(until: { titles() == ["Delete Bookmark", "Delete Bookmark"] }, "The buttons never showed the route as saved again")
        try tap(saveButton(in: panel.host))
        #expect(application.savedRoutes.routes.isEmpty)
    }

    /// The agency can rename a route after the rider saves it.
    @Test func `Opening a saved route's page updates its stored copy`() async throws {
        let application = makeApplication()
        let old = try RouteEntityMappingTests.makeRoute(id: "1_44", shortName: "43")
        application.userDataStore.add(savedRoute: SavedRoute(regionIdentifier: 1, route: old))

        host(RouteStopsViewController(application: application, stopsForRoute: try loadRoute44(), delegate: nil))

        await poll(until: { application.savedRoutes.routes.map(\.route.shortName) == ["44"] }, "The stored copy kept its old name")
        #expect(application.userDataStore.savedRoutes.first?.route.agency?.name == "Metro Transit")
    }

    @Test func `A page whose route is unresolved has nothing to save`() async throws {
        let controller = RouteStopsViewController(application: makeApplication(), stopsForRoute: try unresolvedStopsForRoute(), delegate: nil)
        host(controller)
        try await Task.sleep(for: .milliseconds(300))

        #expect(saveButton(in: controller) == nil)
    }

    // MARK: - Recent routes

    /// Coming back from a stop or trip opened from the list shows this page again,
    /// which isn't another visit.
    @Test func `Opening a route's page makes it a recent route, and coming back to it doesn't move it`() throws {
        let application = makeApplication()
        let store = application.userDataStore
        let data = Fixtures.loadData(file: "stops_for_route_1_44.json")
        let stopsForRoute = try JSONDecoder.RESTDecoder(regionIdentifier: 1).decode(RESTAPIResponse<StopsForRoute>.self, from: data).entry
        let controller = RouteStopsViewController(application: application, stopsForRoute: stopsForRoute, delegate: nil)
        #expect(store.recentRoutes.isEmpty)

        host(controller)
        #expect(store.recentRoutes(in: application.currentRegion).map(\.shortName) == ["44"])

        store.addRecentRoute(try RouteEntityMappingTests.makeRoute(id: "1_8", shortName: "8", region: 1))
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        #expect(store.recentRoutes.map(\.shortName) == ["8", "44"])
    }

    // MARK: - Header and stops

    /// `StopsForRoute.route` and `.stops` are filled in by `HasReferences`; an
    /// unresolved payload must render a blank header and no rows, not trap.
    @Test func `Unresolved route renders no header and no rows`() throws {
        let stopsForRoute = try unresolvedStopsForRoute()

        #expect(RouteStopsView.title(for: stopsForRoute) == "")
        #expect(RouteStopsView.subtitle(for: stopsForRoute) == nil)
        #expect(RouteStopsRow.rows(from: stopsForRoute, directionID: nil).isEmpty)
    }

    @Test func `Resolved route renders its short name, agency, and stops`() throws {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(
            type: StopsForRoute.self,
            fileName: "stops_for_route_1_44.json"
        )

        #expect(RouteStopsView.title(for: stopsForRoute) == "44")
        #expect(RouteStopsView.subtitle(for: stopsForRoute) == "Metro Transit")

        let rows = RouteStopsRow.rows(from: stopsForRoute, directionID: nil)
        #expect(rows.count == 32)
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
