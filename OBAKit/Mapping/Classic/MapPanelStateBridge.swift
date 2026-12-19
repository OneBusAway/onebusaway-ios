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

    /// Owns the half-detent panel that shows the redesigned Stop page over the map.
    let stopSheet = StopSheetPresenter()

    /// Torn down alongside the layer when the sheet closes.
    private var stopFocusCancellables = Set<AnyCancellable>()

    /// The stop whose sheet is up, or `nil` between presentations — the single
    /// switch behind both of the things the map does differently while a sheet
    /// owns the screen: the zoom pill stays down, and every stop but this one
    /// recedes to a background dot.
    ///
    /// Tracked here rather than read from `stopSheet.isPresenting` because the
    /// presenter's own flag flips at points inside `present`/`dismiss` that this
    /// bridge doesn't observe; a stop-to-stop swap in particular runs the
    /// outgoing dismissal in the middle of the incoming presentation.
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

    /// `stopSheetStopID`, not `stopSheet.isPresenting`, which the property's
    /// own documentation calls unreliable.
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

    /// `true` while VoiceOver is running, where the Stop page opens as a full-screen push
    /// instead of the map's half-detent sheet.
    ///
    /// A partial-height FloatingPanel over a live map is a poor modal for VoiceOver — the map
    /// behind it stays in the accessibility tree, and the detents, swipe-to-dismiss, and
    /// collapse-to-`.tip` behaviors are drag gestures VoiceOver can't perform. The pushed
    /// presentation the router builds is a standard, opaque screen with a nav-bar back button
    /// and contained focus, and it skips the sheet path's map-focus wiring (route highlight,
    /// recentering, tab-bar hiding, `stopSheetStopID`) — map-visual bookkeeping that means
    /// nothing while a pushed screen covers the map.
    ///
    /// Read at open time only: a sheet already onscreen when VoiceOver is switched on is left
    /// as-is.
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

    /// Clears the map of what the sheet path would have replaced, because a full-screen push
    /// covers it just as thoroughly.
    ///
    /// A sheet left open behind the push is not merely stale scenery: `stopSheetStopID` stays
    /// set, so every other marker is held down as a gray dot and the zoom pill stays hidden for
    /// the rest of the session, and its route-focus layer and refresh timer keep running behind
    /// a screen nobody can see. Reachable whenever VoiceOver is switched on with a sheet already
    /// up — the one case `prefersPushedStopPage` leaves as-is — and the next stop the rider
    /// opens then pushes over it.
    ///
    /// Deselecting for the same reason: leaving the tapped pin selected only strands a highlight
    /// for the rider to find on the way back. Internal for tests.
    func prepareMapForPushedStopPage(deselecting annotation: MKAnnotation?) {
        dismissStopSheetForReplacement()
        host?.locationPromptPresenter.armsFeedbackPromptOnReturn = true

        guard let annotation else { return }
        mapRegionManager.mapView.deselectAnnotation(annotation, animated: false)
    }

    /// Clears the stop sheet because something else is about to occupy its space —
    /// another panel, a search result, or a region change that invalidates the stop
    /// the sheet is showing.
    ///
    /// The dismissal runs the sheet's handler synchronously, which arms the prompt — so the
    /// cancel has to follow it, not precede it. The two belong together at every call site,
    /// which is why they live here rather than being spelled out at each one.
    func dismissStopSheetForReplacement() {
        stopSheet.dismiss(animated: false)
        host?.locationPromptPresenter.cancelScheduledFeedbackPrompt()
    }

    /// Brings the Stop page up as a half-detent sheet over the map. `stopController` is a plain
    /// `UIViewController` because the context-menu commit hands back the preview's controller
    /// untyped; anything other than the Stop page is pushed rather than dropped.
    func present(stopController: UIViewController, deselecting annotation: MKAnnotation? = nil) {
        guard let host else { return }
        guard let stopPageVC = stopController as? StopPageViewController else {
            application.viewRouter.navigate(to: stopController, from: host)
            return
        }

        stopPageVC.onClose = { [weak self] in self?.stopSheet.dismiss() }

        // This is the map the trip page will hang over, whichever affordance
        // opened it.
        stopPageVC.onTripPagePush = { [weak self] tripPage in
            self?.wireTripFocus(for: tripPage)
        }

        // Only one sheet at a time: clear whatever else is occupying this space first.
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

    /// Dismisses the currently displayed route-stops semi-modal panel, if one exists.
    /// - Parameters:
    ///   - animated: Whether to animate the dismissal.
    ///   - forceCancelRouteSearch: Clear the search when the rider presses Close, even if the active result has changed.
    func dismissExistingSemiModalPanel(animated: Bool = false, forceCancelRouteSearch: Bool = false) {
        // A new search may have published its result before replacing this panel.
        if let routeController = semiModalPanel?.contentViewController as? RouteStopsViewController {
            let routeStops = routeController.stopsForRoute
            let activeRoute = mapRegionManager.searchResponse?.results.first as? StopsForRoute

            if forceCancelRouteSearch || routeStops === activeRoute {
                mapRegionManager.cancelSearch()
            } else {
                // Do not call `cancelSearch()` here: `searchResponse` may now
                // hold a newer place search (or already be cleared on the next
                // run loop), and `cancelSearch()` would erase that result. But
                // `displaySearchResult(mapItem:)` does not remove this route's
                // overlays, and route mode removed its stop annotations when it
                // appeared. Remove only route-owned content while preserving
                // the newly presented search.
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
        // Don't allow the status overlay to be shown when the
        // Floating Panel is fully open because it looks weird.
        let floatingPanelPositionIsCollapsed = vc.state == .tip || vc.state == .hidden
        mapPanelController.currentScrollView?.accessibilityElementsHidden = floatingPanelPositionIsCollapsed

        if let controller = vc.contentViewController as? MapFloatingPanelController {
            controller.didCollapse(floatingPanelPositionIsCollapsed)
        }

        // Disables voiceover interacting with map elements (such as streets and POIs).
        // See #431.
        // Only hide the map from VoiceOver if the sheet is covering the ENTIRE screen.
        // This allows users to interact with map pins when the sheet is in .half or .tip state.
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

    /// Points this map at a trip for as long as its page is on the stack.
    ///
    /// While the trip page is up the map shows that trip and nothing else: the
    /// stop's own routes and vehicles stand down, and come back intact when the
    /// rider pops out. Suppression rather than `end()` — the stop sheet
    /// underneath is still presented.
    private func wireTripFocus(for tripPage: TripPageViewController) {
        tripPage.onMapFocusChanged = { [weak self] tripFocus in
            guard let self else { return }

            // Gated on the layer's own Map-sheet toggle, for the same reason
            // `beginRouteFocus` is: annotation and overlay dispatch consults
            // every registered layer with no enabled check, so a disabled layer
            // that gets begun would still draw. A rider who turned this off keeps
            // the stop's routes instead — which is why the suppression flag
            // follows enablement rather than the push.
            guard self.mapRegionManager.isMapLayerEnabled(id: TripFocusMapLayer.layerID),
                  let tripLayer = self.mapRegionManager.mapLayer(id: TripFocusMapLayer.layerID) as? TripFocusMapLayer else { return }

            let stopLayer = self.mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer
            stopLayer?.setSuppressed(tripFocus != nil)

            if let tripFocus {
                // Evaluated when the layer frames, not now: the sheet is still
                // animating up at this point.
                tripLayer.cameraInsets = { [weak self] in self?.host?.sheetCameraInsets() ?? .zero }
                tripLayer.begin(focus: tripFocus)
            } else {
                tripLayer.end()
            }
        }
    }

    /// Feeds the route-focus layer from the stop page's view model, and routes
    /// "Follow this trip" into the sheet's navigation stack. Owns ONLY the
    /// focus/layer wiring — camera recentering is a separate concern, see
    /// `beginRecentering(stopPageVC:)`.
    ///
    /// Gated on the layer's Map-sheet toggle: `MapRegionManager`'s annotation
    /// and overlay dispatch deliberately consults every registered layer with
    /// no enabled check (mirroring the rendering path), so a disabled layer
    /// must never be wired up to begin with — starting the arrivals sink here
    /// would give it a live feed no toggle turns off. `update(model:)` still
    /// carries its own `focus == nil` guard as a second line of defense, for
    /// the case where the layer is disabled mid-presentation.
    private func beginRouteFocus(focus: StopMapFocus, stopPageVC: StopPageViewController) {
        guard mapRegionManager.isMapLayerEnabled(id: StopRouteFocusMapLayer.layerID),
              let layer = mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer else { return }
        layer.begin(focus: focus)

        let viewModel = stopPageVC.viewModel
        // Routed through the stop page rather than pushing from here, so the
        // callout's "Follow this trip" and the page's own "View full trip" and
        // "Show Trip Details" all land on one screen by one path. `showTripPage`
        // calls back into `onTripPagePush` above.
        layer.onFollowTrip = { [weak stopPageVC] departure in
            stopPageVC?.showTripPage(for: departure)
        }

        // Combine over a @MainActor ObservableObject from UIKit: the same pattern
        // `StopPageViewController.bindArrivalsFeedback()` uses under Swift 6
        // strict concurrency. `sink(receiveValue:)` takes a plain non-Sendable
        // closure, so it inherits @MainActor and crosses no isolation boundary.
        //
        // Everything the layer needs comes from the closure's parameters. Nothing
        // here may re-read `viewModel.stopArrivals`: `@Published` fires in
        // `willSet`, so inside this sink that property still holds the OLD value —
        // nil on the first load. `apply` exists to make that mistake unavailable.
        viewModel.$stopArrivals
            .combineLatest(viewModel.$isListFiltered, viewModel.$stopPreferences)
            .sink { [weak layer, weak viewModel] arrivals, isListFiltered, preferences in
                // Read back, unlike `stopArrivals`: the view model sets it before them.
                layer?.apply(
                    arrivals: arrivals,
                    isListFiltered: isListFiltered,
                    preferences: preferences,
                    serverClock: viewModel?.arrivalsServerClock
                )
            }
            .store(in: &stopFocusCancellables)
    }

    /// Keeps the tapped stop visible above the sheet, independent of whether the
    /// "Route lines & vehicles" layer is enabled — camera framing is not layer
    /// content, so a rider who disables that layer must not also lose
    /// recentering (the bug the spec's "Camera" section exists to fix).
    ///
    /// Subscribing to `$stop` — rather than reading `viewModel.stop` once at
    /// present time — also covers `show(stopID:)` (deep links, nearby-stop
    /// rows), where the stop loads asynchronously after the sheet is already
    /// up; a one-time read there would see nil and leave the stop behind the
    /// sheet. `@Published` replays its current value to a new subscriber, so
    /// this still fires immediately when the stop is already loaded (the
    /// `show(stop:)` path).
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
