//
//  BookmarkArrivalsLoader.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// What a caller wants arrivals for: a stop, and optionally one trip at it.
public struct BookmarkArrivalsRequest: Hashable, Sendable {
    public let stopID: StopID
    public let tripKey: TripBookmarkKey?

    public init(stopID: StopID, tripKey: TripBookmarkKey? = nil) {
        self.stopID = stopID
        self.tripKey = tripKey
    }

    public init(bookmark: BookmarkSnapshot) {
        self.init(stopID: bookmark.stopID, tripKey: TripBookmarkKey(bookmark: bookmark))
    }

    public init(bookmark: Bookmark) {
        self.init(bookmark: bookmark.snapshot)
    }

    public init(watchBookmark: WatchBookmark) {
        self.init(stopID: watchBookmark.stopID, tripKey: TripBookmarkKey(watchBookmark: watchBookmark))
    }

    /// The part of a stop's arrivals this request is about: one trip's
    /// departures for a trip request, every upcoming departure (soonest first)
    /// for a stop request.
    public func matching(_ arrivals: [ArrivalDeparture], at date: Date = Date()) -> [ArrivalDeparture] {
        if let tripKey {
            return arrivals.tripKeyGroupedElements[tripKey] ?? []
        }

        return arrivals
            .filter { $0.temporalState(at: date) != .past }
            .sorted { $0.arrivalDepartureDate < $1.arrivalDepartureDate }
    }
}

/// Fetches arrivals for a set of bookmarks. Stateless: no timer, no cache, no
/// `CoreApplication`. The iOS app's `BookmarkDataLoader`, the iOS widget, and
/// (later) the watch app and its widget all call this.
public struct BookmarkArrivalsLoader: Sendable {
    private let minutesBefore: UInt
    private let minutesAfter: UInt
    private let savedArrivals: SavedArrivalsStore?
    private let timeZone: TimeZone
    private let agencyTimeZoneProvider: AgencyTimeZoneProvider?
    private let cachePolicy: URLRequest.CachePolicy
    private let savesTimetables: Bool
    private let maxSavedArrivalsAge: TimeInterval?
    private let maxSavedScheduleAge: TimeInterval?
    let now: @Sendable () -> Date

    /// Days are judged in the effective zone: a timetable saved for a service
    /// day belongs to that day in the agency zone, not in the device zone.
    /// `saveTodaysScheduleIfNeeded` resolves that zone lazily through
    /// `agencyTimeZoneProvider`; `savedArrivalTimes` reads what a previous
    /// resolution cached.
    private func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        return calendar
    }

    public static let watchDefault = BookmarkArrivalsLoader(
        savedArrivals: .appDefault,
        agencyTimeZoneProvider: .shared,
        maxSavedArrivalsAge: SavedArrivalsStore.defaultMaxArrivalsAge,
        maxSavedScheduleAge: SavedArrivalsStore.defaultMaxScheduleAge
    )

    /// - Parameter savedArrivals: When set, each stop's successful response is
    ///   saved there, and a stop that can't be fetched for lack of a connection
    ///   fails with a `SavedArrivalsFallback` carrying its saved arrivals.
    /// - Parameter timeZone: The zone whose days the saved timetables are
    ///   matched by when no `agencyTimeZoneProvider` is set. Service days are
    ///   agency-zone days, so callers that know the region zone pass it.
    ///   Defaults to the device zone, tracked live: a later device-zone change
    ///   is picked up by later day checks instead of reusing the zone captured
    ///   at init (previously each check read `Calendar.current`).
    /// - Parameter agencyTimeZoneProvider: When set, the agency zone is
    ///   resolved lazily through it — the first time a saved timetable's day
    ///   has to be judged — and cached per region (#2018). Before resolution,
    ///   or when the lookup fails, the day checks fall back to `timeZone`.
    /// - Parameter cachePolicy: For the arrivals requests. A caller whose
    ///   departures carry vehicle positions on to an estimate passes
    ///   `FeatureFlags.realtimeCachePolicy(userDefaults:)`.
    /// - Parameter savesTimetables: Whether `arrivals(for:using:)` also saves
    ///   each stop's timetable for today. A caller that never reads them, such
    ///   as the saved routes in Bookmarks or the nearby stops widget, saves the
    ///   request.
    /// - Parameter now: The current instant the day checks judge "today"
    ///   against. Defaults to the real clock; tests pass a fixed instant so
    ///   the day-boundary fixtures don't depend on when they run. Same
    ///   pattern as `RegionStopSyncService`.
    public init(
        minutesBefore: UInt = 0,
        minutesAfter: UInt = 60,
        savedArrivals: SavedArrivalsStore? = nil,
        timeZone: TimeZone = .autoupdatingCurrent,
        agencyTimeZoneProvider: AgencyTimeZoneProvider? = nil,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy,
        savesTimetables: Bool = true,
        maxSavedArrivalsAge: TimeInterval? = nil,
        maxSavedScheduleAge: TimeInterval? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.minutesBefore = minutesBefore
        self.minutesAfter = minutesAfter
        self.savedArrivals = savedArrivals
        self.timeZone = timeZone
        self.agencyTimeZoneProvider = agencyTimeZoneProvider
        self.cachePolicy = cachePolicy
        self.savesTimetables = savesTimetables
        self.maxSavedArrivalsAge = maxSavedArrivalsAge
        self.maxSavedScheduleAge = maxSavedScheduleAge
        self.now = now
    }

    /// Streams one result per *distinct stop*, as each fetch lands.
    ///
    /// Requests are deduplicated by stop ID: two trip bookmarks at one stop
    /// cost one network call. A failure is delivered, not thrown, so one bad
    /// stop cannot cost the others their data; callers decide what a given
    /// error means. The stream finishes after the last stop reports.
    public func arrivals(
        for requests: [BookmarkArrivalsRequest],
        using apiService: RESTAPIService
    ) -> AsyncStream<(StopID, Result<[ArrivalDeparture], Error>)> {
        var seen = Set<StopID>()
        let stopIDs = requests.map(\.stopID).filter { seen.insert($0).inserted }
        let (stream, continuation) = AsyncStream<(StopID, Result<[ArrivalDeparture], Error>)>.makeStream()

        let task = Task {
            await withTaskGroup(of: Void.self) { group in
                for stopID in stopIDs {
                    group.addTask {
                        do {
                            let arrivals = try await fetchArrivals(stopID: stopID, using: apiService)
                            continuation.yield((stopID, .success(arrivals)))
                            // After the yield, so the departures on screen
                            // don't wait on it.
                            if savesTimetables {
                                await saveTodaysScheduleIfNeeded(stopID: stopID, using: apiService)
                            }
                        } catch {
                            let fallback = savedArrivalsFallback(stopID: stopID, error: error, using: apiService)
                            continuation.yield((stopID, .failure(fallback ?? error)))
                        }
                    }
                }
            }
            continuation.finish()
        }

        continuation.onTermination = { _ in task.cancel() }

        return stream
    }

    private func fetchArrivals(stopID: StopID, using apiService: RESTAPIService) async throws -> [ArrivalDeparture] {
        guard let savedArrivals, let regionID = apiService.regionIdentifier else {
            return try await apiService.getArrivalsAndDeparturesForStop(
                id: stopID,
                minutesBefore: minutesBefore,
                minutesAfter: minutesAfter,
                cachePolicy: cachePolicy
            ).entry.arrivalsAndDepartures
        }

        let (response, body) = try await apiService.getArrivalsAndDeparturesForStopKeepingBody(
            id: stopID,
            minutesBefore: minutesBefore,
            minutesAfter: minutesAfter,
            cachePolicy: cachePolicy
        )
        if let body {
            savedArrivals.save(body, stopID: stopID, regionID: regionID, savedAt: now())
        }
        return response.entry.arrivalsAndDepartures
    }

    /// Saves the stop's timetable for today, unless one was already saved
    /// today: a day's timetable doesn't change, so one fetch per stop per day
    /// is enough. A failure is logged; the next good fetch tries again.
    ///
    /// `arrivals(for:using:)` calls this for each stop it fetches.
    /// `BookmarkDataLoader` also calls it for destination stops, whose
    /// timetables say offline which trips reach them.
    public func saveTodaysScheduleIfNeeded(stopID: StopID, using apiService: RESTAPIService) async {
        guard let savedArrivals, let regionID = apiService.regionIdentifier else { return }
        if let saved = savedArrivals.load(kind: .schedule, stopID: stopID, regionID: regionID) {
            // The zone is only needed to judge a saved timetable's day, so
            // resolve it lazily here: the first check per region fetches
            // agencies-with-coverage once, then caches it. When the provider
            // yields no zone — before resolution, or when the lookup failed
            // — this is `timeZone`: the device zone for the app, widget, and
            // watch, which is the previous behaviour.
            let zone = await agencyTimeZoneProvider?.zone(for: apiService) ?? timeZone
            if calendar(in: zone).isDate(saved.savedAt, inSameDayAs: now()) {
                return
            }
        }

        do {
            let (_, body) = try await apiService.getScheduleForStopKeepingBody(stopID: stopID)
            savedArrivals.save(body, kind: .schedule, stopID: stopID, regionID: regionID, savedAt: now())
        } catch {
            if error.isCancellation { return }
            Logger.error("BookmarkArrivalsLoader: timetable for stop \(stopID) failed: \(error.localizedDescription)")
        }
    }

    /// What was saved for the stop, when `error` means the device couldn't
    /// reach the server and something was. Any other failure (the server
    /// erred, the stop is gone) is not about the connection, so saved data
    /// would only hide it.
    public func savedArrivalsFallback(stopID: StopID, error: Error, using apiService: RESTAPIService) -> SavedArrivalsFallback? {
        guard
            let savedArrivals,
            let regionID = apiService.regionIdentifier,
            [.offline, .timeout].contains(ErrorClassifier.category(for: error))
        else {
            return nil
        }

        let referenceNow = now()
        let savedLive = savedArrivals.load(kind: .arrivals, stopID: stopID, regionID: regionID)
        let decodedArrivals = savedLive.flatMap {
            try? apiService.decodeKeptBody(StopArrivals.self, from: $0.body).entry.arrivalsAndDepartures
        }
        let freshArrivalDate = savedLive.flatMap { saved -> Date? in
            if let maxSavedArrivalsAge, referenceNow.timeIntervalSince(saved.savedAt) > maxSavedArrivalsAge {
                return nil
            }
            return saved.savedAt
        }
        let savedSchedule = savedArrivals.load(
            kind: .schedule,
            stopID: stopID,
            regionID: regionID,
            maxAge: maxSavedScheduleAge,
            now: referenceNow
        )
        let schedule = savedSchedule.flatMap {
            try? apiService.decodeKeptBody(ScheduleForStop.self, from: $0.body).entry
        }

        guard let savedAt = (decodedArrivals != nil ? freshArrivalDate : nil) ?? (schedule != nil ? savedSchedule?.savedAt : nil) else {
            return nil
        }

        // A live fetch asks for no minutes before now, so it never returns a
        // departure that has left. Saved ones age, so drop those that have.
        // Their exact saved visits still count for the timetable: one that left
        // ahead of its timetable time must not come back, while a later loop
        // visit of the same trip must stay.
        let savedVisits = decodedArrivals ?? []
        let scheduledDepartures = schedule?.scheduledDepartures ?? []

        // A stop can give its arrivals a headsign of its own ("University
        // District") where the timetable has the trip's ("University District
        // Lake City"). The saved trips, found in the timetable, link the two.
        let timetableHeadsignsByTrip = Dictionary(scheduledDepartures.map { ($0.tripID, $0.tripHeadsign) }) { first, _ in first }
        var timetableHeadsigns = [TripBookmarkKey: Set<String>]()
        for arrival in savedVisits {
            if let headsign = timetableHeadsignsByTrip[arrival.tripID] {
                timetableHeadsigns[TripBookmarkKey(arrivalDeparture: arrival), default: []].insert(headsign)
            }
        }

        // Expired arrivals can link headsigns, but cannot replace timetable rows.
        let freshVisits = freshArrivalDate == nil ? [] : savedVisits
        let remainingScheduledDepartures = ScheduledDeparture.excludingSavedVisits(
            matching: freshVisits,
            from: scheduledDepartures
        )

        return SavedArrivalsFallback(
            arrivals: freshVisits.filter { $0.temporalState(at: referenceNow) != .past },
            savedAt: savedAt,
            scheduledDepartures: remainingScheduledDepartures.filter { $0.minutes(from: referenceNow) >= 0 },
            timetableHeadsigns: timetableHeadsigns,
            scheduleDate: schedule?.date,
            underlyingError: error
        )
    }

    /// When each trip in `stopID`'s saved timetable lets riders off at the
    /// stop (the last time, for a trip that visits it twice), or `nil` when no
    /// timetable for `serviceDate`'s day is saved for it. Offline, this is how
    /// a destination bookmark tells the trips that reach its destination from
    /// short turns. A pickup-only visit doesn't count: riders can't get off.
    ///
    /// A timetable for another day is no use: a failed save keeps the
    /// previous day's file, and its times would drop today's trips. The day is
    /// compared, not the exact `date`: for today's timetable the server sends
    /// the time of the request, which differs between the two stops' fetches.
    /// It uses the loader's effective time zone, as `saveTodaysScheduleIfNeeded`
    /// does.
    public func savedArrivalTimes(stopID: StopID, serviceDate: Date, using apiService: RESTAPIService) -> [TripIdentifier: Date]? {
        guard
            let savedArrivals,
            let regionID = apiService.regionIdentifier,
            let saved = savedArrivals.load(kind: .schedule, stopID: stopID, regionID: regionID),
            let schedule = try? apiService.decodeKeptBody(ScheduleForStop.self, from: saved.body).entry
        else {
            return nil
        }

        // Synchronous, so this reads the zone a previous lazy resolution
        // cached; before the first resolution, or when the lookup failed,
        // it is `timeZone` — the device zone for the app, widget, and watch,
        // which is the previous behaviour. In the app this has usually
        // resolved by now: the batch load judges (and so resolves) the zone
        // before departures render.
        let zone = agencyTimeZoneProvider?.cachedZone(for: regionID) ?? timeZone
        guard calendar(in: zone).isDate(schedule.date, inSameDayAs: serviceDate) else {
            return nil
        }

        var times = [TripIdentifier: Date]()
        for routeSchedule in schedule.stopRouteSchedules {
            for direction in routeSchedule.stopRouteDirectionSchedules {
                for stopTime in direction.scheduleStopTimes where stopTime.arrivalEnabled {
                    times[stopTime.tripID] = max(times[stopTime.tripID] ?? .distantPast, stopTime.arrivalDate)
                }
            }
        }
        return times
    }

    /// Collects the stream into per-bookmark departures. A bookmark whose stop
    /// failed has **no entry** — distinct from an empty array, which means the
    /// fetch worked and nothing is coming.
    public func departuresByBookmark(
        for bookmarks: [BookmarkSnapshot],
        using apiService: RESTAPIService
    ) async -> [UUID: [ArrivalDeparture]] {
        let requests = bookmarks.map { ($0.id, BookmarkArrivalsRequest(bookmark: $0)) }

        var arrivalsByStop = [StopID: [ArrivalDeparture]]()
        for await (stopID, result) in arrivals(for: requests.map(\.1), using: apiService) {
            switch result {
            case .success(let arrivals):
                arrivalsByStop[stopID] = arrivals
            case .failure(let error):
                Logger.error("BookmarkArrivalsLoader: arrivals failed for stop \(stopID): \(error.localizedDescription)")
            }
        }

        let referenceNow = now()
        var result = [UUID: [ArrivalDeparture]]()
        for (bookmarkID, request) in requests {
            if let arrivals = arrivalsByStop[request.stopID] {
                result[bookmarkID] = request.matching(arrivals, at: referenceNow)
            }
        }
        return result
    }

    public func departuresByBookmark(
        for bookmarks: [Bookmark],
        using apiService: RESTAPIService
    ) async -> [UUID: [ArrivalDeparture]] {
        await departuresByBookmark(for: bookmarks.map(BookmarkSnapshot.init), using: apiService)
    }
}

extension RESTAPIService {
    /// Builds a service for `region` without a `CoreApplication`.
    ///
    /// For extensions. `CoreApplication.init` starts a regions fetch, opens the
    /// stop cache, and increments the launch counter that survey gating reads —
    /// none of which a timeline reload should pay for or cause. Do not reach for
    /// `CoreAppConfig(appBundle:)` instead: it builds a `CLLocationManager`.
    public static func standalone(
        region: Region,
        apiKey: String,
        appVersion: String,
        uuid: String,
        dataLoader: URLDataLoader = URLSession.shared,
        retryPolicy: RetryPolicy = .disabled
    ) -> RESTAPIService {
        RESTAPIService(
            APIServiceConfiguration(
                baseURL: region.OBABaseURL,
                apiKey: apiKey,
                uuid: uuid,
                appVersion: appVersion,
                regionIdentifier: region.regionIdentifier
            ),
            dataLoader: dataLoader,
            retryPolicy: retryPolicy
        )
    }
}
