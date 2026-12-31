//
//  HomeBookmarksSectionModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore
import WidgetKit

/// The home sheet's bookmarks preview: the first few bookmarks by the user's
/// own ordering, with live arrivals for those few only.
///
/// Reuses `BookmarkDataLoader` — the same loader the Bookmarks tab uses — but
/// scoped to the displayed bookmarks and with the loader's own auto-refresh off:
/// `HomeSheetView` activates this on a 30-second cadence while it is on screen
/// and on return to the foreground, and `loadIfNeeded()` gates each activation,
/// so this screen costs at most `limit` requests per staleness window.
///
/// Subclasses `NSObject` to adopt `BookmarkDataDelegate`.
@MainActor
@Observable
final class HomeBookmarksSectionModel: NSObject, BookmarkDataDelegate {

    private(set) var rows: [BookmarkRowViewModel] = [] {
        didSet {
            if isEmpty != rows.isEmpty { isEmpty = rows.isEmpty }
        }
    }

    /// Whether the section has nothing to show; see
    /// `HomeSheetViewModel.visibleSections`.
    private(set) var isEmpty = true

    /// The bookmarks a fetch is scoped to. Read by the loader's provider.
    @ObservationIgnored private(set) var selection: [Bookmark] = []

    private let application: Application
    private let limit: Int

    /// The loader driving this section's arrivals.
    ///
    /// Deliberately `internal`, not `private`: nothing in the app reaches it, and
    /// it exists so `HomeSectionModelTests` can drive a real batch to completion
    /// and assert what this model does with the outcome — in particular the
    /// failed-batch retry path below, which can't be observed from the outside
    /// otherwise. `@testable import` reaches it; the framework's public surface
    /// doesn't grow for a test.
    @ObservationIgnored private(set) var loader: BookmarkDataLoader!

    @ObservationIgnored private var lastFetchDate: Date?
    /// The window the last `loadIfNeeded()` gated on, for the failed-batch backoff.
    @ObservationIgnored private var lastStaleAfter: TimeInterval?
    @ObservationIgnored private var lastFetchedRegionID: Int?
    private let currentDate: () -> Date

    /// How long after a failed batch the next activation may retry it.
    static let failedBatchRetryDelay: TimeInterval = 5

    init(
        application: Application,
        limit: Int = HomeSheetSection.itemLimit,
        currentDate: @escaping () -> Date = { Date() }
    ) {
        self.application = application
        self.limit = limit
        self.currentDate = currentDate
        super.init()

        // The provider reads `selection` at fetch time rather than capturing a
        // snapshot, so `refreshSelection()` before a load is enough to rescope
        // the next batch.
        self.loader = BookmarkDataLoader(
            application: application,
            delegate: self,
            bookmarkProvider: { [weak self] in self?.selection ?? [] },
            autoRefreshes: false,
            savedArrivals: application.savedArrivals
        )

        refreshSelection()
        // The store holds its delegates weakly, so nothing needs removing.
        application.alertsStore.addDelegate(self)

        // `.bookmarksDidChange` may be posted off the main actor, so hop rather
        // than assume isolation. This mirrors the pattern in `MapStopsObserver`.
        //
        // Scoped to this application's own store rather than `object: nil`:
        // `UserDefaultsStore` is the only poster and always posts `object: self`,
        // so narrowing costs nothing in the app and keeps a concurrently-running
        // test suite's store from driving this model.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(bookmarksDidChange),
            name: .bookmarksDidChange,
            object: application.userDataStore
        )
    }

    isolated deinit {
        loader?.cancelUpdates()
    }

    /// Re-reads which bookmarks belong on screen and rebuilds the rows.
    ///
    /// Every pinned bookmark is shown, then unpinned ones fill up to `limit`.
    /// `limit` is therefore a *floor* on the section's size, not a cap: pinning
    /// is the user saying "always keep this one here", so a pin is never squeezed
    /// out by a newer bookmark. With nothing pinned this is just the `limit`
    /// most recent.
    ///
    /// Within each half, most-recently-created first — a bookmark the user just
    /// made should be visible. `sortOrder` can't do that job: `UserDataStore.add`
    /// appends a new bookmark to the end of its group, so ordering by it puts the
    /// newest one *last*, past the cut. It's also renumbered per group, so its
    /// values aren't comparable across groups at all. It still breaks ties,
    /// ascending: bookmarks stored before `dateCreated` existed all decode as
    /// `.distantPast`, and among those the user's own Manage Bookmarks order is
    /// the best signal left.
    func refreshSelection() {
        let all = application.userDataStore
            .findBookmarks(in: application.currentRegion)
            .sorted(by: Self.isOrderedBefore)

        let pinned = all.filter(\.isPinned)
        let unpinned = all.filter { !$0.isPinned }

        selection = pinned + unpinned.prefix(max(0, limit - pinned.count))
        rebuildRows()
    }

    /// Newest first, with the user's manual order breaking same-date ties.
    /// `static` so the ordering can be asserted directly in tests.
    static func isOrderedBefore(_ lhs: Bookmark, _ rhs: Bookmark) -> Bool {
        if lhs.dateCreated != rhs.dateCreated {
            return lhs.dateCreated > rhs.dateCreated
        }
        return lhs.sortOrder < rhs.sortOrder
    }

    // MARK: - Bookmarks

    /// `.bookmarksDidChange` may be posted off the main actor, so hop rather
    /// than assume isolation. Selector-based observation is auto-removed on
    /// dealloc, so no token/deinit needed.
    ///
    /// Goes straight to `loadIfNeeded()`, which re-reads the selection itself.
    /// Calling `refreshSelection()` first would update `selection` *before*
    /// `loadIfNeeded()` snapshots it, so the newly bookmarked stop would never
    /// register as a selection change and its arrivals would never be fetched.
    @objc
    private nonisolated func bookmarksDidChange() {
        Task { @MainActor [weak self] in
            self?.loadIfNeeded()
        }
    }

    /// Fetches arrivals for the current selection, but only when something has
    /// actually changed: the data is stale, the region moved, or the displayed
    /// bookmarks differ. Returns whether a fetch was started.
    ///
    /// The sheet system tears sheet content down and rebuilds it without the
    /// user navigating anywhere, so activation can fire repeatedly per visit —
    /// this gate is what keeps that from becoming repeated network traffic.
    @discardableResult
    func loadIfNeeded(now: Date = Date(), staleAfter: TimeInterval = 30) -> Bool {
        let previousIDs = selection.map(\.id)
        refreshSelection()

        let regionID = application.currentRegion?.regionIdentifier
        let selectionChanged = previousIDs != selection.map(\.id)
        let regionChanged = regionID != lastFetchedRegionID
        let isStale = lastFetchDate.map { now.timeIntervalSince($0) > staleAfter } ?? true

        guard selectionChanged || regionChanged || isStale else { return false }

        lastFetchDate = now
        lastStaleAfter = staleAfter
        lastFetchedRegionID = regionID
        loader.loadData()
        return true
    }

    /// Flips `bookmark`'s pinned state.
    ///
    /// No local refresh: the store posts `.bookmarksDidChange`, which this model
    /// already observes, so the reorder arrives through the same path as any
    /// other bookmark edit rather than a second one that could drift from it.
    func togglePin(_ bookmark: Bookmark) {
        application.userDataStore.setPinned(!bookmark.isPinned, for: bookmark)
    }

    // MARK: - Row Building

    /// Rebuilds the row snapshots from the loader's current arrival data.
    ///
    /// `highlightedTripIDs` is always empty: the flash-on-change affordance
    /// belongs to the Bookmarks tab.
    ///
    /// Guarded against a no-op write for the same reason
    /// `HomeRecentStopsSectionModel.reload()` is: this runs on every activation
    /// and on every loader update, and `BookmarkRowViewModel` is `Equatable`, so
    /// an unchanged rebuild can be dropped rather than republished.
    private func rebuildRows() {
        let rebuilt = selection.map { bookmark in
            guard bookmark.isTripBookmark else {
                return BookmarkRowViewModel(stopBookmark: bookmark, loader: loader, application: application)
            }
            return BookmarkRowViewModel(
                bookmark: bookmark,
                arrivalDepartures: arrivalDepartures(for: bookmark),
                highlightedTripIDs: [],
                hasLoadedArrivalData: loader.hasFetchedData(forStopID: bookmark.stopID),
                savedArrivalsDate: loader.savedArrivalsDate(forStopID: bookmark.stopID),
                scheduledDepartures: TripBookmarkKey(bookmark: bookmark).map { loader.scheduledDepartures(for: $0, destinationStopID: bookmark.hasDestination ? bookmark.destinationStopID : nil) } ?? [],
                destinationLookup: destinationLookup(for: bookmark),
                serviceAlerts: application.alertsStore.alertIndex.alerts(for: bookmark)
            )
        }
        guard rebuilt != rows else { return }
        rows = rebuilt
    }

    private func arrivalDepartures(for bookmark: Bookmark) -> [ArrivalDeparture] {
        guard let key = TripBookmarkKey(bookmark: bookmark) else { return [] }
        return loader.dataForKey(key)
    }

    /// Resolves departures against `bookmark`'s destination; `nil` when it has none.
    private func destinationLookup(for bookmark: Bookmark) -> ((ArrivalDeparture) -> DestinationArrivalLookup)? {
        guard let destinationStopID = bookmark.destinationStopID, bookmark.hasDestination else { return nil }
        let loader: BookmarkDataLoader = self.loader
        return { loader.destinationArrival(for: $0, destinationStopID: destinationStopID) }
    }

    // MARK: - BookmarkDataDelegate

    func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader) {
        // Only during a batch: trip schedules land after theirs has ended, and
        // would otherwise mark the next batch, cancelled or empty, as delivering.
        if dataLoader.isLoading { batchDeliveredArrivals = true }
        rebuildRows()
    }

    /// Whether the batch in flight brought any arrivals. A cancelled or empty
    /// batch ends too, and has nothing to hand the widget or Live Activities.
    @ObservationIgnored private var batchDeliveredArrivals = false

    /// `bookmark`'s arrivals, or nil when this section hasn't loaded them: it
    /// only fetches the bookmarks it shows.
    func loadedArrivals(for bookmark: Bookmark) -> [ArrivalDeparture]? {
        guard loader.hasFetchedData(forStopID: bookmark.stopID) else { return nil }
        return arrivalDepartures(for: bookmark)
    }

    /// Backdates the staleness stamp when a batch finishes having failed, so an
    /// activation from `failedBatchRetryDelay` after the failure retries instead
    /// of being gated out. Clearing the stamp outright let every activation
    /// refetch at once, with no backoff while the server is failing. The delay
    /// counts from the failure, not from when the batch began, so a batch that
    /// times out still gets it.
    ///
    /// `loadIfNeeded()` stamps `lastFetchDate` *before* the batch resolves — it
    /// has to, or two activations in the same run loop would both fetch. That
    /// stamp is only meaningful if the batch succeeded: without this, a failed
    /// batch left the rows stuck in their "Loading…" state for the rest of the
    /// staleness window, and this sheet has neither the polling timer nor the
    /// pull-to-refresh that bail the Bookmarks tab out of the same situation.
    ///
    /// `lastFetchedRegionID` is deliberately left alone: `isStale` is enough to
    /// reopen the gate, and clearing the region too would make the next
    /// successful fetch look like a region change to any future caller.
    func dataLoader(_ dataLoader: BookmarkDataLoader, isLoadingChanged isLoading: Bool) {
        guard !isLoading else { return }
        defer { batchDeliveredArrivals = false }
        // A failed fetch brings no update of its own, and a stop bookmark's
        // card says when its fetch failed.
        rebuildRows()
        if batchDeliveredArrivals {
            // Once per batch that brought arrivals, rather than per stop fetched,
            // and even when another stop in it failed: the ones that loaded are
            // fresh. The panel has no Bookmarks tab to do either: fresh arrival
            // times for the widget (bookmark edits are `BookmarkWidgetRefresher`'s),
            // and running Live Activities, which after a relaunch otherwise get
            // no updates and never unregister when they end.
            BookmarkWidgetRefresher.reloadAllTimelines()
            BookmarkActions.updateRunningLiveActivities(application: application) { [weak self] bookmark in
                self?.loadedArrivals(for: bookmark)
            }
        }
        guard dataLoader.lastBatchHadError, let lastStaleAfter else { return }
        lastFetchDate = currentDate().addingTimeInterval(Self.failedBatchRetryDelay - lastStaleAfter)
    }
}

// MARK: - AgencyAlertsDelegate

extension HomeBookmarksSectionModel: AgencyAlertsDelegate {
    /// The store's alerts changed, so each card looks its alerts up again.
    func agencyAlertsUpdated() {
        rebuildRows()
    }
}
