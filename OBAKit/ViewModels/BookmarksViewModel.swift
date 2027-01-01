//
//  BookmarksViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import CoreLocation
import Observation
import OBAKitCore

/// Screen model for the Bookmarks tab.
///
/// Owns the `BookmarkDataLoader`, builds the displayable section list
/// (`sections`), and tracks collapse state and highlight-on-change flags.
/// Observed by `BookmarksListView` (SwiftUI) and by the hosting
/// `BookmarksViewController` (`observeTracking` and `arrivalUpdates()`).
/// Contains no UIKit imports.
///
/// Subclasses NSObject to adopt the `BookmarkDataDelegate` protocol.
@MainActor
@Observable
final class BookmarksViewModel: NSObject, BookmarkDataDelegate {

    /// Title of the section for bookmarks that aren't in a group.
    static var ungroupedSectionTitle: String {
        OBALoc("bookmarks_controller.ungrouped_bookmarks_section.title", value: "Bookmarks", comment: "The title for the bookmarks controller section that shows bookmarks that aren't in a group.")
    }

    /// Header of the ungrouped bucket in the Bookmarks list when groups sit above
    /// it. Alone, the bucket has no header (a `nil` `BookmarkListSection.title`).
    static var otherSectionTitle: String {
        OBALoc("bookmarks_controller.other_bookmarks_section.title", value: "Other", comment: "Header of the Bookmarks list section holding bookmarks that aren't in a group, shown below the user's bookmark groups.")
    }

    // MARK: - Observed State

    /// Fires each time arrival data is refreshed, after `sections` has been
    /// rebuilt. Consumers listen to push updates into any running Live Activities.
    func arrivalUpdates() -> AsyncStream<Void> {
        didUpdateBroadcaster.stream()
    }
    @ObservationIgnored private let didUpdateBroadcaster = AsyncEventBroadcaster<Void>()

    /// Fires once for each completed refresh batch, even if another batch starts
    /// immediately before a consumer resumes.
    func batchCompletions() -> AsyncStream<Void> {
        batchCompletionBroadcaster.stream()
    }
    @ObservationIgnored private let batchCompletionBroadcaster = AsyncEventBroadcaster<Void>()

    /// The displayable section list, rebuilt by `rebuildSections()` whenever
    /// bookmarks, arrival data, sort preference, or the region change.
    private(set) var sections: [BookmarkListSection] = []

    /// IDs of sections the user has collapsed. Persisted under the same
    /// UserDefaults key (and encoding) the legacy `BookmarksViewController`
    /// used, so existing users' collapse state survives the rewrite.
    private(set) var collapsedSectionIDs: Set<String>

    /// Empty-state content, consulted by the view only when `sections` is
    /// empty — which is why there's no bookmark-count check here: bookmarks
    /// that exist only in *other* regions still deserve the empty state, not a
    /// blank list. The migration variant takes priority so users of the old
    /// app generation know where their bookmarks went.
    var emptyState: (title: String, body: String) {
        if application.hasDataToMigrate {
            return (Strings.emptyBookmarkTitle, Strings.emptyBookmarkBodyWithPendingMigration)
        }
        return (Strings.emptyBookmarkTitle, Strings.emptyBookmarkBody)
    }

    /// `true` while the data loader has any per-bookmark fetch in flight.
    /// Drives spinner UI in consumers; transitions are reported by the loader
    /// once per batch boundary (not once per individual fetch).
    private(set) var isLoading: Bool = false

    /// `true` when the user has chosen to sort bookmarks by group (vs. by distance).
    var sortByGroup: Bool

    /// Whether the most-recently-completed refresh batch had any failed fetch.
    /// Read directly when a batch finishes to pick success vs. failure haptic feedback.
    @ObservationIgnored private(set) var lastRefreshHadError: Bool = false

    // MARK: - Private

    @ObservationIgnored private let application: Application
    @ObservationIgnored private var dataLoader: BookmarkDataLoader!

    /// Between `start()` and `deactivate()`.
    @ObservationIgnored private var isOnScreen = false

    private enum UserDefaultsKey: String {
        case sortByGroup = "OBABookmarksController_SortBookmarksByGroup"
        /// Same key (and `Set<String>` JSON encoding) as the legacy controller's
        /// `collapsedSections` property — do not rename.
        case collapsedSections = "collapsedBookmarkSections"
    }

    // MARK: - Init

    /// - Parameter clock: Times the refreshes of the saved routes' departures.
    init(application: Application, clock: any Clock<Duration> = ContinuousClock()) {
        self.application = application
        application.userDefaults.register(defaults: [UserDefaultsKey.sortByGroup.rawValue: true])
        self.sortByGroup = application.userDefaults.bool(forKey: UserDefaultsKey.sortByGroup.rawValue)
        let decodedCollapsedSections = (try? application.userDefaults.decodeUserDefaultsObjects(
            type: Set<String>.self,
            key: UserDefaultsKey.collapsedSections.rawValue)) ?? nil
        self.collapsedSectionIDs = decodedCollapsedSections ?? []
        super.init()
        self.dataLoader = BookmarkDataLoader(application: application, delegate: self, savedArrivals: application.savedArrivals)
        self.savedRouteDepartures = SavedRouteDepartures(application: application, bookmarkLoader: dataLoader, clock: clock)
        // Distance sorting needs the user's location, which often arrives after
        // `start()` — especially on cold launch, and possibly after every
        // fetch has landed — so without this the group-sort fallback could
        // persist until the next refresh.
        application.locationService.addDelegate(self)
        // The store holds its delegates weakly, so nothing needs removing.
        application.alertsStore.addDelegate(self)

        // Rebuild sections when bookmarks or groups change (e.g. Pin/Unpin,
        // edit, or mutations from another surface). Scoped to this
        // application's own store so concurrently-running test stores cannot
        // drive this view model.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(bookmarksDidChange),
            name: .bookmarksDidChange,
            object: application.userDataStore
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(bookmarksDidChange),
            name: .bookmarkGroupsDidChange,
            object: application.userDataStore
        )
    }

    isolated deinit {
        NotificationCenter.default.removeObserver(self)
        application.locationService.removeDelegate(self)
        dataLoader?.cancelUpdates()
        savedRouteDepartures?.stop()
        didUpdateBroadcaster.finish()
        batchCompletionBroadcaster.finish()
    }

    // MARK: - Lifecycle

    /// Call from `viewWillAppear` / `.task`. Rebuilds the section list
    /// immediately (arrival data arrives asynchronously) and starts the
    /// 30-second refresh cycle.
    func start() {
        isOnScreen = true
        rebuildSections()
        dataLoader.loadData()
        updateSavedRoutePolling()
    }

    /// Call from `viewWillDisappear` / `.onDisappear`.
    func deactivate() {
        isOnScreen = false
        dataLoader.cancelUpdates()
        updateSavedRoutePolling()
    }

    // MARK: - Refresh

    func refresh() {
        dataLoader.loadData()
    }

    /// Drives `.refreshable`: kicks off a refresh batch and suspends until
    /// *that batch* drains (or is retired by `deactivate()`). The loader scopes
    /// the await to the batch this call started, so a previously in-flight
    /// auto-refresh batch completing first can't end the pull early.
    ///
    /// Waits for the saved routes' departures as well.
    func refreshAndWait() async {
        async let savedRoutes: Void = savedRouteDepartures.refreshAndWait()
        await dataLoader.loadDataAndWait()
        await savedRoutes
        if savedRouteDepartures.lastRefreshFailed {
            lastRefreshHadError = true
        }
    }

    // MARK: - Sort

    func updateSortType(byGroup: Bool) {
        sortByGroup = byGroup
        application.userDefaults.setValue(byGroup, forKey: UserDefaultsKey.sortByGroup.rawValue)
        rebuildSections()
    }

    // MARK: - Saved Routes

    /// The routes listed below `sections`. They aren't one of those: a saved
    /// route is in no group and has no stop of its own to sort by distance.
    var savedRoutes: SavedRoutesModel { application.savedRoutes }

    /// Their next departures. Apart from `sections`, so that loading one doesn't
    /// redraw the other.
    @ObservationIgnored private(set) var savedRouteDepartures: SavedRouteDepartures!

    /// They load only while the rider can see them.
    private func updateSavedRoutePolling() {
        if isOnScreen, !isCollapsed(sectionID: Self.savedRoutesSectionID) {
            savedRouteDepartures.start()
        } else {
            savedRouteDepartures.stop()
        }
    }

    /// Persisted in `collapsedSectionIDs` when the rider collapses the Routes
    /// section, so don't rename it.
    static let savedRoutesSectionID = "saved_routes"

    // MARK: - Section Collapse

    /// Whether `section`'s rows are hidden. A section without a header can't be
    /// expanded again, so collapse state persisted while it had one is ignored.
    func isCollapsed(_ section: BookmarkListSection) -> Bool {
        section.title != nil && isCollapsed(sectionID: section.id)
    }

    /// The same for a section that always has a header.
    func isCollapsed(sectionID: String) -> Bool {
        collapsedSectionIDs.contains(sectionID)
    }

    func toggleSectionCollapsed(_ sectionID: String) {
        if collapsedSectionIDs.contains(sectionID) {
            collapsedSectionIDs.remove(sectionID)
        } else {
            collapsedSectionIDs.insert(sectionID)
        }
        updateSavedRoutePolling()

        do {
            try application.userDefaults.encodeUserDefaultsObjects(collapsedSectionIDs, key: UserDefaultsKey.collapsedSections.rawValue)
        } catch let error {
            Logger.error("Unable to encode collapsedSectionIDs: \(error)")
        }
    }

    // MARK: - Data Access

    /// Returns arrival/departure data for the given bookmark's trip key.
    func arrivalDepartures(for bookmark: Bookmark) -> [ArrivalDeparture] {
        guard let key = TripBookmarkKey(bookmark: bookmark) else { return [] }
        return dataLoader.dataForKey(key)
    }

    // MARK: - Bookmark Management

    func deleteBookmark(_ bookmark: Bookmark) {
        // No explicit `rebuildSections()`: `userDataStore.delete(bookmark:)`
        // posts `.bookmarksDidChange`, which this view model observes.
        application.userDataStore.delete(bookmark: bookmark)
    }

    /// `.bookmarksDidChange` / `.bookmarkGroupsDidChange` may be posted off
    /// the main actor, so hop when needed; run synchronously when already on
    /// the main thread so UI actions (such as Pin/Unpin) update `sections`
    /// immediately without a stale frame.
    @objc
    private nonisolated func bookmarksDidChange() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                rebuildSections()
            }
        } else {
            Task { @MainActor [weak self] in
                self?.rebuildSections()
            }
        }
    }

    // MARK: - Section Building

    /// Rebuilds `sections` from the data store and the loader's current
    /// arrival data. Also the only place `shouldHighlight(arrivalDeparture:)`
    /// may run — it mutates the last-seen-minutes table, so calling it from a
    /// view body or computed property would corrupt highlight tracking.
    func rebuildSections() {
        // sectionsSortedByDistance() falls back to group sorting when no
        // location is available.
        let newSections = sortByGroup ? sectionsSortedByGroup() : sectionsSortedByDistance()

        // The loader reports once per bookmark fetch; skip the publish (and
        // the SwiftUI diff it triggers) when nothing visible changed.
        if newSections != sections {
            sections = newSections
        }
    }

    private func sectionsSortedByGroup() -> [BookmarkListSection] {
        var sections = application.userDataStore.bookmarkGroups.compactMap { group in
            buildSection(bookmarks: application.userDataStore.bookmarksInGroup(group), id: group.id.uuidString, title: group.name)
        }

        // Ungrouped bookmarks go last. Below groups they're "Other"; alone, the
        // section has no header — "Bookmarks" would repeat the sheet's title.
        if let ungrouped = buildSection(
            bookmarks: application.userDataStore.bookmarksInGroup(nil),
            id: "unknown_group",
            title: sections.isEmpty ? nil : Self.otherSectionTitle
        ) {
            sections.append(ungrouped)
        }

        return sections
    }

    /// Builds a single section containing all bookmarks in the current region,
    /// sorted by distance from the user's current location.
    private func sectionsSortedByDistance() -> [BookmarkListSection] {
        guard let currentLocation = application.locationService.currentLocation else {
            return sectionsSortedByGroup()
        }

        // Compute each distance once rather than inside the sort comparator.
        let bookmarks = application.userDataStore.bookmarks
            .map { ($0, $0.stop.location.distance(from: currentLocation)) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)

        return [buildSection(
            bookmarks: bookmarks,
            id: "distance_sorted_group",
            title: OBALoc("bookmarks_controller.sorted_by_distance_header", value: "Sorted by Distance", comment: "The table section header on the bookmarks controller for when bookmarks are sorted by distance.")
        )].compactMap { $0 }
    }

    private func buildSection(bookmarks: [Bookmark], id: String, title: String?) -> BookmarkListSection? {
        let currentRegionID = application.regionsService.currentRegion?.id
        let activeBookmarks = bookmarks.filter { $0.regionIdentifier == currentRegionID }

        guard !activeBookmarks.isEmpty else { return nil }

        return BookmarkListSection(id: id, title: title, rows: activeBookmarks.map { buildRow($0) })
    }

    private func buildRow(_ bookmark: Bookmark) -> BookmarkRowViewModel {
        guard bookmark.isTripBookmark else {
            return BookmarkRowViewModel(stopBookmark: bookmark, loader: dataLoader, application: application)
        }

        let arrDeps = arrivalDepartures(for: bookmark)
        var highlighted = Set<TripIdentifier>()
        for arrDep in arrDeps where shouldHighlight(arrivalDeparture: arrDep) {
            highlighted.insert(arrDep.tripID)
        }

        return BookmarkRowViewModel(
            bookmark: bookmark,
            arrivalDepartures: arrDeps,
            highlightedTripIDs: highlighted,
            hasLoadedArrivalData: dataLoader.hasFetchedData(forStopID: bookmark.stopID),
            savedArrivalsDate: dataLoader.savedArrivalsDate(forStopID: bookmark.stopID),
            scheduledDepartures: TripBookmarkKey(bookmark: bookmark).map { dataLoader.scheduledDepartures(for: $0, destinationStopID: bookmark.hasDestination ? bookmark.destinationStopID : nil) } ?? [],
            destinationLookup: destinationLookup(for: bookmark),
            serviceAlerts: application.alertsStore.alertIndex.alerts(for: bookmark)
        )
    }

    /// Resolves departures against `bookmark`'s destination; `nil` when it has none.
    private func destinationLookup(for bookmark: Bookmark) -> ((ArrivalDeparture) -> DestinationArrivalLookup)? {
        guard let destinationStopID = bookmark.destinationStopID, bookmark.hasDestination else { return nil }
        let dataLoader: BookmarkDataLoader = self.dataLoader
        return { dataLoader.destinationArrival(for: $0, destinationStopID: destinationStopID) }
    }

    // MARK: - Arrival departure highlight updates

    @ObservationIgnored private var arrivalDepartureTimes = ArrivalDepartureTimes()

    /// Used to determine if a departure's badge should 'flash' when next rendered,
    /// indicating the departure time for the `ArrivalDeparture` object has changed.
    ///
    /// Stateful: records the latest minutes for future comparison, so it must run
    /// exactly once per departure per `rebuildSections()` pass.
    ///
    /// - Parameter arrivalDeparture: The ArrivalDeparture object
    /// - Returns: Whether or not to highlight the ArrivalDeparture in its row.
    private func shouldHighlight(arrivalDeparture: ArrivalDeparture) -> Bool {
        var highlight = false
        if let lastMinutes = arrivalDepartureTimes[arrivalDeparture.tripID] {
            highlight = lastMinutes != arrivalDeparture.arrivalDepartureMinutes
        }

        arrivalDepartureTimes[arrivalDeparture.tripID] = arrivalDeparture.arrivalDepartureMinutes

        return highlight
    }

    // MARK: - BookmarkDataDelegate

    nonisolated func dataLoaderDidUpdate(_ dataLoader: BookmarkDataLoader) {
        // BookmarkDataLoader calls this from its `@MainActor`
        // `settle(_:stopID:slots:batchID:)`, so we're already on the main actor.
        // `assumeIsolated` confirms that without the round-trip Task hop. Traps
        // loudly if the loader's contract ever changes.
        MainActor.assumeIsolated {
            rebuildSections()
            savedRouteDepartures.takeBookmarkDepartures()
            didUpdateBroadcaster.send(())
        }
    }

    nonisolated func dataLoader(_ dataLoader: BookmarkDataLoader, isLoadingChanged isLoading: Bool) {
        MainActor.assumeIsolated {
            // Capture the batch's error state before flipping `isLoading`, so observers
            // of `isLoading` read an up-to-date `lastRefreshHadError` when notified.
            if !isLoading {
                self.lastRefreshHadError = dataLoader.lastBatchHadError
                refreshStopBookmarkRows()
                savedRouteDepartures.takeBookmarkDepartures()
                batchCompletionBroadcaster.send(())
            }
            self.isLoading = isLoading
        }
    }

    /// A failed fetch brings no update of its own, and a stop bookmark's row
    /// says when its fetch failed. Only those rows are rebuilt: a full
    /// rebuild in the same turn as the last update would clear the trip
    /// bookmarks' highlights before the cards could flash them.
    private func refreshStopBookmarkRows() {
        refreshRows { $0 }
    }

    /// Rebuilds the stop bookmarks' rows, and passes each trip bookmark's row
    /// through `tripRow`.
    private func refreshRows(tripRow: (BookmarkRowViewModel) -> BookmarkRowViewModel) {
        let refreshed = sections.map { section in
            BookmarkListSection(id: section.id, title: section.title, rows: section.rows.map { row in
                row.isTripBookmark ? tripRow(row) : BookmarkRowViewModel(stopBookmark: row.bookmark, loader: dataLoader, application: application)
            })
        }
        if refreshed != sections {
            sections = refreshed
        }
    }
}

// MARK: - AgencyAlertsDelegate

extension BookmarksViewModel: AgencyAlertsDelegate {
    /// The store's alerts changed: each row looks its alerts up again, and
    /// nothing else about a trip bookmark's row is rebuilt, which would clear
    /// the departures it is about to flash.
    func agencyAlertsUpdated() {
        let index = application.alertsStore.alertIndex
        refreshRows { $0.replacingServiceAlerts(index.alerts(for: $0.bookmark)) }
    }
}

// MARK: - LocationServiceDelegate

extension BookmarksViewModel: LocationServiceDelegate {
    /// Re-sorts when the user's location arrives or changes; the rebuild is
    /// equality-gated, so group-sorted users pay nothing for this.
    nonisolated func locationService(_ service: LocationService, locationChanged location: CLLocation) {
        // CLLocationManager delivers delegate callbacks on the thread its
        // manager was created on — the main thread here (see LocationService).
        MainActor.assumeIsolated {
            rebuildSections()
            savedRouteDepartures.locationChanged()
        }
    }

    /// Without permission the saved routes' times go: they'd be for wherever the
    /// rider last was.
    nonisolated func locationService(_ service: LocationService, authorizationStatusChanged status: CLAuthorizationStatus) {
        MainActor.assumeIsolated {
            savedRouteDepartures.locationChanged()
        }
    }
}
