//
//  MapViewController.swift
//  OBANext
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import FloatingPanel
import MapKit
import OBAKitCore
import OTPKit
import UIKit

/// Displays a map, a set of stops rendered as annotation views, and the user's location if authorized.
///
/// `MapViewController` is the average user's primary means of interacting with OneBusAway data.
class MapViewController: UIViewController,
    LocationServiceDelegate,
    MapRegionDelegate,
    MapRegionMapViewDelegate,
    ModalDelegate,
    UIGestureRecognizerDelegate {

    // MARK: - Data & Collaborators

    let application: Application
    var mapRegionManager: MapRegionManager { application.mapRegionManager }
    let viewModel: MapViewModel

    let toolbarCoordinator: MapClassicToolbarCoordinator
    let searchCoordinator: MapClassicSearchCoordinator
    let panelBridge: MapPanelStateBridge
    let locationPromptPresenter: MapLocationPromptPresenter

    // MARK: - Forwarding Surface

    var toolbar: HoverBar { toolbarCoordinator.toolbar }
    var verticalBarItems: MapToolbarItems { toolbarCoordinator.verticalBarItems }
    public var toggleMapTypeButton: UIButton { toolbarCoordinator.toggleMapTypeButton }
    var mapLayerBadge: UILabel { toolbarCoordinator.mapLayerBadge }
    var loadingIndicator: UIActivityIndicatorView { toolbarCoordinator.loadingIndicator }
    var loadingIndicatorTimer: Timer? {
        get { toolbarCoordinator.loadingIndicatorTimer }
        set { toolbarCoordinator.loadingIndicatorTimer = newValue }
    }
    var dataLoadsInFlight: Int { toolbarCoordinator.dataLoadsInFlight }

    var floatingPanel: OBAFloatingPanelController { panelBridge.floatingPanel }
    var stopSheet: StopSheetPresenter { panelBridge.stopSheet }
    var semiModalPanel: FloatingPanelController? { panelBridge.semiModalPanel }
    var semiModalMapItemController: FloatingPanelController? { panelBridge.semiModalMapItemController }
    var isSearchListShown: Bool { panelBridge.isSearchListShown }
    var isStopSheetPresented: Bool { panelBridge.isStopSheetPresented }
    var isShowingRiderActivityPanel: Bool { panelBridge.isShowingRiderActivityPanel(isShowingTripPlanner: semiModalTripPlannerController != nil) }
    var hasSemiModalPanelPresented: Bool { panelBridge.hasSemiModalPanelPresented(tripPlannerPanel: semiModalTripPlannerController) }

    var mapStatusView: MapStatusView { locationPromptPresenter.mapStatusView }
    var feedbackPromptWorkItem: DispatchWorkItem? { locationPromptPresenter.feedbackPromptWorkItem }
    var promptUserOnRegionMismatch: Bool { locationPromptPresenter.promptUserOnRegionMismatch }
    var initialMapChangeMade: Bool {
        get { locationPromptPresenter.initialMapChangeMade }
        set { locationPromptPresenter.initialMapChangeMade = newValue }
    }
    var isSurveyCardShown: Bool { locationPromptPresenter.isSurveyCardShown }
    var mapIsAtANaturalStoppingPoint: Bool {
        locationPromptPresenter.mapIsAtANaturalStoppingPoint(
            stopSheetIsPresenting: stopSheet.isPresenting,
            semiModalPanel: semiModalPanel,
            semiModalMapItemController: semiModalMapItemController,
            applicationIsActive: UIApplication.shared.applicationState == .active
        )
    }

    // MARK: - On-Demand Dock & Trip Planner

    private var _onDemandProbeController: OnDemandProbeController?
    var onDemandProbeController: OnDemandProbeController {
        if let existing = _onDemandProbeController { return existing }
        let controller = OnDemandProbeController.make(application: application)
        _onDemandProbeController = controller
        return controller
    }
    var onDemandDockHost: OnDemandDockHostController?

    private var _tripPlanEmptyFallback: TripPlanEmptyFallback?
    var tripPlanEmptyFallback: TripPlanEmptyFallback {
        if let existing = _tripPlanEmptyFallback { return existing }
        let fallback = TripPlanEmptyFallback(probeController: onDemandProbeController, notificationCenter: application.notificationCenter)
        fallback.onChange = { [weak self] isShowingCard in self?.tripPlanEmptyFallbackDidChange(isShowingCard: isShowingCard) }
        _tripPlanEmptyFallback = fallback
        return fallback
    }

    var tripPlannerPanelObserver: TripPlannerPanelObserver?
    var semiModalTripPlannerController: FloatingPanelController?
    var tripPlanner: TripPlanner?
    var tripPlannerHostingController: UIViewController?
    var tripPlannerMapDelegate: TripPlannerMapDelegate?

    lazy var tripPlannerMapView: MKMapView = {
        let mapView = MKMapView.autolayoutNew()
        mapView.alpha = 0
        view.insertSubview(mapView, belowSubview: mapRegionManager.mapView)
        mapView.pinToSuperview(.edges)
        return mapView
    }()

    /// True while `tripPlannerMapView` is the map on screen.
    var isShowingTripPlannerMap = false {
        didSet {
            if isViewLoaded, oldValue != isShowingTripPlannerMap { renderMapStatus() }
        }
    }

    /// The map the rider is actually looking at (`tripPlannerMapView` in route mode; otherwise the main map).
    var visibleMapView: MKMapView {
        isShowingTripPlannerMap ? tripPlannerMapView : mapRegionManager.mapView
    }

    // MARK: - Map Layers

    var mapLayerRegistrar: MapLayerRegistrar?
    var rentalAnnotationSyncer: RentalAnnotationSyncer?
    var rentalLayerCoordinator: RentalLayerCoordinator? { mapLayerRegistrar?.rentalCoordinator }
    var stopRouteFocusLayerRegionIdentifier: Int?
    let mapLayersTipPresenter = TipPresenter(tip: MapLayersTip())

    /// Internal for tests: stands in for `traitCollection.presentsBarsVertically`.
    var presentsBarsVerticallyOverride: Bool?

    // MARK: - Private State

    private var longPressGesture: UILongPressGestureRecognizer?
    private var resignedActiveAt: Date?
    private var bookmarkReloadTask: Task<Void, Never>?

    // MARK: - Init / Deinit

    public init(application: Application) {
        self.application = application
        let initialMapType = MapBaseType(application.mapRegionManager.userSelectedMapType)
        self.viewModel = MapViewModel(application: application, initialMapType: initialMapType)
        self.toolbarCoordinator = MapClassicToolbarCoordinator(application: application, viewModel: viewModel)
        self.searchCoordinator = MapClassicSearchCoordinator(application: application)
        self.panelBridge = MapPanelStateBridge(application: application)
        self.locationPromptPresenter = MapLocationPromptPresenter(application: application)

        super.init(nibName: nil, bundle: nil)

        searchCoordinator.attach(host: self)
        panelBridge.attach(host: self)
        locationPromptPresenter.attach(host: self)

        toolbarCoordinator.onCenterUserLocation = { [weak self] in self?.centerMapOnUserLocationViaTap(nil) }
        toolbarCoordinator.onToggleMapType = { [weak self] in self?.presentMapSheet() }
        toolbarCoordinator.onPresentWeather = { [weak self] in self?.topmostPresentedController.present($0, animated: true) }

        title = Strings.map
        tabBarItem.image = Icons.mapTabIcon
        tabBarItem.selectedImage = Icons.mapSelectedTabIcon
        tabBarItem.accessibilityIdentifier = "tab_map"

        application.mapRegionManager.addDelegate(self)
        application.locationService.addDelegate(self)
        application.regionsService.addDelegate(self)

        application.notificationCenter.addObserver(self, selector: #selector(applicationDidBecomeActive(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        application.notificationCenter.addObserver(self, selector: #selector(applicationWillResignActive(_:)), name: UIApplication.willResignActiveNotification, object: nil)
        application.notificationCenter.addObserver(self, selector: #selector(reloadBookmarkAnnotations), name: .bookmarksDidChange, object: nil)
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit {
        bookmarkReloadTask?.cancel()
        bookmarkReloadTask = nil
        if let longPressGesture {
            longPressGesture.view?.removeGestureRecognizer(longPressGesture)
        }
        mapLayerRegistrar?.stopObserving()
        _onDemandProbeController?.detach(from: application)
        _tripPlanEmptyFallback?.stop()
        toolbarCoordinator.tearDown()
        searchCoordinator.tearDown()
        panelBridge.tearDown()
        locationPromptPresenter.tearDown()
        mapLayersTipPresenter.stop()
        application.mapRegionManager.removeDelegate(self)
        application.locationService.removeDelegate(self)
        application.regionsService.removeDelegate(self)
        application.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - UIViewController

    public override func loadView() {
        view = MapContainerView()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()

        let mapView = mapRegionManager.mapView
        view.addSubview(mapView)
        mapView.pinToSuperview(.edges)

        panelBridge.installFloatingPanel(in: self)
        installOnDemandDock()

        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        tabBarItem.scrollEdgeAppearance = appearance

        // Add toolbar before constraining the status pill, since the pill's
        // trailing constraint references toolbar.leadingAnchor.
        toolbarCoordinator.installToolbar(in: view, above: mapView)
        observeVerticalBarEdge()
        locationPromptPresenter.installStatusView(in: view, leadingTo: toolbar)

        let gesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        gesture.minimumPressDuration = 0.5
        gesture.delegate = self
        mapView.addGestureRecognizer(gesture)
        longPressGesture = gesture

        configureMapLayers()
        NotificationCenter.default.addObserver(self, selector: #selector(mapLayerStateDidChange(_:)), name: .mapLayerEnabledStateDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(mapLayerStateDidChange(_:)), name: .mapLayerAvailabilityDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rentalRangeFilterDidChange(_:)), name: .rentalRangeFilterDidChange, object: nil)
        application.notificationCenter.addObserver(self, selector: #selector(rentalsDeepLinkPending(_:)), name: .rentalsDeepLinkPending, object: nil)

        bindViewModel()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        application.mapRegionManager.mapViewDelegate = self
        viewModel.reloadBookmarks()
        navigationController?.setNavigationBarHidden(true, animated: false)
        updateControlsPlacement(animated: false)
        locationPromptPresenter.updateVisibleMapRect()
        layoutMapMargins()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)

        viewModel.start()
        updateVoiceover()
        showMapLayersTipIfNeeded()
        showExternallyRequestedContent()

        if locationPromptPresenter.armsFeedbackPromptOnReturn {
            locationPromptPresenter.armsFeedbackPromptOnReturn = false
            locationPromptPresenter.scheduleFeedbackPrompt()
        }
        locationPromptPresenter.checkForSurveyPrompt(viewModel: viewModel)
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)

        navigationController?.setNavigationBarHidden(false, animated: false)
        navigationController?.setToolbarHidden(true, animated: false)
        locationPromptPresenter.cancelScheduledFeedbackPrompt()

        if application.launchRouteGate.isClaimed {
            application.launchRouteGate.suppress()
        }
        mapLayersTipPresenter.stop()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutOnDemandDock()
    }

    // MARK: - ViewModel Binding

    private func bindViewModel() {
        toolbarCoordinator.bind { [weak self] mapType in
            guard let self else { return }
            // Persistence is owned by `MapViewModel.toggleMapType()`; the
            // sink here only mirrors the selection onto MapKit's mapView
            // and refreshes the toolbar icon so both stay in step when
            // the value changes through any path (VM toggle, external
            // defaults edit, cross-view sync).
            self.mapRegionManager.mapView.mapType = mapType.mkMapType
            // Route mode swaps in `tripPlannerMapView` and hides the main map,
            // so a change made mid-trip has to reach the map the rider can see
            // too. Gated on the flag rather than applied unconditionally: the
            // trip map is lazy, and setting a property on it would build it for
            // riders who never plan a trip. See #1451.
            if self.isShowingTripPlannerMap {
                self.tripPlannerMapView.mapType = mapType.mkMapType
            }
        }
        locationPromptPresenter.bind(to: viewModel)
    }

    func renderMapStatus() {
        locationPromptPresenter.renderMapStatus(
            stopSheetStopID: panelBridge.stopSheetStopID,
            isShowingTripPlannerMap: isShowingTripPlannerMap,
            viewModel: viewModel
        )
        toolbarCoordinator.setLocationAvailable(application.locationService.isLocationUseAuthorized)
        layoutMapMargins()
    }

    // MARK: - User Location & Map Chrome

    @objc func centerMapOnUserLocationViaTap(_ sender: Any?) {
        guard isLoadedAndOnScreen else { return }
        application.analytics?.reportEvent(pageURL: "app://localhost/map", label: AnalyticsLabels.mapShowUserLocationButtonTapped, value: nil)
        centerMapOnUserLocation()
    }

    func centerMapOnUserLocation() {
        guard isLoadedAndOnScreen else { return }

        let mapView = visibleMapView
        let userLocation = mapView.userLocation
        guard userLocation.isValid else { return }

        mapView.setCenterCoordinate(
            centerCoordinate: userLocation.coordinate,
            zoomLevel: viewModel.zoomLevelForCurrentLocation(),
            animated: true
        )

        if floatingPanel.state == .full {
            floatingPanel.move(to: .half, animated: true)
        }
    }

    func layoutMapMargins() {
        mapRegionManager.mapView.directionalLayoutMargins = traitCollection.horizontalSizeClass == .regular
            ? NSDirectionalEdgeInsets(top: 0, leading: MapPanelLandscapeLayout.WidthSize + ThemeMetrics.padding, bottom: 0, trailing: 0)
            : NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: MapPanelLayout.EstimatedDrawerTipStateHeight, trailing: 0)
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        mapRegionManager.userPressedMap(gesture)
    }

    /// Must return `true` for user-dropped pin removal to work alongside MKMapView's internal gestures.
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    // MARK: - Application State

    @objc func applicationWillResignActive(_ notification: NSNotification) {
        resignedActiveAt = Date()
    }

    @objc func applicationDidBecomeActive(_ notification: NSNotification) {
        viewModel.onAppBecameActive()

        guard let resignedActiveAt, ReturnRecenter.shouldRecenter(
            absence: abs(resignedActiveAt.timeIntervalSinceNow),
            region: application.regionsService.currentRegion,
            location: application.locationService.currentLocation,
            isShowingSheet: false
        ) else { return }

        centerMapOnUserLocation()
    }

    @objc private func reloadBookmarkAnnotations() {
        bookmarkReloadTask?.cancel()
        bookmarkReloadTask = Task { @MainActor [weak self] in self?.viewModel.reloadBookmarks() }
    }

    // MARK: - Presentation & Delegate Forwarding

    func show(stop: Stop, deselecting annotation: MKAnnotation? = nil) { panelBridge.show(stop: stop, deselecting: annotation) }
    func show(stopID: StopID) { panelBridge.show(stopID: stopID) }
    func prepareMapForPushedStopPage(deselecting annotation: MKAnnotation?) { panelBridge.prepareMapForPushedStopPage(deselecting: annotation) }
    func dismissStopSheetForReplacement() { panelBridge.dismissStopSheetForReplacement() }
    func createSemiModalPanel(childController: UIViewController) -> OBAFloatingPanelController { panelBridge.createSemiModalPanel(childController: childController) }
    func showSemiModalPanel(childController: UIViewController) { panelBridge.showSemiModalPanel(childController: childController) }
    public func dismissModalController(_ controller: UIViewController) { panelBridge.dismissModalController(controller) }
    func dismissExistingSemiModalPanel(animated: Bool = false, forceCancelRouteSearch: Bool = false) { panelBridge.dismissExistingSemiModalPanel(animated: animated, forceCancelRouteSearch: forceCancelRouteSearch) }
    func dismissExistingMapItemController(animated: Bool = false) { panelBridge.dismissExistingMapItemController(animated: animated) }
    func displayMapItemController(_ mapItem: MKMapItem, userPin: UserDroppedPin? = nil) { panelBridge.displayMapItemController(mapItem, userPin: userPin) }
    func updateVoiceover() { panelBridge.updateVoiceover(from: self) }

    /// Enters search with `text` typed in, for the Search intent. The trip
    /// planner, the stop sheet and the route and place panels sit over the
    /// search drawer, so each closes first, as its Close button closes it.
    func showSearch(_ text: String) {
        loadViewIfNeeded()
        tripPlanner?.reset()
        dismissTripPlannerController()
        dismissStopSheetForReplacement()
        dismissExistingMapItemController()
        dismissExistingSemiModalPanel(forceCancelRouteSearch: true)
        panelBridge.mapPanelController.showSearch(text)
    }

    public func locationService(_ service: LocationService, locationChanged location: CLLocation) { locationPromptPresenter.locationChanged(location) }
    public func mapRegionManagerDataLoadingStarted(_ manager: MapRegionManager) { toolbarCoordinator.dataLoadingStarted() }
    public func mapRegionManagerDataLoadingFinished(_ manager: MapRegionManager) { toolbarCoordinator.dataLoadingFinished() }
    public func mapRegionManagerDismissSearch(_ manager: MapRegionManager) { searchCoordinator.dismissSearch() }
    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) { searchCoordinator.mapView(mapView, didSelect: view) }
    func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {}
    func mapRegionManager(_ manager: MapRegionManager, customize stopAnnotationView: StopAnnotationView) { searchCoordinator.customizeStopAnnotationView(stopAnnotationView) }
    public func mapRegionManager(_ manager: MapRegionManager, didSelectUserAnnotation annotation: UserDroppedPin) { searchCoordinator.didSelectUserAnnotation(annotation) }
    public func mapRegionManager(_ manager: MapRegionManager, didRemoveUserAnnotation annotation: UserDroppedPin) { searchCoordinator.didRemoveUserAnnotation(annotation) }
    public func mapRegionManager(_ manager: MapRegionManager, noSearchResults response: SearchResponse) { searchCoordinator.handleNoSearchResults(response) }
    public func mapRegionManager(_ manager: MapRegionManager, disambiguateSearch response: SearchResponse) { searchCoordinator.handleDisambiguateSearch(response) }
    public func mapRegionManager(_ manager: MapRegionManager, showSearchResult response: SearchResponse) { searchCoordinator.handleShowSearchResult(manager, response: response) }
    @objc public func mapRegionManagerShowZoomInStatus(_ manager: MapRegionManager, showStatus: Bool) { searchCoordinator.updateZoomWarnings(stops: showStatus, rentals: manager.rentalZoomHintStatus) }
}
