//
//  BookmarkDataLoader.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

@MainActor
public protocol BookmarkDataDelegate: NSObjectProtocol {
    func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader)
    func dataLoader(_ dataLoader: BookmarkDataLoader, isLoadingChanged isLoading: Bool)
}

public extension BookmarkDataDelegate {
    func dataLoader(_ dataLoader: BookmarkDataLoader, isLoadingChanged isLoading: Bool) {}
}

/// Loads `[ArrivalDeparture]`s every 30 seconds for the list of provided `Bookmark`s.
@MainActor
public class BookmarkDataLoader: NSObject {
    private let refreshInterval = 30.0

    private var timer: Timer?

    private let application: CoreApplication

    public weak var delegate: BookmarkDataDelegate?

    /// Number of per-bookmark fetches still outstanding in the current batch.
    /// Mutated only on the main actor.
    @MainActor private var pendingFetchCount: Int = 0

    /// Monotonically increasing batch identifier. Each `loadData()` call advances it,
    /// so per-fetch completion callbacks from a prior batch can identify themselves
    /// as stale and skip the count decrement.
    @MainActor private var currentBatchID: UInt64 = 0

    /// The current batch's fetches. Cancelled when the batch is retired, so the
    /// saved stops still waiting their turn never load for results that would
    /// be thrown away.
    @MainActor private var batchTask: Task<Void, Never>?

    /// `true` while any per-bookmark fetch in the current batch is in flight.
    /// Drives spinner UI in consumers.
    @MainActor public private(set) var isLoading: Bool = false

    /// `true` if any per-bookmark fetch in the most-recently-completed batch failed.
    /// Reset to `false` at the start of each batch. Consumers read this when `isLoading`
    /// transitions to `false` to decide success vs. failure feedback (e.g. haptics).
    @MainActor public private(set) var lastBatchHadError: Bool = false

    /// Callers suspended in `loadDataAndWait()`, keyed by the batch they started.
    /// Resumed with `true` when that batch drains (`taskFinished`), or with `false`
    /// when superseded (`startBatch`) or retired (`cancelUpdates`).
    @MainActor private var batchContinuations: [UInt64: [CheckedContinuation<Bool, Never>]] = [:]

    /// Bumped synchronously by `cancelUpdates()`. A `loadDataAndWait()` that
    /// reaches its `startRefreshTimer()` re-checks this: cancellation can land
    /// after `taskFinished` resumed the waiter but before the timer is armed,
    /// and re-arming then would leave the 30s refresh running after updates
    /// were stopped.
    @MainActor private var cancellationGeneration: UInt64 = 0

    @MainActor private func resumeContinuations(for batchID: UInt64, completed: Bool) {
        guard let continuations = batchContinuations.removeValue(forKey: batchID) else { return }
        continuations.forEach { $0.resume(returning: completed) }
    }

    @MainActor private func drainPendingContinuations(completed: Bool) {
        guard !batchContinuations.isEmpty else { return }
        let continuations = batchContinuations.values.flatMap { $0 }
        batchContinuations.removeAll()
        continuations.forEach { $0.resume(returning: completed) }
    }

    /// When each stop's latest arrival fetch finished this session — a successful
    /// payload, a literal HTTP 404, or HTTP 200 with body `null`. Lets
    /// consumers distinguish "still loading" from "loaded, but no upcoming
    /// departures". Empty HTTP 200 (also thrown as `APIError.requestNotFound`)
    /// is not recorded here.
    @MainActor private var fetchDates = [StopID: Date]()

    /// `true` once an arrival fetch for `stopID` has finished this session
    /// (success, HTTP 404, or JSON `null`).
    @MainActor public func hasFetchedData(forStopID stopID: StopID) -> Bool {
        fetchDates[stopID] != nil
    }

    /// When `stopID`'s departures were last fetched. A failed fetch doesn't count.
    @MainActor public func fetchDate(forStopID stopID: StopID) -> Date? {
        fetchDates[stopID]
    }

    /// When the departures shown for each stop that couldn't be reached on its
    /// latest fetch were saved. A stop leaves this on its next successful fetch.
    @MainActor private var savedArrivalDates = [StopID: Date]()

    /// When `stopID`'s departures were saved, if the device couldn't reach the
    /// server on the latest fetch and saved ones stand in; `nil` while the
    /// departures are live.
    @MainActor public func savedArrivalsDate(forStopID stopID: StopID) -> Date? {
        savedArrivalDates[stopID]
    }

    /// Each offline stop's saved timetable, soonest first. A stop leaves this
    /// with `savedArrivalDates`.
    @MainActor private var scheduledDeparturesByStop = [StopID: [ScheduledDeparture]]()

    /// The timetable's headsigns for each offline stop's bookmarks, from
    /// `SavedArrivalsFallback.timetableHeadsigns`. Kept with
    /// `scheduledDeparturesByStop`.
    @MainActor private var timetableHeadsignsByStop = [StopID: [TripBookmarkKey: Set<String>]]()

    /// When each trip reaches a destination stop, from the destination's saved
    /// timetable, for the destination bookmarks whose stops are offline. Keyed
    /// by the bookmark's stop, then the destination, since each stop's saved
    /// timetable can be for a different day.
    @MainActor private var destinationArrivalTimesByStop = [StopID: [StopID: [TripIdentifier: Date]]]()

    /// The timetable departures for `key` that haven't left, while its stop
    /// is offline and a timetable was saved; empty otherwise. For a bookmark
    /// whose saved real-time departures have run out.
    ///
    /// With `destinationStopID`, a departure only counts when the
    /// destination's saved timetable has its trip reaching the destination
    /// after it, so a short turn with the same headsign is left out. Without
    /// a saved timetable for the destination on the same day, the route and
    /// headsign decide.
    @MainActor public func scheduledDepartures(for key: TripBookmarkKey, destinationStopID: StopID? = nil) -> [ScheduledDeparture] {
        let arrivalTimes = destinationStopID.flatMap { destinationArrivalTimesByStop[key.stopID]?[$0] }
        let timetableHeadsigns = timetableHeadsignsByStop[key.stopID]?[key] ?? []
        return (scheduledDeparturesByStop[key.stopID] ?? []).filter { departure in
            guard departure.matches(key, timetableHeadsigns: timetableHeadsigns), departure.minutes >= 0 else { return false }
            guard let arrivalTimes else { return true }
            return arrivalTimes[departure.tripID].map { $0 > departure.date } ?? false
        }
    }

    /// The saved arrival times at each destination, from timetables for
    /// `serviceDate`, the day of the bookmark stop's own saved timetable.
    private func savedDestinationArrivalTimes(
        for destinations: [BookmarkDestination],
        serviceDate: Date?,
        using apiService: RESTAPIService
    ) -> [StopID: [TripIdentifier: Date]] {
        guard let serviceDate else { return [:] }
        let arrivalsLoader = BookmarkArrivalsLoader(savedArrivals: savedArrivals, agencyTimeZoneProvider: .shared)
        var arrivalTimes = [StopID: [TripIdentifier: Date]]()
        for destination in destinations {
            arrivalTimes[destination.stopID] = arrivalsLoader.savedArrivalTimes(stopID: destination.stopID, serviceDate: serviceDate, using: apiService)
        }
        return arrivalTimes
    }

    /// Where each stop's latest arrivals are saved for offline use; `nil` to
    /// neither save them nor fall back to them.
    private let savedArrivals: SavedArrivalsStore?

    /// When set, supplies the bookmarks a batch should fetch instead of every
    /// bookmark in the current region. Lets a caller that only displays a few
    /// bookmarks — the home sheet's preview section — reuse this loader without
    /// paying for the whole set.
    private let bookmarkProvider: (() -> [Bookmark])?

    /// When set, supplies immutable bookmark snapshots directly without reading
    /// mutable `Bookmark` objects.
    private let snapshotProvider: (() -> [BookmarkSnapshot])?

    /// When `false`, `startRefreshTimer()` is a no-op, so the loader fetches
    /// only when explicitly asked. Callers that display a handful of bookmarks
    /// outside a dedicated screen don't want a background 30-second cycle.
    private let autoRefreshes: Bool

    public init(
        application: CoreApplication,
        delegate: BookmarkDataDelegate,
        bookmarkProvider: (() -> [Bookmark])? = nil,
        autoRefreshes: Bool = true,
        savedArrivals: SavedArrivalsStore? = nil
    ) {
        self.application = application
        self.delegate = delegate
        self.bookmarkProvider = bookmarkProvider
        self.snapshotProvider = nil
        self.autoRefreshes = autoRefreshes
        self.savedArrivals = savedArrivals
    }

    public init(
        application: CoreApplication,
        delegate: BookmarkDataDelegate,
        snapshotProvider: @escaping () -> [BookmarkSnapshot],
        autoRefreshes: Bool = true,
        savedArrivals: SavedArrivalsStore? = nil
    ) {
        self.application = application
        self.delegate = delegate
        self.bookmarkProvider = nil
        self.snapshotProvider = snapshotProvider
        self.autoRefreshes = autoRefreshes
        self.savedArrivals = savedArrivals
    }

    public func startRefreshTimer() {
        timer?.invalidate()

        guard autoRefreshes else {
            timer = nil
            return
        }

        timer = Timer.scheduledMainActorTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] in
            self?.loadData()
        }
    }

    /// Whether a repeating refresh is currently armed.
    ///
    /// Deliberately `internal`, not `public`: nothing in the app reads it, and
    /// it exists so `BookmarkDataLoaderTests` can assert that a loader built with
    /// `autoRefreshes: false` really installs no timer. `@testable import` reaches
    /// it; the framework's public surface doesn't grow for a test.
    var hasScheduledRefresh: Bool {
        timer?.isValid ?? false
    }

    public func cancelUpdates() {
        timer?.invalidate()
        // Synchronously, before scheduling the retirement below: a waiter that
        // was just resumed with `completed == true` but hasn't armed the timer
        // yet must see this bump and not re-arm.
        cancellationGeneration &+= 1
        // Retire the current batch so any in-flight per-bookmark Task completions
        // (success or failure) see the mismatch and no-op. Used by deactivate/deinit paths.
        // Deliberately captures self strongly: the cleanup below must run even if the
        // owner released us, or suspended loadDataAndWait() callers would leak.
        Task { @MainActor in
            self.currentBatchID &+= 1
            self.batchTask?.cancel()
            self.batchTask = nil
            // Retired fetches will never call taskFinished, so close out the
            // batch here — otherwise `isLoading` stays true forever and anyone
            // awaiting the batch boundary (e.g. pull-to-refresh) hangs.
            self.pendingFetchCount = 0
            if self.isLoading {
                self.isLoading = false
                self.delegate?.dataLoader(self, isLoadingChanged: false)
            }
            self.drainPendingContinuations(completed: false)
        }
    }

    public func loadData() {
        timer?.invalidate()  // retire the timer inline; no separate main-actor hop needed
        let bookmarks = eligibleBookmarkSnapshots()
        // Retiring the old batch (ID advance) and starting the new one happen in a single
        // main-actor Task, so there's no FIFO dependency between two independent Tasks.
        Task { @MainActor in
            self.startBatch(bookmarks: bookmarks, continuation: nil)
        }
        startRefreshTimer()
    }

    /// Starts a refresh batch and suspends until *that specific batch* drains
    /// (or is superseded by a newer batch or retired by `cancelUpdates()`).
    /// Unlike observing `isLoading`, this cannot be satisfied by the completion
    /// of a previously in-flight batch.
    public func loadDataAndWait() async {
        timer?.invalidate()
        let bookmarks = eligibleBookmarkSnapshots()
        // Start the batch on a deferred `Task`, matching `loadData()` and
        // `cancelUpdates()`. The class is `@MainActor`, so nothing needs the
        // hop for isolation; it's for *ordering*. If `loadData()` or
        // `cancelUpdates()` was called in the same main-actor turn just before
        // this, its own deferred `Task` was scheduled first and must run first,
        // or `startBatch`'s `drainPendingContinuations(completed: false)` would
        // release this waiter before its batch is the newest one. With FIFO
        // ordering, this batch is always the newest when its task runs, so the
        // wait is satisfied by *this* batch.
        // Snapshot before scheduling. `cancelUpdates()` bumps this
        // synchronously, so cancellation landing after the batch drained (but
        // before `startRefreshTimer()`) is observed here.
        let generation = cancellationGeneration
        let completedNormally = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            Task { @MainActor in
                self.startBatch(bookmarks: bookmarks, continuation: continuation)
            }
        }
        // Re-check cancellation before re-arming: a `cancelUpdates()` landing
        // in the cancel-after-drain window must not leave the 30s refresh
        // timer running after updates were stopped.
        if completedNormally && cancellationGeneration == generation {
            startRefreshTimer()
        }
    }

    private func eligibleBookmarkSnapshots() -> [BookmarkSnapshot] {
        if let snapshotProvider {
            return snapshotProvider()
        }
        if let bookmarkProvider {
            return bookmarkProvider().map(BookmarkSnapshot.init)
        }
        let currentRegionID = application.regionsService.currentRegion?.id
        return application.userDataStore.bookmarks
            .filter { $0.regionIdentifier == currentRegionID }
            .map(BookmarkSnapshot.init)
    }

    @MainActor private func startBatch(bookmarks: [BookmarkSnapshot], continuation: CheckedContinuation<Bool, Never>?) {
        currentBatchID &+= 1
        let batchID = currentBatchID
        batchTask?.cancel()
        batchTask = nil
        drainPendingContinuations(completed: false)
        beginBatch(count: bookmarks.count)
        if let continuation {
            if bookmarks.isEmpty {
                continuation.resume(returning: true)
            } else {
                batchContinuations[batchID, default: []].append(continuation)
            }
        }

        // `beginBatch` reserved one slot per bookmark. Results arrive per *stop*
        // (the loader fetches each stop once), so count how many slots each stop
        // settles, and release at once the slots that will never fetch. A stop
        // bookmark fetches too, for the stop's next departures, but a stop it
        // shares with trip bookmarks is still fetched once.
        var slotsByStop = [StopID: Int]()
        var tripBookmarkStops = Set<StopID>()
        var destinationsByStop = [StopID: [BookmarkDestination]]()
        for bookmark in bookmarks {
            if application.apiService != nil {
                slotsByStop[bookmark.stopID, default: 0] += 1
                if bookmark.isTripBookmark {
                    tripBookmarkStops.insert(bookmark.stopID)
                }
                if let destination = BookmarkDestination(bookmark: bookmark) {
                    destinationsByStop[bookmark.stopID, default: []].append(destination)
                }
            } else {
                // No fetch will run for this bookmark — release the slot reserved by beginBatch.
                taskFinished(batchID: batchID)
            }
        }

        guard let apiService = application.apiService, !slotsByStop.isEmpty else { return }

        let slots = slotsByStop
        let tripBookmarkStopsSnapshot = tripBookmarkStops
        let destinationsByStopSnapshot = destinationsByStop
        let requests = slots.keys.map { BookmarkArrivalsRequest(stopID: $0) }
        let tripStops = requests.filter { tripBookmarkStopsSnapshot.contains($0.stopID) }
        let savedStops = requests.filter { !tripBookmarkStopsSnapshot.contains($0.stopID) }
        let arrivalsLoader = BookmarkArrivalsLoader(savedArrivals: savedArrivals, agencyTimeZoneProvider: .shared)
        batchTask = Task(priority: .userInitiated) {
            let results = BookmarkDataLoader.arrivals(atOnce: tripStops, inTurn: savedStops, limit: BookmarkDataLoader.savedStopLoadLimit, loader: arrivalsLoader, apiService: apiService)
            for await (stopID, result) in results {
                // The loader only ever reports stops it was asked about, so a
                // miss here means the invariant broke. Settling 0 slots would
                // leave the batch short a release and hang `loadDataAndWait`
                // silently; say so in debug instead.
                guard let stopSlots = slots[stopID] else {
                    assertionFailure("BookmarkArrivalsLoader delivered a stop (\(stopID)) this batch never requested.")
                    continue
                }

                // One task per stop, so a slow `displayError` for one stop
                // does not hold up delivery of the next stop's arrivals.
                let destinations = destinationsByStopSnapshot[stopID] ?? []
                let reportsErrors = tripBookmarkStopsSnapshot.contains(stopID)
                Task { @MainActor in
                    await self.settle(
                        result,
                        stopID: stopID,
                        slots: stopSlots,
                        destinations: destinations,
                        reportsErrors: reportsErrors,
                        apiService: apiService,
                        batchID: batchID
                    )
                }
            }
        }
    }

    /// How many stops that only stop bookmarks use load at once. Stops with a
    /// trip bookmark all start straight away, as they did before stop
    /// bookmarks loaded anything; the rest wait their turn, so a rider with
    /// dozens of saved stops on an older phone (#497) doesn't start dozens of
    /// requests together. A turn lasts until the stop's timetable is saved.
    public nonisolated static let savedStopLoadLimit = 4

    /// `loader`'s results for `atOnce` and `inTurn` as one stream: every stop
    /// in `atOnce` starts straight away, and `inTurn` at most `limit` at a
    /// time, each holding its turn until its own stream ends.
    public nonisolated static func arrivals(
        atOnce: [BookmarkArrivalsRequest],
        inTurn: [BookmarkArrivalsRequest],
        limit: Int,
        loader: BookmarkArrivalsLoader,
        apiService: RESTAPIService
    ) -> AsyncStream<(StopID, Result<[ArrivalDeparture], Error>)> {
        let (stream, continuation) = AsyncStream<(StopID, Result<[ArrivalDeparture], Error>)>.makeStream()
        @Sendable func relay(_ requests: [BookmarkArrivalsRequest]) async {
            for await result in loader.arrivals(for: requests, using: apiService) {
                continuation.yield(result)
            }
        }
        let task = Task {
            // Each child says whether it held a turn.
            await withTaskGroup(of: Bool.self) { group in
                group.addTask { await relay(atOnce); return false }
                var waiting = inTurn[...]
                for _ in 0..<limit {
                    guard let request = waiting.popFirst() else { break }
                    group.addTask { await relay([request]); return true }
                }
                for await heldTurn in group where heldTurn {
                    guard let request = waiting.popFirst() else { continue }
                    // Once cancelled, the stops still waiting are skipped.
                    _ = group.addTaskUnlessCancelled { await relay([request]); return true }
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Applies one stop's result, then releases the slots of every bookmark at
    /// that stop. The release comes last, as it did when this was a `defer`:
    /// `loadDataAndWait()` must not return before the delegate has been told.
    ///
    /// For bookmarks at this stop that track a destination, the arrivals are
    /// delivered first and the trip schedules needed for destination arrival
    /// times load afterwards in a separate task, so neither the departures nor
    /// the batch's completion wait on them.
    ///
    /// - Parameter reportsErrors: Whether a failure is shown to the rider, as
    ///   it is for a stop with a trip bookmark. A stop that only stop
    ///   bookmarks use says so on its row instead, so saving stops adds no
    ///   error alerts.
    @MainActor
    private func settle(
        _ result: Result<[ArrivalDeparture], Error>,
        stopID: StopID,
        slots: Int,
        destinations: [BookmarkDestination],
        reportsErrors: Bool,
        apiService: RESTAPIService,
        batchID: UInt64
    ) async {
        defer {
            for _ in 0..<slots { taskFinished(batchID: batchID) }
        }

        // Skip stale completions: a newer batch has already started (or
        // cancelUpdates() retired this one), so writing this fetch's data would
        // overwrite fresher results, and an error would be shown to a consumer
        // that has moved on.
        guard batchID == currentBatchID else { return }

        switch result {
        case .success(let arrivals):
            fetchDates[stopID] = Date()
            failedStopIDs.remove(stopID)
            // Replace the stop's departures, don't merge: a trip the response
            // no longer lists has left, and would otherwise stay on the card
            // counting down into negative minutes.
            tripBookmarkKeys = tripBookmarkKeys.filter { $0.key.stopID != stopID }
            savedArrivalDates[stopID] = nil
            scheduledDeparturesByStop[stopID] = nil
            timetableHeadsignsByStop[stopID] = nil
            for (key, deps) in arrivals.tripKeyGroupedElements {
                tripBookmarkKeys[key] = deps
            }
            delegate?.dataLoaderDidUpdate(self)

            // Its own task, not an `await` here: the `defer` above releases this
            // stop's slots only when `settle` returns, so waiting on the
            // sequential schedule fetches would hold `isLoading` true and
            // delay `loadDataAndWait()` for as long as they take.
            if !destinations.isEmpty {
                Task { @MainActor [weak self] in
                    await self?.loadTripSchedules(for: destinations, using: apiService, batchID: batchID)
                }

                // The destinations' timetables, saved for offline use, tell
                // which trips reach them.
                let arrivalsLoader = BookmarkArrivalsLoader(savedArrivals: savedArrivals, agencyTimeZoneProvider: .shared)
                let destinationStopIDs = Set(destinations.map(\.stopID))
                Task {
                    for destinationStopID in destinationStopIDs {
                        await arrivalsLoader.saveTodaysScheduleIfNeeded(stopID: destinationStopID, using: apiService)
                    }
                }
            }

        case .failure(let error as APIError) where error.indicatesMissingStop:
            // The stop no longer exists in this region. Don't bulletin —
            // settle the card on "No upcoming departures" and drop any
            // previous countdown for this stop.
            fetchDates[stopID] = Date()
            failedStopIDs.remove(stopID)
            savedArrivalDates[stopID] = nil
            scheduledDeparturesByStop[stopID] = nil
            timetableHeadsignsByStop[stopID] = nil
            tripBookmarkKeys = tripBookmarkKeys.filter { $0.key.stopID != stopID }
            delegate?.dataLoaderDidUpdate(self)

        case .failure(let fallback as SavedArrivalsFallback):
            // Offline, with this stop's last departures or timetable saved:
            // show those, marked as saved, instead of leaving the card on
            // "Loading…". It is still a failed fetch, so it still counts and
            // still reports the error. Destination arrival times aren't
            // looked up: their schedules would need the network too.
            //
            // The stop's departures are replaced, not merged: departures from
            // an earlier fetch this session that aren't in the saved set have
            // left, and would otherwise linger on the card.
            lastBatchHadError = true
            failedStopIDs.remove(stopID)
            savedArrivalDates[stopID] = fallback.savedAt
            scheduledDeparturesByStop[stopID] = fallback.scheduledDepartures
            timetableHeadsignsByStop[stopID] = fallback.timetableHeadsigns
            destinationArrivalTimesByStop[stopID] = savedDestinationArrivalTimes(for: destinations, serviceDate: fallback.scheduleDate, using: apiService)
            tripBookmarkKeys = tripBookmarkKeys.filter { $0.key.stopID != stopID }
            for (key, deps) in fallback.arrivals.tripKeyGroupedElements {
                tripBookmarkKeys[key] = deps
            }
            delegate?.dataLoaderDidUpdate(self)
            if reportsErrors {
                await application.displayError(fallback.underlyingError)
            }

        case .failure(let error):
            // Record the failure against the live batch so the batch-complete
            // signal can report whether any fetch errored.
            lastBatchHadError = true
            failedStopIDs.insert(stopID)
            if reportsErrors {
                await application.displayError(error)
            }
        }
    }

    /// Stops whose latest fetch failed with nothing saved to stand in. A stop
    /// leaves this on its next fetch that settles any other way.
    @MainActor private var failedStopIDs = Set<StopID>()

    /// `true` when `stopID`'s latest fetch failed with nothing saved to show.
    /// Consumers learn of it when the batch ends (`isLoadingChanged`), as a
    /// failure brings no new departures to report through `dataLoaderDidUpdate`.
    @MainActor public func fetchFailed(forStopID stopID: StopID) -> Bool {
        failedStopIDs.contains(stopID)
    }

    @MainActor private func beginBatch(count: Int) {
        lastBatchHadError = false
        pendingFetchCount = count
        let nowLoading = pendingFetchCount > 0
        if nowLoading != isLoading {
            isLoading = nowLoading
            delegate?.dataLoader(self, isLoadingChanged: nowLoading)
        } else if nowLoading == false {
            // Edge case: a batch with zero bookmarks. Notify so consumers can clear any
            // residual UI (e.g. a spinner that was started in anticipation of a pull).
            delegate?.dataLoader(self, isLoadingChanged: false)
        }
    }

    @MainActor private func taskFinished(batchID: UInt64) {
        // Stale completion from a prior batch — current batch's count is authoritative.
        guard batchID == currentBatchID, pendingFetchCount > 0 else { return }
        pendingFetchCount -= 1
        if pendingFetchCount == 0 {
            // Flip isLoading (and notify) before resuming awaiters, so anything
            // they read post-await (e.g. lastBatchHadError) is already current.
            if isLoading {
                isLoading = false
                delegate?.dataLoader(self, isLoadingChanged: false)
            }
            resumeContinuations(for: batchID, completed: true)
        }
    }

    public func dataForKey(_ key: TripBookmarkKey) -> [ArrivalDeparture] {
        tripBookmarkKeys[key, default: []]
    }

    /// Every route's departures at `stopID`, soonest first, for a stop
    /// bookmark. The same data `dataForKey(_:)` hands out a route at a time,
    /// so a stop never needs a second request.
    public func departures(forStopID stopID: StopID) -> [ArrivalDeparture] {
        tripBookmarkKeys
            .filter { $0.key.stopID == stopID }
            .flatMap(\.value)
            // The trip breaks ties, so a rebuild lists equal times in the same order.
            .sorted { ($0.arrivalDepartureDate, $0.tripID) < ($1.arrivalDepartureDate, $1.tripID) }
    }

    /// Every route's timetable departures at `stopID` while it is offline and
    /// a timetable was saved, for a stop bookmark; empty otherwise. Departures
    /// that have left are the caller's to drop, as they leave between refreshes.
    public func scheduledDepartures(forStopID stopID: StopID) -> [ScheduledDeparture] {
        scheduledDeparturesByStop[stopID] ?? []
    }

    // MARK: - Destination Arrivals

    /// How many upcoming departures per destination bookmark get an arrival time.
    /// The card shows one arrival; the rest let it skip departures that don't
    /// reach the destination (short-turn trips) without leaving the card empty.
    static let destinationLookupLimit = 3

    /// Upper bound on cached trip schedules. Schedules are static for a service
    /// day, so the cache is simply reset when it grows past this.
    private static let tripScheduleCacheLimit = 200

    /// Scheduled stop times, by trip run. Cached across refreshes: a trip's
    /// timetable doesn't change during the day, and the deviation used for the
    /// estimate comes from the freshly fetched `ArrivalDeparture` instead.
    private var tripSchedules = [TripScheduleKey: [TripStopTime]]()

    /// Trips whose schedule fetch failed, so `destinationArrival(for:...)` can
    /// report `.unavailable` rather than leaving the card on "Loading…" for as
    /// long as the failure lasts. Kept across refreshes to avoid flicker, but
    /// not a permanent verdict: each refresh retries these trips, and a
    /// success removes the entry.
    private var failedTripSchedules = Set<TripScheduleKey>()

    /// When `arrivalDeparture`'s trip reaches `destinationStopID`, as far as the
    /// loader currently knows.
    public func destinationArrival(for arrivalDeparture: ArrivalDeparture, destinationStopID: StopID) -> DestinationArrivalLookup {
        let key = TripScheduleKey(arrivalDeparture: arrivalDeparture)
        guard let stopTimes = tripSchedules[key] else {
            return failedTripSchedules.contains(key) ? .unavailable : .pending
        }

        if let arrival = DestinationArrival.estimate(origin: arrivalDeparture, stopTimes: stopTimes, destinationStopID: destinationStopID) {
            return .arrives(arrival)
        }
        return .notServed
    }

    /// Fetches the schedules of the upcoming trips each destination needs, one
    /// trip at a time, and tells the delegate once if anything new arrived.
    ///
    /// Runs outside the batch: it isn't counted in `pendingFetchCount`, so it
    /// neither delays `isLoading` nor `loadDataAndWait()`. It stops as soon as
    /// its batch is retired (a newer refresh, or `cancelUpdates()`); the newer
    /// batch looks up whatever is still missing.
    ///
    /// A failed schedule fetch is logged rather than surfaced, and recorded so
    /// the card can stop showing the arrival as loading. The departures are
    /// already on screen, and the schedule is retried next refresh.
    private func loadTripSchedules(for destinations: [BookmarkDestination], using apiService: RESTAPIService, batchID: UInt64) async {
        var requested = Set<TripScheduleKey>()
        var didChange = false

        for destination in destinations {
            // Picked again after every fetch: a trip found not to reach the
            // destination frees its place for the next departure in this pass,
            // instead of leaving that one on "Loading" until the next refresh.
            // Each trip is requested once, so the loop ends.
            while let arrivalDeparture = departuresNeedingSchedules(for: destination)
                .first(where: { !requested.contains(TripScheduleKey(arrivalDeparture: $0)) }) {
                guard batchID == currentBatchID else { return }

                let key = TripScheduleKey(arrivalDeparture: arrivalDeparture)
                requested.insert(key)

                do {
                    let tripDetails = try await apiService.getTrip(
                        tripID: arrivalDeparture.tripID,
                        vehicleID: arrivalDeparture.vehicleID,
                        serviceDate: arrivalDeparture.serviceDate
                    ).entry

                    if tripSchedules.count >= Self.tripScheduleCacheLimit {
                        tripSchedules.removeAll()
                    }
                    tripSchedules[key] = tripDetails.stopTimes
                    failedTripSchedules.remove(key)
                    didChange = true
                } catch {
                    if error.isCancellation { return }
                    Logger.error("BookmarkDataLoader: schedule for trip \(arrivalDeparture.tripID) failed: \(error.localizedDescription)")

                    if failedTripSchedules.count >= Self.tripScheduleCacheLimit {
                        failedTripSchedules.removeAll()
                    }
                    // Only a trip's first failure changes what the card shows.
                    if failedTripSchedules.insert(key).inserted {
                        didChange = true
                    }
                }
            }
        }

        // A schedule that lands as its batch is retired stays cached for the next
        // one, but only the live batch may notify, matching `settle`.
        if didChange, batchID == currentBatchID {
            delegate?.dataLoaderDidUpdate(self)
        }
    }

    /// The upcoming departures for `destination` whose schedules aren't cached,
    /// among the first `destinationLookupLimit` that may still reach the
    /// destination. Departures already known not to reach it don't count
    /// toward the limit, so a run of short-turn trips can't starve the card.
    private func departuresNeedingSchedules(for destination: BookmarkDestination) -> [ArrivalDeparture] {
        var needed = [ArrivalDeparture]()
        var candidates = 0

        for arrivalDeparture in dataForKey(destination.tripKey) where arrivalDeparture.temporalState != .past {
            guard candidates < Self.destinationLookupLimit else { break }

            switch destinationArrival(for: arrivalDeparture, destinationStopID: destination.stopID) {
            case .notServed:
                continue
            case .arrives:
                candidates += 1
            case .pending, .unavailable:
                // Unavailable trips are retried: the failure may have been transient.
                candidates += 1
                needed.append(arrivalDeparture)
            }
        }

        return needed
    }

    /// A dictionary that maps each bookmark to `ArrivalDeparture`s.
    /// This is used to update the UI when new `ArrivalDeparture` objects are loaded.
    private var tripBookmarkKeys = [TripBookmarkKey: [ArrivalDeparture]]()
}

/// The trip and destination stop a destination bookmark needs arrival times for.
struct BookmarkDestination: Sendable {
    let tripKey: TripBookmarkKey
    let stopID: StopID

    init?(bookmark: BookmarkSnapshot) {
        guard
            bookmark.hasDestination,
            let tripKey = TripBookmarkKey(bookmark: bookmark),
            let stopID = bookmark.destinationStopID
        else {
            return nil
        }
        self.tripKey = tripKey
        self.stopID = stopID
    }

    init?(bookmark: Bookmark) {
        self.init(bookmark: bookmark.snapshot)
    }
}
