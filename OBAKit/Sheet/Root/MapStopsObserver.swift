//
//  MapStopsObserver.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import Foundation
import MapKit
import OBAKitCore
import Observation

/// Bridges `MapRegionManager`'s `stopsUpdated` callback to observable arrays
/// a SwiftUI `Map` can render (stops + bookmarks).
///
/// The rendered set **accumulates** across settles (like the UIKit map, until
/// zoom-out) so panning back is instant, bounded by a distance band around the
/// last viewport plus a count cap. Deliberately separate from
/// `mapRegionManager.stops`, which holds only the latest region.
@MainActor
@Observable
final class MapStopsObserver: NSObject, MapRegionDelegate, RegionsServiceDelegate {

    /// A stop with its precomputed labels, so the `Map` builder needn't filter or
    /// format per body eval. `body` re-runs on any state change — including the
    /// continuous `sheetHeight` updates while the sheet is dragged — so
    /// formatting here rather than in the annotation builder keeps hundreds of
    /// localized-string lookups off every frame.
    struct RenderStop: Identifiable {
        let stop: Stop
        /// The route pill under the pin, or `nil` when the stop has no route names.
        let routeLabel: MapRouteLabel?
        let accessibilityLabel: String
        var id: StopID { stop.id }
    }

    /// The accumulated, pruned, id-sorted render set the `Map` draws.
    private(set) var stops: [Stop] = [] {
        didSet { rebuildRenderStops() }
    }

    /// Non-bookmarked, labeled stops, rebuilt only on stop/bookmark changes.
    private(set) var renderStops: [RenderStop] = []

    /// Bookmarks for the current region, deduped by stop (last wins). Decoded
    /// once here rather than per-pin in the annotation builder.
    private(set) var bookmarks: [Bookmark] = []

    /// IDs of bookmarked stops, so regular stop pins can exclude them.
    private(set) var bookmarkedStopIDs: Set<StopID> = []

    /// Moves each time `renderStops` is rebuilt: when stops arrive or leave, a
    /// stop's routes change, or the bookmarks change. The panel lays stop labels
    /// out again on it, rather than comparing those arrays on every body pass.
    private(set) var renderVersion = 0

    /// Evict pins beyond this multiple of the viewport span.
    private let pruneSpanFactor: Double

    /// Hard cap on rendered non-bookmarked pins (frame-rate backstop for dense metros).
    ///
    /// Deliberately separate from `StopsMapLayer.densityBudget` (250), which
    /// `MapAnnotationAdapter` enforces on the UIKit map surface via
    /// `StopAnnotationSync`. The SwiftUI panel accumulates across settles, so it
    /// keeps a wider cap (400). Retune them together if the two surfaces should
    /// ever agree on density.
    private let renderCap: Int

    /// Spatial index over accumulated stops for fast viewport culling and priority capping.
    private let stopIndex = SpatialStopIndex()

    /// Last settled viewport, the prune reference. Nil = no prune (set grows).
    @ObservationIgnored private var viewport: MKCoordinateRegion?

    /// Center of the last settled viewport, published so the home sheet's
    /// nearby section can order stops by it. Nil until the first settle, and
    /// cleared on `reset()` so a stale center never outlives its render set.
    private(set) var viewportCenter: CLLocationCoordinate2D?

    /// `viewportCenter`, for a view that uses it once: reading this in a body
    /// doesn't have the view follow the camera.
    var unobservedViewportCenter: CLLocationCoordinate2D? { viewport?.center }

    /// True once the map has reported a settled camera, through *either* branch
    /// of `MapPanelRootView.onMapCameraChange` — a zoomed-in settle or a
    /// zoomed-out `reset()`. Latched, so it survives the reset that a zoom-out
    /// performs.
    ///
    /// The home sheet reads it to hold its empty state back until "there's
    /// nothing nearby" is a fact rather than the pre-first-settle default. Both
    /// branches count: a map parked at region-level zoom never settles into
    /// `updateViewport(_:)`, and that's exactly a case where the empty state is
    /// the correct thing to show.
    private(set) var hasSettledOnce = false

    private let application: Application
    @ObservationIgnored private var bookmarksChangeTask: Task<Void, Never>?

    init(
        application: Application,
        pruneSpanFactor: Double = 4.0,
        renderCap: Int = 400,
        notificationCenter: NotificationCenter = .default
    ) {
        self.application = application
        self.pruneSpanFactor = pruneSpanFactor
        self.renderCap = renderCap
        // Creating the sequence registers with NotificationCenter synchronously;
        // only iteration is deferred to the owned task below.
        let bookmarkChanges = notificationCenter.notifications(named: .bookmarksDidChange)
        super.init()

        // Seed the accumulator (and published set) so a re-created observer
        // isn't empty. Bookmarks load first: `stops`' `didSet` formats the whole
        // render set, and doing that before `bookmarkedStopIDs` is populated
        // would format once against an empty exclusion set and again right
        // after.
        reloadBookmarks()
        stopIndex.replaceAll(with: application.mapRegionManager.stops)
        stops = orderedStops()
        application.mapRegionManager.addDelegate(self)

        // Re-decode on bookmark changes so a visible pin restyles. The task owns
        // the bounded AsyncSequence subscription and is cancelled in deinit or
        // `stopObserving()`.
        bookmarksChangeTask = Task { [weak self] in
            for await _ in bookmarkChanges {
                guard !Task.isCancelled, let self else { return }
                self.reloadBookmarks()
            }
        }
        // A region switch changes which bookmarks are "current", but doesn't
        // repost `.bookmarksDidChange` — observe the region directly so the pins
        // don't stay filtered to the old region until an unrelated bookmark
        // edit. The delegate table is weak; `stopObserving()` removes it early when the
        // observer outlives its panel.
        application.regionsService.addDelegate(self)
    }

    deinit {
        bookmarksChangeTask?.cancel()
    }

    /// Clears the render set and prune reference on zoom-out. Bookmarks stay
    /// (like the UIKit map, at every zoom level).
    func reset() {
        stopIndex.removeAll()
        viewport = nil
        if !hasSettledOnce {
            hasSettledOnce = true
        }
        // Guarded for the same reason `updateViewport(_:)` hand-rolls its
        // comparison: `CLLocationCoordinate2D` isn't `Equatable`, so a
        // nil-over-nil write would still notify. `MapPanelRootView` calls
        // `reset()` on *every* settle while zoomed out, not just on the zoom-out
        // transition, so an unguarded clear would have the nearby section sort
        // its stops again on each pan.
        if viewportCenter != nil {
            viewportCenter = nil
        }
        guard !stops.isEmpty else { return }
        stops = []
    }

    /// Records the settled viewport and prunes against it. Pruning here (not
    /// only in `stopsUpdated`) bounds the set even on settles that load no
    /// stops. Loop-safe: a re-fired same-region settle changes nothing — neither
    /// `stops` nor `viewportCenter` is republished, so observers aren't invalidated.
    func updateViewport(_ region: MKCoordinateRegion) {
        viewport = region
        if !hasSettledOnce {
            hasSettledOnce = true
        }
        // `CLLocationCoordinate2D` isn't `Equatable`, so a same-value write would
        // still notify. Comparing by hand is what keeps a re-fired settle from a
        // full re-sort of the nearby section for no change.
        if viewportCenter?.latitude != region.center.latitude
            || viewportCenter?.longitude != region.center.longitude {
            viewportCenter = region.center
        }
        if pruneAccumulated() {
            publish()
        }
    }

    // MARK: - Teardown

    /// Unhooks the observer from the shared services it registered with and
    /// cancels its bookmark task.
    ///
    /// The delegate tables are weak, but the observer can outlive its panel (see
    /// `MapPanelRootController`'s `deinit`), which calls this so a leftover observer no longer
    /// reacts to map, region or bookmark changes.
    func stopObserving() {
        application.mapRegionManager.removeDelegate(self)
        application.regionsService.removeDelegate(self)
        bookmarksChangeTask?.cancel()
        bookmarksChangeTask = nil
    }

    // MARK: - RegionsServiceDelegate

    // `@objc` so Obj-C runtime discovery of this optional-protocol method is explicit.
    @objc
    func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        reloadBookmarks()
        regionChanged.send(region)
    }

    /// Fires when the rider changes region, from More > Region, an
    /// `add-region` link or automatic selection. An event, not state: a new
    /// subscriber gets no replay. `MapPanelRootView` moves the map on it: the
    /// UIKit map has `MapRegionManager` move its `MKMapView`, which the panel
    /// never shows.
    let regionChanged = PassthroughSubject<Region, Never>()

    private func reloadBookmarks() {
        let regionBookmarks = application.userDataStore.findBookmarks(in: application.currentRegion)
        let bookmarksByStopID = regionBookmarks.dedupedByStopID()

        bookmarkedStopIDs = Set(bookmarksByStopID.keys)
        // Keep the store's ordering (deduped to each stop's winning bookmark)
        // so republished arrays are deterministic across reloads.
        bookmarks = regionBookmarks.filter { bookmarksByStopID[$0.stopID] === $0 }
        if pruneAccumulated() {
            publish()
        } else {
            rebuildRenderStops()
        }
    }

    // MARK: - MapRegionDelegate

    // `@objc` so Obj-C runtime discovery of this optional-protocol method is explicit.
    @objc
    func mapRegionManager(_ manager: MapRegionManager, stopsUpdated stops: [Stop]) {
        // Add new stops and replace changed ones, but keep the instance for
        // unchanged stops so `ForEach` leaves those pins untouched.
        var mutated = stopIndex.upsert(stops)
        if pruneAccumulated() {
            mutated = true
        }
        if mutated {
            publish()
        }
    }

    // MARK: - Prune / publish

    /// Evicts stops outside the viewport band and caps non-bookmarked stops to
    /// `renderCap` using `SpatialStopIndex` (visibility-first: in-viewport
    /// stops ahead of band-only stops, then high-frequency > nearest center).
    /// Bookmarked stops in the band are kept without consuming `renderCap`
    /// slots because `renderStops` excludes them (they draw as bookmark pins).
    /// Returns `true` if anything was removed. Early-returns cheaply when
    /// nothing is out of bounds or over cap.
    @discardableResult
    private func pruneAccumulated() -> Bool {
        guard let viewport else { return false }

        let inBand = stopIndex.stops(in: viewport, spanFactor: pruneSpanFactor)
        var bookmarkedInBand: [Stop] = []
        var nonBookmarkedInBand: [Stop] = []
        nonBookmarkedInBand.reserveCapacity(inBand.count)

        for stop in inBand {
            if bookmarkedStopIDs.contains(stop.id) {
                bookmarkedInBand.append(stop)
            } else {
                nonBookmarkedInBand.append(stop)
            }
        }

        guard inBand.count != stopIndex.count || nonBookmarkedInBand.count > renderCap else {
            return false
        }

        let keptNonBookmarked: [Stop]
        if nonBookmarkedInBand.count > renderCap {
            keptNonBookmarked = SpatialStopIndex.prioritize(
                nonBookmarkedInBand,
                center: viewport.center,
                visibleViewport: pruneSpanFactor > 1.0 ? viewport : nil,
                bookmarkedStopIDs: [],
                limit: renderCap
            )
        } else {
            keptNonBookmarked = nonBookmarkedInBand
        }

        stopIndex.replaceAll(with: bookmarkedInBand + keptNonBookmarked)
        return true
    }

    private func orderedStops() -> [Stop] {
        stopIndex.allStops.sorted { $0.id < $1.id }
    }

    /// Rebuilds `renderStops` so the filter, route label, and accessibility-label
    /// formatting run once per change, not per body eval.
    private func rebuildRenderStops() {
        renderVersion &+= 1
        renderStops = stops
            .filter { !bookmarkedStopIDs.contains($0.id) }
            .map {
                RenderStop(
                    stop: $0,
                    routeLabel: Formatters.mapRouteLabel($0.routes),
                    accessibilityLabel: Formatters.formattedAccessibilityLabel(stop: $0)
                )
            }
    }

    /// Republishes the render set. Only called after a real mutation, so a
    /// re-fired settle never republishes (avoids the body-eval loop).
    private func publish() {
        stops = orderedStops()
    }
}
