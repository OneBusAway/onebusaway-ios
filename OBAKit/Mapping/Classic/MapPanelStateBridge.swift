//
//  MapPanelStateBridge.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Combine
import FloatingPanel
import MapKit
import OBAKitCore
import UIKit

/// Bridges the classic map's floating search drawer, stop sheet, and semi-modal
/// panels (`MapFloatingPanelController`, `StopSheetPresenter`, and place/route
/// semi-modals) without retaining the host `MapViewController`.
@MainActor
final class MapPanelStateBridge: NSObject, FloatingPanelControllerDelegate, MapPanelDelegate {

    private let application: Application
    private var mapRegionManager: MapRegionManager { application.mapRegionManager }
    private weak var host: MapViewController?

    private var _mapPanelController: MapFloatingPanelController?
    var mapPanelController: MapFloatingPanelController {
        if let existing = _mapPanelController { return existing }
        let controller = MapFloatingPanelController(
            application: application,
            mapRegionManager: application.mapRegionManager,
            delegate: self
        )
        _mapPanelController = controller
        return controller
    }

    private var _floatingPanel: OBAFloatingPanelController?
    var floatingPanel: OBAFloatingPanelController {
        if let existing = _floatingPanel { return existing }
        let panel = OBAFloatingPanelController(application, delegate: self)
        panel.isRemovalInteractionEnabled = false
        panel.surfaceView.appearance = createFloatingPanelSurfaceAppearance()
        panel.set(contentViewController: mapPanelController)
        panel.contentMode = .fitToBounds
        // Content Inset Adjustment + OBAListView don't play well together (#321).
        panel.contentInsetAdjustmentBehavior = .never
        _floatingPanel = panel
        return panel
    }

    private(set) var semiModalPanel: FloatingPanelController?
    private(set) var semiModalMapItemController: FloatingPanelController?

    let stopSheet = StopSheetPresenter()
    private var stopFocusCancellables = Set<AnyCancellable>()

    /// The stop whose sheet is up, or `nil` between presentations.
    private(set) var stopSheetStopID: StopID? {
        didSet {
            guard oldValue != stopSheetStopID else { return }
            mapRegionManager.stopSheetSelection = stopSheetStopID
            host?.renderMapStatus()
            host?.updateOnDemandDockContext()
        }
    }

    // MARK: - Init / Deinit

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

    /// Tears down active Combine subscriptions, delegates, and sheet state.
    func tearDown() {
        stopFocusCancellables.removeAll()
        if stopSheet.isPresenting {
            stopSheet.dismiss(animated: false)
        }
        _floatingPanel?.delegate = nil
        _mapPanelController?.mapPanelDelegate = nil
    }

    // MARK: - Panel State

    var isSearchListShown: Bool {
        _mapPanelController?.inSearchMode ?? false
    }

    var isStopSheetPresented: Bool {
        stopSheetStopID != nil
    }

    func isShowingRiderActivityPanel(isShowingTripPlanner: Bool) -> Bool {
        isSearchListShown
            || semiModalPanel != nil
            || semiModalMapItemController != nil
            || isShowingTripPlanner
    }

    func hasSemiModalPanelPresented(tripPlannerPanel: FloatingPanelController?) -> Bool {
        [semiModalPanel, semiModalMapItemController, tripPlannerPanel]
            .contains { panel in panel.map { $0.parent != nil && $0.state != .hidden } ?? false }
    }

    func exitSearchMode() {
        _mapPanelController?.exitSearchMode()
    }

    func installFloatingPanel(in parent: UIViewController) {
        floatingPanel.addPanel(toParent: parent)
    }

    func updateVoiceover(from presenter: UIViewController) {
        mapRegionManager.preferredLoadDataRegionFudgeFactor = UIAccessibility.isVoiceOverRunning
            ? MapRegionManager.VoiceOverLoadDataRegionFudgeFactor
            : MapRegionManager.DefaultLoadDataRegionFudgeFactor

        if UIAccessibility.isVoiceOverRunning {
            floatingPanel.move(to: .half, animated: true)

            if !floatingPanel.userHasSeenFullSheetVoiceoverChange {
                presenter.topmostPresentedController.present(OBAFloatingPanelController.fullSheetVoiceoverAlert(), animated: true)
                floatingPanel.userHasSeenFullSheetVoiceoverChange = true
            }
        }
    }

    // MARK: - Stop Sheet Presentation

    private var prefersPushedStopPage: Bool {
        UIAccessibility.isVoiceOverRunning
    }

    func show(stop: Stop, deselecting annotation: MKAnnotation? = nil) {
        guard let host else { return }
        guard prefersPushedStopPage else {
            present(stopController: application.viewRouter.makeStopController(stop: stop, showToolbarOnBottom: true), deselecting: annotation)
            return
        }
        prepareMapForPushedStopPage(deselecting: annotation)
        application.viewRouter.navigateTo(stop: stop, from: host)
    }

    func show(stopID: StopID) {
        guard let host else { return }
        guard prefersPushedStopPage else {
            present(stopController: application.viewRouter.makeStopController(stopID: stopID, showToolbarOnBottom: true))
            return
        }
        prepareMapForPushedStopPage(deselecting: nil)
        application.viewRouter.navigateTo(stopID: stopID, from: host)
    }

    func prepareMapForPushedStopPage(deselecting annotation: MKAnnotation?) {
        dismissStopSheetForReplacement()
        host?.locationPromptPresenter.armsFeedbackPromptOnReturn = true

        guard let annotation else { return }
        mapRegionManager.mapView.deselectAnnotation(annotation, animated: false)
    }

    func dismissStopSheetForReplacement() {
        stopSheet.dismiss(animated: false)
        host?.locationPromptPresenter.cancelScheduledFeedbackPrompt()
    }

    func present(stopController: UIViewController, deselecting annotation: MKAnnotation? = nil) {
        guard let host else { return }
        guard let stopPageVC = stopController as? StopPageViewController else {
            application.viewRouter.navigate(to: stopController, from: host)
            return
        }

        stopPageVC.onClose = { [weak self] in self?.stopSheet.dismiss() }
        stopPageVC.onTripPagePush = { [weak self] tripPage in
            self?.wireTripFocus(for: tripPage)
        }

        dismissExistingMapItemController()
        dismissExistingSemiModalPanel()

        floatingPanel.move(to: .tip, animated: true)

        stopSheet.present(stopPageVC, from: host) { [weak self] in
            guard let self else { return }

            if let annotation {
                self.mapRegionManager.mapView.deselectAnnotation(annotation, animated: true)
            }

            self.stopFocusCancellables.removeAll()
            (self.mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer)?.end()
            self.stopSheetStopID = nil

            self.host?.locationPromptPresenter.scheduleFeedbackPrompt()
        }

        // ORDERING IS LOAD-BEARING. `StopSheetPresenter.present` tears the outgoing
        // presentation down as its FIRST statement, which synchronously runs the
        // outgoing dismiss handler — and that handler ends the layer. Building and
        // activating the new focus before this call would have the outgoing handler
        // immediately tear down what we just set up: a blank map on every
        // stop-to-stop tap.
        let focus = StopMapFocus()
        stopPageVC.attach(focus: focus)
        beginRouteFocus(focus: focus, stopPageVC: stopPageVC)

        // Camera framing is not layer content, so it must not answer to the
        // "Route lines & vehicles" Map-sheet toggle the way `beginRouteFocus`
        // does — a rider who turns that layer off must not also lose stop
        // recentering. Unconditional, but still after `stopSheet.present`
        // above for the same outgoing-teardown ordering reason.
        beginRecentering(stopPageVC: stopPageVC)

        // Also after `stopSheet.present`, and for the same reason: a stop-to-stop
        // swap runs the outgoing sheet's dismiss handler inside that call, and
        // that handler clears this.
        stopSheetStopID = stopPageVC.viewModel.stopID

        // `StopSheetPresenter.present` tears the outgoing presentation down as its first
        // statement, which runs the handler above synchronously — so a stop-to-stop swap
        // arms the prompt for a sheet that is being replaced, not dismissed. Cancelling
        // *after* the call is what unschedules that, whereas cancelling before it would
        // be undone a line later.
        host.locationPromptPresenter.cancelScheduledFeedbackPrompt()
    }

    // MARK: - Semi-Modals

    func createSemiModalPanel(childController: UIViewController) -> OBAFloatingPanelController {
        let panel = OBAFloatingPanelController(application, delegate: nil)
        panel.surfaceView.appearance = createFloatingPanelSurfaceAppearance()
        panel.set(contentViewController: childController)
        panel.contentInsetAdjustmentBehavior = .never

        if let scrollableChildController = childController as? Scrollable {
            panel.track(scrollView: scrollableChildController.scrollView)
        }

        return panel
    }

    func showSemiModalPanel(childController: UIViewController) {
        guard let host else { return }
        dismissStopSheetForReplacement()
        dismissExistingMapItemController()
        dismissExistingSemiModalPanel()

        let panel = createSemiModalPanel(childController: childController)
        host.addSemiModalPanel(panel)

        semiModalPanel = panel
        host.updateOnDemandDockContext()
    }

    func dismissExistingSemiModalPanel(animated: Bool = false, forceCancelRouteSearch: Bool = false) {
        if let routeController = semiModalPanel?.contentViewController as? RouteStopsViewController {
            let routeStops = routeController.stopsForRoute
            let activeRoute = mapRegionManager.searchResponse?.results.first as? StopsForRoute

            if forceCancelRouteSearch || routeStops === activeRoute {
                mapRegionManager.cancelSearch()
            } else {
                let mapView = mapRegionManager.mapView
                mapView.removeOverlays(routeStops.polylines)
                mapView.removeAnnotations(routeStops.stops ?? [])
            }
        }

        dismissSemiModalPanel(semiModalPanel, animated: animated) {
            semiModalPanel = nil
        }
    }

    func dismissExistingMapItemController(animated: Bool = false) {
        dismissSemiModalPanel(semiModalMapItemController, animated: animated) {
            semiModalMapItemController = nil
        }
    }

    func displayMapItemController(_ mapItem: MKMapItem, userPin: UserDroppedPin? = nil) {
        guard let host else { return }
        dismissStopSheetForReplacement()
        dismissExistingMapItemController()
        dismissExistingSemiModalPanel()

        let removePinHandler: (() -> Void)?
        if let pin = userPin {
            removePinHandler = { [weak self] in
                self?.mapRegionManager.removeUserAnnotation(pin)
            }
        } else {
            removePinHandler = nil
        }

        floatingPanel.move(to: .tip, animated: true)

        let mapItemController = MapItemViewController(
            application: application,
            mapItem: mapItem,
            delegate: host,
            removePinHandler: removePinHandler,
            planTripHandler: { [weak self] in
                guard let self, let host = self.host else { return }
                self.dismissExistingMapItemController(animated: true)
                host.showTripPlanner(destination: mapItem)
            },
            coverageProbe: host.onDemandCoverageProbe,
            openOnDemandDetail: { [weak host] match, check in
                host?.openOnDemandDetail(match, check: check)
            }
        )
        let semiModal = createSemiModalPanel(childController: mapItemController)
        host.addSemiModalPanel(semiModal)
        semiModalMapItemController = semiModal
        host.updateOnDemandDockContext()
    }

    func dismissModalController(_ controller: UIViewController) {
        if controller == semiModalMapItemController?.contentViewController {
            mapRegionManager.mapView.selectedAnnotations.forEach { annotation in
                if annotation is UserDroppedPin {
                    mapRegionManager.mapView.deselectAnnotation(annotation, animated: true)
                }
            }
            dismissExistingMapItemController(animated: true)
        } else if controller == semiModalPanel?.contentViewController {
            dismissExistingSemiModalPanel(animated: true, forceCancelRouteSearch: true)
        } else {
            controller.dismiss(animated: true, completion: nil)
            host?.updateOnDemandDockContext()
        }
    }

    // MARK: - FloatingPanelControllerDelegate

    func floatingPanel(_ vc: FloatingPanelController, layoutFor newCollection: UITraitCollection) -> FloatingPanelLayout {
        switch newCollection.horizontalSizeClass {
        case .regular:
            return MapPanelLandscapeLayout(initialState: .half)
        default:
            return MapPanelLayout(initialState: .tip)
        }
    }

    func floatingPanelDidChangeState(_ vc: FloatingPanelController) {
        let floatingPanelPositionIsCollapsed = vc.state == .tip || vc.state == .hidden
        mapPanelController.currentScrollView?.accessibilityElementsHidden = floatingPanelPositionIsCollapsed

        if let controller = vc.contentViewController as? MapFloatingPanelController {
            controller.didCollapse(floatingPanelPositionIsCollapsed)
        }

        mapRegionManager.mapView.accessibilityElementsHidden = (vc.state == .full)

        if mapPanelController.inSearchMode && floatingPanelPositionIsCollapsed {
            mapPanelController.exitSearchMode()
        }
        host?.updateOnDemandDockContext()
    }

    // MARK: - MapPanelDelegate

    func mapPanelController(_ controller: MapFloatingPanelController, didSelectStop stopID: Stop.ID) {
        show(stopID: stopID)
    }

    func mapPanelController(_ controller: MapFloatingPanelController, didSelectMapItem mapItem: MKMapItem) {
        floatingPanel.move(to: .half, animated: false)

        let mapDestination = mapItem.placemark.coordinate
        let animated: Bool
        if let currentLocation = application.locationService.currentLocation {
            let distance = mapDestination.distance(from: currentLocation.coordinate)
            animated = distance <= 1609 // roughly 1 mile
        } else {
            animated = false
        }

        mapRegionManager.mapView.setCenter(mapDestination, animated: animated)
        displayMapItemController(mapItem)
    }

    func mapPanelControllerDidChangeChildViewController(_ controller: MapFloatingPanelController) {
        if let newScrollView = controller.currentScrollView {
            floatingPanel.track(scrollView: newScrollView)
        } else if let currentTrackingScrollView = floatingPanel.trackingScrollView {
            floatingPanel.untrack(scrollView: currentTrackingScrollView)
        }
        host?.updateOnDemandDockContext()
    }

    func mapPanelController(_ controller: MapFloatingPanelController, moveTo state: FloatingPanelState, animated: Bool) {
        floatingPanel.move(to: state, animated: animated)
    }

    // MARK: - Private Helpers

    private func createFloatingPanelSurfaceAppearance() -> SurfaceAppearance {
        let appearance = SurfaceAppearance()
        appearance.cornerRadius = ThemeMetrics.cornerRadius
        appearance.backgroundColor = .clear
        return appearance
    }

    private func removeSemiModalPanel(_ panel: FloatingPanelController, animated: Bool = true) {
        panel.willMove(toParent: nil)
        panel.hide(animated: animated) {
            panel.view.removeFromSuperview()
            panel.removeFromParent()
        }
    }

    private func dismissSemiModalPanel(_ panel: FloatingPanelController?, animated: Bool, clear: () -> Void) {
        if let panel {
            removeSemiModalPanel(panel, animated: animated)
            clear()
        }
        host?.updateOnDemandDockContext()
    }

    private func wireTripFocus(for tripPage: TripPageViewController) {
        tripPage.onMapFocusChanged = { [weak self] tripFocus in
            guard let self else { return }
            guard self.mapRegionManager.isMapLayerEnabled(id: TripFocusMapLayer.layerID),
                  let tripLayer = self.mapRegionManager.mapLayer(id: TripFocusMapLayer.layerID) as? TripFocusMapLayer else { return }

            let stopLayer = self.mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer
            stopLayer?.setSuppressed(tripFocus != nil)

            if let tripFocus {
                tripLayer.cameraInsets = { [weak self] in self?.host?.sheetCameraInsets() ?? .zero }
                tripLayer.begin(focus: tripFocus)
            } else {
                tripLayer.end()
            }
        }
    }

    private func beginRouteFocus(focus: StopMapFocus, stopPageVC: StopPageViewController) {
        guard mapRegionManager.isMapLayerEnabled(id: StopRouteFocusMapLayer.layerID),
              let layer = mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer else { return }
        layer.begin(focus: focus)

        let viewModel = stopPageVC.viewModel
        layer.onFollowTrip = { [weak stopPageVC] departure in
            stopPageVC?.showTripPage(for: departure)
        }

        viewModel.$stopArrivals
            .combineLatest(viewModel.$isListFiltered, viewModel.$stopPreferences)
            .sink { [weak layer, weak viewModel] arrivals, isListFiltered, preferences in
                layer?.apply(
                    arrivals: arrivals,
                    isListFiltered: isListFiltered,
                    preferences: preferences,
                    serverClock: viewModel?.arrivalsServerClock
                )
            }
            .store(in: &stopFocusCancellables)
    }

    private func beginRecentering(stopPageVC: StopPageViewController) {
        stopPageVC.viewModel.$stop
            .compactMap { $0 }
            .first()
            .sink { [weak self] stop in
                self?.host?.centerMapAboveSheet(on: stop.coordinate)
            }
            .store(in: &stopFocusCancellables)
    }
}
