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

    /// How long a camera settle is coalesced before stops are fetched.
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
    private var uiKitStopsRequestTask: Task<Void, Never>?
    private var stopsRequestGeneration: UInt64 = 0
    private var pendingStopsRequestTask: Task<Void, Never>?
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
        onZoomInStatusChanged(zoomInStatus)
        onRefreshBookmarkLabels()

        if searchOverridesStopLoading() {
            cancelUIKitStopsRequest()
            return
        }

        guard let mapView else { return }

        guard mapView.visibleMapRect.height <= Self.requiredHeightToShowStops else {
            cancelUIKitStopsRequest()
            mapView.removeAnnotations(type: Stop.self)
            onNotifyStopMarkersChanged()
            return
        }

        guard isStopsLayerEnabled() else {
            onRemoveStopAnnotationsPreservingSelection()
            scheduleRegionChangeTimer()
            return
        }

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

    func requestStops(in region: MKCoordinateRegion) async {
        guard !Task.isCancelled else { return }
        stopsRequestGeneration &+= 1
        let generation = stopsRequestGeneration
        let mapRegion = fudgedRegion(for: region, factor: preferredLoadDataRegionFudgeFactor)

        do {
            guard let stops = try await fetchStops(in: region) else { return }
            guard !Task.isCancelled, generation == stopsRequestGeneration else { return }

            onStopsLoadedForUIKit(stops)

            guard !Task.isCancelled, generation == stopsRequestGeneration else { return }
            await saveStopsToCache(stops)
        } catch {
            if Task.isCancelled || error.isCancellation || generation != stopsRequestGeneration { return }
            Logger.error("API stop request failed, attempting cache fallback: \(error)")

            let cachedStops = await cachedStops(in: mapRegion)
            if Task.isCancelled || generation != stopsRequestGeneration { return }
            if !cachedStops.isEmpty {
                onStopsLoadedForUIKit(cachedStops)
                return
            }
            await application.displayError(error)
        }
    }

    private func cachedStops(in mapRegion: MKCoordinateRegion) async -> [Stop] {
        guard
            let regionId = application.currentRegion?.regionIdentifier,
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

    private func saveStopsToCache(_ stops: [Stop]) async {
        guard let regionId = application.currentRegion?.regionIdentifier,
              let repository = application.stopCacheRepository else { return }
        await Task.detached(priority: .userInitiated) {
            repository.saveStops(stops, regionId: regionId)
        }.value
    }

    private func refreshStopCache(in region: MKCoordinateRegion) async throws -> [Stop]? {
        guard let stops = try await fetchStops(in: region) else { return nil }
        await saveStopsToCache(stops)
        return stops
    }

    private func fetchStops(in region: MKCoordinateRegion, fudgeFactor: Double? = nil) async throws -> [Stop]? {
        guard let apiService = application.apiService else { return nil }

        onDataLoadingStarted()
        defer {
            Task { @MainActor [weak self] in
                self?.onDataLoadingFinished()
            }
        }

        let mapRegion = fudgedRegion(for: region, factor: fudgeFactor ?? preferredLoadDataRegionFudgeFactor)
        return try await apiService.getStops(region: mapRegion).list
    }

    private func fudgedRegion(for region: MKCoordinateRegion, factor: Double) -> MKCoordinateRegion {
        var mapRegion = region
        mapRegion.span.latitudeDelta *= factor
        mapRegion.span.longitudeDelta *= factor
        return mapRegion
    }

    @discardableResult
    private func serveCachedStops(in region: MKCoordinateRegion) async -> Bool {
        guard !Task.isCancelled else { return false }
        let cachedStops = await cachedStops(in: fudgedRegion(for: region, factor: preferredLoadDataRegionFudgeFactor))
        guard !cachedStops.isEmpty, !Task.isCancelled else { return false }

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

    func scheduleStopsRequest(in region: MKCoordinateRegion) {
        if searchOverridesStopLoading() {
            cancelScheduledStopsRequest()
            return
        }

        pendingStopsRequestTask?.cancel()
        pendingStopsRequestTask = Task { [weak self] in
            guard let self else { return }

            let servedFromCache = await self.serveCachedStops(in: region)

            try? await Task.sleep(for: .seconds(Self.stopsRequestDebounceInterval))
            guard !Task.isCancelled else { return }

            do {
                guard let fetched = try await self.refreshStopCache(in: region), !Task.isCancelled else { return }

                if await self.publishWidenedStopsIfEmpty(fetched, in: region) {
                    return
                }

                if self.application.stopCacheRepository == nil {
                    self.onStopsPublishedForSwiftUI(fetched)
                } else {
                    let republished = await self.serveCachedStops(in: region)
                    if !republished, !Task.isCancelled {
                        self.onStopsPublishedForSwiftUI(fetched)
                    }
                }
            } catch {
                if Task.isCancelled || error.isCancellation {
                    return
                }
                Logger.error("Map panel stop refresh failed: \(error)")
                if !servedFromCache {
                    await self.application.displayError(error)
                }
            }
        }
    }

    private func publishWidenedStopsIfEmpty(_ fetched: [Stop], in region: MKCoordinateRegion) async -> Bool {
        guard fetched.isEmpty else { return false }
        let widened: [Stop]
        do {
            widened = try await fetchStops(in: region, fudgeFactor: Self.expandedSearchFudgeFactor) ?? []
        } catch {
            return Task.isCancelled || error.isCancellation
        }
        guard !Task.isCancelled else { return true }
        guard !widened.isEmpty else { return false }
        await saveStopsToCache(widened)
        guard !Task.isCancelled else { return true }
        onStopsPublishedForSwiftUI(widened)
        return true
    }

    func cancelScheduledStopsRequest() {
        pendingStopsRequestTask?.cancel()
        pendingStopsRequestTask = nil
    }
}
