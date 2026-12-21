//
//  MapClassicSearchCoordinator.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OBAKitCore
import UIKit

/// Coordinates map annotation selection, context-menu previews, and search
/// result presentation for the classic `MapViewController`.
@MainActor
final class MapClassicSearchCoordinator: NSObject, UIContextMenuInteractionDelegate {

    private let application: Application
    private weak var host: MapViewController?
    private var searchPresentationTask: Task<Void, Never>?

    init(application: Application) {
        self.application = application
        super.init()
    }

    func attach(host: MapViewController) {
        self.host = host
    }

    isolated deinit {
        tearDown()
    }

    /// Cancels any in-flight asynchronous search-result presentation task.
    func tearDown() {
        searchPresentationTask?.cancel()
        searchPresentationTask = nil
    }

    // MARK: - Map Annotation Selection

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let host else { return }

        if let annotation = view.annotation, host.presentLayerDetail(for: annotation, in: mapView) {
            return
        }

        if let vehicleAnnotation = view.annotation as? StopVehicleAnnotation {
            (application.mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer)?
                .didSelectVehicle(vehicleAnnotation)
            return
        }

        if let cluster = view.annotation as? MKClusterAnnotation, StopCluster.isStopCluster(cluster) {
            host.selectStopCluster(cluster, view: view, in: mapView)
            return
        }

        if let region = view.annotation as? Region {
            presentRegionChangeAlert(for: region, annotation: view.annotation, in: mapView, from: host)
        } else if let stop = selectableStop(for: view.annotation) {
            application.analytics?.reportEvent(pageURL: "app://localhost/map", label: AnalyticsLabels.mapStopAnnotationTapped, value: nil)
            host.show(stop: stop, deselecting: view.annotation)
        } else if let annotation = view.annotation as? UserDroppedPin {
            mapView.setCenter(annotation.coordinate, animated: true)
        } else if let placemark = view.annotation as? MKPlacemark {
            let mapItem = MKMapItem(placemark: placemark)
            host.displayMapItemController(mapItem)
            mapView.deselectAnnotation(view.annotation, animated: true)
        }
    }

    func didSelectUserAnnotation(_ annotation: UserDroppedPin) {
        if let storedMapItem = application.mapRegionManager.mapItem(for: annotation) {
            host?.displayMapItemController(storedMapItem, userPin: annotation)
        } else {
            let placemark = MKPlacemark(coordinate: annotation.coordinate)
            let mapItem = MKMapItem(placemark: placemark)
            mapItem.name = annotation.title ?? UserDroppedPin.defaultTitle
            host?.displayMapItemController(mapItem, userPin: annotation)
        }
    }

    func didRemoveUserAnnotation(_ annotation: UserDroppedPin) {
        host?.dismissExistingMapItemController(animated: true)
    }

    func customizeStopAnnotationView(_ stopAnnotationView: StopAnnotationView) {
        if stopAnnotationView.interactions.isEmpty {
            stopAnnotationView.addInteraction(UIContextMenuInteraction(delegate: self))
        }
    }

    // MARK: - Search Coordination

    func handleNoSearchResults(_ response: SearchResponse) {
        searchPresentationTask?.cancel()
        searchPresentationTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, let host = self.host else { return }
            let message = OBALoc(
                "map_controller.no_search_results_found",
                value: "No search results were found.",
                comment: "A generic message shown when the user's search query produces no search results."
            )
            await AlertPresenter.show(errorMessage: message, presentingController: host.topmostPresentedController)
        }
    }

    func handleDisambiguateSearch(_ response: SearchResponse) {
        searchPresentationTask?.cancel()
        searchPresentationTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, let host = self.host else { return }
            let searchResults = SearchResultsController(searchResponse: response, application: self.application, delegate: host)
            let nav = UINavigationController(rootViewController: searchResults)
            self.application.viewRouter.present(nav, from: host.topmostPresentedController, isModal: true)
        }
    }

    func handleShowSearchResult(_ manager: MapRegionManager, response: SearchResponse) {
        searchPresentationTask?.cancel()
        searchPresentationTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, let host = self.host, let result = response.results.first else { return }

            switch result {
            case let result as MKMapItem:
                let userPin = manager.findUserPin(for: result)
                host.displayMapItemController(result, userPin: userPin)
            case let result as StopsForRoute:
                let routeStopController = RouteStopsViewController(application: self.application, stopsForRoute: result, delegate: host)
                host.showSemiModalPanel(childController: routeStopController)
            case let result as Stop:
                host.show(stop: result)
            case let result as VehicleStatus:
                if let convertible = TripConvertible(vehicleStatus: result) {
                    let tripController = self.application.viewRouter.makeTripController(tripConvertible: convertible)
                    self.application.viewRouter.navigate(to: tripController, from: host)
                } else {
                    let msg = OBALoc(
                        "map_controller.vehicle_not_on_trip_error",
                        value: "The vehicle you chose doesn't appear to be on a trip right now, which means we don't know how to show it to you.",
                        comment: "This message appears when a searched-for vehicle doesn't have an assigned trip."
                    )
                    await AlertPresenter.show(errorMessage: msg, presentingController: host.topmostPresentedController)
                }
            default:
                fatalError()
            }
        }
    }

    func dismissSearch() {
        host?.panelBridge.exitSearchMode()
    }

    func updateZoomWarnings(stops: Bool, rentals: Bool) {
        host?.viewModel.updateZoomWarnings(stops: stops, rentals: rentals)
    }

    // MARK: - UIContextMenuInteractionDelegate

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard
            let annotationView = interaction.view as? MKAnnotationView,
            let stop = annotationView.annotation as? Stop
        else { return nil }

        let previewController = { [weak self] () -> UIViewController in
            guard let self else { return UIViewController() }
            // Built for the sheet, because that's where committing the peek lands it unless
            // VoiceOver is on. The toolbar stays suppressed until `exitPreviewMode()`, so the
            // glance itself is bare.
            let stopController = self.application.viewRouter.makeStopController(stop: stop, showToolbarOnBottom: true)
            (stopController as? Previewable)?.enterPreviewMode()
            return stopController
        }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: previewController, actionProvider: nil)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionCommitAnimating
    ) {
        guard let viewController = animator.previewViewController else { return }

        animator.addCompletion { [weak self] in
            guard let self, let host = self.host else { return }
            // The preview controller was built by `makeStopController`, so it lands in the same
            // sheet a tap would produce — peek-and-pop and tap shouldn't disagree about what
            // opening a stop looks like. With VoiceOver on, a tap pushes the stop page
            // instead, and the preview was built for the sheet, so `show(stop:)` builds the
            // pushed one.
            let annotation = (interaction.view as? MKAnnotationView)?.annotation
            if UIAccessibility.isVoiceOverRunning, let stop = annotation as? Stop {
                // The preview is discarded, so it stays in preview mode: leaving it
                // would donate `OpenStopIntent` once its stop loads, on top of the
                // pushed page's own donation.
                host.show(stop: stop, deselecting: annotation)
                return
            }
            (viewController as? Previewable)?.exitPreviewMode()
            host.panelBridge.present(stopController: viewController, deselecting: annotation)
        }
    }

    // MARK: - Private Helpers

    private func selectableStop(for annotation: MKAnnotation?) -> Stop? {
        switch annotation {
        case let stop as Stop: return stop
        case let bookmark as Bookmark: return bookmark.stop
        default: return nil
        }
    }

    private func presentRegionChangeAlert(
        for region: Region,
        annotation: MKAnnotation?,
        in mapView: MKMapView,
        from host: MapViewController
    ) {
        let title = OBALoc(
            "map_controller.change_region_alert.title",
            value: "Change Region?",
            comment: "Title of the alert that appears when the user is updating their current region manually."
        )
        let messageFmt = OBALoc(
            "map_controller.change_region_alert.message_fmt",
            value: "Would you like to change your region to %@?",
            comment: "Body of the alert that appears when the user is updating their current region manually."
        )
        let alert = UIAlertController(title: title, message: String(format: messageFmt, region.name), preferredStyle: .alert)
        alert.addAction(UIAlertAction.cancelAction)
        alert.addAction(UIAlertAction(
            title: OBALoc(
                "map_controller.change_region_alert.button",
                value: "Change Region",
                comment: "Change Region button on the alert that appears when the user is updating their current region manually."
            ),
            style: .default
        ) { [weak self] _ in
            self?.application.regionsService.automaticallySelectRegion = false
            self?.application.regionsService.currentRegion = region
        })

        host.topmostPresentedController.present(alert, animated: true) { [weak mapView] in
            mapView?.deselectAnnotation(annotation, animated: true)
        }
    }
}
