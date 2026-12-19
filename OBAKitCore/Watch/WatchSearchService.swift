//
//  WatchSearchService.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import Observation

/// Results returned by ``WatchSearchService`` for a watch stop or route query.
public struct WatchSearchResults: Equatable, Sendable {
    public let query: String
    public let stops: [Stop]
    public let routes: [Route]
    public let exactStopMatch: Stop?

    public var isEmpty: Bool {
        stops.isEmpty && routes.isEmpty
    }

    public init(
        query: String,
        stops: [Stop],
        routes: [Route],
        exactStopMatch: Stop? = nil
    ) {
        self.query = query
        self.stops = stops
        self.routes = routes
        self.exactStopMatch = exactStopMatch
    }
}

/// Errors thrown by ``WatchSearchService`` during secondary route-stop lookups.
public enum WatchSearchError: Error, Equatable, LocalizedError {
    case noTransitRegion

    public var errorDescription: String? {
        switch self {
        case .noTransitRegion:
            return Strings.noTransitRegion
        }
    }
}

/// Standalone search service for Apple Watch stop-number and route-name lookup.
///
/// Queries `stops-for-location` (over the active region's `serviceRect` to preserve
/// multi-agency stop-code matches) and `routes-for-location` concurrently, prioritizes
/// exact stop-code matches, cancels superseded in-flight searches cleanly, and
/// persists each region's recent search queries in `UserDefaults`.
@MainActor
@Observable
public final class WatchSearchService {
    public enum Phase: Equatable {
        case idle
        case searching
        case noRegion
        case empty(String)
        case offline
        case failed(String)
        case loaded(WatchSearchResults)
    }

    public typealias APIServiceProvider = @MainActor () -> RESTAPIService?
    public typealias RegionProvider = @MainActor () -> Region?

    /// Holds a dictionary from region identifier (as a string) to that region's
    /// recent queries. A list stored before recents were per region is an array,
    /// which reads as no recents and is replaced on the next write: which region
    /// it came from is unknown.
    public nonisolated static let recentSearchesDefaultsKey = "OBAWatchSearchRecentQueries"
    public nonisolated static let maxRecentSearches = 8

    public private(set) var phase: Phase = .idle
    /// The recent queries of the region the service last loaded them for.
    public private(set) var recentSearches: [String]
    public private(set) var lastQuery: String = ""

    @ObservationIgnored private let apiServiceProvider: APIServiceProvider
    @ObservationIgnored private let regionProvider: RegionProvider
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var currentSearchID: UInt64 = 0
    /// The region `recentSearches` belongs to, so a write never lands in another
    /// region's list; nil when there was no region.
    @ObservationIgnored private var recentSearchesRegionID: Int?

    public init(
        apiServiceProvider: @escaping APIServiceProvider,
        regionProvider: @escaping RegionProvider,
        userDefaults: UserDefaults = .standard
    ) {
        self.apiServiceProvider = apiServiceProvider
        self.regionProvider = regionProvider
        self.userDefaults = userDefaults
        let regionID = regionProvider()?.regionIdentifier
        self.recentSearchesRegionID = regionID
        self.recentSearches = Self.loadRecentSearches(from: userDefaults, regionID: regionID)
    }

    /// Starts an asynchronous search for `query`, cancelling any superseded search in flight.
    public func search(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearch()
            return
        }

        searchTask?.cancel()
        currentSearchID &+= 1
        let searchID = currentSearchID
        lastQuery = trimmed

        searchTask = Task { [weak self] in
            guard let self else { return }
            _ = await self.executeSearch(query: trimmed, searchID: searchID)
        }
    }

    /// Performs a search and awaits completion. Primarily intended for deterministic testing
    /// or structured callers that already manage task cancellation.
    @discardableResult
    public func performSearch(query: String) async -> Phase {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearch()
            return phase
        }

        searchTask?.cancel()
        searchTask = nil
        currentSearchID &+= 1
        let searchID = currentSearchID
        lastQuery = trimmed

        return await executeSearch(query: trimmed, searchID: searchID)
    }

    /// Cancels any active search without erasing the current query text.
    public func cancelSearch() {
        currentSearchID &+= 1
        searchTask?.cancel()
        searchTask = nil
        if case .searching = phase {
            phase = .idle
        }
    }

    /// Cancels any active search and resets the service back to `.idle`.
    public func clearSearch() {
        currentSearchID &+= 1
        searchTask?.cancel()
        searchTask = nil
        lastQuery = ""
        phase = .idle
    }

    /// Clears the search and shows the current region's recent searches.
    /// Call it whenever the region changes.
    public func regionDidChange() {
        clearSearch()
        let regionID = regionProvider()?.regionIdentifier
        recentSearchesRegionID = regionID
        recentSearches = Self.loadRecentSearches(from: userDefaults, regionID: regionID)
    }

    /// Fetches the stop groupings for a route returned by search.
    public func stopsForRoute(_ route: Route) async throws -> StopsForRoute {
        guard let apiService = apiServiceProvider() else {
            throw WatchSearchError.noTransitRegion
        }
        return try await apiService.getStopsForRoute(routeID: route.id).entry
    }

    /// Records a query at the front of `recentSearches`, deduplicating case-insensitively.
    public func recordRecentSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var updated = recentSearches.filter {
            $0.caseInsensitiveCompare(trimmed) != .orderedSame
        }
        updated.insert(trimmed, at: 0)
        if updated.count > Self.maxRecentSearches {
            updated = Array(updated.prefix(Self.maxRecentSearches))
        }
        recentSearches = updated
        storeRecentSearches()
    }

    /// Removes a specific query from `recentSearches`.
    public func removeRecentSearch(_ query: String) {
        recentSearches = recentSearches.filter {
            $0.caseInsensitiveCompare(query) != .orderedSame
        }
        storeRecentSearches()
    }

    /// Clears the current region's recent searches.
    public func clearRecentSearches() {
        recentSearches = []
        storeRecentSearches()
    }

    // MARK: - Private

    private func executeSearch(query: String, searchID: UInt64) async -> Phase {
        guard let apiService = apiServiceProvider(), let bounds = resolveSearchBounds() else {
            guard !Task.isCancelled, currentSearchID == searchID else { return phase }
            phase = .noRegion
            return phase
        }

        // A clear (the clear button or a region change) can land after `search`
        // made this task and before it ran. A spinner set now would stay, over an
        // empty query.
        guard !Task.isCancelled, currentSearchID == searchID else { return phase }
        phase = .searching

        async let stopsOutcome = fetchStops(apiService: apiService, bounds: bounds, query: query)
        async let routesOutcome = fetchRoutes(apiService: apiService, bounds: bounds, query: query)

        let (stopsResult, routesResult) = await (stopsOutcome, routesOutcome)
        guard !Task.isCancelled, currentSearchID == searchID else { return phase }

        return resolveSearchOutcome(
            query: query,
            stopsResult: stopsResult,
            routesResult: routesResult
        )
    }

    private func resolveSearchOutcome(
        query: String,
        stopsResult: Result<[Stop], Error>,
        routesResult: Result<[Route], Error>
    ) -> Phase {
        let stops: [Stop]
        let stopsError: Error?
        switch stopsResult {
        case .success(let list):
            stops = list
            stopsError = nil
        case .failure(let error):
            if Self.isCancellation(error) {
                return phase
            }
            stops = []
            stopsError = error
        }

        let routes: [Route]
        let routesError: Error?
        switch routesResult {
        case .success(let list):
            routes = list
            routesError = nil
        case .failure(let error):
            if Self.isCancellation(error) {
                return phase
            }
            routes = []
            routesError = error
        }

        if stops.isEmpty, routes.isEmpty {
            if let error = primaryError(stopsError, routesError) {
                phase = ErrorClassifier.category(for: error) == .offline ? .offline : .failed(error.localizedDescription)
            } else {
                phase = .empty(query)
            }
            return phase
        }

        let orderedStops = prioritizeExactCodeMatches(in: stops, query: query)
        let exactMatches = orderedStops.filter { Self.isExactCodeMatch($0, query: query) }
        let exactStopMatch = exactMatches.count == 1 ? exactMatches.first : nil

        let results = WatchSearchResults(
            query: query,
            stops: orderedStops,
            routes: routes,
            exactStopMatch: exactStopMatch
        )
        recordRecentSearch(query)
        phase = .loaded(results)
        return phase
    }

    private struct SearchBounds: Sendable {
        let center: CLLocationCoordinate2D
        let latDelta: CLLocationDegrees
        let lonDelta: CLLocationDegrees
        let radiusMeters: CLLocationDistance
    }
    private func resolveSearchBounds() -> SearchBounds? {
        guard let region = regionProvider(), !region.serviceRect.isNull else { return nil }
        let coordinateRegion = MKCoordinateRegion(region.serviceRect)
        let circularRegion = CLCircularRegion(mapRect: region.serviceRect)
        return SearchBounds(
            center: coordinateRegion.center,
            latDelta: coordinateRegion.span.latitudeDelta,
            lonDelta: coordinateRegion.span.longitudeDelta,
            radiusMeters: circularRegion.radius
        )
    }

    private nonisolated func fetchStops(
        apiService: RESTAPIService,
        bounds: SearchBounds,
        query: String
    ) async -> Result<[Stop], Error> {
        let region = MKCoordinateRegion(
            center: bounds.center,
            span: MKCoordinateSpan(latitudeDelta: bounds.latDelta, longitudeDelta: bounds.lonDelta)
        )
        do {
            let response = try await apiService.getStops(region: region, query: query)
            return .success(response.list)
        } catch let error as APIError where error.isNullResponseBody {
            // The server's answer to a query it can't parse (`7/8`, `*`, `?`):
            // HTTP 200 with the body `null`. No stop can match it.
            return .success([])
        } catch {
            return .failure(error)
        }
    }

    private nonisolated func fetchRoutes(
        apiService: RESTAPIService,
        bounds: SearchBounds,
        query: String
    ) async -> Result<[Route], Error> {
        let region = CLCircularRegion(
            center: bounds.center,
            radius: bounds.radiusMeters,
            identifier: "WatchSearchRegion"
        )
        do {
            let response = try await apiService.getRoute(query: query, region: region)
            return .success(response.list)
        } catch let error as APIError where error.isNullResponseBody {
            // `routes-for-location` answers the same unparseable queries the same way.
            return .success([])
        } catch {
            return .failure(error)
        }
    }

    private func prioritizeExactCodeMatches(in stops: [Stop], query: String) -> [Stop] {
        let exact = stops.filter { Self.isExactCodeMatch($0, query: query) }
        let partial = stops.filter { !Self.isExactCodeMatch($0, query: query) }
        return exact + partial
    }

    private func primaryError(_ first: Error?, _ second: Error?) -> Error? {
        if let first, ErrorClassifier.category(for: first) == .offline {
            return first
        }
        if let second, ErrorClassifier.category(for: second) == .offline {
            return second
        }
        return first ?? second
    }

    private nonisolated static func isExactCodeMatch(_ stop: Stop, query: String) -> Bool {
        stop.code.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(query) == .orderedSame
    }

    private nonisolated static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private func storeRecentSearches() {
        guard let regionID = recentSearchesRegionID else { return }
        var byRegion = Self.storedRecentSearches(in: userDefaults)
        byRegion[String(regionID)] = recentSearches.isEmpty ? nil : recentSearches
        if byRegion.isEmpty {
            userDefaults.removeObject(forKey: Self.recentSearchesDefaultsKey)
        } else {
            userDefaults.set(byRegion, forKey: Self.recentSearchesDefaultsKey)
        }
    }

    private nonisolated static func loadRecentSearches(from userDefaults: UserDefaults, regionID: Int?) -> [String] {
        guard let regionID else { return [] }
        let stored = storedRecentSearches(in: userDefaults)[String(regionID)] ?? []
        return Array(stored.prefix(maxRecentSearches))
    }

    private nonisolated static func storedRecentSearches(in userDefaults: UserDefaults) -> [String: [String]] {
        userDefaults.dictionary(forKey: recentSearchesDefaultsKey) as? [String: [String]] ?? [:]
    }
}
