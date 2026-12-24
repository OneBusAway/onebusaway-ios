//
//  MapPanelRootController.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import UIKit
import OBAKitCore

/// UIKit root for the experimental SwiftUI map-panel experience. Hosts
/// `MapPanelRootView` as its single child controller and surfaces nothing
/// else — the SwiftUI tree owns the entire visible UI.
///
/// Lives alongside `ClassicApplicationRootController` rather than inside it
/// so the classic class stays a `UITabBarController` with non-optional tab VCs.
/// The AppDelegates pick between the two via `ApplicationRootControllerFactory`.
public final class MapPanelRootController: UIViewController {

    public let application: Application
    let coordinator: SheetCoordinator<AppSheetRoute>
    private let host: UIHostingController<ModifiedContent<MapPanelRootView, HostedScenePhaseModifier>>
    /// The panel's `scenePhase`, which SwiftUI leaves at `.background` under the
    /// UIKit life cycle; see `HostedScenePhase`.
    private let scenePhase: HostedScenePhase
    private let bridge: TripPresentationBridge
    /// Kept, with `probeController` and `layersModel`, so the panel can unhook them from the
    /// shared services when it goes away.
    let stopsObserver: MapStopsObserver
    let probeController: OnDemandProbeController
    let layersModel: MapPanelLayersModel
    /// For `showRouteOnMap(_:)` and `showSearch(_:)`. Weak because the root
    /// view owns the factory.
    private(set) weak var factory: AppSheetViewFactory?

    public init(application: Application) {
        self.application = application
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        self.coordinator = coordinator
        let bridge = TripPresentationBridge(coordinator: coordinator)
        let displayModel = MapSearchDisplayModel(makeRouteVehicles: RouteVehiclesModel.maker(application: application))
        // Built here, not inside `MapPanelRootView`, because the factory is
        // constructed first and the home sheet's nearby section must observe
        // the same instance the map renders from. Same reasoning as
        // `displayModel` below.
        let tripPlannerMapDisplayModel = TripPlannerMapDisplayModel()
        // Built here for the same reason: the factory must have the instance so the
        // trip planner sheet can push the same model instance the map renders from.
        let stopsObserver = MapStopsObserver(application: application)
        // Built here for the same reason: the trip sheet hands its trip to this
        // instance, and the map draws from it.
        let tripFocusMapDisplayModel = Self.makeTripFocusMapDisplayModel(application: application)
        // Built here for the same reason: the stop sheet hands its arrivals to this
        // instance, and the map draws from it.
        let stopFocusMapDisplayModel = Self.makeStopFocusMapDisplayModel(application: application)
        // Same reasoning for the map models: `AppSheetViewFactory` needs the
        // very instances the map renders from — `MapSheetModel` reads and
        // writes the map type through `MapViewModel`, so a second copy would
        // let the Map settings sheet and the map disagree.
        let initialMapType = MapBaseType(application.mapRegionManager.userSelectedMapType)
        let mapViewModel = MapViewModel(application: application, initialMapType: initialMapType)
        let layersModel = MapPanelLayersModel(application: application)
        let probeController = OnDemandProbeController.make(application: application)
        let factory = AppSheetViewFactory(
            application: application,
            mapViewModel: mapViewModel,
            layersModel: layersModel,
            onPresentTrip: { [weak bridge] arrival in bridge?.present(arrival) },
            onPresentVehicleTrip: { [weak bridge] vehicleStatus in bridge?.present(vehicleStatus: vehicleStatus) },
            presentingController: { [weak bridge] in bridge?.topmostController() },
            coordinator: coordinator,
            searchDisplayModel: displayModel,
            stopsObserver: stopsObserver,
            tripPlannerMapDisplayModel: tripPlannerMapDisplayModel,
            tripFocusMapDisplayModel: tripFocusMapDisplayModel,
            stopFocusMapDisplayModel: stopFocusMapDisplayModel,
            onDemandProbeController: probeController,
            tripSuggestions: Self.makeTripSuggestionController(application: application)
        )
        let rootView = MapPanelRootView(
            application: application,
            mapViewModel: mapViewModel,
            layersModel: layersModel,
            factory: factory,
            coordinator: coordinator,
            searchDisplayModel: displayModel,
            stopsObserver: stopsObserver,
            tripPlannerMapDisplayModel: tripPlannerMapDisplayModel,
            tripFocusMapDisplayModel: tripFocusMapDisplayModel,
            stopFocusMapDisplayModel: stopFocusMapDisplayModel,
            probeController: probeController
        )
        let scenePhase = HostedScenePhase(initialPhase: HostedScenePhase.phase(for: UIApplication.shared.applicationState))
        self.scenePhase = scenePhase
        self.host = UIHostingController(rootView: rootView.modifier(HostedScenePhaseModifier(tracker: scenePhase)))
        self.bridge = bridge
        self.stopsObserver = stopsObserver
        self.probeController = probeController
        self.layersModel = layersModel
        self.factory = factory
        super.init(nibName: nil, bundle: nil)
        self.bridge.host = self
        self.application.viewRouter.register(mapPanelRootController: self)
    }

    /// The API service is read per search because it changes with the region.
    private static func makeTripSuggestionController(application: Application) -> TripSuggestionController {
        TripSuggestionController(
            locationService: application.locationService,
            userDefaults: application.userDefaults,
            dataSource: { [weak application] in
                application?.apiService.map { RESTTripSuggestionDataSource(apiService: $0) }
            }
        )
    }

    /// The rider's location only frames the trip when the app may use it.
    private static func makeTripFocusMapDisplayModel(application: Application) -> TripFocusMapDisplayModel {
        TripFocusMapDisplayModel(userLocation: { [weak application] in
            guard let locationService = application?.locationService,
                  locationService.isLocationUseAuthorized else { return nil }
            return locationService.currentLocation?.coordinate
        })
    }

    /// The API service is read per fetch because it changes with the region; the
    /// panel empties the shape and schedule caches then too.
    private static func makeStopFocusMapDisplayModel(application: Application) -> StopFocusMapDisplayModel {
        let shapeCache = ShapeCache { [weak application] shapeID in
            guard let apiService = await application?.apiService else { throw CancellationError() }
            return try await apiService.getShape(id: shapeID).entry.points
        }
        return StopFocusMapDisplayModel(
            shapeCache: shapeCache,
            formatters: application.formatters,
            vehicleEstimation: StopVehicleEstimation(
                userDefaults: application.userDefaults,
                shapeCache: shapeCache,
                apiService: { [weak application] in await application?.apiService }
            )
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The SwiftUI graph this panel hosts can outlive it: after the map experience switches,
    /// UIKit can keep the last panel's environment, and the models in it, alive. The three that
    /// act on shared services stop here rather than when they are freed.
    isolated deinit {
        stopsObserver.stopObserving()
        probeController.detach(from: application)
        layersModel.stopObserving()
    }

    public override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        // Only now is the window, and so its scene, known.
        scenePhase.attach(to: view.window?.windowScene)
    }

    public override func viewDidLoad() {
        super.viewDidLoad()

        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }

    /// Dismisses the floating sheet through SwiftUI state, so a root swap
    /// doesn't have UIKit yank a sheet SwiftUI still believes is presented
    /// (#2266): on the swap, SwiftUI can re-present the sheet from the
    /// departing host, which keeps the panel, its host and its coordinator
    /// alive. Waits until the presentation is actually gone (or a timeout),
    /// then returns; the swap proceeds either way. Teardown-only — the sheet
    /// is persistent while the panel is on screen.
    @MainActor
    public func dismissFloatingSheet() async {
        // Set before the guard: a panel swapped away before SwiftUI's first presentation
        // must not present the sheet afterwards.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            coordinator.isFloatingSheetPresented = false
        }
        // `presentedViewController` goes nil before UIKit releases the sheet's hosting
        // controller. That controller's content holds the coordinator, so a swap that starts
        // in between can replace the root while the sheet is still being torn down, and a
        // slow runner can leave the presentation and the coordinator behind (#2395). Wait for
        // the controller itself, not just the panel's pointer to it.
        weak var presented: UIViewController?
        presented = presentedViewController
        guard presented != nil else { return }
        let deadline = ContinuousClock.now + .seconds(5)
        while presented != nil {
            if ContinuousClock.now >= deadline {
                Logger.warn("MapPanelRootController: the floating sheet's controller is still alive 5 seconds after dismissal; swapping the root anyway.")
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Shows only `route` on the map, the way picking it in Routes on Map does: loads
    /// its stops, then closes the open sheets and opens the route's sheet. A failed
    /// load shows an error and leaves the sheets as they were.
    func showRouteOnMap(_ route: Route) async {
        await factory?.showRouteOnMap(route)
    }

    /// Opens search with `text` typed in; see `ViewRouter.showSearch(_:from:)`.
    /// `navigate(to:)` keeps a search already open rather than building a new
    /// one, and the text reaches either through the factory's inbox.
    func showSearch(_ text: String) {
        factory?.searchQueryInbox.deliver(text)
        navigate(to: .search)
    }

    /// Navigates to the specified route within the sheet coordinator.
    ///
    /// If separate modal controllers (such as alerts or Safari view controllers)
    /// are currently presented over this controller or its sheets, they are dismissed
    /// first so the sheet is uncovered and interactive. Base and stacked sheets
    /// owned by the coordinator are not dismissed via UIKit; `performNavigation`
    /// updates them via the coordinator.
    ///
    /// - Parameters:
    ///   - route: The destination sheet route to display.
    ///   - popToRootFirst: When `true`, resets the coordinator to `.home` before pushing `route`.
    ///   - afterDismissal: Invoked once a modal dismissal completes. Not invoked if no modal was dismissed.
    /// - Returns: `true` if modal dismissal is pending/in progress; `false` if navigation was performed immediately.
    @MainActor
    @discardableResult
    func navigate(
        to route: AppSheetRoute,
        popToRootFirst: Bool = false,
        onNavigation: (@MainActor () -> Void)? = nil,
        afterDismissal: (@MainActor () -> Void)? = nil
    ) -> Bool {
        if let presenter = separateModalPresenter {
            let presented = presenter.presentedViewController ?? presenter
            if let transition = presented.transitionCoordinator ?? presenter.transitionCoordinator {
                transition.animate(alongsideTransition: nil) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if !self.navigate(to: route, popToRootFirst: popToRootFirst, onNavigation: onNavigation, afterDismissal: afterDismissal) {
                            afterDismissal?()
                        }
                    }
                }
                return true
            }

            if presented.isBeingDismissed || presenter.isBeingDismissed {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if !self.navigate(to: route, popToRootFirst: popToRootFirst, onNavigation: onNavigation, afterDismissal: afterDismissal) {
                        afterDismissal?()
                    }
                }
                return true
            }

            presenter.dismiss(animated: true) { [weak self] in
                defer { afterDismissal?() }
                guard let self else { return }
                self.performNavigation(to: route, popToRootFirst: popToRootFirst)
                onNavigation?()
            }
            return true
        }

        performNavigation(to: route, popToRootFirst: popToRootFirst)
        onNavigation?()
        return false
    }

    /// Finds any separate modal controller presented on top of the coordinator's sheets,
    /// or presented directly by this controller. Coordinator sheets (the base sheet and
    /// stacked sheets) are managed by `coordinator` and are not returned here.
    private var separateModalPresenter: UIViewController? {
        if let presented = presentedViewController, presented !== host.presentedViewController {
            return self
        }
        var current: UIViewController? = host.presentedViewController
        var count = 0
        let maxCoordinatorSheets = 1 + coordinator.stackedEntries.count
        while let c = current, count < maxCoordinatorSheets {
            count += 1
            if count == maxCoordinatorSheets {
                if c.presentedViewController != nil {
                    return c
                }
                return nil
            }
            current = c.presentedViewController
        }
        return nil
    }

    private func performNavigation(to route: AppSheetRoute, popToRootFirst: Bool) {
        if route == .home {
            coordinator.popToRoot()
            return
        }
        if popToRootFirst {
            coordinator.popToRoot()
        }
        coordinator.restoreRoute(route)
    }

    /// Opens the trips a trip suggestion and vehicle search hand over as the
    /// `.tripDetails` sheet, over the map it's showing, and resolves where the
    /// stop sheet's UIKit modals present from. A separate type because `self`
    /// isn't available before `super.init`, and the closures baked into the
    /// factory need to reach it.
    @MainActor
    final class TripPresentationBridge {
        weak var host: UIViewController?
        private let coordinator: SheetCoordinator<AppSheetRoute>
        private let presentError: (String, UIViewController) -> Void

        /// - Parameter presentError: Shows an error message from a controller.
        ///   Injectable so a test can see the vehicle-not-on-trip alert fire.
        init(
            coordinator: SheetCoordinator<AppSheetRoute>,
            presentError: @escaping (String, UIViewController) -> Void = { message, presenter in
                Task { await AlertPresenter.show(errorMessage: message, presentingController: presenter) }
            }
        ) {
            self.coordinator = coordinator
            self.presentError = presentError
        }

        /// Topmost presented controller, so modals land above the sheet stack
        /// rather than underneath it — UIKit ignores `present` on a controller
        /// that already has a `presentedViewController`.
        func topmostController() -> UIViewController? {
            host?.topmostPresentedController
        }

        func present(_ arrival: ArrivalDeparture) {
            open(TripConvertible(arrivalDeparture: arrival))
        }

        func present(vehicleStatus: VehicleStatus) {
            guard let convertible = TripConvertible(vehicleStatus: vehicleStatus) else {
                showVehicleNotOnTrip()
                return
            }
            open(convertible)
        }

        /// Opens the trip over the home sheet, unless it is already open.
        ///
        /// The sheets that led here are closed first, as search closes itself
        /// before opening a result. The trip is drawn on the map, and Choose a Bus
        /// left under a `.medium` trip sheet would cover that map.
        private func open(_ convertible: TripConvertible) {
            let route = AppSheetRoute.tripDetails(convertible)
            // Already open: unwinding would close it only to open it again.
            guard !coordinator.allRoutes.contains(route) else { return }

            coordinator.popToRoot()
            coordinator.push(route)
        }

        /// Same message the UIKit map shows: the vehicle exists but isn't assigned
        /// to a trip, so there's nothing to display.
        private func showVehicleNotOnTrip() {
            // `topmostController()` is nil exactly when `host` is.
            guard let presenter = topmostController() else {
                Logger.error("TripPresentationBridge: dropping the vehicle-not-on-trip alert — host is nil")
                return
            }
            let message = OBALoc(
                "map_controller.vehicle_not_on_trip_error",
                value: "The vehicle you chose doesn't appear to be on a trip right now, which means we don't know how to show it to you.",
                comment: "This message appears when a searched-for vehicle doesn't have an assigned trip."
            )
            // `presenter`, not `host`: by the time we get here the base sheet is
            // still up on `host`, and UIKit ignores `present` on a controller that
            // already has a `presentedViewController`. Presenting from `host`
            // silently drops the alert, leaving the rider on home with no
            // explanation for why their vehicle search went nowhere.
            presentError(message, presenter)
        }
    }
}
