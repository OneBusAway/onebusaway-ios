//
//  WatchBookmarkDeparture.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// The next departure a watch bookmark row shows. Offline, it's the next saved
/// departure, or once those have all left, the next one in the stop's saved
/// timetable.
public struct WatchBookmarkDeparture: Equatable, Sendable {
    /// The next live or saved departure.
    public let arrival: ArrivalDeparture?

    /// Offline with no saved departure left: the next timetable departure.
    public let scheduledDeparture: ScheduledDeparture?

    /// When the departure shown was saved, while the watch can't reach the
    /// server; `nil` while it's live.
    public let savedAt: Date?

    public init(arrival: ArrivalDeparture? = nil, scheduledDeparture: ScheduledDeparture? = nil, savedAt: Date? = nil) {
        self.arrival = arrival
        self.scheduledDeparture = scheduledDeparture
        self.savedAt = savedAt
    }

    /// When the departure shown leaves.
    public var date: Date? {
        arrival?.arrivalDepartureDate ?? scheduledDeparture?.date
    }
}

/// Batch result yielded by `BookmarkArrivalsLoader.nextDepartureBatchByWatchBookmark`
/// preserving per-stop failure and offline counts alongside resolved departures.
public struct WatchBookmarkDeparturesBatch: Equatable, Sendable {
    public let departures: [UUID: WatchBookmarkDeparture]
    public let totalStopCount: Int
    public let failedStopCount: Int
    public let offlineStopCount: Int
    public let offlineBookmarkIDs: Set<UUID>
    public let firstFailureMessage: String?

    public init(
        departures: [UUID: WatchBookmarkDeparture],
        totalStopCount: Int,
        failedStopCount: Int,
        offlineStopCount: Int,
        offlineBookmarkIDs: Set<UUID> = [],
        firstFailureMessage: String? = nil
    ) {
        self.departures = departures
        self.totalStopCount = totalStopCount
        self.failedStopCount = failedStopCount
        self.offlineStopCount = offlineStopCount
        self.offlineBookmarkIDs = offlineBookmarkIDs
        self.firstFailureMessage = firstFailureMessage
    }

    public var hasLiveDepartures: Bool {
        departures.values.contains { $0.savedAt == nil }
    }

    public var allStopsFailedOffline: Bool {
        totalStopCount > 0 && offlineStopCount == totalStopCount && departures.isEmpty
    }
}

extension BookmarkArrivalsLoader {
    /// Each watch bookmark's next departure after `now`, yielded once every
    /// bookmarked stop has reported. A bookmark whose stop failed with nothing
    /// saved has no entry. When the watch can't reach the server, saved
    /// departures stand in for live ones, if this loader has a store.
    ///
    /// Yields as soon as the last stop reports rather than when the loader's
    /// stream ends: the loader saves the day's timetable for each stop after
    /// reporting it, and the rows must not wait for those downloads. The
    /// stream keeps draining after the yield so those saves can finish.
    public func nextDeparturesByWatchBookmark(
        for bookmarks: [WatchBookmark],
        using apiService: RESTAPIService,
        now: Date = Date()
    ) -> AsyncStream<[UUID: WatchBookmarkDeparture]> {
        let (stream, continuation) = AsyncStream<[UUID: WatchBookmarkDeparture]>.makeStream()
        let upstream = nextDepartureBatchByWatchBookmark(for: bookmarks, using: apiService, now: now)
        let task = Task {
            for await batch in upstream {
                continuation.yield(batch.departures)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Streams `WatchBookmarkDeparturesBatch` updates including offline/failure stop counts
    /// so callers can surface explicit stale and offline states instead of empty rows.
    public func nextDepartureBatchByWatchBookmark(
        for bookmarks: [WatchBookmark],
        using apiService: RESTAPIService,
        now: Date = Date()
    ) -> AsyncStream<WatchBookmarkDeparturesBatch> {
        let requests = bookmarks.map { ($0.id, BookmarkArrivalsRequest(watchBookmark: $0)) }
        let (stream, continuation) = AsyncStream<WatchBookmarkDeparturesBatch>.makeStream()

        let task = Task {
            var departures = [UUID: WatchBookmarkDeparture]()
            var pendingStops = Set(requests.map(\.1.stopID))
            let totalStops = pendingStops.count
            var failedStops = Set<StopID>()
            var offlineStops = Set<StopID>()
            var offlineBookmarkIDs = Set<UUID>()
            var firstFailureMessage: String?

            for await (stopID, result) in arrivals(for: requests.map(\.1), using: apiService) {
                switch result {
                case .success:
                    break
                case .failure(let fallback as SavedArrivalsFallback):
                    failedStops.insert(stopID)
                    if Self.isOfflineError(fallback.underlyingError) {
                        offlineStops.insert(stopID)
                        for (bookmarkID, request) in requests where request.stopID == stopID {
                            offlineBookmarkIDs.insert(bookmarkID)
                        }
                    } else if firstFailureMessage == nil {
                        firstFailureMessage = fallback.underlyingError.localizedDescription
                    }
                case .failure(let error):
                    failedStops.insert(stopID)
                    if Self.isOfflineError(error) {
                        offlineStops.insert(stopID)
                        for (bookmarkID, request) in requests where request.stopID == stopID {
                            offlineBookmarkIDs.insert(bookmarkID)
                        }
                    } else if firstFailureMessage == nil {
                        firstFailureMessage = error.localizedDescription
                    }
                }

                for (bookmarkID, request) in requests where request.stopID == stopID {
                    if let departure = Self.departure(for: request, result: result, now: now) {
                        departures[bookmarkID] = departure
                    }
                }
                pendingStops.remove(stopID)
                if pendingStops.isEmpty {
                    continuation.yield(WatchBookmarkDeparturesBatch(
                        departures: departures,
                        totalStopCount: totalStops,
                        failedStopCount: failedStops.count,
                        offlineStopCount: offlineStops.count,
                        offlineBookmarkIDs: offlineBookmarkIDs,
                        firstFailureMessage: firstFailureMessage
                    ))
                }
            }
            continuation.finish()
        }

        continuation.onTermination = { _ in task.cancel() }

        return stream
    }

    private static func isOfflineError(_ error: Error) -> Bool {
        let category = ErrorClassifier.category(for: error)
        return category == .offline || category == .timeout
    }

    /// What one stop's result means for a bookmark at it: the next live
    /// departure, or offline, the next saved one, then the next timetable trip
    /// for the bookmark's route and headsign. `nil` when the stop failed with
    /// nothing saved.
    private static func departure(
        for request: BookmarkArrivalsRequest,
        result: Result<[ArrivalDeparture], Error>,
        now: Date
    ) -> WatchBookmarkDeparture? {
        switch result {
        case .success(let arrivals):
            return WatchBookmarkDeparture(arrival: request.nextArrival(in: arrivals, after: now))
        case .failure(let fallback as SavedArrivalsFallback):
            if let arrival = request.nextArrival(in: fallback.arrivals, after: now) {
                return WatchBookmarkDeparture(arrival: arrival, savedAt: fallback.savedAt)
            }
            let scheduled = fallback.scheduledDepartures.first { departure in
                departure.date > now && request.tripKey.map {
                    departure.matches($0, timetableHeadsigns: fallback.timetableHeadsigns[$0] ?? [])
                } ?? true
            }
            return WatchBookmarkDeparture(scheduledDeparture: scheduled, savedAt: fallback.savedAt)
        case .failure(let error):
            Logger.error("BookmarkArrivalsLoader: arrivals failed for stop \(request.stopID): \(error.localizedDescription)")
            return nil
        }
    }
}

private extension BookmarkArrivalsRequest {
    func nextArrival(in arrivals: [ArrivalDeparture], after now: Date) -> ArrivalDeparture? {
        matching(arrivals, at: now).first { $0.arrivalDepartureDate > now }
    }
}
