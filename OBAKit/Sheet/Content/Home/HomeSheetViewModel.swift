//
//  HomeSheetViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import MapKit
import Observation
import OBAKitCore

// MARK: - HomeSheetViewModel

/// Owns the home sheet's reactive content state: the search bar's placeholder
/// and the preview sections.
///
/// Composes child section models rather than talking to the data sources
/// itself, so each section's rules stay separately readable and testable, and
/// each section of `HomeSheetView` redraws only for its own model.
@MainActor
@Observable
final class HomeSheetViewModel: NSObject, RegionsServiceDelegate {

    let alarms: HomeAlarmsSectionModel
    let alerts: HomeAlertsSectionModel
    let nearby: HomeNearbyStopsSectionModel
    /// What leaves from the stops `nearby` holds; see `HomeNearbyDepartures`.
    let nearbyDepartures: HomeNearbyDeparturesSectionModel
    let recent: HomeRecentStopsSectionModel
    let bookmarks: HomeBookmarksSectionModel

    /// Stored rather than computed so a region change repaints the search bar.
    /// The UIKit panel gets this from its own `RegionsServiceDelegate` callback
    /// (`MapFloatingPanelController.regionsService(_:updatedRegion:)`); a plain
    /// computed property would leave the placeholder naming the old region until
    /// something unrelated happened to invalidate the view.
    private(set) var searchPlaceholder: String

    /// Whether the trip planner is reachable from this region at all, which is
    /// what decides if the discovery tip pointing at the search bar has anything
    /// to introduce. Same gate the placeholder copy uses, stored for the same
    /// reason — a region change has to repaint it.
    private(set) var offersTripPlanning: Bool

    /// The Explore row's shortcuts; see `HomeExploreItem`.
    private(set) var exploreItems: [HomeExploreItem] = [] {
        didSet {
            let hasItems = !exploreItems.isEmpty
            if hasExploreItems != hasItems { hasExploreItems = hasItems }
        }
    }

    /// Whether Explore has a shortcut to offer; see `visibleSections`.
    private(set) var hasExploreItems = false

    /// Whether the sheet knows enough to say its sections are genuinely
    /// empty. False until the map's first camera settle.
    ///
    /// Recents and bookmarks are read from the store synchronously in the
    /// section models' initializers, so they're already accurate at first body
    /// evaluation. Nearby isn't: it's empty until the map settles. Without this
    /// gate, a cold open with nothing saved paints "Nothing Here Yet" for a frame
    /// or two before the nearby stops arrive and replace it.
    private(set) var hasLoadedInitialContent = false

    private let application: Application
    @ObservationIgnored private var layersCancellable: AnyCancellable?
    @ObservationIgnored private var contentTask: Task<Void, Never>?
    /// The bookmarks `nearbyDepartures` last left departures to.
    @ObservationIgnored private var bookmarkIDs: [UUID] = []

    init(application: Application, stopsObserver: MapStopsObserver) {
        self.application = application
        self.searchPlaceholder = SearchPlaceholder.text(for: application)
        self.offersTripPlanning = application.features.tripPlanning == .running
        self.alarms = HomeAlarmsSectionModel(application: application)
        self.alerts = HomeAlertsSectionModel(alertsStore: application.alertsStore)
        self.nearby = HomeNearbyStopsSectionModel(observer: stopsObserver)
        self.recent = HomeRecentStopsSectionModel(application: application)
        let bookmarks = HomeBookmarksSectionModel(application: application)
        self.bookmarks = bookmarks
        self.nearbyDepartures = HomeNearbyDeparturesSectionModel(application: application) { [weak bookmarks] in
            Set((bookmarks?.selection ?? []).compactMap(TripBookmarkKey.init(bookmark:)))
        }
        super.init()

        // `RegionsService` holds delegates weakly, so there's nothing to unregister.
        application.regionsService.addDelegate(self)

        // One snapshot of all three, applied together a turn after they change.
        contentTask = observeTracking(
            track: { [nearby, bookmarks] in
                (stops: nearby.stops, hasSettled: nearby.hasSettled, bookmarkIDs: bookmarks.rows.map(\.id))
            },
            apply: { [weak self] content in
                self?.apply(stops: content.stops, hasSettled: content.hasSettled, bookmarkIDs: content.bookmarkIDs)
            }
        )

        // The map's layers come and go with the region, and are switched from
        // the Map sheet as well as from Explore.
        layersCancellable = Publishers.Merge(
            NotificationCenter.default.publisher(for: .mapLayerAvailabilityDidChange),
            NotificationCenter.default.publisher(for: .mapLayerEnabledStateDidChange)
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.updateExploreItems() }

        updateExploreItems()
    }

    isolated deinit {
        contentTask?.cancel()
    }

    /// Gives the departures model the stops the nearby model picked, and leaves
    /// to the bookmark cards the departures they show.
    private func apply(stops: [Stop], hasSettled: Bool, bookmarkIDs: [UUID]) {
        nearbyDepartures.stops = stops
        // Every bookmark refresh lands here, and only a bookmark added, removed
        // or moved changes what Nearby leaves out.
        if bookmarkIDs != self.bookmarkIDs {
            self.bookmarkIDs = bookmarkIDs
            nearbyDepartures.rebuildRows()
        }
        // Last, so the empty state it allows never shows before the stops that
        // came with the settle. Taken from the nearby model, not the observer,
        // because that one says so only once it has those stops.
        if hasSettled, !hasLoadedInitialContent {
            hasLoadedInitialContent = true
        }
    }

    /// Called when the sheet's content appears. Idempotent: the sheet system
    /// tears content down and rebuilds it without the user navigating anywhere,
    /// so this can fire several times per visit. Every step here is a no-op when
    /// nothing changed: the store reads are cheap and their results are only
    /// stored when they differ, and the bookmark fetch is gated on staleness,
    /// region, and selection.
    func activate() {
        // An alarm's trip passes on the clock, with no notification to say so.
        alarms.reload()
        // The store's high-severity list is windowed on the clock (eight hours),
        // so an alert can age out between the store's own fetches.
        alerts.reload()
        recent.reload()
        bookmarks.loadIfNeeded()
        // A countdown moves without a fetch, so the rows are rebuilt each poll.
        nearbyDepartures.loadIfNeeded()
        nearbyDepartures.rebuildRows()
    }

    /// Sections that currently have something to show, in render order. Empty
    /// sections are dropped entirely — header included.
    ///
    /// Read from each model's `isEmpty` rather than its content: whatever reads
    /// this redraws when a property it's worked out from changes, and the
    /// content changes with every refresh.
    ///
    /// Explore's shortcuts to features don't make the sheet non-empty: alone,
    /// they would replace "Nothing Here Yet" with a row of buttons on a first
    /// launch. So Explore shows only beside another section. The Settings and
    /// More section isn't one of these: the sheet draws it after them always.
    var visibleSections: [HomeSheetSection] {
        var sections: [HomeSheetSection] = []
        if !alarms.isEmpty { sections.append(.alarms) }
        if !alerts.isEmpty { sections.append(.alerts) }
        if !bookmarks.isEmpty { sections.append(.bookmarks) }
        if !nearbyDepartures.isEmpty { sections.append(.nearby) }
        if !recent.isEmpty { sections.append(.recent) }
        if hasExploreItems && !sections.isEmpty {
            sections.append(.explore)
        }
        return sections
    }

    /// Whether the sheet says "Nothing Here Yet": no section, and not before
    /// the first settle (see `hasLoadedInitialContent`). Explore never shows
    /// alone.
    var showsEmptyState: Bool {
        hasLoadedInitialContent && visibleSections.isEmpty
    }

    // MARK: - Explore

    /// The map's bike and scooter layers that this region can show.
    private var rentalLayers: [MapLayer] {
        application.mapRegionManager.mapLayers.filter { $0.group == .otherModes && $0.availability != .unsupported }
    }

    /// Whether the bike and scooter layers are on, or `nil` in a region with
    /// none. On when any is: the tile then switches them all off.
    ///
    /// It reads the setting, so an `.unavailable` layer the rider switched on
    /// still counts, as its Map sheet switch still shows on. "On" can then show
    /// with nothing drawn, when the feed has failed or the map is zoomed out too
    /// far for rentals. Unlike the Map sheet's switches, the tile can also turn
    /// an unavailable layer on. That still does what the rider asked: the layer
    /// draws once its feed recovers or the map zooms in.
    private var rentalsEnabled: Bool? {
        let layers = rentalLayers
        guard !layers.isEmpty else { return nil }
        return layers.contains { application.mapRegionManager.isMapLayerEnabled(id: $0.id) }
    }

    private func updateExploreItems() {
        let items = HomeExploreItem.items(
            offersTripPlanning: offersTripPlanning,
            rentalsEnabled: rentalsEnabled
        )
        guard items != exploreItems else { return }
        exploreItems = items
    }

    /// Shows the map's bikes and scooters, or hides them if any are showing.
    /// The layers post their change, which is what redraws the tile.
    func toggleRentals() {
        let turnOn = rentalsEnabled == false
        for layer in rentalLayers {
            application.mapRegionManager.setMapLayerEnabled(turnOn, id: layer.id)
        }
        updateExploreItems()
    }

    /// The rider's location, for the Nearby rows' walk times.
    var currentLocation: CLLocation? {
        application.locationService.currentLocation
    }

    // MARK: - RegionsServiceDelegate

    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        alerts.reload()
        searchPlaceholder = SearchPlaceholder.text(for: application)
        offersTripPlanning = application.features.tripPlanning == .running
        updateExploreItems()
        // Which recents and bookmarks are "current" changed, and neither store
        // posts a notification for it.
        recent.reload()
        bookmarks.loadIfNeeded()
    }
}
