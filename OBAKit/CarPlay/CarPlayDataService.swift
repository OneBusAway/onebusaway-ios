//
//  CarPlayDataService.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if canImport(CarPlay)
import CoreLocation
import Foundation
import OBAKitCore

/// Snapshot of Favorites/Bookmarks data for the current transit region.
struct CarPlayBookmarksSnapshot {
    let regionID: Int?
    let groups: [BookmarkGroup]
    let groupedBookmarks: [UUID?: [Bookmark]]
    let rowStates: [UUID: CarPlayBookmarkRowState]

    var isEmpty: Bool {
        groupedBookmarks.values.allSatisfy(\.isEmpty)
    }
}

/// Snapshot of Nearby Stops for the current transit region and location.
struct CarPlayNearbyStopsSnapshot {
    let regionID: Int?
    let stops: [Stop]
    let origin: CLLocation?
    let hasLocation: Bool
    let error: Error?
}

/// Loads CarPlay Favorites, Nearby Stops, and Live Stop Departures using `OBAKitCore` loaders
/// and `SavedArrivalsStore` offline fallback.
final class CarPlayDataService {
    private let application: Application
    private let nearbyStopsLoader: NearbyStopsLoader
    private let timetableAllowance: Duration
    private let now: @Sendable () -> Date

    init(
        application: Application,
        nearbyStopsLoader: NearbyStopsLoader = NearbyStopsLoader(),
        timetableAllowance: Duration = .seconds(2),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.application = application
        self.nearbyStopsLoader = nearbyStopsLoader
        self.timetableAllowance = timetableAllowance
        self.now = now
    }

    /// Reads the current region's bookmarks synchronously before async arrival fetches complete.
    func cachedBookmarksSnapshot() -> CarPlayBookmarksSnapshot {
        let regionID = application.regionsService.currentRegion?.regionIdentifier
        let groups = application.userDataStore.bookmarkGroups
        let grouped = groupedBookmarks(inRegionID: regionID)

        var rowStates = [UUID: CarPlayBookmarkRowState]()
        for bookmarks in grouped.values {
            for bookmark in bookmarks {
                rowStates[bookmark.id] = CarPlayBookmarkRowState(bookmark: bookmark)
            }
        }

        return CarPlayBookmarksSnapshot(
            regionID: regionID,
            groups: groups,
            groupedBookmarks: grouped,
            rowStates: rowStates
        )
    }

    /// Loads live (or offline-saved) departures for trip bookmarks in the current region.
    func loadBookmarksSnapshot() async -> CarPlayBookmarksSnapshot {
        let regionID = application.regionsService.currentRegion?.regionIdentifier
        let groups = application.userDataStore.bookmarkGroups
        let grouped = groupedBookmarks(inRegionID: regionID)
        let allBookmarks = grouped.values.flatMap { $0 }

        var rowStates = [UUID: CarPlayBookmarkRowState]()
        for bookmark in allBookmarks {
            rowStates[bookmark.id] = CarPlayBookmarkRowState(bookmark: bookmark)
        }

        let tripBookmarks = allBookmarks.filter(\.isTripBookmark)
        guard !tripBookmarks.isEmpty, let apiService = application.apiService else {
            return CarPlayBookmarksSnapshot(
                regionID: regionID,
                groups: groups,
                groupedBookmarks: grouped,
                rowStates: rowStates
            )
        }

        let arrivalsLoader = BookmarkArrivalsLoader(
            savedArrivals: application.savedArrivals,
            agencyTimeZoneProvider: .shared,
            cachePolicy: FeatureFlags.realtimeCachePolicy(userDefaults: application.userDefaults),
            now: now
        )
        let savedResult = await arrivalsLoader.departuresByBookmarkKeepingSaved(
            for: tripBookmarks,
            using: apiService,
            timetableAllowance: timetableAllowance
        )

        for bookmark in tripBookmarks {
            let liveOrSavedArrivals = savedResult.departures[bookmark.id] ?? []
            let offlineScheduled = savedResult.scheduledDepartures[bookmark.id]
            let isOffline = offlineScheduled != nil
            let hasFetched = savedResult.departures[bookmark.id] != nil || isOffline
            rowStates[bookmark.id] = CarPlayBookmarkRowState(
                bookmark: bookmark,
                arrivals: liveOrSavedArrivals,
                scheduledDepartures: offlineScheduled ?? [],
                hasFetchedData: hasFetched,
                savedAt: isOffline ? savedResult.savedAt : nil
            )
        }

        return CarPlayBookmarksSnapshot(
            regionID: regionID,
            groups: groups,
            groupedBookmarks: grouped,
            rowStates: rowStates
        )
    }

    /// Loads nearby transit stops sorted by distance from the provided or current location.
    func loadNearbyStopsSnapshot(origin overrideOrigin: CLLocation? = nil) async -> CarPlayNearbyStopsSnapshot {
        guard let regionID = application.regionsService.currentRegion?.regionIdentifier,
              let apiService = application.apiService else {
            return CarPlayNearbyStopsSnapshot(
                regionID: nil,
                stops: [],
                origin: nil,
                hasLocation: (overrideOrigin ?? application.locationService.currentLocation) != nil,
                error: nil
            )
        }

        guard let location = overrideOrigin ?? application.locationService.currentLocation else {
            return CarPlayNearbyStopsSnapshot(
                regionID: regionID,
                stops: [],
                origin: nil,
                hasLocation: false,
                error: nil
            )
        }

        do {
            let stops = try await nearbyStopsLoader.stops(near: location.coordinate, using: apiService)
            return CarPlayNearbyStopsSnapshot(
                regionID: regionID,
                stops: stops,
                origin: location,
                hasLocation: true,
                error: nil
            )
        } catch {
            return CarPlayNearbyStopsSnapshot(
                regionID: regionID,
                stops: [],
                origin: location,
                hasLocation: true,
                error: error
            )
        }
    }

    /// Loads live departures for `stop`, falling back to `SavedArrivalsStore` when offline or timed out.
    func loadStopDepartures(for stop: Stop) async -> CarPlayStopDeparturesState {
        guard let apiService = application.apiService else {
            return CarPlayStopDeparturesState(stop: stop, isLoading: false, error: nil)
        }

        let arrivalsLoader = BookmarkArrivalsLoader(
            savedArrivals: application.savedArrivals,
            agencyTimeZoneProvider: .shared,
            cachePolicy: FeatureFlags.realtimeCachePolicy(userDefaults: application.userDefaults),
            now: now
        )

        let request = BookmarkArrivalsRequest(stopID: stop.id)
        var finalState: CarPlayStopDeparturesState?
        for await (_, result) in arrivalsLoader.arrivals(for: [request], using: apiService) {
            switch result {
            case .success(let arrivals):
                finalState = CarPlayStopDeparturesState(
                    stop: stop,
                    arrivals: arrivals,
                    scheduledDepartures: [],
                    savedAt: nil,
                    lastUpdated: now(),
                    isLoading: false,
                    error: nil
                )
            case .failure(let fallback as SavedArrivalsFallback):
                finalState = CarPlayStopDeparturesState(
                    stop: stop,
                    arrivals: fallback.arrivals,
                    scheduledDepartures: fallback.scheduledDepartures,
                    savedAt: fallback.savedAt,
                    lastUpdated: now(),
                    isLoading: false,
                    error: fallback.underlyingError
                )
            case .failure(let error):
                finalState = CarPlayStopDeparturesState(
                    stop: stop,
                    arrivals: [],
                    scheduledDepartures: [],
                    savedAt: nil,
                    lastUpdated: nil,
                    isLoading: false,
                    error: error
                )
            }
        }

        return finalState ?? CarPlayStopDeparturesState(stop: stop, isLoading: false, error: nil)
    }

    private func groupedBookmarks(inRegionID regionID: Int?) -> [UUID?: [Bookmark]] {
        guard let regionID else { return [:] }

        var grouped = [UUID?: [Bookmark]]()
        let groups = application.userDataStore.bookmarkGroups
        for group in groups {
            let items = application.userDataStore.bookmarksInGroup(group).filter { $0.regionIdentifier == regionID }
            if !items.isEmpty {
                grouped[group.id] = items
            }
        }

        let ungrouped = application.userDataStore.bookmarksInGroup(nil).filter { $0.regionIdentifier == regionID }
        if !ungrouped.isEmpty {
            grouped[nil] = ungrouped
        }

        return grouped
    }
}
#endif
