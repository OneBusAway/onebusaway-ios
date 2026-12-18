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
@testable import OBAKit
@testable import OBAKitCore

/// The header and row mapping that `RouteStopsViewController` renders, asserted
/// without a view host — the UIKit counterpart of `RouteStopsSheetViewTests`.
@MainActor
@Suite(.serialized)
final class RouteStopsViewControllerTests {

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
