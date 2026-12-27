//
//  RouteStopsSheetViewTests.swift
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
@testable import OBAKit
@testable import OBAKitCore

/// Row mapping for the route-stops sheet, asserted without a view host.
@MainActor
@Suite(.serialized)
final class RouteStopsSheetViewTests: OBATestCase {

    private let queue = OperationQueue()

    isolated deinit {
        queue.cancelAllOperations()
    }

    /// Puget Sound, whose server has schedule-for-route.
    private func makeApplication() -> Application {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.onUnmatchedRequest = MockDataLoader.throwOnUnmatchedRequest
        return buildApplication(queue: queue, dataLoader: dataLoader)
    }

    private func loadStopsForRoute() throws -> StopsForRoute {
        try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json")
    }

    @Test func `Rows carry each stop name and id`() throws {
        let stopsForRoute = try loadStopsForRoute()
        let stops = try #require(stopsForRoute.directions.first).stops
        let rows = RouteStopsRow.rows(from: stopsForRoute, directionID: nil)

        #expect(rows.count == stops.count)
        let first = try #require(rows.first)
        let firstStop = try #require(stops.first)
        #expect(first.title == firstStop.name)
        #expect(first.stopID == firstStop.id)
    }

    /// The UIKit list showed the adjective form of the stop's cardinal direction as
    /// its subtitle; the SwiftUI rows keep it.
    @Test func `Rows use the adjective form of the stop direction`() throws {
        let stopsForRoute = try loadStopsForRoute()
        let rows = RouteStopsRow.rows(from: stopsForRoute, directionID: nil)
        let firstStop = try #require(stopsForRoute.directions.first?.stops.first)

        let expected = Formatters.adjectiveFormOfCardinalDirection(firstStop.direction) ?? ""
        #expect(rows.first?.subtitle == expected)
    }

    @Test func `Route rows show and speak the feed's wheelchair boarding status`() throws {
        let stops = try #require(try loadStopsForRoute().directions.first).stops
        let statuses = Dictionary(uniqueKeysWithValues: zip(stops.prefix(3).map(\.id), ["ACCESSIBLE", "NOT_ACCESSIBLE", "UNKNOWN"]))
        let fixture = Fixtures.loadData(file: "stops_for_route_1_44.json")
        var root = try #require(try JSONSerialization.jsonObject(with: fixture) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        var references = try #require(data["references"] as? [String: Any])
        let stopReferences = try #require(references["stops"] as? [[String: Any]])
        references["stops"] = stopReferences.map { record in
            var record = record
            if let id = record["id"] as? String, let status = statuses[id] {
                record["wheelchairBoarding"] = status
            }
            return record
        }
        data["references"] = references
        root["data"] = data
        let response = try JSONDecoder.RESTDecoder().decode(RESTAPIResponse<StopsForRoute>.self, from: JSONSerialization.data(withJSONObject: root))
        let rows = Array(RouteStopsRow.rows(from: response.entry, directionID: nil).prefix(3))

        #expect(rows.map(\.wheelchairBoarding) == [.accessible, .notAccessible, .unknown])
        let accessible = try #require(Formatters.wheelchairBoardingText(.accessible))
        let inaccessible = try #require(Formatters.wheelchairBoardingText(.notAccessible))
        #expect(rows.first?.accessibilityLabel.contains(accessible) == true)
        #expect(rows.dropFirst().first?.accessibilityLabel.contains(inaccessible) == true)
        let third = try #require(rows.last)
        #expect(third.accessibilityLabel == [third.title, third.subtitle].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// `StopsForRoute.stops` is an implicitly-unwrapped optional populated by
    /// `HasReferences`, so the rows must not force-unwrap it.
    @Test func `Rows are empty when stops have not been resolved`() throws {
        let stopsForRoute = try Fixtures.dictionaryToModel(
            type: StopsForRoute.self,
            dictionary: [
                "routeId": "1_44",
                "polylines": [],
                "stopIds": [],
                "stopGroupings": []
            ]
        )

        #expect(RouteStopsRow.rows(from: stopsForRoute, directionID: nil).isEmpty)
    }

    // MARK: - Directions

    /// Route 44 towards the University of Washington starts at 1_18085, where the
    /// Ballard direction ends.
    @Test func `Rows list one direction's stops in travel order`() throws {
        let stopsForRoute = try loadStopsForRoute()
        let inbound = try #require(stopsForRoute.directions.last)

        let rows = RouteStopsRow.rows(from: stopsForRoute, directionID: inbound.id)

        #expect(rows.map(\.stopID) == inbound.stops.map(\.id))
        #expect(rows.first?.stopID == "1_18085")
        #expect(rows.last?.stopID == "1_29242")
    }

    @Test func `The list opens on the route's first direction`() throws {
        let stopsForRoute = try loadStopsForRoute()
        let outbound = try #require(stopsForRoute.directions.first)

        let opened = RouteStopsView.direction(withID: nil, in: stopsForRoute)?.id
        let rows = RouteStopsRow.rows(from: stopsForRoute, directionID: nil)
        #expect(opened == 0)
        #expect(rows.map(\.stopID) == outbound.stops.map(\.id))
    }

    @Test func `A direction is found by its id, and an unknown id falls back to the first`() throws {
        let stopsForRoute = try loadStopsForRoute()

        let known = RouteStopsView.direction(withID: 1, in: stopsForRoute)?.id
        let unknown = RouteStopsView.direction(withID: 7, in: stopsForRoute)?.id
        #expect(known == 1)
        #expect(unknown == 0)
    }

    /// Without groupings there is nothing to say which way a stop faces, so the
    /// list is the one the server sent: every stop, in its order.
    @Test func `A route with no groupings lists every stop in the server's order`() throws {
        let stopsForRoute = try Fixtures.loadRESTAPIPayload(type: StopsForRoute.self, fileName: "stops_for_route_1_44.json") { entry in
            entry["stopGroupings"] = [[String: Any]]()
        }
        let flat = (stopsForRoute.stops ?? []).map(\.id)

        let opened = RouteStopsView.direction(withID: nil, in: stopsForRoute)?.id
        let rows = RouteStopsRow.rows(from: stopsForRoute, directionID: nil)
        #expect(opened == nil)
        #expect(rows.map(\.stopID) == flat)
        #expect(flat.count == 63)
    }

    @Test func `A direction is called by the server's name for it`() throws {
        let stopsForRoute = try loadStopsForRoute()
        let names = stopsForRoute.directions.map { RouteStopsView.name(for: $0) }

        #expect(names == ["BALLARD WALLINGFORD", "UNIVERSITY OF WASHINGTON MEDICAL CENTER WALLINGFORD"])
    }

    @Test(arguments: ["", "  "])
    func `A direction the server left unnamed is called by its number`(blank: String) throws {
        let stopsForRoute = try Fixtures.loadStopsForRoute { groups in
            var name = groups[1]["name"] as? [String: Any] ?? [:]
            name["name"] = blank
            groups[1]["name"] = name
        }
        let names = stopsForRoute.directions.map { RouteStopsView.name(for: $0) }

        #expect(names == ["BALLARD WALLINGFORD", ScheduleStrings.directionNumber(2)])
        #expect(names.last?.contains("2") == true)
    }

    @Test func `Two directions get a segmented picker until the text reaches an accessibility size`() {
        #expect(RouteStopsView.usesSegmentedPicker(directionCount: 2, dynamicTypeSize: .large))
        #expect(RouteStopsView.usesSegmentedPicker(directionCount: 2, dynamicTypeSize: .xxxLarge))
        #expect(!RouteStopsView.usesSegmentedPicker(directionCount: 2, dynamicTypeSize: .accessibility1))
        #expect(!RouteStopsView.usesSegmentedPicker(directionCount: 2, dynamicTypeSize: .accessibility5))
        #expect(!RouteStopsView.usesSegmentedPicker(directionCount: 3, dynamicTypeSize: .large))
    }

    @Test func `A vehicle row puts its badge above its words from an accessibility size`() {
        #expect(!RouteStopsView.stacksVehicleBadge(dynamicTypeSize: .large))
        #expect(!RouteStopsView.stacksVehicleBadge(dynamicTypeSize: .xxxLarge))
        #expect(RouteStopsView.stacksVehicleBadge(dynamicTypeSize: .accessibility1))
        #expect(RouteStopsView.stacksVehicleBadge(dynamicTypeSize: .accessibility5))
    }

    // MARK: - Direction on the map

    private func makeSheet(_ stopsForRoute: StopsForRoute, displayModel: MapSearchDisplayModel) -> RouteStopsSheetView {
        RouteStopsSheetView(stopsForRoute: stopsForRoute, displayModel: displayModel, application: makeApplication())
    }

    @Test func `The sheet lists the direction the map draws`() throws {
        let stopsForRoute = try loadStopsForRoute()
        let displayModel = MapSearchDisplayModel()
        displayModel.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))

        let sheet = makeSheet(stopsForRoute, displayModel: displayModel)

        #expect(sheet.selectedDirectionID == 0)
    }

    @Test func `Picking a direction in the sheet draws it on the map and lists it`() throws {
        let stopsForRoute = try loadStopsForRoute()
        let inbound = try #require(stopsForRoute.directions.last)
        let displayModel = MapSearchDisplayModel()
        displayModel.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))
        let sheet = makeSheet(stopsForRoute, displayModel: displayModel)

        sheet.select(inbound)

        #expect(sheet.selectedDirectionID == 1)
        guard case .route(let display) = displayModel.display else {
            Issue.record("Expected the route to stay on the map")
            return
        }
        #expect(display.stops.map(\.id) == inbound.stops.map(\.id))
        let rows = RouteStopsRow.rows(from: stopsForRoute, directionID: sheet.selectedDirectionID)
        #expect(rows.map(\.stopID) == inbound.stops.map(\.id))
    }

    /// The sheet hands the map the panel's last settled viewport, so a direction
    /// that is nowhere in it is brought into view.
    @Test func `Picking a direction that is off the map frames it`() throws {
        let application = makeApplication()
        let stopsForRoute = try loadStopsForRoute()
        let inbound = try #require(stopsForRoute.directions.last)
        let displayModel = MapSearchDisplayModel()
        displayModel.show(stopsForRoute: stopsForRoute, owner: .routeStops(stopsForRoute))
        displayModel.consumeCameraTarget()
        let sheet = RouteStopsSheetView(stopsForRoute: stopsForRoute, displayModel: displayModel, application: application)

        application.mapRegionManager.lastVisibleMapRect = MKMapRect(x: 0, y: 0, width: 1000, height: 1000)
        sheet.select(inbound)

        guard case .rect(let rect) = try #require(displayModel.cameraTarget) else {
            Issue.record("Expected a rect target")
            return
        }
        #expect(rect.contains(inbound.mapRect))
    }

    // MARK: - Schedule

    @Test func `Schedule opens the route's own schedule`() throws {
        let routeID = RouteStopsView.scheduleRouteID(for: try loadStopsForRoute(), application: makeApplication())
        #expect(routeID == "1_44")
    }

    /// OBA 2.0.x has no schedule-for-route, and a route sheet has no stop to fall
    /// back to. San Diego's fixture server reports 2.0.
    @Test func `Schedule is left out on a server without route schedules`() throws {
        let application = makeApplication()
        application.regionsService.currentRegion = try #require(application.regionsService.find(id: 11))

        #expect(RouteStopsView.scheduleRouteID(for: try loadStopsForRoute(), application: application) == nil)
    }
}
