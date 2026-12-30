//
//  MapAnnotationAdapter.swift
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

/// Coordinates annotation view registration, dequeuing and rebinding,
/// stop/bookmark annotation diffing, alert badge caching, and user-location heading display.
@MainActor
final class MapAnnotationAdapter {

    private struct RecentHighSeverityAlertsCache {
        let revision: UInt64
        let alerts: [AgencyAlert]
    }

    private let application: Application
    private weak var mapView: MKMapView?

    var bookmarks = [Bookmark]() {
        didSet {
            displayUniqueStopAnnotations()
        }
    }

    private(set) var stops = [Stop]()
    private let stopIndex = SpatialStopIndex()
    private var isStopIndexSynchronized = true

    private var userLocationAnnotationView: PulsingAnnotationView? {
        didSet {
            updateUserHeadingDisplay()
        }
    }

    private var recentHighSeverityAlertsCache: RecentHighSeverityAlertsCache?
    private var alertsCacheInvalidationTask: Task<Void, Never>?

    // MARK: - Collaborator Callbacks

    var recedesBehindStopSheet: (MKAnnotation) -> Bool = { _ in false }
    var layerAnnotationView: (MKAnnotation, MKMapView) -> MKAnnotationView? = { _, _ in nil }
    var isStopsLayerEnabled: () -> Bool = { true }
    var searchOverridesStopLoading: () -> Bool = { false }
    var shouldHideExtraStopAnnotationData: () -> Bool = { true }
    var showsHeading: () -> Bool = { true }
    var stopAnnotationDelegate: () -> StopAnnotationDelegate? = { nil }
    var onCustomizeStopAnnotationView: (StopAnnotationView) -> Void = { _ in }
    var onUserPinTapped: (UserDroppedPin) -> Void = { _ in }
    var onStopsUpdated: ([Stop]) -> Void = { _ in }
    var onNotifyLayersStopMarkersChanged: () -> Void = {}
    var onAlertsUpdated: () -> Void = {}

    // MARK: - Init

    init(application: Application, mapView: MKMapView) {
        self.application = application
        self.mapView = mapView
    }

    isolated deinit {
        alertsCacheInvalidationTask?.cancel()
    }

    // MARK: - Registration

    func registerAnnotationViews(mapView: MKMapView) {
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

    // MARK: - Stop & Bookmark Sync

    /// UIKit publish: stores stops and diffs the manager's own `mapView`.
    func setStops(_ newStops: [Stop]) {
        stops = newStops
        stopIndex.replaceAll(with: newStops)
        isStopIndexSynchronized = true
        displayUniqueStopAnnotations()
    }

    /// SwiftUI publish: stores stops and notifies delegates, skipping the
    /// offscreen `mapView` diff SwiftUI hosts don't need.
    func publishStopsToDelegates(_ newStops: [Stop]) {
        stops = newStops
        isStopIndexSynchronized = false
        onStopsUpdated(newStops)
    }

    /// Stop IDs the rider is actively looking at — from either a `Stop` or `Bookmark`
    /// annotation selection. Used to preserve callouts when annotations reload.
    private var selectedStopIDs: Set<StopID> {
        guard let mapView else { return [] }
        return Set(mapView.selectedAnnotations.compactMap { annotation -> StopID? in
            if let stop = annotation as? Stop {
                return stop.id
            }
            if let bookmark = annotation as? Bookmark {
                return bookmark.stopID
            }
            return nil
        })
    }

    /// Removes every unselected `Stop` annotation for the layer toggle. A stop
    /// that is selected stays, whether its selection came from a `Stop` or a
    /// `Bookmark` pin; route-search pins are not exempt unless selected.
    /// `Bookmark` annotations are never removed here.
    func removeStopAnnotationsPreservingSelection() {
        guard let mapView else { return }
        let selected = selectedStopIDs
        let stopsToRemove = mapView.annotations.compactMap { $0 as? Stop }.filter { !selected.contains($0.id) }
        mapView.removeAnnotations(stopsToRemove)
        onNotifyLayersStopMarkersChanged()
    }

    func displayUniqueStopAnnotations() {
        reconcileAnnotations(notifyStopsUpdated: true)
    }

    /// Re-evaluates viewport stop culling against the retained `stopIndex` when
    /// the camera settles, so stops excluded by an earlier viewport cap appear
    /// immediately on pan even if the subsequent network refresh fails.
    func refreshStopAnnotationsForViewport() {
        guard !stops.isEmpty else { return }
        reconcileAnnotations(notifyStopsUpdated: false)
    }

    private func reconcileAnnotations(notifyStopsUpdated: Bool) {
        guard let mapView else { return }
        if !isStopIndexSynchronized {
            stopIndex.replaceAll(with: stops)
            isStopIndexSynchronized = true
        }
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
            incomingStops: stops,
            viewport: currentViewport(for: mapView),
            maxStopCount: StopsMapLayer.defaultDensityBudget,
            spatialIndex: stopIndex,
            bookmarksByStopID: Dictionary(uniqueKeysWithValues: bookmarksHash.map { ($0.key, $0.value.id) }),
            selectedStopIDs: selectedStopIDs,
            isStopsLayerEnabled: isStopsLayerEnabled(),
            preserveStopsOutsideIncoming: searchOverridesStopLoading()
        )

        if changes.isEmpty && !notifyStopsUpdated {
            return
        }

        let affectedStopIDs = applyAnnotationChanges(
            changes,
            existingAnnotations: existingAnnotations,
            bookmarksHash: bookmarksHash,
            in: mapView
        )
        refreshAnnotationViews(for: affectedStopIDs)
        if notifyStopsUpdated {
            onStopsUpdated(stops)
        }
        onNotifyLayersStopMarkersChanged()
    }

    private func currentViewport(for mapView: MKMapView) -> MKCoordinateRegion? {
        guard !mapView.bounds.isEmpty,
              mapView.region.span.latitudeDelta > 0,
              mapView.region.span.longitudeDelta > 0 else {
            return nil
        }
        return mapView.region
    }

    private func applyAnnotationChanges(
        _ changes: StopAnnotationSync.Changes,
        existingAnnotations: [MKAnnotation],
        bookmarksHash: [StopID: Bookmark],
        in mapView: MKMapView
    ) -> [StopID] {
        let stopsToRemove = existingAnnotations.compactMap { $0 as? Stop }
            .filter { changes.stopIDsToRemove.contains($0.id) }
        let bookmarksToRemove = existingAnnotations.compactMap { $0 as? Bookmark }
            .filter { changes.bookmarkIDsToRemove.contains($0.id) }
        let annotationsToRemove: [MKAnnotation] = stopsToRemove + bookmarksToRemove

        // Deselect before removing: selected annotations that leave are still
        // removed, so drop their selection first instead of handing MapKit an
        // annotation that disappears while selected.
        for annotation in annotationsToRemove where mapView.selectedAnnotations.contains(where: { $0 === annotation }) {
            mapView.deselectAnnotation(annotation, animated: false)
        }
        if !annotationsToRemove.isEmpty {
            mapView.removeAnnotations(annotationsToRemove)
        }

        // Add bookmarks before stops: a bookmark shadows the Stop annotation
        // for the same stop ID, so it goes on first and the stop batch skips
        // that ID.
        let bookmarksToAdd = bookmarksHash.values.filter { changes.bookmarkIDsToAdd.contains($0.id) }
        if !bookmarksToAdd.isEmpty {
            mapView.addAnnotations(bookmarksToAdd)
        }
        let stopsToAdd = changes.stopIDsToAdd.compactMap { stopIndex.stop(forID: $0) }
        if !stopsToAdd.isEmpty {
            mapView.addAnnotations(stopsToAdd)
        }

        // A bookmark↔stop identity change still needs the surviving view rebound.
        // Only the identity-diff stop IDs — not viewport removals (those annotations
        // are already gone, so scanning for them is wasted main-thread work on every
        // pan). No selected bookmark is among them: one that left was deselected above,
        // and each stop has one bookmark, so none that stayed shares its stop (#1266).
        return Array(Set(bookmarksToRemove.map(\.stopID)))
    }

    private func refreshAnnotationViews(for affectedStopIDs: [StopID]) {
        assert(Thread.isMainThread, "refreshAnnotationViews must be called on the main thread")
        guard let mapView else { return }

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

            // Re-apply presentation after identity rebinding. MapKit recycles
            // views on unnecessary re-adds and shows its default icon until
            // presentation is applied again; `prepareForReuse` only resets the
            // clustering identifier, alert flag, title, and accessibility
            // state and hides the label stack.
            view.annotation = annotation
            view.delegate = stopAnnotationDelegate()
            view.applyPresentation()
            onCustomizeStopAnnotationView(view)
        }
    }

    // MARK: - Label Refresh

    func refreshBookmarkAnnotationLabels() {
        guard let mapView else { return }
        let hideExtra = shouldHideExtraStopAnnotationData()
        for annotation in mapView.annotations where annotation is Bookmark {
            if let stopView = mapView.view(for: annotation) as? StopAnnotationView {
                stopView.isHidingExtraStopAnnotationData = hideExtra
            }
        }
    }

    func refreshVisibleStopAnnotationLabels(shouldHideExtra: Bool) {
        guard let mapView else { return }
        for stop in mapView.annotations(in: mapView.visibleMapRect).filter(type: Stop.self) {
            if let stopView = mapView.view(for: stop) as? StopAnnotationView {
                stopView.isHidingExtraStopAnnotationData = shouldHideExtra
            }
        }
    }

    // MARK: - Annotation View Provisioning

    func annotationView(for annotation: MKAnnotation, in mapView: MKMapView) -> MKAnnotationView? {
        if recedesBehindStopSheet(annotation) {
            return mapView.dequeueReusableAnnotationView(
                withIdentifier: MKMapView.reuseIdentifier(for: BackgroundDotAnnotationView.self),
                for: annotation
            )
        }

        if let layerView = layerAnnotationView(annotation, mapView) {
            return layerView
        }

        guard let reuseIdentifier = reuseIdentifier(for: annotation) else {
            return nil
        }

        let annotationView = mapView.dequeueReusableAnnotationView(withIdentifier: reuseIdentifier, for: annotation)

        if userLocationAnnotationView == nil, let userLocation = annotationView as? PulsingAnnotationView {
            userLocation.headingImageView.isHidden = !showsHeading()
            userLocation.canShowCallout = true
            userLocationAnnotationView = userLocation
        }

        if let stopAnnotation = annotationView as? StopAnnotationView {
            stopAnnotation.delegate = stopAnnotationDelegate()
            stopAnnotation.applyPresentation()
            onCustomizeStopAnnotationView(stopAnnotation)
        }

        if reuseIdentifier == "UserDroppedPin", let markerView = annotationView as? UserPinAnnotationView {
            markerView.animatesWhenAdded = true
            markerView.canShowCallout = false
            markerView.markerTintColor = ThemeColors.shared.brand

            if let userPin = annotation as? UserDroppedPin {
                markerView.onTap = { [weak self] in
                    self?.onUserPinTapped(userPin)
                }
            }
        }

        return annotationView
    }

    private func reuseIdentifier(for annotation: MKAnnotation) -> String? {
        switch annotation {
        case is Bookmark: return MKMapView.reuseIdentifier(for: StopAnnotationView.self)
        case is MKUserLocation: return userLocationAnnotationReuseIdentifier
        case is Region: return MKMapView.reuseIdentifier(for: MKMarkerAnnotationView.self)
        case is Stop: return MKMapView.reuseIdentifier(for: StopAnnotationView.self)
        case is UserDroppedPin: return "UserDroppedPin"
        case let cluster as MKClusterAnnotation where StopCluster.isStopCluster(cluster):
            return MKMapView.reuseIdentifier(for: StopClusterAnnotationView.self)
        default: return nil
        }
    }

    private var userLocationAnnotationReuseIdentifier: String? {
        if application.locationService.accuracyAuthorization == .reducedAccuracy {
            return nil
        } else {
            return MKMapView.reuseIdentifier(for: PulsingAnnotationView.self)
        }
    }

    // MARK: - Stop Annotation Delegate Support & Alerts

    private func currentRecentHighSeverityAlerts() -> [AgencyAlert] {
        let revision = application.alertsStore.alertsRevision
        if let cached = recentHighSeverityAlertsCache, cached.revision == revision {
            return cached.alerts
        }

        let wasEmpty = recentHighSeverityAlertsCache == nil
        let alerts = application.alertsStore.recentHighSeverityAlerts
        recentHighSeverityAlertsCache = RecentHighSeverityAlertsCache(revision: revision, alerts: alerts)
        if wasEmpty {
            alertsCacheInvalidationTask?.cancel()
            alertsCacheInvalidationTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                self?.alertsCacheInvalidationTask = nil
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
        currentRecentHighSeverityAlerts().contains { $0.applies(to: stop) }
    }

    func agencyAlertsUpdated() {
        if let mapView {
            for annotation in mapView.annotations {
                (mapView.view(for: annotation) as? StopAnnotationView)?.refreshAlert()
            }
        }
        onAlertsUpdated()
    }

    // MARK: - User Heading

    func setHeadingVisible(_ visible: Bool) {
        userLocationAnnotationView?.headingImageView.isHidden = !visible
    }

    func updateUserHeadingDisplay() {
        guard
            let heading = application.locationService.currentHeading,
            let annotationView = userLocationAnnotationView
        else {
            return
        }

        annotationView.showUserHeading(heading)
    }
}
