//
//  MapRegionManager.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import CoreLocation
import MapKit
import OBAKitCore

// MARK: - MapRegionDelegate

@objc(OBAMapRegionDelegate)
public protocol MapRegionDelegate {
    @objc optional func mapRegionManager(_ manager: MapRegionManager, stopsUpdated stops: [Stop])

    @objc optional func mapRegionManager(_ manager: MapRegionManager, noSearchResults response: SearchResponse)
    @objc optional func mapRegionManager(_ manager: MapRegionManager, disambiguateSearch response: SearchResponse)
    @objc optional func mapRegionManager(_ manager: MapRegionManager, showSearchResult response: SearchResponse)
    @objc optional func mapRegionManager(_ manager: MapRegionManager, didRemoveUserAnnotation annotation: UserDroppedPin)
    @objc optional func mapRegionManager(_ manager: MapRegionManager, didSelectUserAnnotation annotation: UserDroppedPin)

    /// The map settled on a new viewport (`regionDidChangeAnimated`). The
    /// on-demand probe controller reads the centre and zoom level from it.
    @objc optional func mapRegionManager(_ manager: MapRegionManager, viewportDidSettle rect: MKMapRect)

    @objc optional func mapRegionManagerDismissSearch(_ manager: MapRegionManager)

    @objc optional func mapRegionManagerDataLoadingStarted(_ manager: MapRegionManager)
    @objc optional func mapRegionManagerDataLoadingFinished(_ manager: MapRegionManager)

    @objc optional func mapRegionManagerShowZoomInStatus(_ manager: MapRegionManager, showStatus: Bool)
}

protocol MapRegionMapViewDelegate: NSObjectProtocol {
    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView)
    func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView)
    func mapRegionManager(_ manager: MapRegionManager, customize stopAnnotationView: StopAnnotationView)
}

// MARK: - UserDroppedPin

public class UserDroppedPin: MKPointAnnotation {
    // Matches the isolation of the nonisolated MKPointAnnotation initializer it overrides.
    nonisolated override public init() {
        super.init()
    }

    /// The name of a pin whose location has no better one. VoiceOver reads it as
    /// the pin's label, and the map item card shows it as a title.
    nonisolated static var defaultTitle: String {
        OBALoc(
            "map_controller.dropped_pin_title",
            value: "Dropped Pin",
            comment: "Name given to a pin the user dropped on the map by long-pressing it, when the location has no better name. Also read by VoiceOver."
        )
    }
}

// MARK: - MapRegionManager

/// Slim facade coordinating `MapCameraCoordinator`, `MapSelectionCoordinator`,
/// `MapOverlayManager`, and `MapAnnotationAdapter` behind the existing
/// `MapRegionManager` and `MKMapViewDelegate` surface.
public class MapRegionManager: NSObject,
    MKMapViewDelegate,
    RegionsServiceDelegate,
    StopAnnotationDelegate {

    public static let DefaultLoadDataRegionFudgeFactor: Double = MapCameraCoordinator.defaultLoadDataRegionFudgeFactor

    /// Stops load wider under VoiceOver, which reads the map's pins one by one.
    static let VoiceOverLoadDataRegionFudgeFactor: Double = MapCameraCoordinator.voiceOverLoadDataRegionFudgeFactor

    /// How much wider the map panel looks when the visible area has no stops.
    static let expandedSearchFudgeFactor: Double = MapCameraCoordinator.expandedSearchFudgeFactor

    /// The 'fudge factor' around the current size of the map's
    /// visible region when loading map data.
    public var preferredLoadDataRegionFudgeFactor: Double {
        get { cameraCoordinator.preferredLoadDataRegionFudgeFactor }
        set { cameraCoordinator.preferredLoadDataRegionFudgeFactor = newValue }
    }

    private let application: Application

    let cameraCoordinator: MapCameraCoordinator
    let selectionCoordinator: MapSelectionCoordinator
    let overlayManager: MapOverlayManager
    let annotationAdapter: MapAnnotationAdapter

    public let mapView: MKMapView = {
        let mapView = MKMapView()
        mapView.mapType = .mutedStandard
        mapView.showsUserLocation = true
        mapView.isRotateEnabled = false
        return mapView
    }()

    // MARK: - User Defaults

    /// This user defaults key points to a value that indicates whether stop annotation views should
    /// show labels underneath them enumerating the routes served by that stop.
    public static let mapViewShowsStopAnnotationLabelsDefaultsKey = MapCameraCoordinator.mapViewShowsStopAnnotationLabelsDefaultsKey

    /// UserDefaults key for ``mapViewShowsPointsOfInterest``. Public so Settings
    /// and tests can address the same store the Map sheet writes.
    public static let mapViewShowsPointsOfInterestKey = MapCameraCoordinator.mapViewShowsPointsOfInterestKey

    /// Whether the map view displays current traffic conditions.
    public var mapViewShowsTraffic: Bool {
        get { cameraCoordinator.mapViewShowsTraffic }
        set { cameraCoordinator.mapViewShowsTraffic = newValue }
    }

    /// Whether the map view displays a scale indicator while zooming.
    public var mapViewShowsScale: Bool {
        get { cameraCoordinator.mapViewShowsScale }
        set { cameraCoordinator.mapViewShowsScale = newValue }
    }

    /// Whether the map view shows the direction the user is currently facing in.
    public var mapViewShowsHeading: Bool {
        get { cameraCoordinator.mapViewShowsHeading }
        set { cameraCoordinator.mapViewShowsHeading = newValue }
    }

    /// Whether Apple MapKit Points of Interest (restaurants, shops, etc.) appear
    /// on the browse map.
    public var mapViewShowsPointsOfInterest: Bool {
        get { cameraCoordinator.mapViewShowsPointsOfInterest }
        set { cameraCoordinator.mapViewShowsPointsOfInterest = newValue }
    }

    /// Applies the current POI preference to `mapView`.
    func applyPointsOfInterestVisibility() {
        cameraCoordinator.applyPointsOfInterestVisibility()
    }

    /// Provides storage for the last visible map rect of the map view.
    public var lastVisibleMapRect: MKMapRect? {
        get { cameraCoordinator.lastVisibleMapRect }
        set { cameraCoordinator.lastVisibleMapRect = newValue }
    }

    /// Changing this value will also update `mapView`.
    var userSelectedMapType: MKMapType {
        get { cameraCoordinator.userSelectedMapType }
        set { cameraCoordinator.userSelectedMapType = newValue }
    }

    // MARK: - Init

    public init(application: Application) {
        self.application = application
        self.cameraCoordinator = MapCameraCoordinator(application: application, mapView: mapView)
        self.overlayManager = MapOverlayManager(
            application: application,
            showsPointsOfInterest: cameraCoordinator.mapViewShowsPointsOfInterest
        )
        self.selectionCoordinator = MapSelectionCoordinator(application: application, mapView: mapView)
        self.annotationAdapter = MapAnnotationAdapter(application: application, mapView: mapView)

        super.init()

        wireCoordinators()

        cameraCoordinator.applyInitialConfiguration(
            to: mapView,
            isLocationUseAuthorized: application.locationService.isLocationUseAuthorized
        )

        application.locationService.addDelegate(self)
        application.regionsService.addDelegate(self)
        application.alertsStore.addDelegate(self)

        registerAnnotationViews(mapView: mapView)
        mapView.delegate = self

        Task { @MainActor [weak self] in
            await self?.cameraCoordinator.renderRegionsOnMap()
        }
    }

    isolated deinit {
        mapView.delegate = nil
        mapView.removeAllAnnotations()
        delegates.removeAllObjects()
        application.locationService.removeDelegate(self)
        application.regionsService.removeDelegate(self)
        application.alertsStore.removeDelegate(self)
        cameraCoordinator.tearDown()
        selectionCoordinator.tearDown()
    }

    private func wireCoordinators() {
        overlayManager.currentVisibleMapRect = { [weak self] in
            self?.cameraCoordinator.currentVisibleMapRect ?? .world
        }
        wireCameraCoordinator()
        wireSelectionCoordinator()
        wireAnnotationAdapter()
    }

    private func wireCameraCoordinator() {
        cameraCoordinator.onHeadingVisibilityChanged = { [weak self] visible in
            self?.annotationAdapter.setHeadingVisible(visible)
        }
        cameraCoordinator.onPointsOfInterestVisibilityChanged = { [weak self] shows in
            self?.overlayManager.updateShowsPointsOfInterest(shows)
        }
        cameraCoordinator.onZoomInStatusChanged = { [weak self] status in
            self?.notifyDelegatesZoomInStatus(status: status)
        }
        cameraCoordinator.onStopsLoadedForUIKit = { [weak self] stops in
            self?.annotationAdapter.setStops(stops)
        }
        cameraCoordinator.onStopsPublishedForSwiftUI = { [weak self] stops in
            self?.annotationAdapter.publishStopsToDelegates(stops)
        }
        cameraCoordinator.onDataLoadingStarted = { [weak self] in
            self?.notifyDelegatesDataLoadingStarted()
        }
        cameraCoordinator.onDataLoadingFinished = { [weak self] in
            self?.notifyDelegatesDataLoadingFinished()
        }
        cameraCoordinator.onViewportSettled = { [weak self] rect in
            self?.notifyDelegatesViewportDidSettle(rect)
        }
        cameraCoordinator.onForwardLayersViewport = { [weak self] rect in
            self?.mapLayersViewportDidChange(rect)
        }
        cameraCoordinator.onRefreshBookmarkLabels = { [weak self] in
            self?.annotationAdapter.refreshBookmarkAnnotationLabels()
        }
        cameraCoordinator.onRefreshStopAnnotationsForViewport = { [weak self] in
            self?.annotationAdapter.refreshStopAnnotationsForViewport()
        }
        cameraCoordinator.onRemoveStopAnnotationsPreservingSelection = { [weak self] in
            self?.annotationAdapter.removeStopAnnotationsPreservingSelection()
        }
        cameraCoordinator.onNotifyStopMarkersChanged = { [weak self] in
            self?.overlayManager.notifyStopMarkersChanged()
        }
        cameraCoordinator.onRefreshVisibleStopLabels = { [weak self] hideExtra in
            self?.annotationAdapter.refreshVisibleStopAnnotationLabels(shouldHideExtra: hideExtra)
        }
        cameraCoordinator.searchOverridesStopLoading = { [weak self] in
            self?.selectionCoordinator.searchResponseOverridesStopLoading() ?? false
        }
        cameraCoordinator.isStopsLayerEnabled = { [weak self] in
            self?.overlayManager.isStopsLayerEnabled ?? true
        }
    }

    private func wireSelectionCoordinator() {
        selectionCoordinator.layerParticipatesInBackgroundEmphasis = { [weak self] annotation in
            self?.overlayManager.recedesBehindStopSheet(annotation) ?? false
        }
        selectionCoordinator.onCancelUIKitStopsRequest = { [weak self] in
            self?.cameraCoordinator.cancelUIKitStopsRequest()
        }
        selectionCoordinator.onReloadStopAnnotations = { [weak self] in
            self?.cameraCoordinator.reloadStopAnnotations()
        }
        selectionCoordinator.onNotifyLayersAnnotationsCleared = { [weak self] in
            self?.overlayManager.notifyAnnotationsCleared()
        }
        selectionCoordinator.onNotifyLayersOverlaysCleared = { [weak self] in
            self?.overlayManager.notifyOverlaysCleared()
        }
        selectionCoordinator.onNotifyLayersStopMarkersChanged = { [weak self] in
            self?.overlayManager.notifyStopMarkersChanged()
        }
        selectionCoordinator.onNoSearchResults = { [weak self] response in
            self?.notifyDelegatesNoSearchResults(response: response)
        }
        selectionCoordinator.onDisambiguateSearch = { [weak self] response in
            self?.notifyDelegatesDisambiguationRequired(response: response)
        }
        selectionCoordinator.onShowSearchResult = { [weak self] response in
            self?.notifyDelegatesShowSearchResult(response: response)
        }
        selectionCoordinator.onDismissSearch = { [weak self] in
            self?.notifyDelegatesDismissSearch()
        }
        selectionCoordinator.onUserAnnotationRemoved = { [weak self] annotation in
            self?.notifyDelegatesUserAnnotationRemoved(annotation)
        }
        selectionCoordinator.onDidSelectView = { [weak self] mapView, view in
            self?.mapViewDelegate?.mapView(mapView, didSelect: view)
        }
        selectionCoordinator.onDidDeselectView = { [weak self] mapView, view in
            self?.mapViewDelegate?.mapView(mapView, didDeselect: view)
        }
    }

    private func wireAnnotationAdapter() {
        annotationAdapter.recedesBehindStopSheet = { [weak self] annotation in
            self?.selectionCoordinator.recedesBehindCurrentStopSheet(annotation) ?? false
        }
        annotationAdapter.layerAnnotationView = { [weak self] annotation, mapView in
            self?.overlayManager.annotationView(for: annotation, in: mapView)
        }
        annotationAdapter.isStopsLayerEnabled = { [weak self] in
            self?.overlayManager.isStopsLayerEnabled ?? true
        }
        annotationAdapter.searchOverridesStopLoading = { [weak self] in
            self?.selectionCoordinator.searchResponseOverridesStopLoading() ?? false
        }
        annotationAdapter.shouldHideExtraStopAnnotationData = { [weak self] in
            self?.cameraCoordinator.shouldHideExtraStopAnnotationData ?? true
        }
        annotationAdapter.showsHeading = { [weak self] in
            self?.cameraCoordinator.mapViewShowsHeading ?? true
        }
        annotationAdapter.stopAnnotationDelegate = { [weak self] in
            self
        }
        annotationAdapter.onCustomizeStopAnnotationView = { [weak self] view in
            guard let self else { return }
            self.mapViewDelegate?.mapRegionManager(self, customize: view)
        }
        annotationAdapter.onUserPinTapped = { [weak self] pin in
            self?.notifyDelegatesUserAnnotationSelected(pin)
        }
        annotationAdapter.onStopsUpdated = { [weak self] _ in
            self?.notifyDelegatesStopsChanged()
        }
        annotationAdapter.onNotifyLayersStopMarkersChanged = { [weak self] in
            self?.overlayManager.notifyStopMarkersChanged()
        }
        annotationAdapter.onAlertsUpdated = { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: .mapStopAlertsDidChange, object: self)
        }
    }

    // MARK: - Global Map Helpers

    public func registerAnnotationViews(mapView: MKMapView) {
        annotationAdapter.registerAnnotationViews(mapView: mapView)
    }

    // MARK: - Background De-emphasis

    public var stopSheetSelection: StopID? {
        get { selectionCoordinator.stopSheetSelection }
        set { selectionCoordinator.stopSheetSelection = newValue }
    }

    func annotationsNeedingEmphasisRefresh(from previous: StopID?, to next: StopID?) -> [MKAnnotation] {
        selectionCoordinator.annotationsNeedingEmphasisRefresh(from: previous, to: next)
    }

    // MARK: - Map Layers

    /// The viewport the layer pipeline last saw.
    ///
    /// Seeded from the map view so the UIKit path is unchanged, then written by
    /// whichever host is driving. The panel must write it: the `MKMapView` this
    /// manager owns is never added to a view hierarchy in panel mode, so its
    /// `visibleMapRect` is not the viewport the rider is actually looking at.
    ///
    /// The one place that moves the unhosted map view behind the panel's back is
    /// `regionsService(_:updatedRegion:)`, which frames the new region on it.
    /// That does not clobber this value: `regionDidChangeAnimated` does not fire
    /// for a map view with no window, so the whole-region rect is never
    /// republished to the layers. `MapLayerViewportForwardingTests` pins that.
    public var currentVisibleMapRect: MKMapRect {
        cameraCoordinator.currentVisibleMapRect
    }

    var visibilityState: MapLayerVisibilityState {
        overlayManager.visibilityState
    }

    public func synchronizeLayerAvailability(for layerID: String? = nil) {
        overlayManager.synchronizeLayerAvailability(for: layerID)
    }

    public var mapLayers: [MapLayer] {
        overlayManager.mapLayers
    }

    public static func mapLayerDefaultsKey(id: String) -> String {
        MapOverlayManager.mapLayerDefaultsKey(id: id)
    }

    public func registerMapLayer(_ layer: MapLayer) {
        overlayManager.registerMapLayer(layer)
    }

    public func removeMapLayer(id: String) {
        overlayManager.removeMapLayer(id: id)
    }

    public func removeMapLayer(_ layer: MapLayer) {
        overlayManager.removeMapLayer(layer)
    }

    public func mapLayer(id: String) -> MapLayer? {
        overlayManager.mapLayer(id: id)
    }

    public func isMapLayerEnabled(id: String) -> Bool {
        overlayManager.isMapLayerEnabled(id: id)
    }

    public func setMapLayerEnabled(_ enabled: Bool, id: String) {
        overlayManager.setMapLayerEnabled(enabled, id: id)
    }

    func canToggleMapLayer(id: String) -> Bool {
        overlayManager.canToggleMapLayer(id: id)
    }

    static let rentalMinimumRangeDefaultsKey = MapOverlayManager.rentalMinimumRangeDefaultsKey

    var rentalRangeFilter: RentalRangeFilter {
        get { overlayManager.rentalRangeFilter }
        set { overlayManager.rentalRangeFilter = newValue }
    }

    public var enabledMapLayerCount: Int {
        overlayManager.enabledMapLayerCount
    }

    public var mapLayersDifferFromDefaults: Bool {
        overlayManager.mapLayersDifferFromDefaults(showsPointsOfInterest: mapViewShowsPointsOfInterest)
    }

    public func resetMapLayersToDefaults() {
        overlayManager.resetMapLayersToDefaults {
            mapViewShowsPointsOfInterest = true
        }
    }

    var isStopsLayerEnabled: Bool {
        overlayManager.isStopsLayerEnabled
    }

    func stopsLayerVisibilityDidChange() {
        if isStopsLayerEnabled {
            annotationAdapter.displayUniqueStopAnnotations()
        } else {
            annotationAdapter.removeStopAnnotationsPreservingSelection()
        }
    }

    public func mapLayersViewportDidChange(_ rect: MKMapRect) {
        cameraCoordinator.updateCurrentVisibleMapRect(rect)
        overlayManager.forwardViewportToEnabledLayers()
    }

    // MARK: - Map View Delegate

    weak var mapViewDelegate: MapRegionMapViewDelegate?

    // MARK: - Delegates

    private let delegates = NSHashTable<MapRegionDelegate>.weakObjects()

    public func addDelegate(_ delegate: MapRegionDelegate) {
        delegates.add(delegate)
    }

    public func removeDelegate(_ delegate: MapRegionDelegate) {
        delegates.remove(delegate)
    }

    private func notifyDelegatesNoSearchResults(response: SearchResponse) {
        for delegate in delegates.allObjects {
            delegate.mapRegionManager?(self, noSearchResults: response)
        }
    }

    private func notifyDelegatesDisambiguationRequired(response: SearchResponse) {
        for delegate in delegates.allObjects {
            delegate.mapRegionManager?(self, disambiguateSearch: response)
        }
    }

    private func notifyDelegatesShowSearchResult(response: SearchResponse) {
        for delegate in delegates.allObjects {
            delegate.mapRegionManager?(self, showSearchResult: response)
        }
    }

    private func notifyDelegatesStopsChanged() {
        for delegate in delegates.allObjects {
            delegate.mapRegionManager?(self, stopsUpdated: stops)
        }
    }

    private func notifyDelegatesDataLoadingStarted() {
        for delegate in delegates.allObjects {
            delegate.mapRegionManagerDataLoadingStarted?(self)
        }
    }

    private func notifyDelegatesDataLoadingFinished() {
        for delegate in delegates.allObjects {
            delegate.mapRegionManagerDataLoadingFinished?(self)
        }
    }

    private func notifyDelegatesDismissSearch() {
        for delegate in delegates.allObjects {
            delegate.mapRegionManagerDismissSearch?(self)
        }
    }

    private func notifyDelegatesZoomInStatus(status: Bool) {
        for delegate in delegates.allObjects {
            delegate.mapRegionManagerShowZoomInStatus?(self, showStatus: status)
        }
    }

    private func notifyDelegatesViewportDidSettle(_ rect: MKMapRect) {
        for delegate in delegates.allObjects {
            delegate.mapRegionManager?(self, viewportDidSettle: rect)
        }
    }

    private func notifyDelegatesUserAnnotationRemoved(_ annotation: UserDroppedPin) {
        for delegate in delegates.allObjects {
            delegate.mapRegionManager?(self, didRemoveUserAnnotation: annotation)
        }
    }

    private func notifyDelegatesUserAnnotationSelected(_ annotation: UserDroppedPin) {
        for delegate in delegates.allObjects {
            delegate.mapRegionManager?(self, didSelectUserAnnotation: annotation)
        }
    }

    // MARK: - Stops & Bookmarks

    public var bookmarks: [Bookmark] {
        get { annotationAdapter.bookmarks }
        set { annotationAdapter.bookmarks = newValue }
    }

    public var stops: [Stop] {
        annotationAdapter.stops
    }

    // MARK: - Zoom In Warning & Extra Stop Data

    static let requiredHeightToShowStops = MapCameraCoordinator.requiredHeightToShowStops
    static let stopsRequestDebounceInterval: TimeInterval = MapCameraCoordinator.stopsRequestDebounceInterval

    public static func shouldShowZoomInWarning(forVisibleMapRectHeight height: Double) -> Bool {
        MapCameraCoordinator.shouldShowZoomInWarning(forVisibleMapRectHeight: height)
    }

    public var zoomInStatus: Bool {
        cameraCoordinator.zoomInStatus
    }

    public static let requiredHeightToShowExtraStopData = MapCameraCoordinator.requiredHeightToShowExtraStopData

    public static func shouldShowExtraStopData(forVisibleMapRectHeight height: Double) -> Bool {
        MapCameraCoordinator.shouldShowExtraStopData(forVisibleMapRectHeight: height)
    }

    public static func shouldShowStopAnnotationLabels(
        forVisibleMapRectHeight height: Double,
        isStandardMapType: Bool,
        showLabelsDefault: Bool
    ) -> Bool {
        MapCameraCoordinator.shouldShowStopAnnotationLabels(
            forVisibleMapRectHeight: height,
            isStandardMapType: isStandardMapType,
            showLabelsDefault: showLabelsDefault
        )
    }

    var shouldHideExtraStopAnnotationData: Bool {
        cameraCoordinator.shouldHideExtraStopAnnotationData
    }

    func refreshBookmarkAnnotationLabels() {
        annotationAdapter.refreshBookmarkAnnotationLabels()
    }

    // MARK: - Search

    public func cancelSearch() {
        selectionCoordinator.cancelSearch()
    }

    public var searchResponse: SearchResponse? {
        get { selectionCoordinator.searchResponse }
        set { selectionCoordinator.searchResponse = newValue }
    }

    /// Narrows the searched route on the map to one of its directions. See
    /// `MapSelectionCoordinator.show(direction:of:)`.
    func show(direction: StopsForRoute.Direction, of stopsForRoute: StopsForRoute) {
        selectionCoordinator.show(direction: direction, of: stopsForRoute)
    }

    /// Takes a searched route's lines and stops off the map and leaves the rest.
    /// See `MapSelectionCoordinator.removeRouteContent(of:)`.
    func removeRouteContent(of stopsForRoute: StopsForRoute) {
        selectionCoordinator.removeRouteContent(of: stopsForRoute)
    }

    func _loadSearchResponse(_ searchResponse: SearchResponse, route: Route) async {
        await selectionCoordinator._loadSearchResponse(searchResponse, route: route)
    }

    func loadSearchResponse(_ searchResponse: SearchResponse, route: Route) {
        selectionCoordinator.loadSearchResponse(searchResponse, route: route)
    }

    // MARK: - Stop Annotation Delegate

    func isStopBookmarked(_ stop: Stop) -> Bool {
        annotationAdapter.isStopBookmarked(stop)
    }

    var iconFactory: StopIconFactory {
        annotationAdapter.iconFactory
    }

    var clustersStops: Bool {
        annotationAdapter.clustersStops
    }

    func hasAlert(for stop: Stop) -> Bool {
        annotationAdapter.hasAlert(for: stop)
    }

    // MARK: - MKMapViewDelegate

    public func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        cameraCoordinator.handleRegionDidChange(in: mapView)
    }

    public func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
        selectionCoordinator.handleDidSelectAnnotation(annotation)
    }

    public func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        selectionCoordinator.handleDidSelectView(view, in: mapView)
    }

    public func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
        selectionCoordinator.handleDidDeselectView(view, in: mapView)
    }

    public func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        annotationAdapter.annotationView(for: annotation, in: mapView)
    }

    public func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        overlayManager.renderer(for: overlay, in: mapView)
    }

    // MARK: - RegionsServiceDelegate

    public func regionsService(_ service: RegionsService, updatedRegionsList regions: [Region]) {
        Task { @MainActor [weak self] in
            await self?.cameraCoordinator.renderRegionsOnMap()
        }
    }

    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        cameraCoordinator.cancelUIKitStopsRequest()
        cameraCoordinator.cancelScheduledStopsRequest()
        cameraCoordinator.frameRegion(region)
    }

    // MARK: - User-Dropped Pins

    public var userAnnotations: [UserDroppedPin] {
        selectionCoordinator.userAnnotations
    }

    public func userPressedMap(_ gesture: UILongPressGestureRecognizer) {
        selectionCoordinator.userPressedMap(gesture)
    }

    public func removeUserAnnotation(_ annotation: UserDroppedPin) {
        selectionCoordinator.removeUserAnnotation(annotation)
    }

    public func findUserPin(for mapItem: MKMapItem) -> UserDroppedPin? {
        selectionCoordinator.findUserPin(for: mapItem)
    }

    public func mapItem(for annotation: UserDroppedPin) -> MKMapItem? {
        selectionCoordinator.mapItem(for: annotation)
    }

    // MARK: - Data Loading

    static let cachedStopReadLimit = MapCameraCoordinator.cachedStopReadLimit

    func requestStops(in region: MKCoordinateRegion) async {
        await cameraCoordinator.requestStops(in: region)
    }

    func requestDataForMapRegion() async {
        await cameraCoordinator.requestDataForMapRegion()
    }

    @objc func requestDataForMapRegion(_ timer: Timer) {
        cameraCoordinator.triggerUIKitStopsRequest()
    }

    func scheduleStopsRequest(in region: MKCoordinateRegion) {
        cameraCoordinator.scheduleStopsRequest(in: region)
    }

    func cancelScheduledStopsRequest() {
        cameraCoordinator.cancelScheduledStopsRequest()
    }
}

// MARK: - LocationServiceDelegate

extension MapRegionManager: LocationServiceDelegate {
    public func locationService(_ service: LocationService, authorizationStatusChanged status: CLAuthorizationStatus) {
        mapView.showsUserLocation = false
        mapView.showsUserLocation = service.isLocationUseAuthorized
    }

    public func locationService(_ service: LocationService, locationChanged location: CLLocation) {
        // nop.
    }

    public func locationService(_ service: LocationService, headingChanged heading: CLHeading?) {
        annotationAdapter.updateUserHeadingDisplay()
    }
}

// MARK: - AgencyAlertsDelegate

extension MapRegionManager: AgencyAlertsDelegate {
    public func agencyAlertsUpdated() {
        annotationAdapter.agencyAlertsUpdated()
    }
}

extension Notification.Name {
    /// Posted (object: the `MapRegionManager`) when agency alerts load, so the
    /// SwiftUI map, which has no annotation views to refresh, draws its pins again.
    static let mapStopAlertsDidChange = Notification.Name("OBAMapStopAlertsDidChange")
}
