//
//  MapFloatingPanelController.swift
//  OBANext
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import UIKit
import Combine
import FloatingPanel
import OBAKitCore
import MapKit
import TipKit
import SwiftUI

protocol MapPanelDelegate: NSObjectProtocol {
    func mapPanelController(_ controller: MapFloatingPanelController, didSelectStop stopID: Stop.ID)
    func mapPanelController(_ controller: MapFloatingPanelController, didSelectMapItem mapItem: MKMapItem)
    func mapPanelControllerDidChangeChildViewController(_ controller: MapFloatingPanelController)
    func mapPanelController(_ controller: MapFloatingPanelController, moveTo state: FloatingPanelState, animated: Bool)
}

/// This is the view controller that powers the drawer on the `MapViewController`.
class MapFloatingPanelController: VisualEffectViewController,
    AgencyAlertsDelegate,
    AppContext,
    RegionsServiceDelegate,
    SearchDelegate,
    NearbyStopsListDataSource,
    NearbyStopsListDelegate,
    UISearchBarDelegate,
    UIPopoverPresentationControllerDelegate {

    let mapRegionManager: MapRegionManager

    public weak var mapPanelDelegate: MapPanelDelegate?
    public private(set) var currentScrollView: UIScrollView?

    public let application: Application

    let viewModel: MapPanelViewModel
    private var cancellables = Set<AnyCancellable>()

    // Nearby Stops
    private var nearbyStopsListViewController: NearbyStopsListViewController!

    // NearbyStopsListDataSource — cached from Combine emissions so synchronous
    // `@Published` (`willSet`) updates never read stale ViewModel values.
    private(set) var highSeverityAlerts: [AgencyAlert] = []
    private(set) var stops: [Stop] = []
    var userLocation: CLLocation? { application.locationService.currentLocation }

    private var resetFudgeFactorWorkItem: DispatchWorkItem?
    /// The in-flight search; held for cancellation and so tests can await it.
    private(set) var searchTask: Task<Void, Never>?

    /// The route the rider last picked from the search list.
    private var requestedRoute: RouteDestination?

    // Search
    private var searchListViewController: UIHostingController<SearchListView>!
    var searchBarText: String = ""

    // MARK: - Init/Deinit
    init(application: Application, mapRegionManager: MapRegionManager, delegate: MapPanelDelegate) {
        self.application = application
        self.mapRegionManager = mapRegionManager
        self.mapPanelDelegate = delegate
        self.viewModel = MapPanelViewModel(application: application)
        self.highSeverityAlerts = viewModel.highSeverityAlerts
        self.stops = viewModel.nearbyStops

        super.init(nibName: nil, bundle: nil)

        self.mapRegionManager.addDelegate(self)
        self.application.regionsService.addDelegate(self)
        self.application.alertsStore.addDelegate(self)
    }

    // isolated: the body touches main-actor state (delegate lists).
    isolated deinit {
        tripPlannerTipPresenter.stop()
        resetFudgeFactorWorkItem?.cancel()
        searchTask?.cancel()
        mapRegionManager.removeDelegate(self)
        application.regionsService.removeDelegate(self)
        application.alertsStore.removeDelegate(self)
    }

    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - UI

    /// Used to hide or show content when the floating panel disappears behind the tab bar on iOS 26.
    func didCollapse(_ collapsed: Bool) {
        childContentContainerView.isHidden = collapsed
        nearbyStopsListViewController.view.isHidden = collapsed
    }

    private var childContentContainerView: UIView!

    func toggleSearch(showingSearch: Bool) {
        let oldViewController: UIViewController = showingSearch ? nearbyStopsListViewController : searchListViewController
        let newViewController: UIViewController = showingSearch ? searchListViewController : nearbyStopsListViewController

        if newViewController.parent === self, newViewController.view.superview === childContentContainerView {
            return
        }

        oldViewController.willMove(toParent: nil)
        oldViewController.view.removeFromSuperview()
        oldViewController.removeFromParent()

        newViewController.willMove(toParent: self)
        addChild(newViewController)
        childContentContainerView.addSubview(newViewController.view)
        newViewController.view.pinToSuperview(.edges)
        newViewController.didMove(toParent: self)

        // Update the current scroll view, so FloatingPanel can track the newly installed view.
        currentScrollView = showingSearch ? nil : nearbyStopsListViewController.scrollView

        mapPanelDelegate?.mapPanelControllerDidChangeChildViewController(self)
    }

    /// The nearby list's scroll view arrives on the list's first layout, after
    /// `toggleSearch` has installed the list, so FloatingPanel is told again.
    private func nearbyStopsScrollViewChanged() {
        guard nearbyStopsListViewController.parent === self else { return }
        currentScrollView = nearbyStopsListViewController.scrollView
        mapPanelDelegate?.mapPanelControllerDidChangeChildViewController(self)
    }

    // MARK: - UI/Search

    public private(set) var inSearchMode = false {
        didSet {
            guard inSearchMode != oldValue else { return }

            if inSearchMode {
                application.analytics?.reportEvent(pageURL: "app://localhost/map", label: AnalyticsLabels.searchSelected, value: nil)
                viewModel.enterSearchMode()
            }
            else {
                viewModel.exitSearchMode()
                // Panel move to .tip is handled by viewModel.$requestedPanelDetent binding.
            }

            toggleSearch(showingSearch: inSearchMode)
        }
    }

    private lazy var searchBar: UISearchBar = {
        let searchBar = UISearchBar.autolayoutNew()
        searchBar.searchBarStyle = .minimal
        searchBar.delegate = self
        searchBar.searchTextField.accessibilityIdentifier = "map_search_field"
        return searchBar
    }()

    // MARK: - UIViewController

    public override func viewDidLoad() {
        super.viewDidLoad()

        // Add search bar
        visualEffectView.contentView.addSubview(searchBar)
        searchBar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchBar.topAnchor.constraint(equalTo: visualEffectView.contentView.safeAreaLayoutGuide.topAnchor, constant: ThemeMetrics.floatingPanelTopInset),
            searchBar.leadingAnchor.constraint(equalTo: visualEffectView.contentView.safeAreaLayoutGuide.leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: visualEffectView.contentView.safeAreaLayoutGuide.trailingAnchor)
        ])

        // Add child content container view
        childContentContainerView = UIView.autolayoutNew()
        visualEffectView.contentView.addSubview(childContentContainerView)
        NSLayoutConstraint.activate([
            childContentContainerView.topAnchor.constraint(equalTo: searchBar.bottomAnchor, constant: 0),
            childContentContainerView.leadingAnchor.constraint(equalTo: visualEffectView.contentView.leadingAnchor),
            childContentContainerView.trailingAnchor.constraint(equalTo: visualEffectView.contentView.trailingAnchor),
            childContentContainerView.bottomAnchor.constraint(equalTo: visualEffectView.contentView.bottomAnchor)
        ])

        // Initialize view controllers
        nearbyStopsListViewController = NearbyStopsListViewController()
        nearbyStopsListViewController.view.translatesAutoresizingMaskIntoConstraints = false
        nearbyStopsListViewController.dataSource = self
        nearbyStopsListViewController.delegate = self
        nearbyStopsListViewController.onScrollViewChange = { [weak self] in
            self?.nearbyStopsScrollViewChanged()
        }

        nearbyStopsListViewController.onExpandSearchTapped = { [weak self] in
            guard let self else { return }

            self.resetFudgeFactorWorkItem?.cancel()

            self.mapRegionManager.preferredLoadDataRegionFudgeFactor = 3.0

            // Force a data reload by simulating a region change event.
            self.mapRegionManager.mapView(self.mapRegionManager.mapView, regionDidChangeAnimated: false)

            // Create a new work item to reset the value
            let workItem = DispatchWorkItem { [weak self] in
                // This ensures that the next time the user pans the map normally,
                // the app goes back to its standard, efficient search radius.
                self?.mapRegionManager.preferredLoadDataRegionFudgeFactor =
                    UIAccessibility.isVoiceOverRunning ? MapRegionManager.VoiceOverLoadDataRegionFudgeFactor : MapRegionManager.DefaultLoadDataRegionFudgeFactor
            }

            self.resetFudgeFactorWorkItem = workItem

            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: workItem)
        }

        let searchListView = UIHostingController(rootView: SearchListView(searchInteractor: searchInteractor))
        searchListViewController = searchListView
        searchListViewController.view.translatesAutoresizingMaskIntoConstraints = false
        searchListViewController.view.backgroundColor = .clear

        bindViewModel()
    }

    private func bindViewModel() {
        bindNearbyContent()
        bindPanelDetent()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)

        toggleSearch(showingSearch: inSearchMode)
        updateSearchBarPlaceholderText()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)

        tripPlannerTipPresenter.showIfNeeded(
            in: self,
            sourceItem: { [weak self] in self?.searchBar },
            sourceRect: { [weak self] in self?.searchBar.bounds },
            animated: animated
        )
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)

        tripPlannerTipPresenter.stop()
    }

    // MARK: - Tips

    private let tripPlannerTipPresenter = TipPresenter(tip: TripPlannerTip())

    // MARK: - Agency Alerts

    public func agencyAlertsUpdated() {
        viewModel.refreshAlerts()
    }

    // MARK: - NearbyStopsListViewControllerDelegate methods
    func didSelect(stopID: Stop.ID) {
        mapPanelDelegate?.mapPanelController(self, didSelectStop: stopID)
    }

    func didSelect(agencyAlert: AgencyAlert) {
        self.application.viewRouter.navigateTo(alert: agencyAlert, from: self)
    }

    func previewViewController(for stopID: Stop.ID) -> UIViewController? {
        return application.viewRouter.makeStopController(stopID: stopID)
    }

    // MARK: - Search UI and Data

    private func updateSearchBarPlaceholderText() {
        guard let region = application.regionsService.currentRegion else {
            searchBar.placeholder = nil
            return
        }

        if application.features.tripPlanning == .running {
            searchBar.placeholder = OBALoc("map_floating_panel.where_are_you_going", value: "Where are you going?", comment: "Search bar placeholder on the map floating panel when the trip planner is enabled.")
        }
        else {
            searchBar.placeholder = Formatters.searchPlaceholderText(region: region)
        }
    }

    func performSearch(request: SearchRequest) {
        if let searchText = searchBar.text {
            application.analytics?.reportSearchQuery(searchText)
        }

        searchBar.resignFirstResponder()
        mapPanelDelegate?.mapPanelController(self, moveTo: .half, animated: true)

        cancelRouteRequest()
        searchTask?.cancel()
        searchTask = Task { [weak application = self.application] in
            guard let application else { return }
            await application.searchManager.search(request: request)
        }
    }

    func showMapItem(_ mapItem: MKMapItem) {
        // Save to recent map items
        application.userDataStore.addRecentMapItem(mapItem)

        cancelRouteRequest()
        mapPanelDelegate?.mapPanelController(self, didSelectMapItem: mapItem)
        exitSearchMode()
    }

    func searchInteractor(_ searchInteractor: SearchInteractor, showStop stop: Stop) {
        cancelRouteRequest()
        mapPanelDelegate?.mapPanelController(self, didSelectStop: stop.id)
    }

    /// The map leaves search once the route has loaded.
    func searchInteractor(_ searchInteractor: SearchInteractor, showRoute destination: RouteDestination) {
        searchTask?.cancel()
        requestedRoute = destination
        application.queueOrOpenRoute(destination)
    }

    /// The app loads a picked route, so it would still open after the rider moved on.
    /// Not part of `exitSearchMode()`, which the map calls to show the loaded route.
    private func cancelRouteRequest() {
        if let requestedRoute { application.cancelOpeningRoute(requestedRoute) }
        requestedRoute = nil
    }

    func searchInteractorClearRecentSearches(_ searchInteractor: SearchInteractor) {
        confirmClearing(title: Strings.clearRecentSearchesConfirmation) { $0.deleteAllRecentMapItems() }
    }

    func searchInteractorClearRecentRoutes(_ searchInteractor: SearchInteractor) {
        confirmClearing(title: SearchInteractor.clearRecentRoutesConfirmation) { $0.deleteAllRecentRoutes() }
    }

    private func confirmClearing(title: String, clear: @escaping (UserDataStore) -> Void) {
        let alertController = UIAlertController.deletionAlert(title: title) { [weak self] _ in
            guard let self = self else { return }
            clear(self.application.userDataStore)
            self.searchInteractor.searchModeObjects(text: searchBarText)
        }

        present(alertController, animated: true, completion: nil)
    }

    var offersSearchScopes: Bool { false }

    var isVehicleSearchAvailable: Bool {
        application.features.obaco == .running
    }

    public func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        searchBarText = searchText
        searchInteractor.searchModeObjects(text: searchBarText)
    }

    public func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        // The list still holds the last search's rows, or none yet.
        searchBarText = searchBar.text ?? ""
        searchInteractor.searchModeObjects(text: searchBarText)
        inSearchMode = true
        searchBar.showsCancelButton = true
    }

    public func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        cancelRouteRequest()
        exitSearchMode()
    }

    /// Enters search with `text` in the search bar and its suggestions listed,
    /// as if the rider had typed it; see `ViewRouter.showSearch(_:from:)`.
    func showSearch(_ text: String) {
        loadViewIfNeeded()
        searchBar.text = text
        searchBarText = text
        searchBar.showsCancelButton = true
        inSearchMode = true
        searchInteractor.searchModeObjects(text: text)
        searchBar.becomeFirstResponder()
    }

    /// Cancels searching and exits search mode.
    /// Keyboard dismissal alone (for example via interactive list scrolling or
    /// `searchBar.resignFirstResponder()` in `performSearch`) intentionally stays
    /// in search mode until an explicit exit (`exitSearchMode()`).
    public func exitSearchMode() {
        searchTask?.cancel()
        searchTask = nil
        searchBar.text = nil
        searchBar.resignFirstResponder()
        searchBar.showsCancelButton = false
        inSearchMode = false
    }

    lazy var searchInteractor = SearchInteractor(application: application, delegate: self)
}

// MARK: - ViewModel Binding

private extension MapFloatingPanelController {
    func bindNearbyContent() {
        // `@Published` emits in `willSet`, before the backing property updates.
        // Capture the emitted values directly before refreshing the list so
        // `NearbyStopsListDataSource` never reads stale ViewModel state.
        Publishers.CombineLatest(viewModel.$nearbyStops, viewModel.$highSeverityAlerts)
            .sink { [weak self] stops, alerts in
                guard let self else { return }
                self.stops = stops
                self.highSeverityAlerts = alerts
                self.nearbyStopsListViewController.updateList()
            }
            .store(in: &cancellables)
    }

    func bindPanelDetent() {
        // Map PanelDetent to FloatingPanel state here, so the view model stays free of FloatingPanel.
        viewModel.$requestedPanelDetent
            .dropFirst()
            // Re-publishing the same detent shouldn't re-trigger a `move(to:)` animation.
            .removeDuplicates()
            .sink { [weak self] detent in
                guard let self else { return }
                let state: FloatingPanelState
                switch detent {
                case .tip:  state = .tip
                case .half: state = .half
                case .full: state = .full
                }
                mapPanelDelegate?.mapPanelController(self, moveTo: state, animated: true)
            }
            .store(in: &cancellables)
    }
}

// MARK: - MapRegionDelegate

extension MapFloatingPanelController: MapRegionDelegate {
    public func mapRegionManager(_ manager: MapRegionManager, showSearchResult response: SearchResponse) {
        exitSearchMode()
    }

    public func mapRegionManager(_ manager: MapRegionManager, stopsUpdated stops: [Stop]) {
        viewModel.updateNearbyStops(stops)
    }

    // MARK: - RegionsServiceDelegate

    public func regionsService(_ service: RegionsService, updatedRegion region: Region) {
        updateSearchBarPlaceholderText()
    }
}
