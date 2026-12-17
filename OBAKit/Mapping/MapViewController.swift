//
//  MapViewController.swift
//  OBANext
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

// swiftlint:disable file_length

import UIKit
import MapKit
import Combine
import FloatingPanel
import OBAKitCore
import SwiftUI
import OTPKit
import SafariServices

/// Displays a map, a set of stops rendered as annotation views, and the user's location if authorized.
///
/// `MapViewController` is the average user's primary means of interacting with OneBusAway data.
class MapViewController: UIViewController,
    FloatingPanelControllerDelegate,
    LocationServiceDelegate,
    MapRegionDelegate,
    MapRegionMapViewDelegate,
    ModalDelegate,
    MapPanelDelegate,
    UIContextMenuInteractionDelegate,
    UIGestureRecognizerDelegate {

    // MARK: - Hoverbar

    lazy var toolbar: HoverBar = {
        let hover = HoverBar.autolayoutNew()
        hover.tintColor = ThemeColors.shared.label
        hover.stackView.addArrangedSubview(locationButton)

        locationButton.isHidden = !application.locationService.isLocationUseAuthorized

        hover.stackView.addArrangedSubview(HoverBarSeparator())
        hover.stackView.addArrangedSubview(toggleMapTypeButton)
        updateMapTypeButton(mapType: viewModel.mapType)

        if application.features.obaco == .running {
            hover.stackView.addArrangedSubview(HoverBarSeparator())
            hover.stackView.addArrangedSubview(weatherButton)
        }

        configureLargeContentViewer(on: hover, buttons: [locationButton, toggleMapTypeButton, weatherButton])

        return hover
    }()

    /// The hover bar's controls as system toolbar items, for a vertical bar. See
    /// `MapViewController+VerticalBar.swift`.
    lazy var verticalBarItems: MapToolbarItems = {
        let items = MapToolbarItems(
            location: locationButton,
            mapLayers: toggleMapTypeButton,
            weather: weatherButton,
            showsWeather: application.features.obaco == .running
        )
        items.setLocationAvailable(application.locationService.isLocationUseAuthorized)
        return items
    }()

    // MARK: - Data

    let application: Application

    var mapRegionManager: MapRegionManager {
        return application.mapRegionManager
    }

    let viewModel: MapViewModel
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Surveys

    private var surveyCardView: SurveyLauncherCardView?

    // MARK: - On-demand dock

    lazy var onDemandProbeController = OnDemandProbeController.make(application: application)
    var onDemandDockHost: OnDemandDockHostController?
    lazy var tripPlanEmptyFallback: TripPlanEmptyFallback = {
        let fallback = TripPlanEmptyFallback(probeController: onDemandProbeController, notificationCenter: application.notificationCenter)
        fallback.onChange = { [weak self] isShowingCard in self?.tripPlanEmptyFallbackDidChange(isShowingCard: isShowingCard) }
        return fallback
    }()
    /// The planner panel's delegate, held here because the panel keeps it weakly.
    var tripPlannerPanelObserver: TripPlannerPanelObserver?

    // MARK: - Init

    public init(application: Application) {
        self.application = application
        let initialMapType = MapBaseType(application.mapRegionManager.userSelectedMapType)
        self.viewModel = MapViewModel(application: application, initialMapType: initialMapType)

        super.init(nibName: nil, bundle: nil)

        title = Strings.map
        tabBarItem.image = Icons.mapTabIcon
        tabBarItem.selectedImage = Icons.mapSelectedTabIcon
        tabBarItem.accessibilityIdentifier = "tab_map"

        // Assign delegates
        self.application.mapRegionManager.addDelegate(self)
        self.application.locationService.addDelegate(self)
        self.application.regionsService.addDelegate(self)

        self.application.notificationCenter.addObserver(self, selector: #selector(applicationDidBecomeActive(_:)), name: UIApplication.didBecomeActiveNotification, object: nil)
        self.application.notificationCenter.addObserver(self, selector: #selector(applicationWillResignActive(_:)), name: UIApplication.willResignActiveNotification, object: nil)
        self.application.notificationCenter.addObserver(self, selector: #selector(reloadBookmarkAnnotations), name: .bookmarksDidChange, object: nil)
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit {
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

        mapStatusView.configure(with: application.locationService)

        let statusTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleMapStatusTap(_:)))
        mapStatusView.addGestureRecognizer(statusTapGesture)

        view.addSubview(mapStatusView)

        mapStatusView.onLargeContentViewerActivate = { [weak self] in
            guard let self else { return }
            self.activateMapStatus(sender: self.mapStatusView)
        }

        floatingPanel.addPanel(toParent: self)
        installOnDemandDock()

        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        tabBarItem.scrollEdgeAppearance = appearance

        // Add toolbar before constraining the status pill, since the pill's
        // trailing constraint references toolbar.leadingAnchor.
        view.insertSubview(toolbar, aboveSubview: mapView)

        // Toolbar: anchored to safe area top-right, independent of status pill.
        // This matches Apple Maps where right-side buttons stay fixed regardless
        // of whether a floating status element is visible.
        NSLayoutConstraint.activate([
            toolbar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -ThemeMetrics.controllerMargin),
            toolbar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ThemeMetrics.controllerMargin),
            toolbar.widthAnchor.constraint(equalToConstant: 42.0),
            locationButton.heightAnchor.constraint(equalTo: locationButton.widthAnchor),
            toggleMapTypeButton.heightAnchor.constraint(equalTo: toggleMapTypeButton.widthAnchor)
        ])
        observeVerticalBarEdge()

        // Status pill: centered horizontally, anchored to safe area top.
        // Max width prevents overflow on long status text or large Dynamic Type.
        // Trailing constraint keeps the pill from overlapping the toolbar on narrow devices.
        NSLayoutConstraint.activate([
            mapStatusView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            mapStatusView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: ThemeMetrics.padding),
            mapStatusView.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.85),
            mapStatusView.trailingAnchor.constraint(lessThanOrEqualTo: toolbar.leadingAnchor, constant: -ThemeMetrics.padding),
        ])

        // Long press gesture to add a pin to the map

        longPressGesture = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPressGesture.minimumPressDuration = 0.5
        longPressGesture.delegate = self
        mapView.addGestureRecognizer(longPressGesture)

        configureMapLayers()
        NotificationCenter.default.addObserver(self, selector: #selector(mapLayerStateDidChange(_:)), name: .mapLayerEnabledStateDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(mapLayerStateDidChange(_:)), name: .mapLayerAvailabilityDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rentalRangeFilterDidChange(_:)), name: .rentalRangeFilterDidChange, object: nil)

        bindViewModel()
    }

    private func bindViewModel() {
        bindWeather()
        bindMapStatus()
        bindMapType()
        bindSurveyPrompt()
    }

    private func bindSurveyPrompt() {
        viewModel.surveyToPresent
            .receive(on: DispatchQueue.main)
            .sink { [weak self] survey in self?.presentSurvey(survey) }
            .store(in: &cancellables)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        // Only one map will be visible on screen at any given time,
        // and so we can swap this delegate on the MapRegionManager
        // at different times. I think this expectation will become
        // unfounded when UIScene gets adopted in the app. TODO.
        application.mapRegionManager.mapViewDelegate = self
        viewModel.reloadBookmarks()

        navigationController?.setNavigationBarHidden(true, animated: false)
        updateControlsPlacement(animated: false)

        updateVisibleMapRect()
        layoutMapMargins()

    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)

        viewModel.start()
        updateVoiceover()
        showMapLayersTipIfNeeded()
        showExternallyRequestedContent()

        if armsFeedbackPromptOnReturn {
            armsFeedbackPromptOnReturn = false
            scheduleFeedbackPrompt()
        }
        Task { @MainActor [weak viewModel] in await viewModel?.checkForSurveyPrompt() }
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)

        navigationController?.setNavigationBarHidden(false, animated: false)
        // Pushed pages bring their own bar items; they shouldn't inherit the map's.
        navigationController?.setToolbarHidden(true, animated: false)

        // A rider who dismisses a stop sheet and immediately switches tabs shouldn't be
        // chased by an alert from a screen they've left.
        cancelScheduledFeedbackPrompt()

        // A launch route still loading would be drawn behind wherever the rider
        // went. One not claimed yet, still waiting for a region, can show later.
        if application.launchRouteGate.isClaimed {
            application.launchRouteGate.suppress()
        }

        mapLayersTipPresenter.stop()
    }

    // MARK: - Surveys

    /// Called from `bindViewModel()` when `MapViewModel.surveyToPresent` emits.
    /// The VM owns "once per session" + reminder scheduling; the VC owns the UI.
    private func presentSurvey(_ survey: Survey) {
        // Guard against a stray double-emit from racing the floating card. If
        // a card is already up, tell the VM we didn't present so it rolls back
        // its session flag and a later check can re-emit.
        guard surveyCardView == nil else {
            viewModel.didPresentSurveyPrompt(survey, presented: false)
            return
        }
        presentMapSurveyCard(for: survey)
        // Reminder advances on confirmed presentation; the VM rolls back its
        // session flag if `presented` is false.
        viewModel.didPresentSurveyPrompt(survey, presented: true)
    }

    /// Presents the floating survey launcher card above the search panel. The
    /// card is the single entry point for every map survey: tapping `Take survey`
    /// opens an external survey, or presents the full in-app survey for others.
    private func presentMapSurveyCard(for survey: Survey) {
        let card = SurveyLauncherCardView(style: .floating)
        card.configure(title: survey.launcherTitle, subtitle: nil)
        card.onTakeSurvey = { [weak self] in self?.handleMapSurveyTakeSurvey(survey) }
        card.onDismiss = { [weak self] in self?.handleMapSurveyDismiss(survey) }

        // 16pt insets and gap above the search panel, per the design handoff.
        let cardInset: CGFloat = 16.0
        view.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: cardInset),
            card.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -cardInset),
            card.bottomAnchor.constraint(equalTo: floatingPanel.surfaceView.topAnchor, constant: -cardInset)
        ])
        surveyCardView = card

        card.alpha = 0
        card.transform = CGAffineTransform(translationX: 0, y: 12)
        UIView.animate(withDuration: 0.3, delay: 0, options: .curveEaseOut) {
            card.alpha = 1
            card.transform = .identity
        }
        updateOnDemandDockContext()
    }

    private func handleMapSurveyTakeSurvey(_ survey: Survey) {
        if survey.isExternalSurvey {
            let launcher = ExternalSurveyLauncher(surveyService: application.surveyService)
            launcher.launch(
                survey: survey,
                stop: nil,
                onSuccess: { [weak self] in self?.dismissMapSurveyCard() },
                onFailure: { [weak self] in
                    self?.dismissMapSurveyCard()
                    self?.showMapExternalSurveyError()
                }
            )
        } else {
            let surveyVC = SurveyViewController(survey: survey, surveyService: application.surveyService)
            let navigation = UINavigationController(rootViewController: surveyVC)
            topmostPresentedController.present(navigation, animated: true)
            dismissMapSurveyCard()
        }
    }

    private func handleMapSurveyDismiss(_ survey: Survey) {
        application.surveyService.postpone(survey)
        dismissMapSurveyCard()
    }

    private func dismissMapSurveyCard() {
        guard let card = surveyCardView else { return }
        surveyCardView = nil
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseIn, animations: {
            card.alpha = 0
            card.transform = CGAffineTransform(translationX: 0, y: 12)
        }, completion: { _ in
            card.removeFromSuperview()
        })
        updateOnDemandDockContext()
    }

    private func showMapExternalSurveyError() {
        topmostPresentedController.present(ExternalSurveyLauncher.errorAlert(), animated: true)
    }

    // MARK: - User Location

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

        // It is possible to activate the center map button via Voiceover. When the user
        // centers the map on their location, partially collapse the sheet to enable mapview interaction.
        if floatingPanel.state == .full {
            floatingPanel.move(to: .half, animated: true)
        }
    }

    // MARK: - Status View Handlers

    @objc private func handleMapStatusTap(_ sender: UITapGestureRecognizer) {
        activateMapStatus(sender: sender)
    }

    private func activateMapStatus(sender: Any) {
        // The stops zoom target (~1 km tall) is inside the rental window too, so
        // one zoom serves both hints.
        //
        // Branch on what the pill shows, not on the view model: while a stop sheet
        // is up or in route mode the zoom hints stand down and a location warning
        // can show in their place, and tapping that must open its alert rather
        // than zoom the map behind it.
        switch mapStatusView.indicator {
        case .zoomInForStops, .zoomInForRentals:
            didTapZoomInForStops()
        default:
            didTapMapStatus(sender)
        }
    }

    private func didTapZoomInForStops() {
        let currentCenter = mapRegionManager.mapView.region.center

        let targetSpan = MKCoordinateSpan(
            latitudeDelta: MapViewModel.zoomInForStopsSpan,
            longitudeDelta: MapViewModel.zoomInForStopsSpan
        )

        let newRegion = MKCoordinateRegion(center: currentCenter, span: targetSpan)
        mapRegionManager.mapView.setRegion(newRegion, animated: true)
    }

    @objc func didTapMapStatus(_ sender: Any) {
        guard isLoadedAndOnScreen else { return }
        // See `MapStatusTapAction` for the App Review rule this follows.
        switch MapStatusTapAction(mapStatusView.state(for: application.locationService)) {
        case .requestAuthorization:
            application.locationService.requestInUseAuthorization()
        case .requestFullAccuracy:
            application.locationService.requestTemporaryFullAccuracyAuthorization(withPurposeKey: MapStatusView.fullAccuracyPurposeKey)
        case .offerSettings:
            let alert = MapStatusView.locationServicesOffAlert { [weak self] in
                guard let self, let url = URL(string: UIApplication.openSettingsURLString) else { return }
                self.application.open(url, options: [:], completionHandler: nil)
            }
            topmostPresentedController.present(alert, animated: true)
        case .nothing:
            break
        }
    }

    private lazy var locationButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(Icons.nearMe, for: .normal)
        button.addTarget(self, action: #selector(centerMapOnUserLocationViaTap), for: .touchUpInside)
        button.accessibilityLabel = OBALoc("map_controller.center_user_location", value: "Center map on current location", comment: "Map controller for centering the map on the user's current location.")
        return button
    }()

    // MARK: - Weather

    private lazy var weatherButton: UIButton = {
        var config = UIButton.Configuration.plain()
        config.imagePlacement = .top
        config.title = "—"
        // The toolbar pins this button to 42pt (see the width constraint above),
        // and `.plain()` ships nonzero horizontal insets that the old
        // `UIButton(type: .system)` did not have. That left the title too little
        // room: a two-digit temperature already wrapped onto three lines
        // ("1", "8", "°"). Zero the horizontal insets only — the vertical ones
        // still separate the icon from the temperature under `imagePlacement`.
        // See: https://github.com/OneBusAway/onebusaway-ios/issues/1344
        config.contentInsets.leading = 0
        config.contentInsets.trailing = 0
        let button = UIButton(configuration: config)
        // The title can't grow past what fits in 42pt, so it stops at the largest
        // non-accessibility size; beyond that the large content viewer (set up
        // with the toolbar) shows it full size. The font has to be built against
        // the button's own traits — `preferredFont(forTextStyle:)` alone reads the
        // app-wide size and ignores this cap.
        button.maximumContentSizeCategory = .extraExtraExtraLarge
        button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { [weak button] incoming in
            var outgoing = incoming
            outgoing.font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: button?.traitCollection).bold
            return outgoing
        }
        // No `adjustsFontSizeToFitWidth` here, deliberately. Autoshrink only acts
        // on a label pinned to one line, and a `UIButton.Configuration` title is
        // not — so setting it shrinks nothing while reading as though the width
        // problem were handled. `7f2c1b8b` added it in 2019, #1318's Configuration
        // switch dropped it, and #1357 restored it; it has been inert since.
        //
        // It was never what fixed #1344 either: `18°` wrapped because `.plain()`
        // insets ate the 42pt, which the block above corrects.
        //
        // Making it real needs `titleLabel?.numberOfLines = 1` alongside it, which
        // trades wrapping for truncation when the scale floor still doesn't fit.
        // That is a visible change to a 42pt toolbar button and wants a device.
        button.addTarget(self, action: #selector(showWeather), for: .touchUpInside)
        button.accessibilityLabel = OBALoc("map_controller.show_weather_button", value: "Show Weather Forecast", comment: "Accessibility label for a button that provides the current forecast")
        return button
    }()

    @objc private func showWeather() {
        guard weatherDisplay != nil else { return }

        let host = UIHostingController(
            rootView: WeatherDetailPopupHost(viewModel: viewModel)
        )
        host.modalPresentationStyle = .overFullScreen
        host.modalTransitionStyle = .crossDissolve
        host.view.backgroundColor = .clear
        topmostPresentedController.present(host, animated: true)
    }

    private var weatherDisplay: WeatherDisplay? {
        didSet {
            if let display = weatherDisplay {
                // Configuration-based buttons ignore `setTitle`/`setImage`. Update
                // the configuration only so the stacked icon + temp actually show.
                var config = weatherButton.configuration ?? .plain()
                config.image = UIImage(systemName: WeatherFormatter.systemImageName(for: display.header.iconName))?
                    .withRenderingMode(.alwaysTemplate)
                config.title = display.buttonTitle
                weatherButton.configuration = config
                weatherButton.accessibilityValue = display.buttonAccessibilityValue
                weatherButton.largeContentTitle = display.buttonTitle
                weatherButton.largeContentImage = config.image
                weatherButton.isHidden = false
                verticalBarItems.updateWeather(
                    symbolName: WeatherFormatter.systemImageName(for: display.header.iconName),
                    temperature: display.buttonTitle,
                    accessibilityValue: display.buttonAccessibilityValue
                )
            } else {
                weatherButton.isHidden = true
                verticalBarItems.updateWeather(symbolName: nil, temperature: nil, accessibilityValue: nil)
            }
        }
    }

    // MARK: - Long Press Gesture

    private var longPressGesture: UILongPressGestureRecognizer!

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        // Only handle the began state to avoid multiple pins
        guard gesture.state == .began else { return }
        mapRegionManager.userPressedMap(gesture)
    }

    // MARK: - UIGestureRecognizerDelegate

    /// Must return `true` for user-dropped pin removal to work alongside MKMapView's internal gestures.
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }

    // MARK: - Trip Planner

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

    /// True while `tripPlannerMapView` is the map on screen. Set by
    /// `showTripPlannerMapView()` and `hideTripPlannerMapView()`, which live in
    /// `MapViewController+TripPlanner.swift` — hence internal, not `private(set)`.
    var isShowingTripPlannerMap = false {
        didSet {
            // The zoom pills stand down in route mode; see `renderMapStatus()`.
            if isViewLoaded, oldValue != isShowingTripPlannerMap { renderMapStatus() }
        }
    }

    /// The map the rider is actually looking at. `tripPlannerMapView` stands in for
    /// the main map for the duration of route mode, so anything that moves or reads
    /// "the map" has to ask which of the two is on screen. See #1441.
    ///
    /// Keyed on `isShowingTripPlannerMap` rather than on either map's `isHidden`:
    /// `tripPlannerMapView` is lazy and starts life with `isHidden == false`, so an
    /// `isHidden` test would name the wrong map until the first planned trip ends,
    /// and would build the map merely to ask the question.
    var visibleMapView: MKMapView {
        isShowingTripPlannerMap ? tripPlannerMapView : mapRegionManager.mapView
    }

    // MARK: - Map Type
    public lazy var toggleMapTypeButton: UIButton = {
        let button = UIButton(type: .system)
        button.addTarget(self, action: #selector(toggleMapType), for: .touchUpInside)
        button.accessibilityLabel = MapTypeButtonPresentation.accessibilityLabel

        button.addSubview(mapLayerBadge)
        NSLayoutConstraint.activate([
            mapLayerBadge.topAnchor.constraint(equalTo: button.topAnchor, constant: 2),
            mapLayerBadge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
            mapLayerBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 15),
            mapLayerBadge.heightAnchor.constraint(equalToConstant: 15)
        ])

        return button
    }()

    /// The active-layer count on the basemap button — the primary discoverability
    /// lever for the Map sheet: layer state is readable without opening anything.
    lazy var mapLayerBadge: UILabel = {
        let label = UILabel.autolayoutNew()
        // Scales with Dynamic Type, capped where a digit still fits the badge on
        // a 42pt button; the large content viewer covers the sizes beyond.
        label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(for: .systemFont(ofSize: 10, weight: .bold), maximumPointSize: 13)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = MapTypeButtonPresentation.badgeTextColor
        label.textAlignment = .center
        label.backgroundColor = ThemeColors.shared.brand
        label.layer.cornerRadius = 7.5
        label.layer.masksToBounds = true
        label.isHidden = true
        label.isUserInteractionEnabled = false
        // The count is folded into the button's accessibility value instead.
        label.isAccessibilityElement = false
        return label
    }()

    /// The basemap button opens the Map sheet, which absorbs the old
    /// standard/hybrid toggle as its basemap tiles.
    @objc private func toggleMapType() {
        presentMapSheet()
    }

    // MARK: - Map Layers

    /// Retained here because `RegionsService` holds its delegates weakly.
    var mapLayerRegistrar: MapLayerRegistrar?

    /// Mirrors the coordinator's published rentals onto the map view. Retained here
    /// because `RentalLayerCoordinator` no longer knows about `MKMapView`, so the
    /// syncer is the UIKit-side bridge and must be retained by the view controller.
    var rentalAnnotationSyncer: RentalAnnotationSyncer?

    var rentalLayerCoordinator: RentalLayerCoordinator? { mapLayerRegistrar?.rentalCoordinator }

    /// The region `StopRouteFocusMapLayer` was last (re)registered for, so
    /// `configureMapLayers()` can tell an actual region change (rebuild, with a
    /// fresh `ShapeCache`) apart from `updatedRegionsList` firing with the same
    /// region — which happens routinely and must not tear the layer down.
    var stopRouteFocusLayerRegionIdentifier: Int?

    let mapLayersTipPresenter = TipPresenter(tip: MapLayersTip())

    // The layer/sheet/tip machinery lives in MapViewController+MapLayers.swift.

    // MARK: - Application State

    private var resignedActiveAt: Date?

    @objc func applicationWillResignActive(_ notification: NSNotification) {
        resignedActiveAt = Date()
    }

    @objc func applicationDidBecomeActive(_ notification: NSNotification) {
        // EC12: notify ViewModel so it can refresh data (e.g. weather) without UIKit imports.
        viewModel.onAppBecameActive()

        // Shared with the map panel. The UIKit map re-centers whatever it shows,
        // as it always has.
        guard let resignedActiveAt, ReturnRecenter.shouldRecenter(
            absence: abs(resignedActiveAt.timeIntervalSinceNow),
            region: application.regionsService.currentRegion,
            location: application.locationService.currentLocation,
            isShowingSheet: false
        ) else { return }

        centerMapOnUserLocation()
    }

    @objc private func reloadBookmarkAnnotations() {
        DispatchQueue.main.async { [weak self] in
            self?.viewModel.reloadBookmarks()
        }
    }

    // MARK: - Content Presentation

    /// Displays the specified stop.
    ///
    /// - Parameters:
    ///   - stop: The stop to display.
    ///   - annotation: The annotation the stop was opened from, if any. Deselected when the
    ///     stop sheet closes so the map doesn't keep a pin highlighted for a dismissed sheet.
    func show(stop: Stop, deselecting annotation: MKAnnotation? = nil) {
        guard prefersPushedStopPage else {
            present(stopController: application.viewRouter.makeStopController(stop: stop, showToolbarOnBottom: true), deselecting: annotation)
            return
        }
        prepareMapForPushedStopPage(deselecting: annotation)
        application.viewRouter.navigateTo(stop: stop, from: self)
    }

    /// Displays the specified stop by ID.
    func show(stopID: StopID) {
        guard prefersPushedStopPage else {
            present(stopController: application.viewRouter.makeStopController(stopID: stopID, showToolbarOnBottom: true))
            return
        }
        prepareMapForPushedStopPage(deselecting: nil)
        application.viewRouter.navigateTo(stopID: stopID, from: self)
    }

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

    /// Set while a pushed stop page covers the map. Coming back from it is a
    /// stopping point, as closing the stop sheet is, so it arms the feedback
    /// prompt too.
    private var armsFeedbackPromptOnReturn = false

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
        armsFeedbackPromptOnReturn = true

        guard let annotation else { return }
        mapRegionManager.mapView.deselectAnnotation(annotation, animated: false)
    }

    /// Brings the Stop page up as a half-detent sheet over the map. `stopController` is a plain
    /// `UIViewController` because the context-menu commit hands back the preview's controller
    /// untyped; anything other than the Stop page is pushed rather than dropped.
    private func present(stopController: UIViewController, deselecting annotation: MKAnnotation? = nil) {
        guard let stopPageVC = stopController as? StopPageViewController else {
            application.viewRouter.navigate(to: stopController, from: self)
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

        stopSheet.present(stopPageVC, from: self) { [weak self] in
            guard let self else { return }

            if let annotation {
                self.mapRegionManager.mapView.deselectAnnotation(annotation, animated: true)
            }

            self.stopFocusCancellables.removeAll()
            (self.mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer)?.end()
            self.stopSheetStopID = nil
            self.floatingPanel.view.accessibilityElementsHidden = false

            self.scheduleFeedbackPrompt()
        }

        // The search panel is still there beneath the stop sheet, where VoiceOver and
        // Speak Screen read it in place of what's drawn (#2329). After `present`, like
        // everything below: a stop-to-stop swap runs the outgoing handler inside it.
        floatingPanel.view.accessibilityElementsHidden = true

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
        cancelScheduledFeedbackPrompt()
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
            guard mapRegionManager.isMapLayerEnabled(id: TripFocusMapLayer.layerID),
                  let tripLayer = mapRegionManager.mapLayer(id: TripFocusMapLayer.layerID) as? TripFocusMapLayer else { return }

            let stopLayer = mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer
            stopLayer?.setSuppressed(tripFocus != nil)

            if let tripFocus {
                // Evaluated when the layer frames, not now: the sheet is still
                // animating up at this point.
                tripLayer.cameraInsets = { [weak self] in self?.sheetCameraInsets() ?? .zero }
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
        // calls back into `onTripPagePush` below.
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
                self?.centerMapAboveSheet(on: stop.coordinate)
            }
            .store(in: &stopFocusCancellables)
    }

    /// Torn down alongside the layer when the sheet closes.
    private var stopFocusCancellables = Set<AnyCancellable>()

    /// Owns the half-detent panel that shows the redesigned Stop page over the map.
    /// Internal so trip-planner tests can put a sheet up the same way a map pin does.
    lazy var stopSheet = StopSheetPresenter()

    /// The stop whose sheet is up, or nil between presentations — the single
    /// switch behind both of the things the map does differently while a sheet
    /// owns the screen: the zoom pill stays down, and every stop but this one
    /// recedes to a background dot.
    ///
    /// Tracked here rather than read from `stopSheet.isPresenting` because the
    /// presenter's own flag flips at points inside `present`/`dismiss` that this
    /// controller doesn't observe; a stop-to-stop swap in particular runs the
    /// outgoing dismissal in the middle of the incoming presentation.
    private var stopSheetStopID: StopID? {
        didSet {
            guard oldValue != stopSheetStopID else { return }
            mapRegionManager.stopSheetSelection = stopSheetStopID
            renderMapStatus()
            updateOnDemandDockContext()
        }
    }

    /// Presents the feedback prompt after a stop sheet is dismissed, a natural
    /// stopping point.
    private lazy var feedbackPromptPresenter = FeedbackPromptPresenter(application: application)

    // MARK: - Feedback Prompt

    /// The pending delayed presentation, held so it can be cancelled when the map fills
    /// the space the dismissed sheet left behind. Readable for tests.
    private(set) var feedbackPromptWorkItem: DispatchWorkItem?

    /// Arms the feedback prompt a beat after a stop sheet leaves the screen.
    ///
    /// The delay keeps the alert from racing the sheet's dismissal animation, per Apple's
    /// sample guidance on delaying review asks. It also means the map can change out from
    /// under the scheduled block — another sheet, a place card, a tab switch, a trip to the
    /// background — so eligibility is re-checked when the timer fires rather than when it
    /// is set.
    private func scheduleFeedbackPrompt() {
        cancelScheduledFeedbackPrompt()

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.feedbackPromptWorkItem = nil
            self.feedbackPromptPresenter.presentIfEligible(from: self) { [weak self] in
                self?.mapIsAtANaturalStoppingPoint ?? false
            }
        }

        feedbackPromptWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: workItem)
    }

    private func cancelScheduledFeedbackPrompt() {
        feedbackPromptWorkItem?.cancel()
        feedbackPromptWorkItem = nil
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
        cancelScheduledFeedbackPrompt()
    }

    /// Whether the map is still the quiet, unoccupied screen it was when the prompt was armed.
    ///
    /// `presentIfEligible`'s own `presentedViewController == nil` check can't see any of this:
    /// the stop sheet and the semi-modal panels are FloatingPanel *children* of this controller,
    /// not modal presentations. The spec's rule that the prompt never appears on the stop screen
    /// depends entirely on the first three clauses here. Internal for tests.
    var mapIsAtANaturalStoppingPoint: Bool {
        !stopSheet.isPresenting
            && semiModalPanel == nil
            && semiModalMapItemController == nil
            && view.window != nil
            && UIApplication.shared.applicationState == .active
    }

    // MARK: - Overlays

    /// Internal for tests.
    let mapStatusView = MapStatusView.autolayoutNew()

    /// Sets the margins for the map view to keep the scale and legal info within the viewable area.
    /// Call this when you modify top level UI.
    func layoutMapMargins() {
        if traitCollection.horizontalSizeClass == .regular {
            self.mapRegionManager.mapView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: MapPanelLandscapeLayout.WidthSize + ThemeMetrics.padding, bottom: 0, trailing: 0)
        } else {
            self.mapRegionManager.mapView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: MapPanelLayout.EstimatedDrawerTipStateHeight, trailing: 0)
        }
    }

    // MARK: - Semi Modals

    private(set) var semiModalPanel: FloatingPanelController?

    /// A search, map item, or trip planner panel the rider opened over the map.
    var isShowingRiderActivityPanel: Bool {
        mapPanelController.inSearchMode
            || semiModalPanel != nil
            || semiModalMapItemController != nil
            || semiModalTripPlannerController != nil
    }

    private func createFloatingPanelSurfaceAppearance() -> SurfaceAppearance {
        let appearance = SurfaceAppearance()
        appearance.cornerRadius = ThemeMetrics.cornerRadius
        appearance.backgroundColor = .clear
        return appearance
    }

    /// `OBAFloatingPanelController` rather than a plain `FloatingPanelController`
    /// for its grabber: a labelled element with Expand and Collapse actions, the
    /// only way a VoiceOver or Switch Control user can resize the card. Not
    /// `MapViewController` as delegate — its delegate methods are written for the
    /// main map panel and would impose its layout here; callers that need panel
    /// events (the trip planner) set their own.
    func createSemiModalPanel(childController: UIViewController) -> OBAFloatingPanelController {
        let panel = OBAFloatingPanelController(application, delegate: nil)
        panel.surfaceView.appearance = createFloatingPanelSurfaceAppearance()

        // Set a content view controller.
        panel.set(contentViewController: childController)

        panel.contentInsetAdjustmentBehavior = .never

        if let scrollableChildController = childController as? Scrollable {
            panel.track(scrollView: scrollableChildController.scrollView)
        }

        return panel
    }

    private func removeSemiModalPanel(_ panel: FloatingPanelController, animated: Bool = true) {
        panel.willMove(toParent: nil)

        panel.hide(animated: animated) {
            panel.view.removeFromSuperview()
            panel.removeFromParent()
        }
    }

    func showSemiModalPanel(childController: UIViewController) {
        dismissStopSheetForReplacement()
        dismissExistingMapItemController()
        dismissExistingSemiModalPanel()

        let panel = createSemiModalPanel(childController: childController)
        addSemiModalPanel(panel)

        semiModalPanel = panel
        updateOnDemandDockContext()
    }

    // MARK: - Floating Panel Controller

    /// The floating panel controller, which displays a drawer at the bottom of the map.
    lazy var floatingPanel: OBAFloatingPanelController = {
        let panel = OBAFloatingPanelController(application, delegate: self)
        panel.isRemovalInteractionEnabled = false
        panel.surfaceView.appearance = createFloatingPanelSurfaceAppearance()

        // Set a content view controller.
        panel.set(contentViewController: mapPanelController)

        panel.contentMode = .fitToBounds

        // Content Inset Adjustment + OBAListView don't play well together and causes undefined behavior,
        // as described in "OBAListView "sticky" row behavior while scrolling in panel" (#321)
        panel.contentInsetAdjustmentBehavior = .never

        return panel
    }()

    public func floatingPanel(_ vc: FloatingPanelController, layoutFor newCollection: UITraitCollection) -> FloatingPanelLayout {
        switch newCollection.horizontalSizeClass {
        case .regular:
            return MapPanelLandscapeLayout(initialState: .half)
        default:
            return MapPanelLayout(initialState: .tip)
        }
    }

    public func floatingPanelDidChangeState(_ vc: FloatingPanel.FloatingPanelController) {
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
        updateOnDemandDockContext()
    }

    func updateVoiceover() {
        mapRegionManager.preferredLoadDataRegionFudgeFactor = UIAccessibility.isVoiceOverRunning ? MapRegionManager.VoiceOverLoadDataRegionFudgeFactor : MapRegionManager.DefaultLoadDataRegionFudgeFactor

        if UIAccessibility.isVoiceOverRunning {
            floatingPanel.move(to: .half, animated: true)

            if !floatingPanel.userHasSeenFullSheetVoiceoverChange {
                topmostPresentedController.present(OBAFloatingPanelController.fullSheetVoiceoverAlert(), animated: true)
                floatingPanel.userHasSeenFullSheetVoiceoverChange = true
            }
        }
    }

    // MARK: - Modal Delegate

    public func dismissModalController(_ controller: UIViewController) {
        // Check if it's the map item controller
        if controller == semiModalMapItemController?.contentViewController {
            // Only deselect user-dropped pin annotations — other annotation types
            // (stops, bookmarks) manage their own selection state.
            mapRegionManager.mapView.selectedAnnotations.forEach { annotation in
                if annotation is UserDroppedPin {
                    mapRegionManager.mapView.deselectAnnotation(annotation, animated: true)
                }
            }

            dismissExistingMapItemController(animated: true)
        }
        // Check if it's the semi modal panel
        else if controller == semiModalPanel?.contentViewController {
            dismissExistingSemiModalPanel(animated: true, forceCancelRouteSearch: true)
        }
        else {
            controller.dismiss(animated: true, completion: nil)
            updateOnDemandDockContext()
        }
    }

    // MARK: - Map Item Controller

    private(set) var semiModalMapItemController: FloatingPanelController?

    private func dismissSemiModalPanel(_ panel: FloatingPanelController?, animated: Bool, clear: () -> Void) {
        if let panel {
            removeSemiModalPanel(panel, animated: animated)
            clear()
        }
        updateOnDemandDockContext()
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
                // overlays, and route mode removed
                // its stop annotations when it appeared. Remove only route-owned
                // content while preserving the newly presented search.
                let mapView = mapRegionManager.mapView
                mapView.removeOverlays(routeStops.polylines)
                mapView.removeAnnotations(routeStops.stops ?? [])
            }
        }

        dismissSemiModalPanel(semiModalPanel, animated: animated) {
            semiModalPanel = nil
        }
    }

    /// Dismisses the currently displayed map item controller panel, if one exists.
    /// Ensures proper cleanup before displaying a new map item or when the associated pin is removed.
    /// - Parameter animated: Whether to animate the dismissal. Use `false` for immediate replacement,
    ///   `true` for user-initiated actions like pin removal.
    func dismissExistingMapItemController(animated: Bool = false) {
        dismissSemiModalPanel(semiModalMapItemController, animated: animated) {
            semiModalMapItemController = nil
        }
    }

    /// Presents a `MapItemController` with the provided `MKMapItem` as a semi-modal panel.
    /// - Parameters:
    ///   - mapItem: The map item to display
    ///   - userPin: Optional user-dropped pin associated with this map item (for removal functionality)
    func displayMapItemController(_ mapItem: MKMapItem, userPin: UserDroppedPin? = nil) {
        dismissStopSheetForReplacement()
        dismissExistingMapItemController()
        dismissExistingSemiModalPanel()
        // Create remove pin handler if this is a user-dropped pin
        let removePinHandler: (() -> Void)?
        if let pin = userPin {
            removePinHandler = { [weak self] in
                self?.mapRegionManager.removeUserAnnotation(pin)
            }
        } else {
            removePinHandler = nil
        }

        self.floatingPanel.move(to: .tip, animated: true)

        let mapItemController = MapItemViewController(
            application: application,
            mapItem: mapItem,
            delegate: self,
            removePinHandler: removePinHandler,
            planTripHandler: { [weak self] in
                guard let self else { return }
                self.dismissExistingMapItemController(animated: true)
                self.showTripPlanner(destination: mapItem)
            },
            coverageProbe: onDemandCoverageProbe,
            openOnDemandDetail: { [weak self] match, check in self?.openOnDemandDetail(match, check: check) }
        )
        let semiModal = createSemiModalPanel(childController: mapItemController)
        addSemiModalPanel(semiModal)
        self.semiModalMapItemController = semiModal
        updateOnDemandDockContext()
    }

    // MARK: - Map Panel Controller

    private lazy var mapPanelController = MapFloatingPanelController(application: application, mapRegionManager: application.mapRegionManager, delegate: self)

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
        }
        else {
            animated = false
        }

        mapRegionManager.mapView.setCenter(mapDestination, animated: animated)
        displayMapItemController(mapItem)
    }

    func mapPanelControllerDidChangeChildViewController(_ controller: MapFloatingPanelController) {
        // If there is a new scroll view, tell floating panel to track the new scroll view.
        // Else, untrack its currently tracking scroll view.
        if let newScrollView = controller.currentScrollView {
            floatingPanel.track(scrollView: newScrollView)
        } else if let currentTrackingScrollView = floatingPanel.trackingScrollView {
            floatingPanel.untrack(scrollView: currentTrackingScrollView)
        }
        updateOnDemandDockContext()
    }

    func mapPanelController(_ controller: MapFloatingPanelController, moveTo state: FloatingPanelState, animated: Bool) {
        floatingPanel.move(to: state, animated: animated)
    }

    // MARK: Loading Indicator

    lazy var loadingIndicator: UIActivityIndicatorView = {
        let indicator: UIActivityIndicatorView

        indicator = UIActivityIndicatorView(style: .medium)
        indicator.color = ThemeColors.shared.brand

        indicator.hidesWhenStopped = true
        return indicator
    }()

    var loadingIndicatorTimer: Timer?

    /// Map data loads that have started and not finished. Loads overlap, so the
    /// spinner stays up until the last one finishes, not the first (#2353).
    private(set) var dataLoadsInFlight = 0

    public func mapRegionManagerDataLoadingStarted(_ manager: MapRegionManager) {
        dataLoadsInFlight += 1
        // A load that overlaps another rides on the timer the first one started.
        guard dataLoadsInFlight == 1 else { return }

        // Never orphan a scheduled timer: one left running could show the
        // spinner after every load has finished.
        loadingIndicatorTimer?.invalidate()
        loadingIndicatorTimer = nil

        // If loading takes more than a second, show the activity indicator.
        loadingIndicatorTimer = Timer.scheduledMainActorTimer(withTimeInterval: 1, repeats: false) { [weak self] in
            guard let self = self, self.dataLoadsInFlight > 0 else { return }
            UIView.transition(with: self.toolbar.stackView, duration: 0.25, options: .allowAnimatedContent, animations: {
                self.toolbar.stackView.addArrangedSubview(self.loadingIndicator)
                self.loadingIndicator.startAnimating()
            })
        }
    }

    public func mapRegionManagerDataLoadingFinished(_ manager: MapRegionManager) {
        // Never below zero: a load that started before this controller was
        // listening finishes without a start.
        dataLoadsInFlight = max(dataLoadsInFlight - 1, 0)
        guard dataLoadsInFlight == 0 else { return }

        loadingIndicatorTimer?.invalidate()
        loadingIndicatorTimer = nil

        UIView.transition(with: self.toolbar.stackView, duration: 0.25, options: .allowAnimatedContent, animations: {
            self.toolbar.stackView.removeArrangedSubview(self.loadingIndicator)
            self.loadingIndicator.stopAnimating()
        })
    }

    public func mapRegionManagerDismissSearch(_ manager: MapRegionManager) {
        mapPanelController.exitSearchMode()
    }

    // MARK: - LocationServiceDelegate

    /// Internal so `showPendingRentalsIfNeeded()` can latch it: a deep-linked
    /// camera must not be yanked to the device by the next GPS fix.
    var initialMapChangeMade = false

    private(set) var promptUserOnRegionMismatch = true

    /// Whether `applyLaunchCamera` has had a usable fix. Only the first fix is a
    /// launch: a rider who opened the map in the region and later walks out of
    /// it isn't asked to change region mid-session, whether the next look comes
    /// from a location update or from the map reappearing.
    private var hasAppliedLaunchFix = false

    private static let programmaticRadiusInMeters = 200.0

    private var regionMismatchBulletin: RegionMismatchBulletin?

    /// Updates the visible area on the map view based on the user's selected `Region` and current location.
    private func updateVisibleMapRect() {
        applyLaunchCamera(userLocation: application.locationService.currentLocation)
    }

    /// Frames GPS when it sits in the selected region; otherwise the region's
    /// service rect (or last in-region viewport). The first location fix used
    /// to call `programmaticallyUpdateVisibleMapRegion` unconditionally, which
    /// is why a Taipei GPS with Puget Sound selected opened on Taipei (#615).
    private func applyLaunchCamera(userLocation: CLLocation?) {
        guard !hasAppliedLaunchFix,
              let currentRegion = application.regionsService.currentRegion else { return }
        if LaunchMapCamera.isValidLocation(userLocation) {
            hasAppliedLaunchFix = true
        }

        switch LaunchMapCamera.target(
            selectedRegion: currentRegion,
            userLocation: userLocation,
            lastVisibleMapRect: mapRegionManager.lastVisibleMapRect
        ) {
        case .userLocation:
            if let userLocation {
                programmaticallyUpdateVisibleMapRegion(location: userLocation)
            }
        case .mapRect(let rect, let showMismatch):
            if !initialMapChangeMade {
                mapRegionManager.mapView.visibleMapRect = rect
                // Latch on mismatch so the next GPS callback cannot yank the
                // camera to the device. No GPS yet: leave the latch open so a
                // later in-region fix can still zoom in for stops.
                if showMismatch {
                    initialMapChangeMade = true
                }
            }
            if showMismatch && promptUserOnRegionMismatch {
                promptUserOnRegionMismatch = false
                if let regionMismatchBulletin = RegionMismatchBulletin(application: application),
                   let uiApp = application.delegate?.uiApplication {
                    self.regionMismatchBulletin = regionMismatchBulletin
                    self.regionMismatchBulletin?.show(in: uiApp)
                }
            }
        }
    }

    func programmaticallyUpdateVisibleMapRegion(location: CLLocation) {
        guard !initialMapChangeMade else {
            return
        }

        initialMapChangeMade = true
        let region = MKCoordinateRegion(center: location.coordinate, latitudinalMeters: MapViewController.programmaticRadiusInMeters, longitudinalMeters: MapViewController.programmaticRadiusInMeters)
        mapRegionManager.mapView.setRegion(region, animated: false)
    }

    public func locationService(_ service: LocationService, locationChanged location: CLLocation) {
        applyLaunchCamera(userLocation: location)
    }

}

// MARK: - MapRegionDelegate

extension MapViewController {
    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        // Layer-owned annotations (rental vehicles, rental clusters) present
        // their own detail sheets.
        if let annotation = view.annotation, presentLayerDetail(for: annotation, in: mapView) {
            return
        }

        if let vehicleAnnotation = view.annotation as? StopVehicleAnnotation {
            // The layer decides what a marker tap means — focus the route, or
            // clear it. Which one depends on whether this is the marker focus is
            // already standing on, so it needs the annotation, not just its route.
            (mapRegionManager.mapLayer(id: StopRouteFocusMapLayer.layerID) as? StopRouteFocusMapLayer)?
                .didSelectVehicle(vehicleAnnotation)
            return
        }

        if let cluster = view.annotation as? MKClusterAnnotation, StopCluster.isStopCluster(cluster) {
            selectStopCluster(cluster, view: view, in: mapView)
            return
        }

        if let region = view.annotation as? Region {
            let title = OBALoc("map_controller.change_region_alert.title", value: "Change Region?", comment: "Title of the alert that appears when the user is updating their current region manually.")
            let messageFmt = OBALoc("map_controller.change_region_alert.message_fmt", value: "Would you like to change your region to %@?", comment: "Body of the alert that appears when the user is updating their current region manually.")
            let alert = UIAlertController(title: title, message: String(format: messageFmt, region.name), preferredStyle: .alert)
            alert.addAction(UIAlertAction.cancelAction)
            alert.addAction(UIAlertAction(title: OBALoc("map_controller.change_region_alert.button", value: "Change Region", comment: "Change Region button on the alert that appears when the user is updating their current region manually."), style: .default, handler: { _ in
                self.application.regionsService.automaticallySelectRegion = false
                self.application.regionsService.currentRegion = region
            }))

            topmostPresentedController.present(alert, animated: true) {
                mapView.deselectAnnotation(view.annotation, animated: true)
            }
        } else if let stop = selectableStop(for: view.annotation) {
            application.analytics?.reportEvent(pageURL: "app://localhost/map", label: AnalyticsLabels.mapStopAnnotationTapped, value: nil)
            show(stop: stop, deselecting: view.annotation)
        } else if let annotation = view.annotation as? UserDroppedPin {
            // Sheet presentation for user-dropped pins is handled via
            // mapRegionManager(_:didSelectUserAnnotation:) delegate callback.
            // Early return here prevents falling through to the MKPlacemark case.
            mapView.setCenter(annotation.coordinate, animated: true)
            return
        } else if let placemark = view.annotation as? MKPlacemark {
            let mapItem = MKMapItem(placemark: placemark)
            displayMapItemController(mapItem)
            mapView.deselectAnnotation(view.annotation, animated: true)
        }
    }

    public func mapRegionManager(_ manager: MapRegionManager, didSelectUserAnnotation annotation: UserDroppedPin) {
        presentMapItem(for: annotation)
    }

    private func presentMapItem(for userPin: UserDroppedPin) {
        if let storedMapItem = mapRegionManager.mapItem(for: userPin) {
            displayMapItemController(storedMapItem, userPin: userPin)
        } else {
            let placemark = MKPlacemark(coordinate: userPin.coordinate)
            let mapItem = MKMapItem(placemark: placemark)
            mapItem.name = userPin.title ?? UserDroppedPin.defaultTitle
            displayMapItemController(mapItem, userPin: userPin)
        }
    }

    func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
        // nop.
    }

    func mapRegionManager(_ manager: MapRegionManager, customize stopAnnotationView: StopAnnotationView) {
        if stopAnnotationView.interactions.count == 0 {
            let interaction = UIContextMenuInteraction(delegate: self)
            stopAnnotationView.addInteraction(interaction)
        }
    }

    /// The stop an annotation opens, for the two annotation types that render as a
    /// `StopAnnotationView`. Bookmarked stops appear on the map as `Bookmark` rather than `Stop`
    /// (see `MapRegionManager.displayUniqueStopAnnotations`), so anything that opens stops from
    /// the map has to handle both or bookmarked stops quietly stop responding to taps.
    private func selectableStop(for annotation: MKAnnotation?) -> Stop? {
        switch annotation {
        case let stop as Stop: return stop
        case let bookmark as Bookmark: return bookmark.stop
        default: return nil
        }
    }

    public func mapRegionManager(_ manager: MapRegionManager, noSearchResults response: SearchResponse) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await AlertPresenter.show(errorMessage: OBALoc("map_controller.no_search_results_found", value: "No search results were found.", comment: "A generic message shown when the user's search query produces no search results."), presentingController: topmostPresentedController)
        }
    }

    public func mapRegionManager(_ manager: MapRegionManager, disambiguateSearch response: SearchResponse) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let searchResults = SearchResultsController(searchResponse: response, application: application, delegate: self)
            let nav = UINavigationController(rootViewController: searchResults)
            application.viewRouter.present(nav, from: topmostPresentedController, isModal: true)
        }
    }

    public func mapRegionManager(_ manager: MapRegionManager, showSearchResult response: SearchResponse) {
        Task { @MainActor [weak self] in
            guard let self, let result = response.results.first else { return }

            switch result {
            case let result as MKMapItem:
                // Check if this MapItem is associated with a user-dropped pin
                let userPin = manager.findUserPin(for: result)
                displayMapItemController(result, userPin: userPin)
            case let result as StopsForRoute:
                let routeStopController = RouteStopsViewController(application: application, stopsForRoute: result, delegate: self)
                showSemiModalPanel(childController: routeStopController)
            case let result as Stop:
                show(stop: result)
            case let result as VehicleStatus:
                if let convertible = TripConvertible(vehicleStatus: result) {
                    let tripController = application.viewRouter.makeTripController(tripConvertible: convertible)
                    application.viewRouter.navigate(to: tripController, from: self)
                }
                else {
                    let msg = OBALoc("map_controller.vehicle_not_on_trip_error", value: "The vehicle you chose doesn't appear to be on a trip right now, which means we don't know how to show it to you.", comment: "This message appears when a searched-for vehicle doesn't have an assigned trip.")
                    await AlertPresenter.show(errorMessage: msg, presentingController: topmostPresentedController)
                }
            default:
                fatalError()
            }
        }
    }

    public func mapRegionManager(_ manager: MapRegionManager, didRemoveUserAnnotation annotation: UserDroppedPin) {
        // Dismiss any open map item controller when a pin is removed
        dismissExistingMapItemController(animated: true)
    }

    @objc public func mapRegionManagerShowZoomInStatus(_ manager: MapRegionManager, showStatus: Bool) {
        viewModel.updateZoomWarnings(stops: showStatus, rentals: manager.rentalZoomHintStatus)
    }
}

// MARK: - Context Menus

extension MapViewController {
    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard
            let annotationView = interaction.view as? MKAnnotationView,
            let stop = annotationView.annotation as? Stop
        else { return nil }

        let previewController = { () -> UIViewController in
            // Built for the sheet, because that's where committing the peek lands it unless
            // VoiceOver is on. The toolbar stays suppressed until `exitPreviewMode()`, so the
            // glance itself is bare.
            let stopController = self.application.viewRouter.makeStopController(stop: stop, showToolbarOnBottom: true)
            (stopController as? Previewable)?.enterPreviewMode()
            return stopController
        }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: previewController, actionProvider: nil)
    }

    public func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionCommitAnimating) {
        guard let viewController = animator.previewViewController else { return }

        animator.addCompletion {
            // The preview controller was built by `makeStopController`, so it lands in the same
            // sheet a tap would produce — peek-and-pop and tap shouldn't disagree about what
            // opening a stop looks like. With VoiceOver on, a tap pushes the stop page
            // instead, and the preview was built for the sheet, so `show(stop:)` builds the
            // pushed one.
            let annotation = (interaction.view as? MKAnnotationView)?.annotation
            if self.prefersPushedStopPage, let stop = annotation as? Stop {
                // The preview is discarded, so it stays in preview mode: leaving it
                // would donate `OpenStopIntent` once its stop loads, on top of the
                // pushed page's own donation.
                self.show(stop: stop, deselecting: annotation)
                return
            }
            (viewController as? Previewable)?.exitPreviewMode()
            self.present(stopController: viewController, deselecting: annotation)
        }
    }
}

// MARK: - ViewModel Binding

private extension MapViewController {
    func bindWeather() {
        viewModel.$weatherDisplay
            .sink { [weak self] display in self?.weatherDisplay = display }
            .store(in: &cancellables)
    }

    func bindMapStatus() {
        // Redrawn on the next main-queue turn, not inside the change (#1547), for two
        // reasons. `objectWillChange` fires before the new state lands, so a redraw
        // from inside it draws the value being replaced. And drawing lays the map
        // out, which can settle its region and update the warning again from inside
        // the send, where Combine drops the nested value. Either way "Zoom in for
        // stops" stayed up at street level with stops on screen. A redraw after the
        // change reads the settled state, however many changes led to it, and
        // `objectWillChange` covers every input without a list to keep in step.
        viewModel.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.renderMapStatus() }
            .store(in: &cancellables)

        // Not a status binding, but `viewDidLoad`'s other observers live in the class
        // body, which is at SwiftLint's `type_body_length` limit.
        application.notificationCenter.addObserver(self, selector: #selector(rentalsDeepLinkPending(_:)), name: .rentalsDeepLinkPending, object: nil)
    }

    func bindMapType() {
        viewModel.$mapType
            .sink { [weak self] mapType in
                guard let self else { return }
                // Persistence is owned by `MapViewModel.toggleMapType()`; the
                // sink here only mirrors the selection onto MapKit's mapView
                // and refreshes the toolbar icon so both stay in step when
                // the value changes through any path (VM toggle, external
                // defaults edit, cross-view sync).
                mapRegionManager.mapView.mapType = mapType.mkMapType
                // Route mode swaps in `tripPlannerMapView` and hides the main map,
                // so a change made mid-trip has to reach the map the rider can see
                // too. Gated on the flag rather than applied unconditionally: the
                // trip map is lazy, and setting a property on it would build it for
                // riders who never plan a trip. See #1451.
                if isShowingTripPlannerMap {
                    tripPlannerMapView.mapType = mapType.mkMapType
                }
                updateMapTypeButton(mapType: mapType)
            }
            .store(in: &cancellables)
    }

    func renderMapStatus() {
        let locationState = mapStatusView.state(for: application.locationService)
        // "Zoom in for stops" stays down while a stop sheet is up: it would sit on
        // top of the route lines the sheet came up to show, to tell the rider about
        // stops they are no longer looking for. Location warnings still surface —
        // those are actionable, and tapping the pill is how you act on them.
        // The rental hint follows the same rule, for the same reason.
        //
        // Both stay down in route mode too. The warnings describe the main map,
        // which is hidden behind the trip planner's then, and tapping one would zoom
        // that hidden map.
        let showsZoomHints = stopSheetStopID == nil && !isShowingTripPlannerMap
        mapStatusView.configure(
            for: locationState,
            zoomInStatus: viewModel.showZoomWarning && showsZoomHints,
            rentalZoomInStatus: viewModel.showRentalZoomHint && showsZoomHints
        )
        locationButton.isHidden = !application.locationService.isLocationUseAuthorized
        verticalBarItems.setLocationAvailable(application.locationService.isLocationUseAuthorized)
        layoutMapMargins()
    }
}

// MARK: - On-demand dock context

/// Kept out of the class body (SwiftLint `type_body_length`); in this file so
/// it can read the private state behind the dock's visibility rule.
extension MapViewController {
    var isSurveyCardShown: Bool { surveyCardView != nil }

    /// A panel being removed is still parented until its hide animation ends,
    /// but its state is `.hidden` from the start.
    var hasSemiModalPanelPresented: Bool {
        [semiModalPanel, semiModalMapItemController, semiModalTripPlannerController]
            .contains { panel in panel.map { $0.parent != nil && $0.state != .hidden } ?? false }
    }

    var isSearchListShown: Bool { mapPanelController.inSearchMode }

    /// `stopSheetStopID`, not `stopSheet.isPresenting`, which the property's
    /// own documentation calls unreliable.
    var isStopSheetPresented: Bool { stopSheetStopID != nil }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutOnDemandDock()
    }
}

// swiftlint:enable file_length
