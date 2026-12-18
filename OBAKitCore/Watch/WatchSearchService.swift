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
/// persists recent search queries in `UserDefaults`.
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
    public typealias LocationProvider = @MainActor () -> CLLocation?

    public nonisolated static let recentSearchesDefaultsKey = "OBAWatchSearchRecentQueries"
    public nonisolated static let maxRecentSearches = 8

    public private(set) var phase: Phase = .idle
    public private(set) var recentSearches: [String]
    public private(set) var lastQuery: String = ""

    @ObservationIgnored private let apiServiceProvider: APIServiceProvider
    @ObservationIgnored private let regionProvider: RegionProvider
    @ObservationIgnored private let locationProvider: LocationProvider
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var currentSearchID: UInt64 = 0

    public init(
        apiServiceProvider: @escaping APIServiceProvider,
        regionProvider: @escaping RegionProvider,
        locationProvider: @escaping LocationProvider = { nil },
        userDefaults: UserDefaults = .standard
    ) {
        self.apiServiceProvider = apiServiceProvider
        self.regionProvider = regionProvider
        self.locationProvider = locationProvider
        self.userDefaults = userDefaults
        self.recentSearches = Self.loadRecentSearches(from: userDefaults)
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
        userDefaults.set(updated, forKey: Self.recentSearchesDefaultsKey)
    }

    /// Removes a specific query from `recentSearches`.
    public func removeRecentSearch(_ query: String) {
        let updated = recentSearches.filter {
            $0.caseInsensitiveCompare(query) != .orderedSame
        }
        recentSearches = updated
        if updated.isEmpty {
            userDefaults.removeObject(forKey: Self.recentSearchesDefaultsKey)
        } else {
            userDefaults.set(updated, forKey: Self.recentSearchesDefaultsKey)
        }
    }

    /// Clears all persisted recent watch searches.
    public func clearRecentSearches() {
        recentSearches = []
        userDefaults.removeObject(forKey: Self.recentSearchesDefaultsKey)
    }

    // MARK: - Private

    private func executeSearch(query: String, searchID: UInt64) async -> Phase {
        guard let apiService = apiServiceProvider(), let bounds = resolveSearchBounds() else {
            guard !Task.isCancelled, currentSearchID == searchID else { return phase }
            phase = .noRegion
            return phase
        }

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
        if let region = regionProvider(), !region.serviceRect.isNull {
            let coordinateRegion = MKCoordinateRegion(region.serviceRect)
            let circularRegion = CLCircularRegion(mapRect: region.serviceRect)
            return SearchBounds(
                center: coordinateRegion.center,
                latDelta: coordinateRegion.span.latitudeDelta,
                lonDelta: coordinateRegion.span.longitudeDelta,
                radiusMeters: circularRegion.radius
            )
        }
        if let location = locationProvider() {
            let coordinateRegion = MKCoordinateRegion(
                center: location.coordinate,
                latitudinalMeters: 15_000,
                longitudinalMeters: 15_000
            )
            return SearchBounds(
                center: coordinateRegion.center,
                latDelta: coordinateRegion.span.latitudeDelta,
                lonDelta: coordinateRegion.span.longitudeDelta,
                radiusMeters: 15_000
            )
        }
        return nil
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

    private nonisolated static func loadRecentSearches(from userDefaults: UserDefaults) -> [String] {
        let stored = userDefaults.stringArray(forKey: recentSearchesDefaultsKey) ?? []
        return Array(stored.prefix(maxRecentSearches))
    }
}
