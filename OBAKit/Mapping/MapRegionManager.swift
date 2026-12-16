//
//  MapRegionManager.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//
// swiftlint:disable file_length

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

// MARK: - MapRegionManager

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

public class MapRegionManager: NSObject,
    MKMapViewDelegate,
    RegionsServiceDelegate,
    StopAnnotationDelegate {

    public static let DefaultLoadDataRegionFudgeFactor: Double = 1.1

    /// Stops load wider under VoiceOver, which reads the map's pins one by one.
    static let VoiceOverLoadDataRegionFudgeFactor: Double = 1.5

    /// How much wider the map panel looks when the visible area has no stops.
    ///
    /// The panel opens on the rider at street zoom (`zoomLevelForCurrentLocation`),
    /// about 300 m across with the sheet covering half of it. Standing farther
    /// than ~150 m from a stop, the 1.1× load found nothing, so a new rider's
    /// first map after onboarding or a region change had no pins and no Nearby
    /// section, and recentring couldn't help because the camera was already
    /// there. The classic map's Nearby list offers "Expand search" for this,
    /// at the same 3×.
    static let expandedSearchFudgeFactor: Double = 3.0

    /// The 'fudge factor' around the current size of the map's
    /// visible region when loading map data. This will mean that we load some
    /// stops that are just outside of the visible bounds of the screen, which mean
    /// that stops should (fingers crossed) seem to load instantly.
    ///
    /// The number of stops loaded is still limited by the server, see `RESTAPIService.getStops` for details.
    /// Note, that this is a `preferred` value. `MapRegionManager` may or may not respect this value.
    /// The default value may be accessed as a constant, `MapRegionManager.DefaultLoadDataRegionFudgeFactor`.
    ///
    /// By default, this value is set to `1.1x`, but should be adjusted depending on user context, such as:
    /// - If no stops were loaded within the given region, you could set this value to something higher and attempt to load data again.
    /// - In low-density geographic regions, you may want to set this value higher in order to display a full list of stops.
    /// - When VoiceOver is enabled, it can be reasonably assumed that the user won't be visually overloaded with
    /// the map being full of annotations, therefore loading more stops is encouraged.
    public var preferredLoadDataRegionFudgeFactor: Double = MapRegionManager.DefaultLoadDataRegionFudgeFactor

    private let application: Application

    private var regionChangeRequestTimer: Timer?

    /// In-flight stop fetch started by `requestDataForMapRegion(_:)`.
    private var uiKitStopsRequestTask: Task<Void, Never>?

    /// Monotonic token used to discard stale or cancelled `requestStops(in:)` results.
    private var stopsRequestGeneration: UInt64 = 0

    /// Debounced request task for SwiftUI hosts driving `scheduleStopsRequest(in:)`.
    private var pendingStopsRequestTask: Task<Void, Never>?

    /// In-flight stops-for-route fetch started by `loadSearchResponse(_:route:)`.
    private var routeSearchTask: Task<Void, Never>?

    private var userLocationAnnotationView: PulsingAnnotationView? {
        didSet {
            updateUserHeadingDisplay()
        }
    }

    public let mapView: MKMapView = {
        let mapView = MKMapView()
        mapView.mapType = .mutedStandard
        mapView.showsUserLocation = true
        mapView.isRotateEnabled = false
        // `pointOfInterestFilter` / `selectableMapFeatures` are applied in
        // `applyPointsOfInterestVisibility()` once UserDefaults is registered.

        return mapView
    }()

    // MARK: - User Defaults

    /// This user defaults key points to a value that indicates whether stop annotation views should
    /// show labels underneath them enumerating the routes served by that stop.
    public static let mapViewShowsStopAnnotationLabelsDefaultsKey = "mapRegionManager.mapViewShowsStopAnnotationLabels"

    /// Whether the map view displays current traffic conditions.
    ///
    /// `true` by default.
    public var mapViewShowsTraffic: Bool {
        get {
            MapDisplaySettings.effectiveShowsTraffic(displaySettings.showsTraffic)
        }
        set {
            displaySettings.showsTraffic = newValue
            mapView.showsTraffic = newValue
        }
    }

    /// Show Scale, Show Traffic and Show Heading, shared with the map panel.
    private var displaySettings: MapDisplaySettings {
        MapDisplaySettings(userDefaults: application.userDefaults)
    }

    /// Whether the map view displays a scale indicator while zooming.
    ///
    /// `true` by default.
    public var mapViewShowsScale: Bool {
        get { displaySettings.showsScale }
        set {
            displaySettings.showsScale = newValue
            mapView.showsScale = newValue
        }
    }

    /// Whether the map view shows the direction the user is currently facing in.
    ///
    /// Defaults to `true`.
    public var mapViewShowsHeading: Bool {
        get { displaySettings.showsHeading }
        set {
            displaySettings.showsHeading = newValue
            userLocationAnnotationView?.headingImageView.isHidden = !newValue
        }
    }

    /// Whether Apple MapKit Points of Interest (restaurants, shops, etc.) appear
    /// on the browse map. Riders complained about clutter; this is the Map sheet
    /// / Settings preference that turns them off (#1246).
    ///
    /// `true` by default — matches MapKit's stock appearance.
    public var mapViewShowsPointsOfInterest: Bool {
        get { application.userDefaults.bool(forKey: Self.mapViewShowsPointsOfInterestKey) }
        set {
            guard mapViewShowsPointsOfInterest != newValue else { return }
            application.userDefaults.set(newValue, forKey: Self.mapViewShowsPointsOfInterestKey)
            visibilityState.showsPointsOfInterest = newValue
            applyPointsOfInterestVisibility()
            NotificationCenter.default.post(name: .mapPointsOfInterestVisibilityDidChange, object: nil)
        }
    }

    /// UserDefaults key for ``mapViewShowsPointsOfInterest``. Public so Settings
    /// and tests can address the same store the Map sheet writes.
    public static let mapViewShowsPointsOfInterestKey = "mapRegionManager.mapViewShowsPointsOfInterest"

    /// Applies the current POI preference to `mapView`. Also drops
    /// `.pointsOfInterest` from `selectableMapFeatures` when hidden so riders
    /// can't still tap ghosts that aren't drawn.
    func applyPointsOfInterestVisibility() {
        if mapViewShowsPointsOfInterest {
            mapView.pointOfInterestFilter = .includingAll
            mapView.selectableMapFeatures = [.physicalFeatures, .pointsOfInterest]
        } else {
            mapView.pointOfInterestFilter = .excludingAll
            mapView.selectableMapFeatures = [.physicalFeatures]
        }
    }

    /// Provides storage for the last visible map rect of the map view.
    ///
    /// In the event that this value is unavailable, the getter will try to offer up an alternative,
    /// such as the current region's service rect.
    public var lastVisibleMapRect: MKMapRect? {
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
    private let lastVisibleMapRectKey = "mapRegionManager.lastVisibleMapRect"

    private let mapViewMapTypeKey = "mapRegionManager.selectedMapType"

    /// Changing this value will also update `mapView`.
    var userSelectedMapType: MKMapType {
        get {
            let rawMapType: Int = application.userDefaults.integer(forKey: mapViewMapTypeKey)
            return MKMapType(rawValue: UInt(rawMapType)) ?? .mutedStandard
        } set {
            application.userDefaults.set(newValue.rawValue, forKey: mapViewMapTypeKey)
            mapView.mapType = newValue
        }
    }

    // MARK: - Init

    public init(application: Application) {
        self.application = application

        application.userDefaults.register(defaults: [
            mapViewMapTypeKey: MKMapType.mutedStandard.rawValue,
            MapRegionManager.mapViewShowsStopAnnotationLabelsDefaultsKey: true,
            MapRegionManager.mapViewShowsPointsOfInterestKey: true,
        ])

        super.init()

        application.locationService.addDelegate(self)
        application.regionsService.addDelegate(self)
        application.alertsStore.addDelegate(self)

        mapView.showsUserLocation = application.locationService.isLocationUseAuthorized
        mapView.showsScale = mapViewShowsScale
        mapView.showsTraffic = mapViewShowsTraffic
        mapView.mapType = userSelectedMapType
        currentVisibleMapRect = mapView.visibleMapRect
        applyPointsOfInterestVisibility()

        visibilityState = MapLayerVisibilityState(
            showsPointsOfInterest: mapViewShowsPointsOfInterest,
            rentalRangeFilter: rentalRangeFilter
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(mapLayerAvailabilityDidChangeNotification(_:)),
            name: .mapLayerAvailabilityDidChange,
            object: nil
        )

        registerAnnotationViews(mapView: mapView)

        mapView.delegate = self

        Task { @MainActor [weak self] in
            await self?.renderRegionsOnMap()
        }
    }

    isolated deinit {
        mapView.delegate = nil
        mapView.removeAllAnnotations()
        delegates.removeAllObjects()
        application.locationService.removeDelegate(self)
        application.regionsService.removeDelegate(self)
        application.alertsStore.removeDelegate(self)
        cancelUIKitStopsRequest()
        pendingStopsRequestTask?.cancel()
        routeSearchTask?.cancel()

        // Cancel all ongoing geocoding operations
        for geocoder in activeGeocoders.values {
            geocoder.cancelGeocode()
        }
        activeGeocoders.removeAll()

        // Clean up user pins
        userAnnotations.removeAll()
        userMapItems.removeAll()
    }

    // MARK: - Global Map Helpers

    public func registerAnnotationViews(mapView: MKMapView) {
        mapView.registerAnnotationView(MKMarkerAnnotationView.self)
        mapView.registerAnnotationView(StopAnnotationView.self)
        mapView.registerAnnotationView(StopClusterAnnotationView.self)
        mapView.registerAnnotationView(PulsingAnnotationView.self)
        mapView.registerAnnotationView(PulsingVehicleAnnotationView.self)
        mapView.registerAnnotationView(RentalAnnotationView.self)
        mapView.registerAnnotationView(RentalClusterAnnotationView.self)
        mapView.registerAnnotationView(BackgroundDotAnnotationView.self)
        mapView.register(UserPinAnnotationView.self, forAnnotationViewWithReuseIdentifier: "UserDroppedPin")
    }

    // MARK: - Background De-emphasis

    /// The stop whose sheet currently occupies the map, or nil when no sheet is up.
    ///
    /// While it is set, every *other* stop, bookmark, and rental marker collapses
    /// into a subtle gray dot that doesn't answer taps, so the selected stop's
    /// route lines and vehicles read against a network that is still legible as
    /// *position* but no longer competes with them. Set by `MapViewController`
    /// when it presents and dismisses the sheet.
    public var stopSheetSelection: StopID? {
        didSet {
            guard oldValue != stopSheetSelection else { return }
            refreshBackgroundAnnotationEmphasis(previousSelection: oldValue)
        }
    }

    /// Whether `annotation` renders as a background dot under `selection`.
    ///
    /// Stops and bookmarks are the manager's own; everything else answers through
    /// the layer that draws it. The route-focus layer declines, so its vehicles
    /// keep their full markers — they are what the sheet came up to show.
    ///
    /// Takes the selection rather than reading `stopSheetSelection`, so the
    /// refresh below can ask the same question of the outgoing selection and the
    /// incoming one.
    private func recedesBehindStopSheet(_ annotation: MKAnnotation, selection: StopID?) -> Bool {
        guard let selection else { return false }
        // The sheet's own stop keeps its pin: it is the anchor that everything
        // else on screen — the route lines, the vehicles, the sheet — describes.
        if let stop = annotation as? Stop, stop.id == selection { return false }
        if let bookmark = annotation as? Bookmark, bookmark.stopID == selection { return false }
        return participatesInBackgroundEmphasis(annotation)
    }

    /// A type test, deliberately blind to the current selection: whether this
    /// annotation is one whose emphasis a stop sheet can change at all.
    private func participatesInBackgroundEmphasis(_ annotation: MKAnnotation) -> Bool {
        if annotation is Stop || annotation is Bookmark { return true }
        return mapLayers.contains { $0.recedesBehindStopSheet(annotation) }
    }

    /// The annotations on the map that would draw differently under `next` than
    /// they do under `previous` — exactly the set the refresh below churns.
    ///
    /// Opening or closing a sheet flips nearly everything, and there is no
    /// avoiding that. A stop-to-stop swap — tapping a second pin while the first
    /// one's sheet is up — flips exactly the two stops involved, and re-adding
    /// the other several hundred markers (`RentalMapLayer.densityBudget` alone
    /// is 500) to hand each one back the view it already had is work the sheet
    /// transition can feel.
    ///
    /// Split out and left internal because the churn itself happens inside
    /// `MKMapView`, which offers nothing to observe it by; this is the seam a
    /// test can assert against.
    func annotationsNeedingEmphasisRefresh(from previous: StopID?, to next: StopID?) -> [MKAnnotation] {
        mapView.annotations.filter {
            recedesBehindStopSheet($0, selection: previous) != recedesBehindStopSheet($0, selection: next)
        }
    }

    /// MapKit asks `viewFor` once, when an annotation is added, so changing the
    /// selection changes nothing for what is already on screen. Removing and
    /// re-adding an annotation is the supported way to force a fresh round trip.
    private func refreshBackgroundAnnotationEmphasis(previousSelection: StopID?) {
        let affected = annotationsNeedingEmphasisRefresh(from: previousSelection, to: stopSheetSelection)
        guard !affected.isEmpty else { return }
        mapView.removeAnnotations(affected)
        mapView.addAnnotations(affected)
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
    public private(set) var currentVisibleMapRect: MKMapRect = .world

    /// Pure visibility and selection state for map layers.
    private(set) var visibilityState = MapLayerVisibilityState()

    /// Synchronizes live availability from registered map layers into `visibilityState`.
    public func synchronizeLayerAvailability(for layerID: String? = nil) {
        if let layerID = layerID, let layer = mapLayer(id: layerID) {
            visibilityState.updateAvailability(layer.availability, id: layerID)
        } else {
            for layer in mapLayers {
                visibilityState.updateAvailability(layer.availability, id: layer.id)
            }
        }
    }

    @objc private func mapLayerAvailabilityDidChangeNotification(_ note: Notification) {
        synchronizeLayerAvailability(for: note.object as? String)
    }

    /// Registered toggleable data layers, in Map sheet order.
    public private(set) var mapLayers: [MapLayer] = []

    /// The UserDefaults key persisting a layer's on/off state.
    public static func mapLayerDefaultsKey(id: String) -> String {
        "mapLayer.\(id).enabled"
    }

    /// Registers a layer, registers its persistence default, and activates it when
    /// its persisted state says on. Layers appear in the Map sheet in registration
    /// order within their group.
    public func registerMapLayer(_ layer: MapLayer) {
        guard !mapLayers.contains(where: { $0.id == layer.id }) else { return }

        application.userDefaults.register(defaults: [
            Self.mapLayerDefaultsKey(id: layer.id): layer.isEnabledByDefault
        ])
        mapLayers.append(layer)

        let persisted = application.userDefaults.bool(forKey: Self.mapLayerDefaultsKey(id: layer.id))
        visibilityState.register(layer: MapLayerDescriptor(layer: layer), persistedEnabled: persisted)

        if isMapLayerEnabled(id: layer.id) {
            layer.activate()
            forwardViewport(to: layer)
        }
    }

    /// Deactivates and removes a layer (e.g. when the region changes to one that
    /// doesn't support it). The persisted preference is kept.
    public func removeMapLayer(id: String) {
        guard let index = mapLayers.firstIndex(where: { $0.id == id }) else { return }
        let layer = mapLayers.remove(at: index)
        if isMapLayerEnabled(id: id) {
            layer.deactivate()
        }
        visibilityState.remove(id: id)
    }

    /// Deactivates and removes a specific layer instance.
    /// Ensures the old instance is deactivated even if a replacement with the same ID is registered.
    public func removeMapLayer(_ layer: MapLayer) {
        if let index = mapLayers.firstIndex(where: { $0 === layer }) {
            let removed = mapLayers.remove(at: index)
            if isMapLayerEnabled(id: removed.id) {
                removed.deactivate()
            }
            visibilityState.remove(id: removed.id)
        } else {
            layer.deactivate()
        }
    }

    public func mapLayer(id: String) -> MapLayer? {
        mapLayers.first { $0.id == id }
    }

    public func isMapLayerEnabled(id: String) -> Bool {
        visibilityState.isEnabled(id: id)
    }

    /// Turns a registered layer on or off and saves the choice. A layer that is
    /// unsupported, or already in the requested state, is left as it is.
    ///
    /// Only layers passed to `registerMapLayer(_:)` can change. For any other ID
    /// this does nothing and saves nothing, and `isMapLayerEnabled(id:)` returns
    /// `false` for it, so a preference set before its layer registers is dropped.
    public func setMapLayerEnabled(_ enabled: Bool, id: String) {
        synchronizeLayerAvailability(for: id)
        guard visibilityState.setEnabled(enabled, id: id) else { return }
        applyMapLayerEnabled(enabled, id: id, layer: mapLayer(id: id))
    }

    private func applyMapLayerEnabled(_ enabled: Bool, id: String, layer: MapLayer?) {
        application.userDefaults.set(enabled, forKey: Self.mapLayerDefaultsKey(id: id))

        if let layer = layer {
            if enabled {
                layer.activate()
                forwardViewport(to: layer)
            } else {
                layer.deactivate()
            }
        }

        NotificationCenter.default.post(name: .mapLayerEnabledStateDidChange, object: id)
        application.analytics?.reportEvent(
            pageURL: "app://localhost/map",
            label: AnalyticsLabels.mapLayerToggled,
            value: "\(id):\(enabled ? "on" : "off")"
        )
    }

    /// Whether a layer tile or toggle can be tapped by the rider.
    /// Unavailable layers cannot be turned on, but an already-enabled layer can always be turned off.
    func canToggleMapLayer(id: String) -> Bool {
        synchronizeLayerAvailability(for: id)
        return visibilityState.canToggle(id: id)
    }

    /// The UserDefaults key persisting the shared rental minimum-range threshold.
    static let rentalMinimumRangeDefaultsKey = "mapLayer.rentals.minimumRangeMeters"

    /// The minimum-range filter shared by the Bikes and Scooters layers — one
    /// threshold, not one per layer.
    ///
    /// It lives here beside the per-layer enablement so `mapLayersDifferFromDefaults`
    /// and `resetMapLayersToDefaults()` cover it, which is what makes the Map
    /// sheet's Reset button honest. No `register(defaults:)` is needed: an unset
    /// key reads as 0, which is exactly `.any`.
    var rentalRangeFilter: RentalRangeFilter {
        get {
            RentalRangeFilter(
                minimumRangeMeters: application.userDefaults.integer(forKey: Self.rentalMinimumRangeDefaultsKey)
            )
        }
        set {
            guard rentalRangeFilter != newValue else { return }
            application.userDefaults.set(newValue.minimumRangeMeters, forKey: Self.rentalMinimumRangeDefaultsKey)
            visibilityState.rentalRangeFilter = newValue

            NotificationCenter.default.post(name: .rentalRangeFilterDidChange, object: nil)
            application.analytics?.reportEvent(
                pageURL: "app://localhost/map",
                label: AnalyticsLabels.rentalRangeFilterChanged,
                value: String(newValue.minimumRangeMeters)
            )
        }
    }

    /// The number of enabled, non-hidden layers — the basemap button's badge.
    public var enabledMapLayerCount: Int {
        synchronizeLayerAvailability()
        return visibilityState.enabledLayerCount
    }

    /// True when any layer's on/off state differs from its default, the rental
    /// range filter is active *and visible*, or Points of Interest are hidden —
    /// drives the Map sheet's Reset affordance. The filter row only renders when
    /// a `.otherModes` layer is registered (rental layers are region-gated), so a
    /// non-zero filter left over from another region must not offer a Reset that
    /// changes nothing on screen.
    public var mapLayersDifferFromDefaults: Bool {
        visibilityState.showsPointsOfInterest = mapViewShowsPointsOfInterest
        visibilityState.rentalRangeFilter = rentalRangeFilter
        synchronizeLayerAvailability()
        return visibilityState.differsFromDefaults
    }

    /// Restores every registered layer to its default on/off state, clears the
    /// rental range filter, and shows Points of Interest again.
    public func resetMapLayersToDefaults() {
        let previousSelections = mapLayers.map { ($0, isMapLayerEnabled(id: $0.id)) }
        rentalRangeFilter = .any
        mapViewShowsPointsOfInterest = true

        for (layer, wasEnabled) in previousSelections {
            guard let current = mapLayer(id: layer.id), current === layer else { continue }
            let targetEnabled = layer.isEnabledByDefault
            guard wasEnabled != targetEnabled else { continue }

            visibilityState.resetSelection(id: layer.id)
            applyMapLayerEnabled(targetEnabled, id: layer.id, layer: layer)
        }
    }

    /// Whether stop annotations should render. True when no stops layer is
    /// registered — the layer row is additive; its absence must not hide stops.
    var isStopsLayerEnabled: Bool {
        visibilityState.isStopsLayerEnabled
    }

    /// Called by `StopsMapLayer` when its toggle flips; re-renders stop annotations.
    func stopsLayerVisibilityDidChange() {
        if isStopsLayerEnabled {
            displayUniqueStopAnnotations()
        } else {
            removeStopAnnotationsPreservingSelection()
        }
    }

    /// Stop IDs the rider is actively looking at — from either a `Stop` or `Bookmark`
    /// annotation selection. Used to preserve callouts when annotations reload.
    private var selectedStopIDs: Set<StopID> {
        Set(mapView.selectedAnnotations.compactMap { annotation -> StopID? in
            if let stop = annotation as? Stop {
                return stop.id
            }
            if let bookmark = annotation as? Bookmark {
                return bookmark.stopID
            }
            return nil
        })
    }

    /// Removes stop annotations for the layer toggle, but never a stop the rider is
    /// actively looking at: a searched or selected stop is explicit user intent and
    /// outranks the browse-layer preference (bookmarks get the same exemption).
    private func removeStopAnnotationsPreservingSelection() {
        let stopsToRemove = mapView.annotations.compactMap { $0 as? Stop }.filter { !selectedStopIDs.contains($0.id) }
        mapView.removeAnnotations(stopsToRemove)
        notifyMapLayersStopMarkersChanged()
    }

    /// Feeds the current viewport to a layer, applying its zoom window: outside
    /// the window the layer receives nil and removes its annotations.
    private func forwardViewport(to layer: MapLayer) {
        let visibleRect = currentVisibleMapRect
        let insideWindow = layer.zoomWindow.contains(visibleHeight: visibleRect.height)
        layer.viewportDidChange(insideWindow ? visibleRect : nil)
    }

    /// Records a new viewport and fans it out to every enabled layer.
    ///
    /// Called by both hosts: `mapView(_:regionDidChangeAnimated:)` on the UIKit
    /// path, and `.onMapCameraChange` on the SwiftUI panel.
    public func mapLayersViewportDidChange(_ rect: MKMapRect) {
        currentVisibleMapRect = rect
        for layer in mapLayers where isMapLayerEnabled(id: layer.id) {
            forwardViewport(to: layer)
        }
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

    // MARK: - Delegates/Search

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

    /// Notifies delegates that data loading has started.
    /// In UI terms, this should mean that a loading indicator is shown in the app.
    private func notifyDelegatesDataLoadingStarted() {
        for delegate in delegates.allObjects {
            delegate.mapRegionManagerDataLoadingStarted?(self)
        }
    }

    /// Notifies delegates that data loading has finished.
    /// In UI terms, this should mean that a loading indicator is hidden in the app.
    private func notifyDelegatesDataLoadingFinished() {
        for delegate in delegates.allObjects {
            delegate.mapRegionManagerDataLoadingFinished?(self)
        }
    }

    /// Instructs delegates to close/dismiss their search UIs.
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

    // MARK: - Setters

    public var bookmarks = [Bookmark]() {
        didSet {
            displayUniqueStopAnnotations()
        }
    }

    public private(set) var stops = [Stop]()

    /// UIKit publish: stores stops and diffs the manager's own `mapView`.
    private func setStops(_ newStops: [Stop]) {
        stops = newStops
        displayUniqueStopAnnotations()
    }

    /// SwiftUI publish: stores stops and notifies delegates, skipping the
    /// offscreen `mapView` diff SwiftUI hosts don't need.
    private func publishStopsToDelegates(_ newStops: [Stop]) {
        stops = newStops
        notifyDelegatesStopsChanged()
    }

    private func displayUniqueStopAnnotations() {
        // When multiple bookmarks exist for the same stop, the last one in the bookmarks array takes precedence
        let bookmarksHash = bookmarks.dedupedByStopID()

        let existingAnnotations = mapView.annotations
        let existingStopIDs = Set(existingAnnotations.compactMap { ($0 as? Stop)?.id })
        let existingBookmarks = existingAnnotations.compactMap { annotation -> StopAnnotationSync.BookmarkRef? in
            guard let bookmark = annotation as? Bookmark else { return nil }
            return StopAnnotationSync.BookmarkRef(id: bookmark.id, stopID: bookmark.stopID)
        }
        let changes = StopAnnotationSync.changes(
            existingStopIDs: existingStopIDs,
            existingBookmarks: existingBookmarks,
            incomingStopIDs: Set(stops.map(\.id)),
            bookmarksByStopID: Dictionary(uniqueKeysWithValues: bookmarksHash.map { ($0.key, $0.value.id) }),
            selectedStopIDs: selectedStopIDs,
            isStopsLayerEnabled: isStopsLayerEnabled,
            preserveStopsOutsideIncoming: searchResponseOverridesStopLoading()
        )

        let stopsToRemove = existingAnnotations.compactMap { $0 as? Stop }
            .filter { changes.stopIDsToRemove.contains($0.id) }
        let bookmarksToRemove = existingAnnotations.compactMap { $0 as? Bookmark }
            .filter { changes.bookmarkIDsToRemove.contains($0.id) }
        let annotationsToRemove: [MKAnnotation] = stopsToRemove + bookmarksToRemove

        for annotation in annotationsToRemove {
            guard mapView.selectedAnnotations.contains(where: { $0 === annotation }) else { continue }
            mapView.deselectAnnotation(annotation, animated: false)
        }
        mapView.removeAnnotations(annotationsToRemove)

        mapView.addAnnotations(bookmarksHash.values.filter { changes.bookmarkIDsToAdd.contains($0.id) })
        mapView.addAnnotations(stops.filter { changes.stopIDsToAdd.contains($0.id) })

        // A bookmark↔stop identity change still needs the surviving view rebound.
        // Only the identity-diff stop IDs — not viewport removals (those annotations
        // are already gone, so scanning for them is wasted main-thread work on every
        // pan). No selected bookmark is among them: one that left was deselected above,
        // and each stop has one bookmark, so none that stayed shares its stop (#1266).
        let affectedStopIDs = Set(bookmarksToRemove.map(\.stopID))
        refreshAnnotationViews(for: Array(affectedStopIDs))
        notifyDelegatesStopsChanged()
        notifyMapLayersStopMarkersChanged()
    }

    private func refreshAnnotationViews(for affectedStopIDs: [StopID]) {
        assert(Thread.isMainThread, "refreshAnnotationViews must be called on the main thread")
        for stopID in affectedStopIDs {
            let newAnnotation = mapView.annotations.first { annotation in
                if let bookmark = annotation as? Bookmark {
                    return bookmark.stopID == stopID
                } else if let stop = annotation as? Stop {
                    return stop.id == stopID
                }
                return false
            }
            guard let annotation = newAnnotation,
                  let view = mapView.view(for: annotation) as? StopAnnotationView else {
                continue
            }

            // Rebinding a selected annotation dismisses its callout; skip it.
            guard !mapView.selectedAnnotations.contains(where: { $0 === annotation }) else {
                continue
            }

            // Re-apply presentation after identity rebinding. The icon flash this
            // PR removes came from MapKit recycling views on unnecessary re-adds,
            // not from `prepareForReuse` (which only clears the label stack).
            view.annotation = annotation
            view.delegate = self
            view.applyPresentation()
            mapViewDelegate?.mapRegionManager(self, customize: view)
        }
    }
    // MARK: - Zoom In Warning

    /// Above this visible-map-rect height (in map points), the map is considered
    /// too zoomed-out to load or display stops. Both the UIKit region-change path
    /// and SwiftUI hosts (via `MapPanelRootView`) gate stop loading on this value
    /// so the two surfaces agree on when stops appear.
    static let requiredHeightToShowStops = 40000.0

    /// How long a camera settle is coalesced before stops are fetched. Shared by
    /// the UIKit `regionChangeRequestTimer` and the SwiftUI `scheduleStopsRequest`
    /// debounce so retuning one surface can't silently leave the other behind.
    static let stopsRequestDebounceInterval: TimeInterval = 0.25

    /// Whether the zoom-in-for-stops warning should show for a map whose
    /// visible `MKMapRect` is `height` map points tall. Exposed so the SwiftUI
    /// `MapPanelRootView` drives its status pill from the same threshold the
    /// UIKit map uses, keeping the two surfaces in agreement.
    public static func shouldShowZoomInWarning(forVisibleMapRectHeight height: Double) -> Bool {
        height > requiredHeightToShowStops
    }

    public var zoomInStatus: Bool {
        MapRegionManager.shouldShowZoomInWarning(forVisibleMapRectHeight: mapView.visibleMapRect.height)
    }

    private func updateZoomWarningOverlay() {
        notifyDelegatesZoomInStatus(status: zoomInStatus)
    }

    // MARK: - Search

    public func cancelSearch() {
        routeSearchTask?.cancel()
        routeSearchTask = nil
        searchResponse = nil
        mapView.removeAllAnnotations()
        mapView.removeOverlays(mapView.overlays)
        reloadStopAnnotations()
        notifyMapLayersAnnotationsCleared()
        notifyMapLayersOverlaysCleared()
        // The wholesale removal took stop markers with it; layers that keep clear
        // of them must stop avoiding markers that are gone.
        notifyMapLayersStopMarkersChanged()
    }

    /// `removeAllAnnotations` strips layer annotations behind the layers' backs;
    /// tell them so their bookkeeping and the map agree again.
    private func notifyMapLayersAnnotationsCleared() {
        for layer in mapLayers where isMapLayerEnabled(id: layer.id) {
            layer.mapAnnotationsWereCleared()
        }
    }

    /// Stops arrive with a fetch, well after the region change that asked for them,
    /// so a layer that has to keep clear of their markers can't learn where they
    /// are from `viewportDidChange`.
    private func notifyMapLayersStopMarkersChanged() {
        for layer in mapLayers where isMapLayerEnabled(id: layer.id) {
            layer.stopMarkersDidChange()
        }
    }

    /// Wholesale overlay removal strips layer overlays behind the layers' backs;
    /// tell each enabled layer so it can re-add its own. Mirrors
    /// `notifyMapLayersAnnotationsCleared()`.
    private func notifyMapLayersOverlaysCleared() {
        for layer in mapLayers where isMapLayerEnabled(id: layer.id) {
            layer.mapOverlaysWereCleared()
        }
    }

    private func searchResponseOverridesStopLoading() -> Bool {
        guard
            let searchResponse = searchResponse,
            searchResponse.results.count == 1
        else { return false }

        return true
    }

    public var searchResponse: SearchResponse? {
        didSet {
            routeSearchTask?.cancel()
            routeSearchTask = nil
            if searchResponseOverridesStopLoading() {
                cancelUIKitStopsRequest()
            }

            guard let searchResponse = searchResponse else {
                return
            }

            guard searchResponse.results.count > 0 else {
                notifyDelegatesNoSearchResults(response: searchResponse)
                return
            }

            guard
                searchResponse.results.count == 1,
                let result = searchResponse.results.first
            else {
                notifyDelegatesDisambiguationRequired(response: searchResponse)
                return
            }

            switch result {
            case let result as MKMapItem:
                displaySearchResult(mapItem: result)
                notifyDelegatesShowSearchResult(response: searchResponse)
            case let result as Route:
                loadSearchResponse(searchResponse, route: result)
            case let result as StopsForRoute:
                displaySearchResult(stopsForRoute: result)
                notifyDelegatesShowSearchResult(response: searchResponse)
            case let result as Stop:
                displaySearchResult(stop: result)
                notifyDelegatesDismissSearch()
            case is VehicleStatus:
                notifyDelegatesShowSearchResult(response: searchResponse)
            default:
                Logger.error("Unhandled search result object! \(result)")
            }
        }
    }

    private func displaySearchResult(mapItem: MKMapItem) {
        mapView.setCenter(mapItem.placemark.coordinate, animated: true)

        // Only add the annotation if it's not a user-dropped pin (to avoid duplicates)
        if findUserPin(for: mapItem) == nil {
            mapView.addAnnotation(mapItem.placemark)
        }

        // Clear searchResponse on next run loop to allow normal stop loading when panning
        DispatchQueue.main.async { [weak self] in
            self?.searchResponse = nil
        }
    }

    private func displaySearchResult(stopsForRoute: StopsForRoute) {
        mapView.removeAllAnnotations()
        notifyMapLayersAnnotationsCleared()

        mapView.addOverlays(stopsForRoute.polylines)
        // `StopsForRoute.stops` is filled in by `HasReferences`; an unresolved
        // payload has no stops to add, and force-unwrapping it here would trap.
        mapView.addAnnotations(stopsForRoute.stops ?? [])
        notifyMapLayersStopMarkersChanged()

        // An unresolved route has no polylines, so its bounding rect is null.
        // Fitting that rect would move the camera to nowhere.
        let mapRect = stopsForRoute.mapRect
        guard !mapRect.isNull else { return }

        let inset: CGFloat = 40.0
        mapView.visibleMapRect = self.mapView.mapRectThatFits(mapRect, edgePadding: mapView.edgePadding(top: inset, horizontal: inset, bottom: 200))
    }

    private func displaySearchResult(stop: Stop) {
        mapView.addAnnotation(stop)
        notifyMapLayersStopMarkersChanged()
        mapView.setCenterCoordinate(centerCoordinate: stop.coordinate, zoomLevel: 18, animated: true)
        mapView.selectAnnotation(stop, animated: false)

        // Clear searchResponse on next run loop to allow normal stop loading when panning
        // The annotation and callout remain visible even after searchResponse is cleared
        DispatchQueue.main.async { [weak self] in
            self?.searchResponse = nil
        }
    }

    // MARK: - Search/Route

    func _loadSearchResponse(_ searchResponse: SearchResponse, route: Route) async {
        guard let apiService = application.apiService else {
            return
        }
        let result = await Self.fetchStops(for: route, from: apiService)
        await showStops(result, for: searchResponse)
    }

    func loadSearchResponse(_ searchResponse: SearchResponse, route: Route) {
        routeSearchTask?.cancel()
        routeSearchTask = nil
        guard let apiService = application.apiService else {
            return
        }
        // `self` is weak and only taken back once the fetch is done, so a fetch in
        // flight doesn't keep the manager alive and the cancel in `deinit` can run.
        routeSearchTask = Task { [weak self] in
            let result = await MapRegionManager.fetchStops(for: route, from: apiService)
            await self?.showStops(result, for: searchResponse)
        }
    }

    private static func fetchStops(for route: Route, from apiService: RESTAPIService) async -> Result<StopsForRoute, Error> {
        do {
            return .success(try await apiService.getStopsForRoute(routeID: route.id).entry)
        } catch {
            return .failure(error)
        }
    }

    /// Shows a route's stops, or the error, if `searchResponse` is still the current search.
    private func showStops(_ result: Result<StopsForRoute, Error>, for searchResponse: SearchResponse) async {
        switch result {
        case .success(let stopsForRoute):
            guard !Task.isCancelled, self.searchResponse === searchResponse else {
                return
            }
            routeSearchTask = nil
            self.searchResponse = SearchResponse(response: searchResponse, substituteResult: stopsForRoute)
        case .failure(let error):
            guard !Task.isCancelled, !error.isCancellation, self.searchResponse === searchResponse else {
                return
            }
            routeSearchTask = nil
            await self.application.displayError(error)
        }
    }

    // MARK: - Stop Annotation Delegate

    private struct RecentHighSeverityAlertsCache {
        let revision: UInt64
        let alerts: [AgencyAlert]
    }

    private var recentHighSeverityAlertsCache: RecentHighSeverityAlertsCache?

    private func currentRecentHighSeverityAlerts() -> [AgencyAlert] {
        // Read `alertsRevision` before `recentHighSeverityAlerts` so a concurrent
        // store update can never tag stale alerts with a newer revision.
        let revision = application.alertsStore.alertsRevision
        if let cached = recentHighSeverityAlertsCache, cached.revision == revision {
            return cached.alerts
        }

        let wasEmpty = recentHighSeverityAlertsCache == nil
        let alerts = application.alertsStore.recentHighSeverityAlerts
        recentHighSeverityAlertsCache = RecentHighSeverityAlertsCache(revision: revision, alerts: alerts)
        if wasEmpty {
            // Drop the snapshot once the current main-runloop pass finishes so
            // pins rendered in the same burst share one evaluation while later
            // passes re-check time-based active periods and the 8-hour window.
            DispatchQueue.main.async { [weak self] in
                self?.recentHighSeverityAlertsCache = nil
            }
        }
        return alerts
    }

    func isStopBookmarked(_ stop: Stop) -> Bool {
        application.userDataStore.findBookmark(stopID: stop.id) != nil
    }

    var iconFactory: StopIconFactory {
        application.stopIconFactory
    }

    var clustersStops: Bool {
        application.userDefaults.bool(forKey: FeatureFlags.clustersStopsKey)
    }

    func hasAlert(for stop: Stop) -> Bool {
        return currentRecentHighSeverityAlerts().contains { $0.applies(to: stop) }
    }

    /// Above this visible-map-rect height (map points), stop pins are too
    /// zoomed-out for their under-pin label. Shared with `MapPanelRootView`.
    ///
    /// 7,000 still showed route lists at a city-block zoom where pins overlap
    /// and the text is unreadable. 5,000 keeps labels for street-level zoom
    /// where they help, and hides them sooner when zoomed out (#132).
    public static let requiredHeightToShowExtraStopData = 5000.0

    /// Height half of the under-pin label gate. Callers combine it with the
    /// standard-map-type and "show labels" default checks.
    public static func shouldShowExtraStopData(forVisibleMapRectHeight height: Double) -> Bool {
        height <= requiredHeightToShowExtraStopData
    }

    /// The full under-pin label gate (standard map + zoomed in + user default on),
    /// shared so every map surface gates labels identically.
    public static func shouldShowStopAnnotationLabels(
        forVisibleMapRectHeight height: Double,
        isStandardMapType: Bool,
        showLabelsDefault: Bool
    ) -> Bool {
        isStandardMapType
            && shouldShowExtraStopData(forVisibleMapRectHeight: height)
            && showLabelsDefault
    }

    var shouldHideExtraStopAnnotationData: Bool {
        // Everything but hybrid/satellite (incl. muted standard) is "standard".
        let isStandardMapType = !(mapView.mapType == .hybrid || mapView.mapType == .satellite)
        return !MapRegionManager.shouldShowStopAnnotationLabels(
            forVisibleMapRectHeight: mapView.visibleMapRect.height,
            isStandardMapType: isStandardMapType,
            showLabelsDefault: application.userDefaults.bool(forKey: MapRegionManager.mapViewShowsStopAnnotationLabelsDefaultsKey)
        )
    }

    // MARK: - Map View Delegate

    /// Applies the current under-pin label gate to every bookmark pin on the map.
    /// Bookmarks stay visible through search, zoom, and a disabled stops layer,
    /// so this must run before those early returns.
    func refreshBookmarkAnnotationLabels() {
        let hideExtra = shouldHideExtraStopAnnotationData
        for annotation in mapView.annotations where annotation is Bookmark {
            if let stopView = mapView.view(for: annotation) as? StopAnnotationView {
                stopView.isHidingExtraStopAnnotationData = hideExtra
            }
        }
    }

    private func reloadStopAnnotations() {
        // Ahead of every early return below, including the search-result guard.
        // The pill states something about the current zoom, so it has to be
        // re-derived on every settle — and a route search suppresses stop
        // reloading without ever clearing `searchResponse` on its own, so a
        // warning updated after that guard freezes until the search is
        // cancelled. Mirrors the ordering `MapPanelRootView.onMapCameraChange`
        // already uses.
        updateZoomWarningOverlay()

        // Bookmark pins are user content, so their label gate must refresh even
        // when stop loading is suppressed by search, zoom, or a disabled layer.
        refreshBookmarkAnnotationLabels()

        if searchResponseOverridesStopLoading() {
            cancelUIKitStopsRequest()
            return
        }

        // The zoom gate applies regardless of the layer toggle: `getStops` with a
        // region-scale bounding box is exactly what the 40,000-height gate prevents.
        guard mapView.visibleMapRect.height <= MapRegionManager.requiredHeightToShowStops else {
            cancelUIKitStopsRequest()
            mapView.removeAnnotations(type: Stop.self)
            notifyMapLayersStopMarkersChanged()
            return
        }

        guard isStopsLayerEnabled else {
            removeStopAnnotationsPreservingSelection()
            // Data still loads even when annotations are hidden: other surfaces
            // (like the nearby stops list) read `stops` directly.
            regionChangeRequestTimer?.invalidate()
            regionChangeRequestTimer = Timer.scheduledTimer(timeInterval: Self.stopsRequestDebounceInterval, target: self, selector: #selector(requestDataForMapRegion(_:)), userInfo: nil, repeats: false)
            return
        }

        for stop in mapView.annotations(in: mapView.visibleMapRect).filter(type: Stop.self) {
            if let stopView = mapView.view(for: stop) as? StopAnnotationView {
                stopView.isHidingExtraStopAnnotationData = shouldHideExtraStopAnnotationData
            }
        }

        regionChangeRequestTimer?.invalidate()

        regionChangeRequestTimer = Timer.scheduledTimer(timeInterval: Self.stopsRequestDebounceInterval, target: self, selector: #selector(requestDataForMapRegion(_:)), userInfo: nil, repeats: false)
    }

    private var isHidingRegions: Bool? {
        didSet {
            if oldValue != isHidingRegions {
                let val = isHidingRegions ?? true
                application.regionsService.regions
                    .compactMap { mapView.view(for: $0) }
                    .forEach { $0.isHidden = val }
            }
        }
    }

    private func reloadRegionAnnotations() {
        isHidingRegions = mapView.visibleMapRect.height <= MapRegionManager.requiredHeightToShowStops
    }

    public func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        lastVisibleMapRect = mapView.visibleMapRect

        reloadRegionAnnotations()
        reloadStopAnnotations()
        mapLayersViewportDidChange(mapView.visibleMapRect)

        for delegate in delegates.allObjects {
            delegate.mapRegionManager?(self, viewportDidSettle: mapView.visibleMapRect)
        }
    }

    public func mapView(_ mapView: MKMapView, didSelect annotation: any MKAnnotation) {
        guard let feature = annotation as? MKMapFeatureAnnotation else { return }

        Task { [weak self] in
            await self?.handleMapFeatureSelection(feature)
        }
    }

    @MainActor
    private func handleMapFeatureSelection(_ feature: MKMapFeatureAnnotation) async {
        let request = MKMapItemRequest(mapFeatureAnnotation: feature)

        do {
            let mapItem = try await request.mapItem

            let searchRequest = SearchRequest(
                query: mapItem.name ?? UserDroppedPin.defaultTitle,
                type: .address
            )
            let response = SearchResponse(
                request: searchRequest,
                results: [mapItem],
                boundingRegion: nil,
                error: nil
            )

            mapView.setCenter(mapItem.placemark.coordinate, animated: true)
            notifyDelegatesShowSearchResult(response: response)

        } catch {
            Logger.error("Failed to fetch map item: \(error)")

            // Fallback: create basic MKMapItem
            let placemark = MKPlacemark(coordinate: feature.coordinate)
            let mapItem = MKMapItem(placemark: placemark)
            mapItem.name = feature.title ?? UserDroppedPin.defaultTitle

            let searchRequest = SearchRequest(
                query: feature.title ?? UserDroppedPin.defaultTitle,
                type: .address
            )
            let response = SearchResponse(
                request: searchRequest,
                results: [mapItem],
                boundingRegion: nil,
                error: nil
            )

            mapView.setCenter(mapItem.placemark.coordinate, animated: true)
            notifyDelegatesShowSearchResult(response: response)
        }
    }

    public func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        mapViewDelegate?.mapView(mapView, didSelect: view)
    }

    public func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
        mapViewDelegate?.mapView(mapView, didDeselect: view)
    }

    public func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        // Ahead of the layer loop: while a stop sheet is up, a receding annotation
        // gets the shared dot instead of the view its owner would have built.
        if recedesBehindStopSheet(annotation, selection: stopSheetSelection) {
            return mapView.dequeueReusableAnnotationView(
                withIdentifier: MKMapView.reuseIdentifier(for: BackgroundDotAnnotationView.self),
                for: annotation
            )
        }

        // Registered layers get first claim on their own annotation (and cluster)
        // types; everything else falls through to the built-in annotation types.
        for layer in mapLayers {
            if let layerView = layer.annotationView(for: annotation, in: mapView) {
                return layerView
            }
        }

        guard let reuseIdentifier = reuseIdentifier(for: annotation) else {
            return nil
        }

        let annotationView = mapView.dequeueReusableAnnotationView(withIdentifier: reuseIdentifier, for: annotation)

        if self.userLocationAnnotationView == nil, let userLocation = annotationView as? PulsingAnnotationView {
            userLocation.headingImageView.isHidden = !mapViewShowsHeading
            userLocation.canShowCallout = true
            self.userLocationAnnotationView = userLocation
        }

        if let stopAnnotation = annotationView as? StopAnnotationView {
            stopAnnotation.delegate = self
            stopAnnotation.applyPresentation()
            mapViewDelegate?.mapRegionManager(self, customize: stopAnnotation)
        }

        if reuseIdentifier == "UserDroppedPin", let markerView = annotationView as? UserPinAnnotationView {
            markerView.animatesWhenAdded = true
            markerView.canShowCallout = false
            markerView.markerTintColor = ThemeColors.shared.brand

            if let userPin = annotation as? UserDroppedPin {
                markerView.onTap = { [weak self] in
                    self?.notifyDelegatesUserAnnotationSelected(userPin)
                }
            }
        }

        return annotationView
    }

    private func reuseIdentifier(for annotation: MKAnnotation) -> String? {
        switch annotation {
        case is Bookmark: return MKMapView.reuseIdentifier(for: StopAnnotationView.self)
        case is MKUserLocation: return self.userLocationAnnotationReuseIdentifier
        case is Region: return MKMapView.reuseIdentifier(for: MKMarkerAnnotationView.self)
        case is Stop: return MKMapView.reuseIdentifier(for: StopAnnotationView.self)
        case is UserDroppedPin: return "UserDroppedPin"
        case let cluster as MKClusterAnnotation where StopCluster.isStopCluster(cluster):
            return MKMapView.reuseIdentifier(for: StopClusterAnnotationView.self)
        default: return nil
        }
    }

    // On iOS 14, use the default MKUserLocationView because it will display imprecise locations elegantly.
    private var userLocationAnnotationReuseIdentifier: String? {
        // Use the default MKUserLocationView when the user has only authorized imprecise location access.
        if application.locationService.accuracyAuthorization == .reducedAccuracy {
            return nil
        }
        else {
            return MKMapView.reuseIdentifier(for: PulsingAnnotationView.self)
        }
    }

    public func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        // Layers get first claim, mirroring `viewFor annotation`. This loop MUST
        // precede the `as? MKPolyline` branch below: a layer's overlay can be an
        // `MKPolyline` subclass, which that branch would otherwise claim and paint
        // as a generic 3pt brand-colored stroke.
        //
        // Deliberately unfiltered by enablement, exactly like the annotation path:
        // `deactivate()` is what removes a layer's overlays. Gating here on the
        // UserDefaults flag would leave a stale overlay falling through to the
        // generic branch instead of its own renderer.
        for layer in mapLayers {
            if let layerRenderer = layer.renderer(for: overlay, in: mapView) {
                return layerRenderer
            }
        }

        if let overlay = overlay as? MKPolyline {
            let renderer = MKPolylineRenderer(polyline: overlay)
            renderer.strokeColor = ThemeColors.shared.brand.withAlphaComponent(0.75)
            renderer.lineWidth = 3.0
            renderer.lineCap = .round

            return renderer
        }

        // Previously `fatalError()`. An unexpected overlay type is not worth
        // aborting a transit app over — log it and draw nothing.
        Logger.error("No renderer for overlay of type \(type(of: overlay)); drawing nothing.")
        return MKOverlayRenderer(overlay: overlay)
    }

    // MARK: - Regions

    public func regionsService(_ service: RegionsService, updatedRegionsList regions: [Region]) {
        Task { @MainActor [weak self] in
            await self?.renderRegionsOnMap()
        }
    }

    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        guard let rect = LaunchMapCamera.validServiceRect(for: region) else { return }
        mapView.setVisibleMapRect(rect, animated: true)
    }

    @MainActor
    private func renderRegionsOnMap() async {
        mapView.updateAnnotations(with: application.regionsService.regions)
    }

    // MARK: - User-dropped pin
    // Made this public so can be accessed in MapViewController
    public private(set) var userAnnotations: [UserDroppedPin] = []
    // Dictionary mapping pin -> data
    private var userMapItems: [UserDroppedPin: MKMapItem] = [:]
    // Dictionary to track ongoing geocoding operations
    private var activeGeocoders: [UserDroppedPin: CLGeocoder] = [:]

    public func userPressedMap(_ gesture: UILongPressGestureRecognizer) {
        let touchPoint = gesture.location(in: mapView)
        let coordinate = mapView.convert(touchPoint, toCoordinateFrom: mapView)

        // Check if long-press is near an existing pin - if so, remove it.
        // This 44pt radius provides a larger touch target than the pin marker itself,
        // making it easier for users to remove pins without precise tapping.
        for pin in userAnnotations {
            let pinPoint = mapView.convert(pin.coordinate, toPointTo: mapView)
            let distance = hypot(touchPoint.x - pinPoint.x, touchPoint.y - pinPoint.y)

            if distance <= 44.0 {
                removeUserAnnotation(pin)
                return
            }
        }

        // Create new pin
        setUserAnnotation(coordinate: coordinate, title: nil, subtitle: nil)

        // Limit stored pins to prevent unbounded growth
        limitStoredPins(maxPins: 10)
    }
}

// MARK: - User-dropped pin management

extension MapRegionManager {
    /// Removes a specific user-dropped pin from the map and cleans up associated data
    public func removeUserAnnotation(_ annotation: UserDroppedPin) {
        // Notify delegates first (so UI can dismiss while data is still vaguely valid, though irrelevant)
        notifyDelegatesUserAnnotationRemoved(annotation)

        // Cancel any ongoing geocoding for this annotation
        if let geocoder = activeGeocoders[annotation] {
            geocoder.cancelGeocode()
            activeGeocoders.removeValue(forKey: annotation)
        }

        // Remove from data structures first
        userAnnotations.removeAll { $0 === annotation }
        userMapItems.removeValue(forKey: annotation)

        // Remove from map view last (visual removal)
        mapView.removeAnnotation(annotation)
    }

    /// Limits the number of stored pins to prevent unbounded growth
    /// - Parameter maxPins: Maximum number of pins to keep (default: 10)
    private func limitStoredPins(maxPins: Int = 10) {
        guard userAnnotations.count > maxPins else { return }

        // Remove oldest pins (first in array)
        let pinsToRemove = userAnnotations.prefix(userAnnotations.count - maxPins)

        for pin in pinsToRemove {
            // Cancel any ongoing geocoding
            if let geocoder = activeGeocoders[pin] {
                geocoder.cancelGeocode()
                activeGeocoders.removeValue(forKey: pin)
            }

            // Clean up data
            userMapItems.removeValue(forKey: pin)
            mapView.removeAnnotation(pin)
        }

        userAnnotations.removeFirst(userAnnotations.count - maxPins)
    }

    /// Finds a user-dropped pin for a given MKMapItem
    /// - Parameter mapItem: The map item to find the associated pin for
    /// - Returns: The pin associated with this map item, or nil
    public func findUserPin(for mapItem: MKMapItem) -> UserDroppedPin? {
        // First try to find by object identity
        if let pin = userMapItems.first(where: { $0.value === mapItem })?.key {
            return pin
        }

        // Fallback: find by coordinate matching
        let coord = mapItem.placemark.coordinate
        return userMapItems.first { (_, item) in
            let itemCoord = item.placemark.coordinate
            return abs(itemCoord.latitude - coord.latitude) < 0.0001 &&
                   abs(itemCoord.longitude - coord.longitude) < 0.0001
        }?.key
    }

    /// Entrypoint for displaying a user-driven search result on the map
    /// - Parameters:
    ///   - coordinate: The coordinate of the search result
    ///   - title: Optional title; it will be overwritten
    ///   - subtitle: Optional subtitle; it will be overwritten
    private func setUserAnnotation(coordinate: CLLocationCoordinate2D, title: String?, subtitle: String?) {
        let annotation = UserDroppedPin()
        annotation.coordinate = coordinate
        annotation.title = title ?? UserDroppedPin.defaultTitle
        annotation.subtitle = subtitle ?? "Lat: \(coordinate.latitude), Lon: \(coordinate.longitude)"

        // Add to array
        self.userAnnotations.append(annotation)
        mapView.addAnnotation(annotation)

        reverseGeocodeLocation(coordinate: coordinate, annotation: annotation)
    }

    private func reverseGeocodeLocation(coordinate: CLLocationCoordinate2D, annotation: UserDroppedPin) {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)

        // Use a local geocoder so multiple dropped pins can be reverse geocoded concurrently.
        let geocoder = CLGeocoder()

        // Track this geocoder so we can cancel it if needed
        activeGeocoders[annotation] = geocoder

        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, error in
            // CLGeocoder invokes its completion handler on the main thread.
            MainActor.assumeIsolated {
                self?.handleGeocodeResult(annotation: annotation, placemarks: placemarks, error: error)
            }
        }
    }

    private func handleGeocodeResult(annotation: UserDroppedPin, placemarks: [CLPlacemark]?, error: Error?) {
        // Remove from active geocoders
        activeGeocoders.removeValue(forKey: annotation)

        // Verify this annotation still exists in our array (not removed)
        guard self.userAnnotations.contains(where: { $0 === annotation }) else {
            return
        }

        if let error = error {
            // Check if it was cancelled
            if (error as NSError).code == CLError.geocodeCanceled.rawValue {
                return
            }
            Logger.error("Geocoding error: \(error.localizedDescription)")
            annotation.title = UserDroppedPin.defaultTitle
            annotation.subtitle = OBALoc(
                "map_controller.dropped_pin_no_details",
                value: "Could not retrieve location details",
                comment: "Subtitle of a pin the user dropped on the map when looking up its address failed."
            )
            return
        }

        guard let placemark = placemarks?.first else {
            annotation.title = UserDroppedPin.defaultTitle
            return
        }

        // Update annotation with location details
        self.updateAnnotation(annotation, with: placemark)

        // Create and Store MapItem
        let mapItem = MKMapItem(placemark: MKPlacemark(placemark: placemark))
        mapItem.name = annotation.title // Ensure the MapItem has the name we just generated

        // Store in Dictionary
        self.userMapItems[annotation] = mapItem

        // Trigger the initial "Open Sheet" behavior via SearchResponse
        // This mimics the "search" behavior to open the sheet immediately upon drop
        let query = annotation.title ?? "User Dropped Pin"
        let request = SearchRequest(query: query, type: .address)
        let response = SearchResponse(request: request, results: [mapItem], boundingRegion: nil, error: nil)
        self.searchResponse = response

        // Clear searchResponse on next run loop to allow normal stop loading when panning
        DispatchQueue.main.async { [weak self] in
            self?.searchResponse = nil
        }
    }

    // Helper to retrieve item
    public func mapItem(for annotation: UserDroppedPin) -> MKMapItem? {
        return userMapItems[annotation]
    }

    private func updateAnnotation(_ annotation: UserDroppedPin, with placemark: CLPlacemark) {
        // Build the title from available components
        var titleComponents: [String] = []

        if let name = placemark.name {
            titleComponents.append(name)
        } else if let thoroughfare = placemark.thoroughfare {
            titleComponents.append(thoroughfare)
        } else if let locality = placemark.locality {
            titleComponents.append(locality)
        }

        // Build the subtitle
        var subtitleComponents: [String] = []

        if let locality = placemark.locality {
            subtitleComponents.append(locality)
        }
        if let administrativeArea = placemark.administrativeArea {
            subtitleComponents.append(administrativeArea)
        }
        if let country = placemark.country {
            subtitleComponents.append(country)
        }

        // Set the annotation text
        annotation.title = titleComponents.isEmpty ? UserDroppedPin.defaultTitle : titleComponents.joined(separator: ", ")
        annotation.subtitle = subtitleComponents.joined(separator: ", ")
    }
}

// MARK: - Data Loading

/// Stop fetching, caching, and publishing — the shared engine behind both the
/// UIKit region-change path and the SwiftUI map panel's debounced settles.
/// Split into an extension so the two surfaces' loading code reads as one
/// unit rather than a slab in the middle of the UIKit map-view plumbing.
extension MapRegionManager {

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
        let mapRegion = fudgedRegion(for: region, factor: preferredLoadDataRegionFudgeFactor)

        do {
            guard let stops = try await fetchStops(in: region) else { return }
            guard !Task.isCancelled, generation == stopsRequestGeneration else { return }

            await MainActor.run {
                guard !Task.isCancelled, self.stopsRequestGeneration == generation else { return }
                // Some UI code is dependent on this being changed on Main.
                self.setStops(stops)
            }

            guard !Task.isCancelled, generation == stopsRequestGeneration else { return }
            // Published before caching, so the pins aren't waiting on a SQLite write.
            await saveStopsToCache(stops)
        } catch {
            // A cancelled request isn't a failure. It arrives in more than one
            // shape — Swift's `CancellationError`, or a URLSession
            // `NSError`/`URLError` carrying `NSURLErrorCancelled` — so match
            // `scheduleStopsRequest` and check both rather than a typed catch.
            // Otherwise panning quickly across uncached area pops an error
            // bulletin for a request the user themselves superseded.
            if Task.isCancelled || error.isCancellation || generation != stopsRequestGeneration { return }

            Logger.error("API stop request failed, attempting cache fallback: \(error)")

            // On API failure, try serving from cache before showing error.
            let cachedStops = await cachedStops(in: mapRegion)
            if Task.isCancelled || generation != stopsRequestGeneration { return }
            if !cachedStops.isEmpty {
                await MainActor.run {
                    guard !Task.isCancelled, self.stopsRequestGeneration == generation else { return }
                    self.setStops(cachedStops)
                }
                return
            }
            await self.application.displayError(error)
        }
    }

    /// The most stops one cached read returns, nearest the centre first. With a
    /// whole region synced (#1555) the box can hold hundreds; the panel keeps
    /// only the 400 nearest anyway (`MapStopsObserver`'s render cap).
    static let cachedStopReadLimit = 400

    /// Reads cached stops for `mapRegion` (already fudge-factor expanded) from
    /// `StopCacheRepository`, using a bounding-box query capped at
    /// `cachedStopReadLimit`. Returns `[]` when the repository or current region
    /// is unavailable, or nothing is cached.
    ///
    /// The read and decode run off the main actor: with a full cache they take
    /// milliseconds that panning shouldn't pay.
    ///
    /// See: https://github.com/OneBusAway/onebusaway-ios/issues/62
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

    /// Persists `stops` to `StopCacheRepository` for offline use.
    /// The write runs in a detached task, off the main actor: a long hold on
    /// the shared database queue (e.g. behind a `VACUUM`) must not stall the
    /// map. Callers await it, so `refreshStopCache` still writes before its
    /// caller re-serves from the cache.
    /// See: https://github.com/OneBusAway/onebusaway-ios/issues/62
    private func saveStopsToCache(_ stops: [Stop]) async {
        guard let regionId = application.currentRegion?.regionIdentifier,
              let repository = application.stopCacheRepository else { return }
        await Task.detached(priority: .userInitiated) {
            repository.saveStops(stops, regionId: regionId)
        }.value
    }

    /// Fetches stops, caches them, and returns the set so callers can publish it
    /// directly when the cache can't (e.g. the database failed to open). Returns
    /// `nil` when no API service is configured; rethrows network errors.
    private func refreshStopCache(in region: MKCoordinateRegion) async throws -> [Stop]? {
        guard let stops = try await fetchStops(in: region) else { return nil }
        await saveStopsToCache(stops)
        return stops
    }

    /// Fetches stops for `region`, applying the shared fudge factor and bracketing
    /// the call with the loading-started/finished delegate notifications.
    ///
    /// Neither caches nor publishes: `requestStops` publishes before writing to
    /// SQLite so its pins don't wait on the write, while `refreshStopCache`
    /// caches first and republishes from the cache band. Keeping that choice with
    /// the callers is the only reason this is separate from `refreshStopCache`.
    ///
    /// Returns `nil` when no API service is configured — callers must be able to
    /// tell "nothing was attempted" from "the fetch succeeded and this region
    /// genuinely has no stops", because only the latter should be published.
    private func fetchStops(in region: MKCoordinateRegion, fudgeFactor: Double? = nil) async throws -> [Stop]? {
        guard let apiService = application.apiService else { return nil }

        await MainActor.run {
            notifyDelegatesDataLoadingStarted()
        }
        defer {
            Task { @MainActor in
                notifyDelegatesDataLoadingFinished()
            }
        }

        let mapRegion = fudgedRegion(for: region, factor: fudgeFactor ?? preferredLoadDataRegionFudgeFactor)
        return try await apiService.getStops(region: mapRegion).list
    }

    /// Applies the network fudge-factor expansion to `region`, so the cache
    /// read covers the same bounds the network fetches and saves.
    private func fudgedRegion(for region: MKCoordinateRegion, factor: Double) -> MKCoordinateRegion {
        var mapRegion = region
        mapRegion.span.latitudeDelta *= factor
        mapRegion.span.longitudeDelta *= factor
        return mapRegion
    }

    /// Publishes cached stops for `region` immediately (instant revisits),
    /// publishing only the latest region — neighborhood persistence lives in
    /// `MapStopsObserver`. Returns `true` if it published a non-empty set; a
    /// cache miss or cancelled task is a no-op that returns `false`.
    @discardableResult
    private func serveCachedStops(in region: MKCoordinateRegion) async -> Bool {
        // Bail before the SQLite bounding-box query when the task is already
        // cancelled — a settle superseded by a newer one shouldn't pay for a
        // GRDB read whose result would be thrown away.
        guard !Task.isCancelled else { return false }
        let cachedStops = await cachedStops(in: fudgedRegion(for: region, factor: preferredLoadDataRegionFudgeFactor))
        guard !cachedStops.isEmpty, !Task.isCancelled else { return false }

        await MainActor.run {
            self.publishStopsToDelegates(cachedStops)
        }
        return true
    }

    /// UIKit entrypoint: loads stops for the manager's own `mapView` region.
    func requestDataForMapRegion() async {
        await requestStops(in: mapView.region)
    }

    @objc func requestDataForMapRegion(_ timer: Timer) {
        cancelUIKitStopsRequest()
        let generation = stopsRequestGeneration
        uiKitStopsRequestTask = Task(priority: .utility) { [weak self] in
            guard let self, !Task.isCancelled, self.stopsRequestGeneration == generation else { return }
            await self.requestDataForMapRegion()
        }
    }

    private func cancelUIKitStopsRequest() {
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
        if searchResponseOverridesStopLoading() {
            cancelScheduledStopsRequest()
            return
        }

        pendingStopsRequestTask?.cancel()
        pendingStopsRequestTask = Task { [weak self] in
            guard let self else { return }

            // Publish the band around this region immediately (before the
            // debounce), so a settle over a recently-viewed area shows pins
            // without waiting on the network.
            let servedFromCache = await self.serveCachedStops(in: region)

            try? await Task.sleep(for: .seconds(Self.stopsRequestDebounceInterval))
            guard !Task.isCancelled else { return }

            do {
                // Refresh the cache, but don't publish the raw response —
                // publishing the narrower network region between two band
                // publishes flickers the band's outer pins.
                // `nil` means no API service, so nothing was fetched and there is
                // nothing to publish — bail rather than blanking a band that
                // already has pins. An *empty* result is different: the fetch
                // succeeded and this region really has no stops, so it must be
                // published so `stops` stops describing the region we left.
                guard let fetched = try await self.refreshStopCache(in: region), !Task.isCancelled else { return }

                // Nothing in view: look wider once before showing an empty map.
                if await self.publishWidenedStopsIfEmpty(fetched, in: region) {
                    return
                }

                if self.application.stopCacheRepository == nil {
                    // No cache to round-trip through, so publish directly —
                    // otherwise the map would show no pins at all.
                    await MainActor.run { self.publishStopsToDelegates(fetched) }
                } else {
                    // Re-serve the band with the fresh stops: band → band, a
                    // clean incremental add, never band → narrow → band.
                    let republished = await self.serveCachedStops(in: region)

                    // Cache reads can be empty after a successful fetch (e.g. cache write
                    // failure or missing cache key). Fall back to the fetched stops so the
                    // map isn't left blank, unless the request was cancelled by a newer one.
                    if !republished, !Task.isCancelled {
                        await MainActor.run { self.publishStopsToDelegates(fetched) }
                    }
                }
            } catch {
                // A cancelled request isn't a failure — it's the expected
                // outcome of a newer camera settle superseding this one, and it
                // arrives in several shapes (Swift `CancellationError`, or a
                // URLSession `NSError`/`URLError` with `NSURLErrorCancelled`),
                // so lean on `Error.isCancellation` plus `Task.isCancelled`
                // rather than a typed catch. Surfacing it would pop a modal
                // error bulletin every time the user pans across an uncached
                // area twice in quick succession.
                if Task.isCancelled || error.isCancellation {
                    return
                }
                Logger.error("Map panel stop refresh failed: \(error)")
                // Surface the error only when nothing is on-screen.
                if !servedFromCache {
                    await self.application.displayError(error)
                }
            }
        }
    }

    /// When `fetched` is empty, fetches stops `expandedSearchFudgeFactor` times
    /// wider than `region` and publishes them.
    ///
    /// Returns `true` when the caller has nothing left to do: the wider stops
    /// were published, or the request was superseded while fetching them.
    /// Returns `false` when `fetched` had stops, or the wider search found
    /// none or failed, so the caller publishes `fetched` as usual. The wider
    /// search is best effort, so its failure is never surfaced.
    ///
    /// Published as fetched: the cache band read only covers the default
    /// fudge factor, so re-serving from the cache would drop the wider stops.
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
        await MainActor.run { publishStopsToDelegates(widened) }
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

// MARK: - Location Service Delegate

extension MapRegionManager: LocationServiceDelegate {
    public func locationService(_ service: LocationService, authorizationStatusChanged status: CLAuthorizationStatus) {
        // "reset" this property to change the user location annotation view as needed.
        mapView.showsUserLocation = false
        mapView.showsUserLocation = service.isLocationUseAuthorized
    }

    public func locationService(_ service: LocationService, locationChanged location: CLLocation) {
        // nop.
    }

    public func locationService(_ service: LocationService, headingChanged heading: CLHeading?) {
        updateUserHeadingDisplay()
    }

    private func updateUserHeadingDisplay() {
        guard
            let heading = application.locationService.currentHeading,
            let annotationView = userLocationAnnotationView
        else {
            return
        }

        annotationView.showUserHeading(heading)
    }
}

// MARK: - Agency Alerts Delegate

extension MapRegionManager: AgencyAlertsDelegate {
    /// Pins on screen worked out their alert when they were shown; bring them up
    /// to date, so VoiceOver reads an alert that loaded since.
    public func agencyAlertsUpdated() {
        for annotation in mapView.annotations {
            (mapView.view(for: annotation) as? StopAnnotationView)?.refreshAlert()
        }
        NotificationCenter.default.post(name: .mapStopAlertsDidChange, object: self)
    }
}

extension Notification.Name {
    /// Posted (object: the `MapRegionManager`) when agency alerts load, so the
    /// SwiftUI map, which has no annotation views to refresh, draws its pins again.
    static let mapStopAlertsDidChange = Notification.Name("OBAMapStopAlertsDidChange")
}

// swiftlint:enable file_length
