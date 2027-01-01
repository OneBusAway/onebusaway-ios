//
//  MapSelectionCoordinator.swift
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
import UIKit

/// Coordinates stop-sheet selection emphasis, search result presentation,
/// Apple Maps feature selection, and user-dropped pins with reverse geocoding.
@MainActor
final class MapSelectionCoordinator {

    private let application: Application
    private weak var mapView: MKMapView?

    /// The stop whose sheet currently occupies the map, or nil when no sheet is up.
    var stopSheetSelection: StopID? {
        didSet {
            guard oldValue != stopSheetSelection else { return }
            refreshBackgroundAnnotationEmphasis(previousSelection: oldValue)
        }
    }

    var searchResponse: SearchResponse? {
        didSet {
            handleSearchResponseChanged()
        }
    }

    private var routeSearchTask: Task<Void, Never>?
    private var clearSearchResponseTask: Task<Void, Never>?
    private var mapFeatureSelectionTask: Task<Void, Never>?
    private var mapFeatureSelectionGeneration: UInt = 0
    private var activeMapFeatureRequest: (id: UUID, request: MKMapItemRequest)?

    private(set) var userAnnotations: [UserDroppedPin] = []
    private var userMapItems: [UserDroppedPin: MKMapItem] = [:]
    private var activeGeocoders: [UserDroppedPin: CLGeocoder] = [:]

    // MARK: - Collaborator Callbacks

    var layerParticipatesInBackgroundEmphasis: (MKAnnotation) -> Bool = { _ in false }
    var onCancelUIKitStopsRequest: () -> Void = {}
    var onReloadStopAnnotations: () -> Void = {}
    var onNotifyLayersAnnotationsCleared: () -> Void = {}
    var onNotifyLayersOverlaysCleared: () -> Void = {}
    var onNotifyLayersStopMarkersChanged: () -> Void = {}

    var onNoSearchResults: (SearchResponse) -> Void = { _ in }
    var onDisambiguateSearch: (SearchResponse) -> Void = { _ in }
    var onShowSearchResult: (SearchResponse) -> Void = { _ in }
    var onDismissSearch: () -> Void = {}
    var onUserAnnotationRemoved: (UserDroppedPin) -> Void = { _ in }
    var onDidSelectView: (MKMapView, MKAnnotationView) -> Void = { _, _ in }
    var onDidDeselectView: (MKMapView, MKAnnotationView) -> Void = { _, _ in }

    // MARK: - Init & Teardown

    init(application: Application, mapView: MKMapView) {
        self.application = application
        self.mapView = mapView
    }

    isolated deinit {
        tearDown()
    }

    func tearDown() {
        routeSearchTask?.cancel()
        routeSearchTask = nil
        clearSearchResponseTask?.cancel()
        clearSearchResponseTask = nil
        cancelMapFeatureSelection()

        for geocoder in activeGeocoders.values {
            geocoder.cancelGeocode()
        }
        activeGeocoders.removeAll()
        userAnnotations.removeAll()
        userMapItems.removeAll()
    }

    // MARK: - Background De-emphasis

    /// Whether `annotation` renders as a background dot under `selection`.
    func recedesBehindStopSheet(_ annotation: MKAnnotation, selection: StopID?) -> Bool {
        guard let selection else { return false }
        if let stop = annotation as? Stop, stop.id == selection { return false }
        if let bookmark = annotation as? Bookmark, bookmark.stopID == selection { return false }
        return participatesInBackgroundEmphasis(annotation)
    }

    func recedesBehindCurrentStopSheet(_ annotation: MKAnnotation) -> Bool {
        recedesBehindStopSheet(annotation, selection: stopSheetSelection)
    }

    private func participatesInBackgroundEmphasis(_ annotation: MKAnnotation) -> Bool {
        if annotation is Stop || annotation is Bookmark { return true }
        return layerParticipatesInBackgroundEmphasis(annotation)
    }

    /// The annotations on the map that would draw differently under `next` than
    /// they do under `previous`.
    func annotationsNeedingEmphasisRefresh(from previous: StopID?, to next: StopID?) -> [MKAnnotation] {
        guard let mapView else { return [] }
        return mapView.annotations.filter {
            recedesBehindStopSheet($0, selection: previous) != recedesBehindStopSheet($0, selection: next)
        }
    }

    private func refreshBackgroundAnnotationEmphasis(previousSelection: StopID?) {
        guard let mapView else { return }
        let affected = annotationsNeedingEmphasisRefresh(from: previousSelection, to: stopSheetSelection)
        guard !affected.isEmpty else { return }
        mapView.removeAnnotations(affected)
        mapView.addAnnotations(affected)
    }

    // MARK: - Search

    func searchResponseOverridesStopLoading() -> Bool {
        guard
            let searchResponse,
            searchResponse.results.count == 1
        else { return false }

        return true
    }

    func cancelSearch() {
        routeSearchTask?.cancel()
        routeSearchTask = nil
        clearSearchResponseTask?.cancel()
        clearSearchResponseTask = nil
        cancelMapFeatureSelection()
        searchResponse = nil
        if let mapView {
            mapView.removeAllAnnotations()
            mapView.removeOverlays(mapView.overlays)
        }
        onReloadStopAnnotations()
        onNotifyLayersAnnotationsCleared()
        onNotifyLayersOverlaysCleared()
        onNotifyLayersStopMarkersChanged()
    }

    private func handleSearchResponseChanged() {
        routeSearchTask?.cancel()
        routeSearchTask = nil
        clearSearchResponseTask?.cancel()
        clearSearchResponseTask = nil
        if searchResponse != nil {
            cancelMapFeatureSelection()
        }
        if searchResponseOverridesStopLoading() {
            onCancelUIKitStopsRequest()
        }

        guard let searchResponse else {
            return
        }

        guard searchResponse.results.count > 0 else {
            onNoSearchResults(searchResponse)
            return
        }

        guard
            searchResponse.results.count == 1,
            let result = searchResponse.results.first
        else {
            onDisambiguateSearch(searchResponse)
            return
        }

        switch result {
        case let result as MKMapItem:
            displaySearchResult(mapItem: result)
            onShowSearchResult(searchResponse)
        case let result as Route:
            loadSearchResponse(searchResponse, route: result)
        case let result as StopsForRoute:
            displaySearchResult(stopsForRoute: result)
            onShowSearchResult(searchResponse)
        case let result as Stop:
            displaySearchResult(stop: result)
            onDismissSearch()
        case is VehicleStatus:
            onShowSearchResult(searchResponse)
        default:
            Logger.error("Unhandled search result object! \(result)")
        }
    }

    private func displaySearchResult(mapItem: MKMapItem) {
        if let mapView {
            mapView.setCenter(mapItem.placemark.coordinate, animated: true)

            if findUserPin(for: mapItem) == nil {
                mapView.addAnnotation(mapItem.placemark)
            }
        }

        clearSearchResponseTask?.cancel()
        clearSearchResponseTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            self?.clearSearchResponseTask = nil
            self?.searchResponse = nil
        }
    }

    /// Draws the route's first direction, which is the one its stop list opens on,
    /// or the whole route when it has no directions. Either way the map frames the
    /// whole route, so the other direction is in view when the rider picks it.
    private func displaySearchResult(stopsForRoute: StopsForRoute) {
        guard let mapView else { return }
        mapView.removeAllAnnotations()
        onNotifyLayersAnnotationsCleared()

        let direction = stopsForRoute.directions.first
        mapView.addOverlays(direction?.polylines ?? stopsForRoute.polylines)
        mapView.addAnnotations(direction?.stops ?? stopsForRoute.stops ?? [])
        onNotifyLayersStopMarkersChanged()

        frame(stopsForRoute.mapRect, in: mapView)
    }

    /// Narrows the searched route on the map to `direction`, the one the rider
    /// picked in its stop list. Does nothing once another search has taken the
    /// route's place.
    ///
    /// The map stays where the rider put it while any of the direction's stops is
    /// in view, and frames the direction otherwise.
    func show(direction: StopsForRoute.Direction, of stopsForRoute: StopsForRoute) {
        guard let mapView, (searchResponse?.results.first as? StopsForRoute) === stopsForRoute else { return }
        removeRouteContent(of: stopsForRoute)
        mapView.addOverlays(direction.polylines)
        mapView.addAnnotations(direction.stops)
        onNotifyLayersStopMarkersChanged()

        if !direction.hasStop(in: mapView.visibleMapRect) {
            frame(direction.mapRect, in: mapView)
        }
    }

    /// Takes a searched route's lines and stops off the map, whichever of its
    /// directions is drawn. Everything else on the map stays.
    func removeRouteContent(of stopsForRoute: StopsForRoute) {
        guard let mapView else { return }
        let directions = stopsForRoute.directions
        mapView.removeOverlays(stopsForRoute.polylines + directions.flatMap(\.polylines))
        mapView.removeAnnotations((stopsForRoute.stops ?? []) + directions.flatMap(\.stops))
    }

    private func frame(_ mapRect: MKMapRect, in mapView: MKMapView) {
        guard !mapRect.isNull else { return }

        let inset: CGFloat = 40.0
        mapView.visibleMapRect = mapView.mapRectThatFits(
            mapRect,
            edgePadding: mapView.edgePadding(top: inset, horizontal: inset, bottom: 200)
        )
    }

    private func displaySearchResult(stop: Stop) {
        if let mapView {
            mapView.addAnnotation(stop)
            onNotifyLayersStopMarkersChanged()
            mapView.setCenterCoordinate(centerCoordinate: stop.coordinate, zoomLevel: 18, animated: true)
            mapView.selectAnnotation(stop, animated: false)
        }

        clearSearchResponseTask?.cancel()
        clearSearchResponseTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            self?.clearSearchResponseTask = nil
            self?.searchResponse = nil
        }
    }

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
        routeSearchTask = Task { [weak self] in
            let result = await Self.fetchStops(for: route, from: apiService)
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
            await application.displayError(error)
        }
    }

    // MARK: - Map Selection & Map Features

    func handleDidSelectAnnotation(_ annotation: any MKAnnotation) {
        guard let feature = annotation as? MKMapFeatureAnnotation else { return }

        let request = MKMapItemRequest(mapFeatureAnnotation: feature)
        let requestID = UUID()
        scheduleMapFeatureSelection(
            coordinate: feature.coordinate,
            fallbackTitle: feature.title,
            requestEntry: (id: requestID, request: request)
        ) { [weak self] in
            try await withTaskCancellationHandler {
                try await request.mapItem
            } onCancel: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.cancelMapItemRequest(id: requestID)
                }
            }
        }
    }

    @discardableResult
    func handleMapFeatureSelection(
        coordinate: CLLocationCoordinate2D,
        fallbackTitle: String?,
        resolve: @escaping @MainActor () async throws -> MKMapItem
    ) -> Task<Void, Never> {
        scheduleMapFeatureSelection(
            coordinate: coordinate,
            fallbackTitle: fallbackTitle,
            requestEntry: nil,
            resolve: resolve
        )
    }

    func handleDidSelectView(_ view: MKAnnotationView, in mapView: MKMapView) {
        onDidSelectView(mapView, view)
    }

    func handleDidDeselectView(_ view: MKAnnotationView, in mapView: MKMapView) {
        onDidDeselectView(mapView, view)
    }

    @discardableResult
    private func scheduleMapFeatureSelection(
        coordinate: CLLocationCoordinate2D,
        fallbackTitle: String?,
        requestEntry: (id: UUID, request: MKMapItemRequest)?,
        resolve: @escaping @MainActor () async throws -> MKMapItem
    ) -> Task<Void, Never> {
        cancelMapFeatureSelection()
        let generation = mapFeatureSelectionGeneration
        activeMapFeatureRequest = requestEntry
        let requestID = requestEntry?.id

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performMapFeatureSelection(
                generation: generation,
                coordinate: coordinate,
                fallbackTitle: fallbackTitle,
                requestID: requestID,
                resolve: resolve
            )
        }
        mapFeatureSelectionTask = task
        return task
    }

    private func cancelMapFeatureSelection() {
        mapFeatureSelectionTask?.cancel()
        mapFeatureSelectionTask = nil
        activeMapFeatureRequest?.request.cancel()
        activeMapFeatureRequest = nil
        mapFeatureSelectionGeneration &+= 1
    }

    private func cancelMapItemRequest(id: UUID) {
        guard activeMapFeatureRequest?.id == id else { return }
        activeMapFeatureRequest?.request.cancel()
        activeMapFeatureRequest = nil
    }

    private func performMapFeatureSelection(
        generation: UInt,
        coordinate: CLLocationCoordinate2D,
        fallbackTitle: String?,
        requestID: UUID?,
        resolve: @escaping @MainActor () async throws -> MKMapItem
    ) async {
        defer {
            if let requestID, activeMapFeatureRequest?.id == requestID {
                activeMapFeatureRequest = nil
            }
            if generation == mapFeatureSelectionGeneration {
                mapFeatureSelectionTask = nil
            }
        }

        guard !Task.isCancelled, generation == mapFeatureSelectionGeneration else { return }

        do {
            let mapItem = try await resolve()
            presentMapFeatureResult(
                mapItem: mapItem,
                query: mapItem.name ?? UserDroppedPin.defaultTitle,
                generation: generation
            )
        } catch {
            guard !Task.isCancelled, !error.isCancellation, generation == mapFeatureSelectionGeneration else {
                return
            }

            Logger.error("Failed to fetch map item: \(error)")

            let placemark = MKPlacemark(coordinate: coordinate)
            let mapItem = MKMapItem(placemark: placemark)
            let title = fallbackTitle ?? UserDroppedPin.defaultTitle
            mapItem.name = title
            presentMapFeatureResult(mapItem: mapItem, query: title, generation: generation)
        }
    }

    private func presentMapFeatureResult(mapItem: MKMapItem, query: String, generation: UInt) {
        guard !Task.isCancelled, generation == mapFeatureSelectionGeneration else { return }

        let searchRequest = SearchRequest(
            query: query,
            type: .address
        )
        let response = SearchResponse(
            request: searchRequest,
            results: [mapItem],
            boundingRegion: nil,
            error: nil
        )

        mapView?.setCenter(mapItem.placemark.coordinate, animated: true)
        onShowSearchResult(response)
    }

    // MARK: - User-Dropped Pins

    func userPressedMap(_ gesture: UILongPressGestureRecognizer) {
        guard let mapView else { return }
        let touchPoint = gesture.location(in: mapView)
        let coordinate = mapView.convert(touchPoint, toCoordinateFrom: mapView)

        for pin in userAnnotations {
            let pinPoint = mapView.convert(pin.coordinate, toPointTo: mapView)
            let distance = hypot(touchPoint.x - pinPoint.x, touchPoint.y - pinPoint.y)

            if distance <= 44.0 {
                removeUserAnnotation(pin)
                return
            }
        }

        setUserAnnotation(coordinate: coordinate, title: nil, subtitle: nil)
        limitStoredPins(maxPins: 10)
    }

    func removeUserAnnotation(_ annotation: UserDroppedPin) {
        onUserAnnotationRemoved(annotation)

        if let geocoder = activeGeocoders[annotation] {
            geocoder.cancelGeocode()
            activeGeocoders.removeValue(forKey: annotation)
        }

        userAnnotations.removeAll { $0 === annotation }
        userMapItems.removeValue(forKey: annotation)

        mapView?.removeAnnotation(annotation)
    }

    private func limitStoredPins(maxPins: Int = 10) {
        guard userAnnotations.count > maxPins else { return }

        let pinsToRemove = userAnnotations.prefix(userAnnotations.count - maxPins)

        for pin in pinsToRemove {
            if let geocoder = activeGeocoders[pin] {
                geocoder.cancelGeocode()
                activeGeocoders.removeValue(forKey: pin)
            }

            userMapItems.removeValue(forKey: pin)
            mapView?.removeAnnotation(pin)
        }

        userAnnotations.removeFirst(userAnnotations.count - maxPins)
    }

    func findUserPin(for mapItem: MKMapItem) -> UserDroppedPin? {
        if let pin = userMapItems.first(where: { $0.value === mapItem })?.key {
            return pin
        }

        let coord = mapItem.placemark.coordinate
        return userMapItems.first { (_, item) in
            let itemCoord = item.placemark.coordinate
            return abs(itemCoord.latitude - coord.latitude) < 0.0001 &&
                   abs(itemCoord.longitude - coord.longitude) < 0.0001
        }?.key
    }

    func mapItem(for annotation: UserDroppedPin) -> MKMapItem? {
        userMapItems[annotation]
    }

    private func setUserAnnotation(coordinate: CLLocationCoordinate2D, title: String?, subtitle: String?) {
        let annotation = UserDroppedPin()
        annotation.coordinate = coordinate
        annotation.title = title ?? UserDroppedPin.defaultTitle
        annotation.subtitle = subtitle ?? "Lat: \(coordinate.latitude), Lon: \(coordinate.longitude)"

        userAnnotations.append(annotation)
        mapView?.addAnnotation(annotation)

        reverseGeocodeLocation(coordinate: coordinate, annotation: annotation)
    }

    private func reverseGeocodeLocation(coordinate: CLLocationCoordinate2D, annotation: UserDroppedPin) {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let geocoder = CLGeocoder()
        activeGeocoders[annotation] = geocoder

        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, error in
            MainActor.assumeIsolated {
                self?.handleGeocodeResult(annotation: annotation, placemarks: placemarks, error: error)
            }
        }
    }

    private func handleGeocodeResult(annotation: UserDroppedPin, placemarks: [CLPlacemark]?, error: Error?) {
        activeGeocoders.removeValue(forKey: annotation)

        guard userAnnotations.contains(where: { $0 === annotation }) else {
            return
        }

        if let error {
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

        updateAnnotation(annotation, with: placemark)

        let mapItem = MKMapItem(placemark: MKPlacemark(placemark: placemark))
        mapItem.name = annotation.title

        userMapItems[annotation] = mapItem

        let query = annotation.title ?? "User Dropped Pin"
        let request = SearchRequest(query: query, type: .address)
        let response = SearchResponse(request: request, results: [mapItem], boundingRegion: nil, error: nil)
        searchResponse = response

        clearSearchResponseTask?.cancel()
        clearSearchResponseTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            self?.clearSearchResponseTask = nil
            self?.searchResponse = nil
        }
    }

    private func updateAnnotation(_ annotation: UserDroppedPin, with placemark: CLPlacemark) {
        var titleComponents: [String] = []

        if let name = placemark.name {
            titleComponents.append(name)
        } else if let thoroughfare = placemark.thoroughfare {
            titleComponents.append(thoroughfare)
        } else if let locality = placemark.locality {
            titleComponents.append(locality)
        }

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

        annotation.title = titleComponents.isEmpty ? UserDroppedPin.defaultTitle : titleComponents.joined(separator: ", ")
        annotation.subtitle = subtitleComponents.joined(separator: ", ")
    }
}
