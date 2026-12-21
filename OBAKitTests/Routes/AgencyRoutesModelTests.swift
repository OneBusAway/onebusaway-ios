//
//  AgencyRoutesModelTests.swift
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

/// What a test loader saw and should do. Main-actor isolated, like the loader.
private final class LoaderScript {
    var requestedAgencyIDs: [String] = []
    var fails = false
}

/// An agency's route list: how routes are grouped, sorted, searched and labelled,
/// and how the list loads.
@Suite(.serialized)
@MainActor
final class AgencyRoutesModelTests: OBATestCase {

    // MARK: - Helpers

    /// Sound Transit, trimmed to ten routes over three modes, in server order.
    private func soundTransit() throws -> [Route] {
        try Fixtures.loadRESTAPIPayload(type: [Route].self, fileName: "routes_for_agency_40.json")
    }

    /// Washington State Ferries, four routes, every short name empty.
    private func ferries() throws -> [Route] {
        try Fixtures.loadRESTAPIPayload(type: [Route].self, fileName: "routes_for_agency_95.json")
    }

    private func bus(_ shortName: String, id: String? = nil, longName: String? = nil, description: String? = nil) throws -> Route {
        var dict: [String: Any] = ["id": id ?? "1_\(shortName)", "agencyId": "1", "shortName": shortName, "type": 3]
        dict["longName"] = longName
        dict["description"] = description
        return try Fixtures.dictionaryToModel(type: Route.self, dictionary: dict)
    }

    private func ids(_ sections: [AgencyRoutesSection]) -> [[RouteID]] {
        sections.map { $0.routes.map(\.id) }
    }

    // MARK: - Grouping and sorting

    @Test func `An agency running several modes gets a section per mode, in GTFS order`() throws {
        let sections = AgencyRoutesModel.sections(routes: try soundTransit(), query: "")

        #expect(sections.map(\.mode) == [.lightRail, .rail, .bus])
        #expect(ids(sections) == [
            ["40_100479", "40_2LINE", "40_TLINE"],
            ["40_SNDR_EV", "40_SNDR_TL"],
            ["40_532", "40_100236", "40_560", "40_1-SHUTTLE", "40_2-SHUTTLE"]
        ])
    }

    /// A "Ferry" heading over a ferry-only agency says nothing.
    @Test func `An agency running one mode gets one section with no heading, sorted by name`() throws {
        let sections = AgencyRoutesModel.sections(routes: try ferries(), query: "")

        #expect(sections.map(\.mode) == [nil])
        #expect(sections.first?.routes.map(\.displayName) == [
            "Clinton - Mukilteo", "Southworth - Fauntleroy", "Southworth - Vashon Island", "Tahlequah - Point Defiance"
        ])
    }

    @Test func `Route numbers sort the way riders count`() throws {
        let routes = try ["10", "2", "C Line", "1", "101"].map { try bus($0) }

        let sections = AgencyRoutesModel.sections(routes: routes, query: "")

        #expect(sections.first?.routes.map(\.shortName) == ["1", "2", "10", "101", "C Line"])
    }

    /// Sound Transit runs two routes named "Shuttle".
    @Test func `Routes with the same name keep a stable order by ID`() throws {
        let routes = [try bus("Shuttle", id: "40_2-SHUTTLE"), try bus("Shuttle", id: "40_1-SHUTTLE")]

        let sections = AgencyRoutesModel.sections(routes: routes, query: "")

        #expect(ids(sections) == [["40_1-SHUTTLE", "40_2-SHUTTLE"]])
    }

    // MARK: - Search

    @Test func `Search matches the long name and keeps the mode headings`() throws {
        let sections = AgencyRoutesModel.sections(routes: try soundTransit(), query: "lynnwood")

        #expect(sections.map(\.mode) == [.lightRail])
        #expect(ids(sections) == [["40_100479", "40_2LINE"]])
    }

    @Test func `Search matches the short name and the description, ignoring case and accents`() throws {
        let routes = [
            try bus("8", longName: nil, description: "Seattle Center - Capitol Hill - Rainier Beach"),
            try bus("E Line", longName: "RapidRide E Line", description: nil),
            try bus("40", longName: nil, description: "Northgate - Downtown Seattle")
        ]

        #expect(ids(AgencyRoutesModel.sections(routes: routes, query: "e line")) == [["1_E Line"]])
        #expect(ids(AgencyRoutesModel.sections(routes: routes, query: "CAPITOL")) == [["1_8"]])
        #expect(ids(AgencyRoutesModel.sections(routes: routes, query: "Northgaté")) == [["1_40"]])
    }

    @Test func `A blank search shows everything, and a search with no match shows nothing`() throws {
        let routes = try soundTransit()

        #expect(AgencyRoutesModel.sections(routes: routes, query: "  ").flatMap(\.routes).count == routes.count)
        #expect(AgencyRoutesModel.sections(routes: routes, query: "monorail").isEmpty)
    }

    // MARK: - Loading

    @Test func `Loading lists the routes, and showing the screen again does not fetch them again`() async throws {
        let routes = try ferries()
        let script = LoaderScript()
        let model = AgencyRoutesModel(agencyID: "95", agencyName: "Washington State Ferries") { agencyID in
            script.requestedAgencyIDs.append(agencyID)
            return routes
        }

        await model.loadIfNeeded()
        await model.loadIfNeeded()

        #expect(script.requestedAgencyIDs == ["95"])
        #expect(model.sections.flatMap(\.routes).count == 4)
    }

    @Test func `A failed load is reported, and Retry loads again`() async throws {
        let script = LoaderScript()
        script.fails = true
        let routes = try ferries()
        let model = AgencyRoutesModel(agencyID: "95", agencyName: "Washington State Ferries") { _ in
            if script.fails { throw APIError.invalidResponseData(regionName: "Puget Sound") }
            return routes
        }

        await model.loadIfNeeded()
        guard case .failed = model.state else {
            Issue.record("Expected the load to fail")
            return
        }

        script.fails = false
        await model.load()
        #expect(model.sections.flatMap(\.routes).count == 4)
    }

    /// Leaving the screen cancels the load. That must not show an error, and the
    /// screen loads again if it comes back.
    @Test func `A cancelled load is not reported as a failure`() async throws {
        let model = AgencyRoutesModel(agencyID: "95", agencyName: "Washington State Ferries") { _ in
            // Waits until the load's task is cancelled, then fails as URLSession does.
            do { try await Task.sleep(for: .seconds(60)) } catch { throw URLError(.cancelled) }
            return []
        }

        let load = Task { await model.loadIfNeeded() }
        load.cancel()
        await load.value

        guard case .loading = model.state else {
            Issue.record("Expected a cancelled load to leave the list loading, not failed")
            return
        }
    }

    /// A request can fail with `URLError.cancelled` while the load's task is still
    /// running. That is a failure like any other, with Retry, not an endless spinner.
    @Test func `A request cancelled below the model fails the load`() async throws {
        let model = AgencyRoutesModel(agencyID: "95", agencyName: "Washington State Ferries") { _ in
            throw URLError(.cancelled)
        }

        await model.loadIfNeeded()

        guard case .failed = model.state else {
            Issue.record("Expected a stray cancellation to fail the load")
            return
        }
    }

    /// An app whose server answers Sound Transit's routes.
    private func makeApplication(dataLoader: MockDataLoader) -> Application {
        dataLoader.mock(data: Fixtures.loadData(file: "routes_for_agency_40.json")) { request in
            request.url?.path.hasSuffix("/api/where/routes-for-agency/40.json") ?? false
        }
        return buildApplication(queue: OperationQueue(), dataLoader: dataLoader)
    }

    /// Sound Transit as the agencies list has it.
    private func soundTransitAgency() throws -> AgencyWithCoverage {
        let agencies = try JSONDecoder.RESTDecoder().decode(
            RESTAPIResponse<[AgencyWithCoverage]>.self,
            from: Fixtures.loadData(file: "agencies_with_coverage.json")
        ).list
        return try #require(agencies.first { $0.agencyID == "40" })
    }

    @Test func `The model built from an agency loads that agency's routes from the server`() async throws {
        let application = makeApplication(dataLoader: MockDataLoader(testName: name))

        let model = AgencyRoutesModel(agency: try soundTransitAgency(), application: application)
        await model.loadIfNeeded()

        #expect(model.agencyID == "40")
        #expect(model.sections.flatMap(\.routes).count == 10)
    }

    /// The agency ID means nothing to another region's server, so Retry after a
    /// region change still asks the server the list opened with.
    @Test func `Loading after a region change still asks the region the list opened in`() async throws {
        let dataLoader = MockDataLoader(testName: name)
        dataLoader.onUnmatchedRequest = MockDataLoader.throwOnUnmatchedRequest
        let application = makeApplication(dataLoader: dataLoader)
        let model = AgencyRoutesModel(agency: try soundTransitAgency(), application: application)
        let openedHost = try #require(application.apiService?.baseURL.host())

        application.regionsService.currentRegion = Fixtures.tampaRegion
        let newHost = try #require(application.apiService?.baseURL.host())
        try #require(newHost != openedHost, "the region change kept the same server")
        await model.load()

        let hosts = dataLoader.recordedRequests
            .filter { $0.url?.path.contains("/routes-for-agency/") ?? false }
            .compactMap { $0.url?.host() }
        #expect(hosts == [openedHost])
        #expect(model.sections.flatMap(\.routes).count == 10)
    }

    // MARK: - Rows

    @Test func `A route with no short name shows its mode, and VoiceOver says the mode`() throws {
        let ferry = try #require(try ferries().first)
        let train = try #require(try soundTransit().first { $0.id == "40_2LINE" })

        #expect(RouteListRow.showsModeImage(for: ferry))
        #expect(RouteListRow.spokenMode(for: ferry) == "Ferry")
        #expect(!RouteListRow.showsModeImage(for: train))
        #expect(RouteListRow.spokenMode(for: train) == nil)
    }

    @Test func `The subtitle is the long name, else the description, and never repeats the title`() throws {
        let routes = try soundTransit()
        let ferry = try #require(try ferries().first { $0.id == "95_2116" })

        // Long name.
        #expect(AgencyRoutesView.subtitle(for: try #require(routes.first { $0.id == "40_532" })) == "Everett Station - Bellevue")
        // Blank long name: the description, the way King County Metro names its routes.
        #expect(AgencyRoutesView.subtitle(for: try #require(routes.first { $0.id == "40_100236" })) == "Redmond - Seattle")
        // The long name is already the title, and the description is blank.
        #expect(AgencyRoutesView.subtitle(for: ferry) == nil)
    }

    @Test func `Routes on Map does not repeat a ferry's name under it`() throws {
        let ferry = try Fixtures.dictionaryToModel(type: Route.self, dictionary: [
            "id": "95_2116", "agencyId": "95", "shortName": "", "longName": "Tahlequah - Point Defiance", "type": 4,
            "agency": [
                "id": "95", "name": "Washington State Ferries", "lang": "en", "phone": "", "privateService": false,
                "timezone": "America/Los_Angeles", "url": "https://wsdot.wa.gov/ferries"
            ]
        ])

        #expect(RoutesOnMapView.subtitle(for: ferry) == "Washington State Ferries")
    }
}
