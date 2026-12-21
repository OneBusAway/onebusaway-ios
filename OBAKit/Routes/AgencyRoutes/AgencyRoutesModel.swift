//
//  AgencyRoutesModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore

/// One block of an agency's route list: the routes of one mode, or every route
/// when the agency runs a single mode. Then `mode` is nil and the block has no
/// header, because a "Bus" heading over a bus-only agency says nothing.
struct AgencyRoutesSection: Identifiable, Equatable {
    let mode: Route.RouteType?
    let routes: [Route]

    var id: Int { mode?.rawValue ?? -1 }
}

/// Loads every route an agency runs and arranges it for `AgencyRoutesView`.
///
/// The server sends the whole list in one unsorted response, about 400 routes at
/// most, so searching and sorting happen here rather than on the server.
@Observable
final class AgencyRoutesModel {

    enum State {
        case loading
        case loaded([Route])
        case failed(Error)
    }

    typealias Loader = @MainActor (_ agencyID: String) async throws -> [Route]

    let agencyID: String
    let agencyName: String

    private(set) var state: State = .loading

    /// What the rider typed into the search field.
    var query = ""

    @ObservationIgnored private let loader: Loader

    init(agencyID: String, agencyName: String, loader: @escaping Loader) {
        self.agencyID = agencyID
        self.agencyName = agencyName
        self.loader = loader
    }

    /// Loads from the server of the region the list was opened in. The agency ID
    /// means nothing to another region's server, so a region change doesn't move
    /// Retry there. With no region selected, loading fails the same way a route
    /// search does.
    convenience init(agency: AgencyWithCoverage, application: Application) {
        let apiService = application.apiService
        self.init(agencyID: agency.agencyID, agencyName: agency.agency?.name ?? agency.agencyID) { agencyID in
            guard let apiService else {
                throw APIError.noRegionSelected
            }
            return try await apiService.getRoutesForAgency(agencyID: agencyID).list
        }
    }

    /// The sections to show for the routes loaded so far and the current search.
    var sections: [AgencyRoutesSection] {
        guard case .loaded(let routes) = state else { return [] }
        return Self.sections(routes: routes, query: query)
    }

    /// Loads once. Coming back to the screen keeps the list rather than fetching it again.
    func loadIfNeeded() async {
        guard case .loading = state else { return }
        await load()
    }

    /// Loads the list, replacing whatever is there. Retry calls this.
    func load() async {
        state = .loading
        do {
            state = .loaded(try await loader(agencyID))
        } catch {
            // Leaving the screen cancels the load. That isn't a failure to report,
            // and `loadIfNeeded` tries again if the screen comes back. The task's
            // flag decides, not the error: a `URLError.cancelled` this task didn't
            // ask for is an ordinary failure, with Retry, not an endless spinner.
            if Task.isCancelled { return }
            Logger.error("AgencyRoutesModel: failed to load routes for agency \(agencyID): \(error)")
            state = .failed(error)
        }
    }

    // MARK: - Arranging

    /// Filters `routes` by `query`, then groups and sorts them.
    ///
    /// - Routes match when the short name, long name or description contains the query,
    ///   ignoring case and accents. A blank query matches everything.
    /// - Sections are by mode only when the agency runs more than one. That is decided on
    ///   the whole list, so headers don't come and go as the rider types.
    /// - Modes follow their GTFS order (light rail, subway, rail, bus, ferry, and so on),
    ///   with unknown last.
    /// - Within a section, routes sort by display name the way riders count, so 2 comes
    ///   before 10, then by ID.
    static func sections(routes: [Route], query: String) -> [AgencyRoutesSection] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty ? routes : routes.filter { matches($0, query: query) }
        guard !matching.isEmpty else { return [] }

        let runsSeveralModes = Set(routes.map(\.routeType)).count > 1
        guard runsSeveralModes else {
            return [AgencyRoutesSection(mode: nil, routes: sorted(matching))]
        }

        return Dictionary(grouping: matching, by: \.routeType)
            .sorted { $0.key.rawValue < $1.key.rawValue }
            .map { AgencyRoutesSection(mode: $0.key, routes: sorted($0.value)) }
    }

    private static func matches(_ route: Route, query: String) -> Bool {
        [route.shortName, route.longName, route.routeDescription]
            .compactMap { $0 }
            .contains { $0.localizedStandardContains(query) }
    }

    private static func sorted(_ routes: [Route]) -> [Route] {
        routes.sorted { lhs, rhs in
            switch lhs.displayName.localizedStandardCompare(rhs.displayName) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return lhs.id < rhs.id
            }
        }
    }
}
