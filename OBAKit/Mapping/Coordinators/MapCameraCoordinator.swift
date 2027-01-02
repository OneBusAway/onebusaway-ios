//
//  MapCameraCoordinator.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import MapKit
import OBAKitCore

/// Coordinates camera state, persisted map display preferences, zoom gates,
/// region annotations, and viewport-driven stop loading/caching.
@MainActor
final class MapCameraCoordinator {

    static let defaultLoadDataRegionFudgeFactor: Double = 1.1
    static let voiceOverLoadDataRegionFudgeFactor: Double = 1.5
    static let expandedSearchFudgeFactor: Double = 3.0

    static let mapViewShowsStopAnnotationLabelsDefaultsKey = "mapRegionManager.mapViewShowsStopAnnotationLabels"
    static let mapViewShowsPointsOfInterestKey = "mapRegionManager.mapViewShowsPointsOfInterest"
    private let lastVisibleMapRectKey = "mapRegionManager.lastVisibleMapRect"
    private let mapViewMapTypeKey = "mapRegionManager.selectedMapType"

    /// Above this visible-map-rect height (in map points), the map is considered
    /// too zoomed-out to load or display stops.
    static let requiredHeightToShowStops = 40000.0

    /// How long a camera settle is coalesced before stops are fetched. Shared by
    /// the UIKit `regionChangeRequestTimer` and the SwiftUI `scheduleStopsRequest`
    /// debounce so retuning one surface can't silently leave the other behind.
    static let stopsRequestDebounceInterval: TimeInterval = 0.25

    /// Above this visible-map-rect height (map points), stop pins are too
    /// zoomed-out for their under-pin label.
    static let requiredHeightToShowExtraStopData = 5000.0

    /// The most stops one cached read returns, nearest the centre first.
    static let cachedStopReadLimit = 400

    private let application: Application
    private weak var mapView: MKMapView?

    var preferredLoadDataRegionFudgeFactor: Double = defaultLoadDataRegionFudgeFactor
    private(set) var currentVisibleMapRect: MKMapRect = .world

    private var regionChangeRequestTimer: Timer?

    /// In-flight stop fetch started by `requestDataForMapRegion()`.
    private var uiKitStopsRequestTask: Task<Void, Never>?

    /// Monotonic token used to discard stale or cancelled `requestStops(in:)` results.
    private var stopsRequestGeneration: UInt64 = 0

    /// Debounced request task for SwiftUI hosts driving `scheduleStopsRequest(in:)`.
    private(set) var pendingStopsRequestTask: Task<Void, Never>?

    private var isHidingRegions: Bool?

    // MARK: - Collaborator Callbacks

    var onHeadingVisibilityChanged: (Bool) -> Void = { _ in }
    var onPointsOfInterestVisibilityChanged: (Bool) -> Void = { _ in }
    var onZoomInStatusChanged: (Bool) -> Void = { _ in }
    var onStopsLoadedForUIKit: ([Stop]) -> Void = { _ in }
    var onStopsPublishedForSwiftUI: ([Stop]) -> Void = { _ in }
    var onDataLoadingStarted: () -> Void = {}
    var onDataLoadingFinished: () -> Void = {}
    var onViewportSettled: (MKMapRect) -> Void = { _ in }
    var onForwardLayersViewport: (MKMapRect) -> Void = { _ in }
    var onRefreshBookmarkLabels: () -> Void = {}
    var onRefreshStopAnnotationsForViewport: () -> Void = {}
    var onRemoveStopAnnotationsPreservingSelection: () -> Void = {}
    var onNotifyStopMarkersChanged: () -> Void = {}
    var onRefreshVisibleStopLabels: (Bool) -> Void = { _ in }
    var searchOverridesStopLoading: () -> Bool = { false }
    var isStopsLayerEnabled: () -> Bool = { true }

    // MARK: - Init & Teardown

    init(application: Application, mapView: MKMapView) {
        self.application = application
        self.mapView = mapView

        application.userDefaults.register(defaults: [
            mapViewMapTypeKey: MKMapType.mutedStandard.rawValue,
            Self.mapViewShowsStopAnnotationLabelsDefaultsKey: true,
            Self.mapViewShowsPointsOfInterestKey: true,
        ])
    }

    isolated deinit {
        tearDown()
    }

    func tearDown() {
        cancelUIKitStopsRequest()
        cancelScheduledStopsRequest()
    }

    /// Applies initial persisted display settings and POI visibility to `mapView`.
    func applyInitialConfiguration(to mapView: MKMapView, isLocationUseAuthorized: Bool) {
        mapView.showsUserLocation = isLocationUseAuthorized
        mapView.showsScale = mapViewShowsScale
        mapView.showsTraffic = mapViewShowsTraffic
        mapView.mapType = userSelectedMapType
        currentVisibleMapRect = mapView.visibleMapRect
        applyPointsOfInterestVisibility()
    }

    // MARK: - Display Settings

    private var displaySettings: MapDisplaySettings {
        MapDisplaySettings(userDefaults: application.userDefaults)
    }

    var mapViewShowsTraffic: Bool {
        get {
            MapDisplaySettings.effectiveShowsTraffic(displaySettings.showsTraffic)
        }
        set {
            displaySettings.showsTraffic = newValue
            mapView?.showsTraffic = newValue
        }
    }

    var mapViewShowsScale: Bool {
        get { displaySettings.showsScale }
        set {
            displaySettings.showsScale = newValue
            mapView?.showsScale = newValue
        }
    }

    var mapViewShowsHeading: Bool {
        get { displaySettings.showsHeading }
        set {
            displaySettings.showsHeading = newValue
            onHeadingVisibilityChanged(newValue)
        }
    }

    var mapViewShowsPointsOfInterest: Bool {
        get { application.userDefaults.bool(forKey: Self.mapViewShowsPointsOfInterestKey) }
        set {
            guard mapViewShowsPointsOfInterest != newValue else { return }
            application.userDefaults.set(newValue, forKey: Self.mapViewShowsPointsOfInterestKey)
            onPointsOfInterestVisibilityChanged(newValue)
            applyPointsOfInterestVisibility()
            NotificationCenter.default.post(name: .mapPointsOfInterestVisibilityDidChange, object: nil)
        }
    }

    func applyPointsOfInterestVisibility() {
        guard let mapView else { return }
        if mapViewShowsPointsOfInterest {
            mapView.pointOfInterestFilter = .includingAll
            mapView.selectableMapFeatures = [.physicalFeatures, .pointsOfInterest]
        } else {
            mapView.pointOfInterestFilter = .excludingAll
            mapView.selectableMapFeatures = [.physicalFeatures]
        }
    }

    var lastVisibleMapRect: MKMapRect? {
        get {
            let regionFallback = LaunchMapCamera.validServiceRect(for: application.regionsService.currentRegion)

            guard let rawValue = application.userDefaults.value(forKey: lastVisibleMapRectKey) as? Data else {
                return regionFallback
            }

            do {
                let decoded = try PropertyListDecoder().decode(MKMapRect.self, from: rawValue)
                if let validRect = LaunchMapCamera.validMapRect(decoded) {
                    return validRect
                }
            } catch let error {
                Logger.error("Unable to decode last visible map rect: \(error)")
            }

            return regionFallback
        }
        set {
            guard let newValue else {
                application.userDefaults.removeObject(forKey: lastVisibleMapRectKey)
                return
            }
            guard LaunchMapCamera.isValidMapRect(newValue) else {
                return
            }
            do {
                let encodedValue = try PropertyListEncoder().encode(newValue)
                application.userDefaults.set(encodedValue, forKey: lastVisibleMapRectKey)
            } catch let error {
                Logger.error("Unable to encode last visible map rect: \(error)")
            }
        }
    }

    var userSelectedMapType: MKMapType {
        get {
            let rawMapType: Int = application.userDefaults.integer(forKey: mapViewMapTypeKey)
            return MKMapType(rawValue: UInt(rawMapType)) ?? .mutedStandard
        }
        set {
            application.userDefaults.set(newValue.rawValue, forKey: mapViewMapTypeKey)
            mapView?.mapType = newValue
        }
    }

    // MARK: - Zoom Gates

    static func shouldShowZoomInWarning(forVisibleMapRectHeight height: Double) -> Bool {
        height > requiredHeightToShowStops
    }

    var zoomInStatus: Bool {
        guard let mapView else { return false }
        return Self.shouldShowZoomInWarning(forVisibleMapRectHeight: mapView.visibleMapRect.height)
    }

    static func shouldShowExtraStopData(forVisibleMapRectHeight height: Double) -> Bool {
        height <= requiredHeightToShowExtraStopData
    }

    static func shouldShowStopAnnotationLabels(
        forVisibleMapRectHeight height: Double,
        isStandardMapType: Bool,
        showLabelsDefault: Bool
    ) -> Bool {
        isStandardMapType
            && shouldShowExtraStopData(forVisibleMapRectHeight: height)
            && showLabelsDefault
    }

    var shouldHideExtraStopAnnotationData: Bool {
        guard let mapView else { return true }
        let isStandardMapType = !(mapView.mapType == .hybrid || mapView.mapType == .satellite)
        return !Self.shouldShowStopAnnotationLabels(
            forVisibleMapRectHeight: mapView.visibleMapRect.height,
            isStandardMapType: isStandardMapType,
            showLabelsDefault: application.userDefaults.bool(forKey: Self.mapViewShowsStopAnnotationLabelsDefaultsKey)
        )
    }

    func updateCurrentVisibleMapRect(_ rect: MKMapRect) {
        currentVisibleMapRect = rect
    }

    // MARK: - Viewport & Region Framing

    func handleRegionDidChange(in mapView: MKMapView) {
        lastVisibleMapRect = mapView.visibleMapRect

        reloadRegionAnnotations()
        reloadStopAnnotations()
        onForwardLayersViewport(mapView.visibleMapRect)
        onViewportSettled(mapView.visibleMapRect)
    }

    func reloadStopAnnotations() {
        // Ahead of every early return below, including the search-result guard.
        // The pill states something about the current zoom, so it has to be
        // re-derived on every settle — and a route search suppresses stop
        // reloading without ever clearing `searchResponse` on its own, so a
        // warning updated after that guard freezes until the search is
        // cancelled. Mirrors the ordering `MapCanvasView.handleCameraEnd`
        // already uses.
        onZoomInStatusChanged(zoomInStatus)

        // Bookmark pins are user content, so their label gate must refresh even
        // when stop loading is suppressed by search, zoom, or a disabled layer.
        onRefreshBookmarkLabels()

        if searchOverridesStopLoading() {
            cancelUIKitStopsRequest()
            return
        }

        guard let mapView else { return }

        // The zoom gate applies regardless of the layer toggle: `getStops` with a
        // region-scale bounding box is exactly what the 40,000-height gate prevents.
        guard mapView.visibleMapRect.height <= Self.requiredHeightToShowStops else {
            cancelUIKitStopsRequest()
            mapView.removeAnnotations(type: Stop.self)
            onNotifyStopMarkersChanged()
            return
        }

        guard isStopsLayerEnabled() else {
            onRemoveStopAnnotationsPreservingSelection()
            // Data still loads even when annotations are hidden: other surfaces
            // (like the nearby stops list) read `stops` directly.
            scheduleRegionChangeTimer()
            return
        }

        onRefreshStopAnnotationsForViewport()
        onRefreshVisibleStopLabels(shouldHideExtraStopAnnotationData)
        scheduleRegionChangeTimer()
    }

    private func scheduleRegionChangeTimer() {
        regionChangeRequestTimer?.invalidate()
        regionChangeRequestTimer = Timer.scheduledMainActorTimer(
            withTimeInterval: Self.stopsRequestDebounceInterval,
            repeats: false
        ) { [weak self] in
            self?.triggerUIKitStopsRequest()
        }
    }

    private func reloadRegionAnnotations() {
        guard let mapView else { return }
        let nextValue = mapView.visibleMapRect.height <= Self.requiredHeightToShowStops
        if isHidingRegions != nextValue {
            isHidingRegions = nextValue
            application.regionsService.regions
                .compactMap { mapView.view(for: $0) }
                .forEach { $0.isHidden = nextValue }
        }
    }

    func renderRegionsOnMap() async {
        mapView?.updateAnnotations(with: application.regionsService.regions)
    }

    func frameRegion(_ region: Region) {
        guard let rect = LaunchMapCamera.validServiceRect(for: region) else { return }
        mapView?.setVisibleMapRect(rect, animated: true)
    }

    // MARK: - Stop Data Loading & Caching

    private struct FetchedStops {
        let stops: [Stop]
        let regionID: Int?
    }

    private var activeRegionID: Int? {
        application.currentRegion?.regionIdentifier
    }

    private func isCurrentRegion(_ expectedRegionID: Int?) -> Bool {
        activeRegionID == expectedRegionID
    }

    private func isActiveRequest(_ expectedRegionID: Int?) -> Bool {
        !Task.isCancelled && activeRegionID == expectedRegionID
    }

    private func isCurrentRegion(_ expectedRegionID: Int?, fetchedRegionID: Int?) -> Bool {
        activeRegionID == expectedRegionID && activeRegionID == fetchedRegionID
    }

    /// Loads stops for an explicitly provided region and stores them in `stops`.
    ///
    /// Takes the region as a parameter rather than reading `mapView.region`, so
    /// callers that don't own this manager's `mapView` can drive it. Publishing
    /// goes through `setStops(_:)`, which diffs this manager's own `mapView`
    /// annotations — SwiftUI hosts want `scheduleStopsRequest(in:)` instead,
    /// which debounces, serves the cache first, and skips that diff.
    ///
    /// Applies the same fudge factor, cache-save, and cache-fallback behavior as
    /// the UIKit region-change path.
    func requestStops(in region: MKCoordinateRegion) async {
        guard !Task.isCancelled else { return }
        stopsRequestGeneration &+= 1
        let generation = stopsRequestGeneration
        let requestRegionID = activeRegionID
        let mapRegion = fudgedRegion(for: region, factor: preferredLoadDataRegionFudgeFactor)

        do {
            guard let fetched = try await fetchStops(in: region) else { return }
            guard !Task.isCancelled,
                  generation == stopsRequestGeneration,
                  isCurrentRegion(requestRegionID, fetchedRegionID: fetched.regionID) else { return }

            onStopsLoadedForUIKit(fetched.stops)

            guard !Task.isCancelled,
                  generation == stopsRequestGeneration,
                  isCurrentRegion(requestRegionID, fetchedRegionID: fetched.regionID) else { return }
            // Published before caching, so the pins aren't waiting on a SQLite write.
            await saveStopsToCache(fetched.stops, regionID: fetched.regionID)
        } catch {
            // A cancelled request isn't a failure. It arrives in more than one
            // shape — Swift's `CancellationError`, or a URLSession
            // `NSError`/`URLError` carrying `NSURLErrorCancelled` — so match
            // `scheduleStopsRequest` and check both rather than a typed catch.
            // Otherwise panning quickly across uncached area pops an error
            // bulletin for a request the user themselves superseded.
            if Task.isCancelled || error.isCancellation || generation != stopsRequestGeneration || !isCurrentRegion(requestRegionID) {
                return
            }
            Logger.error("API stop request failed, attempting cache fallback: \(error)")

            // On API failure, try serving from cache before showing error.
            let cachedStops = await cachedStops(in: mapRegion, regionID: requestRegionID)
            if Task.isCancelled || generation != stopsRequestGeneration || !isCurrentRegion(requestRegionID) {
                return
            }
            if !cachedStops.isEmpty {
                onStopsLoadedForUIKit(cachedStops)
                return
            }
            await application.displayError(error)
        }
    }

    private func cachedStops(in mapRegion: MKCoordinateRegion, regionID: Int?) async -> [Stop] {
        guard
            let regionId = regionID,
            let repository = application.stopCacheRepository
        else {
            return []
        }

        let minLat = mapRegion.center.latitude - mapRegion.span.latitudeDelta / 2.0
        let maxLat = mapRegion.center.latitude + mapRegion.span.latitudeDelta / 2.0
        let minLon = mapRegion.center.longitude - mapRegion.span.longitudeDelta / 2.0
        let maxLon = mapRegion.center.longitude + mapRegion.span.longitudeDelta / 2.0
        let limit = Self.cachedStopReadLimit

        return await Task.detached(priority: .userInitiated) {
            repository.stopsInRegion(
                minLat: minLat, maxLat: maxLat,
                minLon: minLon, maxLon: maxLon,
                regionId: regionId,
                limit: limit
            )
        }.value
    }

    private func saveStopsToCache(_ stops: [Stop], regionID: Int?) async {
        guard let regionId = regionID,
              let repository = application.stopCacheRepository else { return }
        await Task.detached(priority: .userInitiated) {
            repository.saveStops(stops, regionId: regionId)
        }.value
    }

    private func refreshStopCache(in region: MKCoordinateRegion, expectedRegionID: Int?) async throws -> [Stop]? {
        guard let fetched = try await fetchStops(in: region) else { return nil }
        guard !Task.isCancelled, isCurrentRegion(expectedRegionID, fetchedRegionID: fetched.regionID) else { return nil }
        await saveStopsToCache(fetched.stops, regionID: fetched.regionID)
        guard !Task.isCancelled, isCurrentRegion(expectedRegionID, fetchedRegionID: fetched.regionID) else { return nil }
        return fetched.stops
    }

    private func fetchStops(in region: MKCoordinateRegion, fudgeFactor: Double? = nil) async throws -> FetchedStops? {
        guard let apiService = application.apiService else { return nil }
        let regionID = apiService.regionIdentifier ?? activeRegionID

        onDataLoadingStarted()
        defer {
            Task { @MainActor [weak self] in
                self?.onDataLoadingFinished()
            }
        }

        let mapRegion = fudgedRegion(for: region, factor: fudgeFactor ?? preferredLoadDataRegionFudgeFactor)
        let stops = try await apiService.getStops(region: mapRegion).list
        return FetchedStops(stops: stops, regionID: regionID)
    }

    private func fudgedRegion(for region: MKCoordinateRegion, factor: Double) -> MKCoordinateRegion {
        var mapRegion = region
        mapRegion.span.latitudeDelta *= factor
        mapRegion.span.longitudeDelta *= factor
        return mapRegion
    }

    @discardableResult
    private func serveCachedStops(in region: MKCoordinateRegion, regionID: Int?) async -> Bool {
        guard !Task.isCancelled, isCurrentRegion(regionID) else { return false }
        let cachedStops = await cachedStops(
            in: fudgedRegion(for: region, factor: preferredLoadDataRegionFudgeFactor),
            regionID: regionID
        )
        guard !cachedStops.isEmpty, !Task.isCancelled, isCurrentRegion(regionID) else { return false }

        onStopsPublishedForSwiftUI(cachedStops)
        return true
    }

    func requestDataForMapRegion() async {
        guard let mapView else { return }
        await requestStops(in: mapView.region)
    }

    func triggerUIKitStopsRequest() {
        cancelUIKitStopsRequest()
        let generation = stopsRequestGeneration
        uiKitStopsRequestTask = Task(priority: .utility) { [weak self] in
            guard let self, !Task.isCancelled, self.stopsRequestGeneration == generation else { return }
            await self.requestDataForMapRegion()
        }
    }

    func cancelUIKitStopsRequest() {
        stopsRequestGeneration &+= 1
        regionChangeRequestTimer?.invalidate()
        regionChangeRequestTimer = nil
        uiKitStopsRequestTask?.cancel()
        uiKitStopsRequestTask = nil
    }

    /// Debounced, fire-and-forget entrypoint for SwiftUI hosts. Coalesces rapid
    /// camera settles (on the shared `stopsRequestDebounceInterval`, same as the
    /// UIKit timer) and cancels any in-flight request before loading stops for
    /// `region`.
    func scheduleStopsRequest(in region: MKCoordinateRegion) {
        // Mirror the guard at the top of the UIKit `reloadStopAnnotations`
        // path: while a single search result is displayed, region stop-loading
        // is suppressed so the search result isn't overwritten by a camera
        // settle.
        //
        // Cancel rather than merely declining to schedule: a settle from just
        // before the search may still be sitting in its debounce, and letting
        // it land would publish the panned region's stops over the search
        // result — the exact outcome this guard exists to prevent.
        if searchOverridesStopLoading() {
            cancelScheduledStopsRequest()
            return
        }

        pendingStopsRequestTask?.cancel()
        let requestRegionID = activeRegionID
        pendingStopsRequestTask = Task { [weak self] in
            guard let self, self.isActiveRequest(requestRegionID) else { return }

            // Publish the band around this region immediately (before the
            // debounce), so a settle over a recently-viewed area shows pins
            // without waiting on the network.
            let servedFromCache = await self.serveCachedStops(in: region, regionID: requestRegionID)

            try? await Task.sleep(for: .seconds(Self.stopsRequestDebounceInterval))
            guard self.isActiveRequest(requestRegionID) else { return }

            do {
                // Refresh the cache, but don't publish the raw response —
                // publishing the narrower network region between two band
                // publishes flickers the band's outer pins.
                // `nil` means there was no API service, or the request was cancelled
                // or the region changed while it was in flight. Either way there is
                // nothing to publish — bail rather than blanking a band that
                // already has pins. An *empty* result is different: the fetch
                // succeeded and is saved. Without a cache repository the caller
                // publishes `fetched` directly; with one it re-serves the cache
                // band, which can still hold earlier stops because saving
                // upserts rather than replacing the region.
                guard let fetched = try await self.refreshStopCache(in: region, expectedRegionID: requestRegionID),
                      self.isActiveRequest(requestRegionID) else { return }

                // Nothing in view: look wider once before showing an empty map.
                if await self.publishWidenedStopsIfEmpty(fetched, in: region, expectedRegionID: requestRegionID) {
                    return
                }

                await self.publishScheduledStops(fetched, in: region, regionID: requestRegionID)
            } catch {
                // A cancelled request isn't a failure — it's the expected
                // outcome of a newer camera settle superseding this one, and it
                // arrives in several shapes (Swift `CancellationError`, or a
                // URLSession `NSError`/`URLError` with `NSURLErrorCancelled`),
                // so lean on `Error.isCancellation` plus `Task.isCancelled`
                // rather than a typed catch. Surfacing it would pop a modal
                // error bulletin every time the user pans across an uncached
                // area twice in quick succession.
                if error.isCancellation || !self.isActiveRequest(requestRegionID) {
                    return
                }
                Logger.error("Map panel stop refresh failed: \(error)")
                // Surface the error when this request did not serve cached stops.
                if !servedFromCache {
                    await self.application.displayError(error)
                }
            }
        }
    }

    private func publishScheduledStops(_ fetched: [Stop], in region: MKCoordinateRegion, regionID: Int?) async {
        guard isActiveRequest(regionID) else { return }

        if application.stopCacheRepository == nil {
            // No cache to round-trip through, so publish directly —
            // otherwise the map would show no pins at all.
            onStopsPublishedForSwiftUI(fetched)
            return
        }

        // Re-serve the band with the fresh stops: band → band, a
        // clean incremental add, never band → narrow → band.
        let republished = await serveCachedStops(in: region, regionID: regionID)

        // Cache reads can be empty after a successful fetch (e.g. cache write
        // failure or missing cache key). Fall back to the fetched stops so the
        // map isn't left blank, unless the request was cancelled by a newer one.
        if !republished, isActiveRequest(regionID) {
            onStopsPublishedForSwiftUI(fetched)
        }
    }

    /// When `fetched` is empty, fetches stops `expandedSearchFudgeFactor` times
    /// wider than `region` and publishes them.
    ///
    /// Returns `true` when the caller has nothing left to do: the wider stops
    /// were published, or the request was superseded while fetching them.
    /// Returns `false` when `fetched` had stops, or the wider search found
    /// none or failed. The caller then publishes `fetched` directly when there
    /// is no cache repository; with one it re-serves the cache band, which can
    /// publish earlier cached stops because saving upserts rather than
    /// replacing the region, and falls back to `fetched` only when that read
    /// is empty. The wider search is best effort, so its failure is never
    /// surfaced.
    ///
    /// Published as fetched: the cache band read only covers the default
    /// fudge factor, so re-serving from the cache would drop the wider stops.
    private func publishWidenedStopsIfEmpty(
        _ fetched: [Stop],
        in region: MKCoordinateRegion,
        expectedRegionID: Int?
    ) async -> Bool {
        guard fetched.isEmpty else { return false }
        let widened: FetchedStops
        do {
            guard let result = try await fetchStops(in: region, fudgeFactor: Self.expandedSearchFudgeFactor) else {
                return !isCurrentRegion(expectedRegionID)
            }
            widened = result
        } catch {
            return Task.isCancelled || error.isCancellation || !isCurrentRegion(expectedRegionID)
        }
        guard !Task.isCancelled, isCurrentRegion(expectedRegionID, fetchedRegionID: widened.regionID) else { return true }
        guard !widened.stops.isEmpty else { return false }
        await saveStopsToCache(widened.stops, regionID: widened.regionID)
        guard !Task.isCancelled, isCurrentRegion(expectedRegionID, fetchedRegionID: widened.regionID) else { return true }
        onStopsPublishedForSwiftUI(widened.stops)
        return true
    }

    /// Cancels any stops request scheduled via `scheduleStopsRequest(in:)` that
    /// hasn't fired yet. Called by SwiftUI hosts when the camera settles zoomed
    /// out past `requiredHeightToShowStops`, so a request debounced while zoomed
    /// in doesn't land after the host has cleared its annotations.
    func cancelScheduledStopsRequest() {
        pendingStopsRequestTask?.cancel()
        pendingStopsRequestTask = nil
    }
}
