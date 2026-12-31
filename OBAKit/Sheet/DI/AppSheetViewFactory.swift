//
//  AppSheetViewFactory.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import SwiftUI
import MapKit
import OBAKitCore
import OTPKit

// MARK: - AppSheetViewFactory

/// The single DI seam for the SwiftUI sheet system.
///
/// The `view(for:)` dispatcher provides compiler-enforced exhaustiveness for routing call sites.
///
/// Sheet views own their VM via `@StateObject` + `@autoclosure`, or an
/// optional `@State` filled on first appear, so per-route view builders look
/// eager but are evaluated lazily: the VM builder runs once per view identity.
@MainActor
final class AppSheetViewFactory {

    let application: Application
    let mapViewModel: MapViewModel
    let layersModel: MapPanelLayersModel
    let onPresentTrip: (ArrivalDeparture) -> Void
    /// Resolves the controller a UIKit modal should be presented from.
    ///
    /// The sheet system bridges SwiftUI `.sheet(...)` to UIKit modals on the
    /// host, so by the time a stop sheet is visible the host already has a
    /// `presentedViewController` — and UIKit silently ignores `present` on such
    /// a controller. The provider walks to the top of that chain, the same way
    /// `TripPresentationBridge` does.
    let presentingController: () -> UIViewController?

    let onPresentVehicleTrip: (VehicleStatus) -> Void
    let coordinator: SheetCoordinator<AppSheetRoute>
    let searchDisplayModel: MapSearchDisplayModel
    let stopsObserver: MapStopsObserver
    let tripPlannerMapDisplayModel: TripPlannerMapDisplayModel
    let tripFocusMapDisplayModel: TripFocusMapDisplayModel
    let stopFocusMapDisplayModel: StopFocusMapDisplayModel
    /// The dock's probe controller: the picker writes its highlight, which the
    /// panel mirrors onto the zone layer, so bar pages and picker rows share
    /// one source of truth.
    let onDemandProbeController: OnDemandProbeController
    /// The panel's trip suggestions: the card the root view shows, and the Map
    /// sheet's switch.
    let tripSuggestions: TripSuggestionController

    /// Nothing here is defaulted, on purpose, and for two separate reasons.
    ///
    /// `presentingController`: every stop-sheet action — schedules, bookmarks,
    /// the route filter, report-a-problem, the alarm picker — resolves through
    /// it, so a call site that omitted it would build a factory whose sheet
    /// renders correctly and then silently ignores every button on it.
    ///
    /// `coordinator`, `searchDisplayModel`, `stopsObserver`,
    /// `tripPlannerMapDisplayModel`, `tripFocusMapDisplayModel`,
    /// `stopFocusMapDisplayModel`, and `onDemandProbeController`: they must be the
    /// same instances the hosting `MapPanelRootView` observes. A factory built with its own private copies
    /// would push routes onto a coordinator nobody is watching, draw into a
    /// display model nobody renders, observe a different stop set than the map
    /// is showing, push trip state into a model nobody renders, or highlight a
    /// zone the map never hears about — silently, with the sheets simply
    /// appearing to do nothing.
    init(
        application: Application,
        mapViewModel: MapViewModel,
        layersModel: MapPanelLayersModel,
        onPresentTrip: @escaping (ArrivalDeparture) -> Void,
        onPresentVehicleTrip: @escaping (VehicleStatus) -> Void,
        presentingController: @escaping () -> UIViewController?,
        coordinator: SheetCoordinator<AppSheetRoute>,
        searchDisplayModel: MapSearchDisplayModel,
        stopsObserver: MapStopsObserver,
        tripPlannerMapDisplayModel: TripPlannerMapDisplayModel,
        tripFocusMapDisplayModel: TripFocusMapDisplayModel,
        stopFocusMapDisplayModel: StopFocusMapDisplayModel,
        onDemandProbeController: OnDemandProbeController,
        tripSuggestions: TripSuggestionController
    ) {
        self.application = application
        self.mapViewModel = mapViewModel
        self.layersModel = layersModel
        self.onPresentTrip = onPresentTrip
        self.onPresentVehicleTrip = onPresentVehicleTrip
        self.presentingController = presentingController
        self.coordinator = coordinator
        self.searchDisplayModel = searchDisplayModel
        self.stopsObserver = stopsObserver
        self.tripPlannerMapDisplayModel = tripPlannerMapDisplayModel
        self.tripFocusMapDisplayModel = tripFocusMapDisplayModel
        self.stopFocusMapDisplayModel = stopFocusMapDisplayModel
        self.onDemandProbeController = onDemandProbeController
        self.tripSuggestions = tripSuggestions
    }

    /// Built once and shared: the search sheet and the results sheet must route a
    /// picked result the same way, and both need the same coordinator instance.
    private(set) lazy var searchResultRouter = SearchResultRouter(
        application: application,
        coordinator: coordinator,
        displayModel: searchDisplayModel,
        onPresentVehicleTrip: onPresentVehicleTrip
    )

    /// Text the Search intent asked the search sheet to show; see `SearchQueryInbox`.
    let searchQueryInbox = SearchQueryInbox()

    // MARK: - Dispatcher

    @ViewBuilder
    func view(for route: AppSheetRoute) -> some View {
        switch route {
        case .home:
            homeView()

        case .more:
            moreView()

        case .search:
            searchView()

        case .nearbyAll:
            nearbyAllView()

        case .recentStopsAll:
            recentStopsAllView()

        case .bookmarksAll:
            bookmarksAllView()

        // Wiring a push for one of these routes before its view exists will
        // trip the debug assertion in `unimplementedView(for:)` — register the
        // view here before reaching for `SheetCoordinator.push(...)`.
        case .tripPlanner(let request):
            tripPlannerView(request: request)

        case .tripDetails(let tripConvertible, let destinationStopID, let transferContext):
            tripDetailsView(tripConvertible: tripConvertible, destinationStopID: destinationStopID, transferContext: transferContext)

        case .transitAlert(let alertID):
            transitAlertView(alertID: alertID)

        case .settings:
            settingsView()

        case .searchResults(let response):
            searchResultsView(response: response)

        case .routeStops(let stopsForRoute):
            routeStopsView(stopsForRoute: stopsForRoute)

        case .mapItem(let mapItem):
            mapItemView(mapItem: mapItem)

        case .nearbyStops(let coordinate):
            nearbyStopsView(coordinate: coordinate)

        case .stopDetails(let stopID, let transferContext):
            stopDetailView(stopID: stopID, transferContext: transferContext)

        case .tripSuggestions(let candidates):
            chooseTripSuggestionView(candidates: candidates)

        case .rentalDetail(let rentalID):
            rentalDetailView(rentalID: rentalID)

        case .rentalCluster(let memberIDs):
            rentalClusterView(memberIDs: memberIDs)

        case .onDemandService(let service, let locationCheck):
            onDemandServiceView(service: service, locationCheck: locationCheck)

        case .onDemandPicker(let payload):
            onDemandPickerView(payload: payload)

        case .mapSettings:
            mapSettingsView()
        }
    }

    // MARK: - Per-route view builders

    func homeView() -> HomeSheetView {
        HomeSheetView(
            application: self.application,
            viewModel: HomeSheetViewModel(
                application: self.application,
                stopsObserver: self.stopsObserver
            ),
            onSelectAlert: { [coordinator] alert in
                let route = AppSheetRoute.transitAlert(alertID: alert.id)
                guard coordinator.stackedRoutes.last != route else { return }
                coordinator.push(route)
            },
            onOpenSettings: { [coordinator] in
                guard coordinator.stackedRoutes.last != .settings else { return }
                coordinator.push(.settings)
            }
        )
    }

    /// Native SwiftUI destination for `AppSheetRoute.more`.
    func moreView() -> MoreSheetView {
        MoreSheetView(
            application: application,
            presentingController: presentingController,
            onOpenSettings: { [coordinator] in
                guard coordinator.stackedRoutes.last != .settings else { return }
                coordinator.push(.settings)
            },
            onSelectRoute: { [weak self] route in
                await self?.showRouteOnMap(route)
            },
            onSelectOnDemandService: { [coordinator] service in
                coordinator.push(.onDemandService(service))
            },
            onClose: { [coordinator] in
                coordinator.truncateStacked(toDepth: coordinator.stackedRoutes.lastIndex(of: .more) ?? coordinator.stackedRoutes.count)
            }
        )
    }

    /// Native SwiftUI destination for `AppSheetRoute.settings`,
    /// wiring Done to popping the route from the coordinator.
    func settingsView() -> SettingsSheetView {
        SettingsSheetView(application: application) { [coordinator] in
            coordinator.pop()
        }
    }

    /// The alert page for the given alert ID if found in `application.alertsStore`,
    /// with a Close button that pops it.
    func transitAlertPage(alertID: String) -> TransitAlertDetailView? {
        guard let alert = findTransitAlert(alertID: alertID) else { return nil }
        return TransitAlertDetailView(model: TransitAlertDetailModel(alert: alert, application: application)) { [coordinator] in
            coordinator.pop()
        }
    }

    /// Renders transit alert details inside a stacked sheet if found in
    /// `application.alertsStore`, or a fallback notice if absent.
    @ViewBuilder
    func transitAlertView(alertID: String) -> some View {
        if let page = transitAlertPage(alertID: alertID) {
            page
        } else {
            alertNotFoundView
        }
    }

    func findTransitAlert(alertID: String) -> TransitAlertViewModel? {
        if let alert = application.alertsStore.agencyAlerts.first(where: { $0.id == alertID }) {
            return alert
        }
        if let alert = application.alertsStore.recentHighSeverityAlerts.first(where: { $0.id == alertID }) {
            return alert
        }
        return nil
    }

    private var alertNotFoundView: some View {
        Text(OBALoc(
            "app_sheet.transit_alert_not_found",
            value: "Alert not found",
            comment: "Shown on transit alert sheet when the requested alert cannot be found"
        ))
        .font(.headline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding()
    }

    /// The Stop page as a native SwiftUI sheet over the map panel.
    ///
    /// It renders the same departures as the pushed screen — through the shared
    /// `StopDeparturesSections` — but replaces the navigation bar with a pinned
    /// Refresh/Close strip and a row of circular actions, and collapses the map
    /// header away as the list scrolls so the actions stay reachable.
    ///
    /// The transfer context highlights the rider's trip, unless they've turned the
    /// trip highlight off: the same check `ViewRouter.makeStopController` makes.
    func stopDetailView(stopID: Stop.ID, transferContext: TransferContext? = nil) -> StopDetailsSheetRootView {
        let transferContext = application.userDataStore.displayedTransferContext(transferContext)
        return StopDetailsSheetRootView(
            stopID: stopID,
            makeViewModel: {
                let cachedStop = self.application.currentRegion.flatMap {
                    self.application.stopCacheRepository?.stop(stopID: stopID, regionId: $0.regionIdentifier)
                }
                return StopViewModel(environment: self.application, stopID: stopID, stop: cachedStop, transferContext: transferContext)
            },
            makePresenter: {
                let presenter = StopPageActionPresenter(
                    application: self.application,
                    presentingController: self.presentingController
                )
                // Not `onPresentTrip`: that unwinds to Home, which is right for trip
                // suggestions and vehicle search. A departure tapped here opens its trip
                // on top of this Stop sheet so Back returns to the stop, and goes
                // back to the trip instead if it's already open further down.
                presenter.onShowTripInSheet = { [coordinator = self.coordinator] departure, transferContext in
                    coordinator.open(
                        .tripDetails(TripConvertible(arrivalDeparture: departure), transferContext: transferContext),
                        from: .stopDetails(stopID: stopID)
                    )
                }
                presenter.onShowNearbyStopsInSheet = { [coordinator = self.coordinator] coordinate in
                    coordinator.open(.nearbyStops(coordinate: coordinate), from: .stopDetails(stopID: stopID))
                }
                presenter.onShowOnDemandServiceInSheet = { [coordinator = self.coordinator] service in
                    coordinator.open(.onDemandService(service), from: .stopDetails(stopID: stopID))
                }
                presenter.onShowStopInSheet = { [coordinator = self.coordinator] stop in
                    coordinator.open(.stopDetails(stopID: stop.id), from: .stopDetails(stopID: stopID))
                }
                presenter.onShowTripPlannerInSheet = { [coordinator = self.coordinator] action, stop, mode in
                    coordinator.open(.tripPlanner(action.request(stop: stop, mode: mode)), from: .stopDetails(stopID: stopID))
                }
                presenter.onModalDismiss = {
                    StopPageViewController.postModalDismissedAnnouncement()
                }
                return presenter
            },
            makeFeedback: { DataLoadFeedbackGenerator(application: self.application) },
            formatters: self.application.formatters,
            userDefaults: self.application.userDefaults,
            mapLink: stopMapLink(stopID: stopID)
        )
    }

    /// Draws the stop's routes and vehicles on the panel's map while its sheet is
    /// on the stack. The drawing ends when the route leaves the stack
    /// (`StopFocusMapDisplayModel.clearIfOwnerAbsent(from:)`).
    private func stopMapLink(stopID: StopID) -> StopSheetMapLink {
        let owner = AppSheetRoute.stopDetails(stopID: stopID)
        return StopSheetMapLink(
            show: { [stopFocusMapDisplayModel, coordinator] focus, stop in
                // Same wait, and the same check after it, as the trip page's focus
                // in `tripDetailsView`: publishing the map's state from inside a
                // view update is undefined behaviour, and the sheet can close
                // during the wait.
                Task { @MainActor in
                    guard coordinator.allRoutes.contains(owner) else { return }
                    stopFocusMapDisplayModel.show(focus: focus, owner: owner, stop: stop)
                }
            },
            apply: { [stopFocusMapDisplayModel] arrivals, isListFiltered, preferences, serverClock in
                // Behind `show`'s wait, so the first emission isn't dropped for
                // arriving before its sheet is known.
                Task { @MainActor in
                    stopFocusMapDisplayModel.apply(
                        arrivals: arrivals,
                        isListFiltered: isListFiltered,
                        preferences: preferences,
                        serverClock: serverClock,
                        owner: owner
                    )
                }
            }
        )
    }

    /// The SwiftUI trip page as a stacked sheet over the panel's map.
    ///
    /// The page hands its map focus over each time it appears, and the panel's map
    /// draws the trip from it. The drawing ends when the route leaves the stack
    /// (`TripFocusMapDisplayModel.clearIfOwnerAbsent(from:)`), so the page's own
    /// `nil` is ignored.
    ///
    /// The page's ways onward go through the coordinator. A tapped stop opens the
    /// panel's stop sheet above the trip, as a stop does everywhere else in the
    /// panel, and the trip before or after this one opens a trip sheet the same
    /// way. Back pops the route rather than letting the page dismiss
    /// itself from UIKit: the coordinator's stack is what holds the sheet on
    /// screen, so it is closed there, as `StopDetailsSheetView`'s Close is.
    func tripDetailsView(
        tripConvertible: TripConvertible,
        destinationStopID: StopID? = nil,
        transferContext: TransferContext? = nil
    ) -> TripPageSheetView {
        let owner = AppSheetRoute.tripDetails(tripConvertible, destinationStopID: destinationStopID, transferContext: transferContext)
        return TripPageSheetView(
            tripConvertible: tripConvertible,
            destinationStopID: destinationStopID,
            makeViewModel: {
                let viewModel = TripViewModel(
                    application: self.application,
                    tripConvertible: tripConvertible,
                    destinationStopID: destinationStopID,
                    transferContext: transferContext
                )
                viewModel.shouldSkipProgrammaticRefresh = { UIAccessibility.isVoiceOverRunning }
                return viewModel
            },
            makePresenter: {
                TripPageActionPresenter(
                    application: self.application,
                    presentingController: self.presentingController
                )
            },
            userDefaults: application.userDefaults,
            formatters: application.formatters,
            onMapFocusChanged: { [tripFocusMapDisplayModel, coordinator] focus in
                // Ending the drawing is the route stack's job, not the page's.
                guard let focus else { return }
                // The sheet reports from `onAppear`, which can run while SwiftUI is
                // still building this sheet. Publishing the map's state from inside
                // that update is undefined behaviour ("Publishing changes from within
                // view updates"), so wait a turn.
                Task { @MainActor in
                    // The sheet can close during that turn. The stack change that
                    // would have cleared the drawing has already been handled by
                    // then, so drawing now would leave the trip on the map, and the
                    // ambient stops hidden, until the next one.
                    guard coordinator.allRoutes.contains(owner) else { return }
                    tripFocusMapDisplayModel.show(focus: focus, owner: owner)
                }
            },
            // The stop can already be open further down, when the rider came to
            // this trip from that stop's sheet. `open` goes back to it rather than
            // stacking a second copy, and it stays as the rider left it, with the
            // context it was first opened with.
            onSelectStop: { [coordinator] stopID, transferContext in
                coordinator.open(
                    .stopDetails(stopID: stopID, transferContext: transferContext),
                    from: owner
                )
            },
            // What the trip starts as or continues as opens above it, so Back
            // returns here. A rider who went from a trip to the one after it and
            // taps "Starts as" there goes back down to the first. That sheet is
            // looked for by its trip alone: one opened from a shared link also
            // carries the sharer's destination stop, so `open` wouldn't recognize
            // it, and it keeps that stop when the rider goes back to it.
            onSelectTrip: { [coordinator] adjacent in
                let alreadyOpen = coordinator.stackedRoutes.last(where: { route in
                    guard case .tripDetails(let openTrip, _, _) = route else { return false }
                    return openTrip.tripID == adjacent.tripID
                })
                coordinator.open(
                    alreadyOpen ?? .tripDetails(adjacent),
                    from: owner
                )
            },
            onClose: { [coordinator] in coordinator.pop() }
        )
    }

    private func chooseTripSuggestionView(candidates: [TripSuggestionCandidate]) -> ChooseTripSuggestionView {
        ChooseTripSuggestionView(
            candidates: candidates,
            formatters: self.application.formatters,
            onSelect: { [weak self] candidate in self?.trackTripSuggestion(candidate) },
            onClose: { [coordinator] in coordinator.pop() }
        )
    }

    /// Opens a suggested vehicle's trip, from the card or Choose a Bus. The
    /// suggestion is dismissed first, so the trips it offered aren't offered again
    /// during this ride.
    func trackTripSuggestion(_ candidate: TripSuggestionCandidate) {
        tripSuggestions.dismiss()
        if let arrival = candidate.arrivalDeparture {
            onPresentTrip(arrival)
        }
    }

    /// The Map sheet, shared verbatim with `MapViewController`. Its own doc
    /// comment calls it "the single canonical place riders turn layers on and
    /// off" — so the panel reuses it rather than growing a parallel surface.
    func mapSettingsView() -> MapSheetView {
        MapSheetView(model: MapSheetModel(
            mapRegionManager: self.application.mapRegionManager,
            mapViewModel: self.mapViewModel,
            tripSuggestionDefaults: self.application.userDefaults,
            onSelectRoute: { [weak self] route in
                guard let self else { return }
                Task { await self.showRouteOnMap(route) }
            }
        ))
    }

    /// A route picked from the Map sheet's Routes on Map list takes the same
    /// resolve-then-present path as a route picked from search results, so the
    /// route sheet's Close is what restores the ambient stops here too.
    ///
    /// Resolved before unwinding, for the reason `SearchResultsSelection.select`
    /// gives: a failed request leaves the rider on the list they tapped.
    func showRouteOnMap(_ route: Route) async {
        let router = searchResultRouter
        let stackAtTap = coordinator.allRoutes
        let resolved = await router.resolve(result: route)
        // The rider may have moved on while the route loaded; unwinding now would
        // tear down whatever they opened instead.
        guard !Task.isCancelled, coordinator.allRoutes == stackAtTap else { return }
        guard let resolved else {
            if let error = router.lastError {
                await application.displayError(error)
            }
            return
        }
        coordinator.popToRoot()
        router.present(resolved)
    }

    /// Resolves the id to a live model, so a vehicle that leaves the feed while
    /// the sheet is open reads as gone rather than as a stale row.
    @ViewBuilder
    func rentalDetailView(rentalID: VehicleRental.ID) -> some View {
        if let rental = layersModel.rental(withID: rentalID) {
            RentalDetailView(
                rental: rental,
                fetchedAt: layersModel.rentalFetchedAt,
                staleAfter: layersModel.rentalStaleAfter,
                userLocation: layersModel.rentalUserLocation,
                onPlanTrip: planTripUsingRental,
                onOpenLink: openRentalLink
            )
        } else {
            rentalGoneView
        }
    }

    @ViewBuilder
    func rentalClusterView(memberIDs: [VehicleRental.ID]) -> some View {
        let rentals = layersModel.rentals(withIDs: memberIDs)
        if rentals.isEmpty {
            rentalClusterGoneView
        } else {
            RentalClusterListView(
                rentals: rentals,
                fetchedAt: layersModel.rentalFetchedAt,
                staleAfter: layersModel.rentalStaleAfter,
                userLocation: layersModel.rentalUserLocation,
                onPlanTrip: planTripUsingRental,
                onSelectRental: selectRentalFromCluster,
                onOpenLink: openRentalLink
            )
        }
    }

    /// Drills from the cluster list into one vehicle's sheet, as a pushed route.
    ///
    /// The cluster list can present its own rental sheet, and does on the UIKit surface.
    /// Here it must not: that sheet and the stacked layer's next route would be two
    /// presentations from one view, which SwiftUI answers with "Currently, only presenting
    /// a single sheet is supported" — leaving anything pushed from the rental sheet (the
    /// trip planner, in particular) queued until the rider dismissed it by hand.
    ///
    /// Routing through the coordinator instead keeps one presentation owner, and lands on
    /// the same `.rentalDetail` route a tap on a lone map pin opens.
    var selectRentalFromCluster: (VehicleRental) -> Void {
        { [coordinator, layersModel] rental in
            layersModel.pinForOpenSheet([rental])
            coordinator.push(.rentalDetail(rentalID: rental.id))
        }
    }

    /// Whether the rental sheets should offer trip planning at all: the same
    /// predicate `TripPlannerSheetView` and the UIKit `showTripPlanner` gate on,
    /// so the button never pushes a planner that can only say "unavailable".
    ///
    /// Split out from `planTripUsingRental` so the gate is testable against an
    /// arbitrary region. Driving it through `RegionsService` instead would mean
    /// writing a custom region to the shared on-disk regions store, which every
    /// `Application` in the test process reads — it takes down unrelated suites.
    static func offersTripPlanning(in region: Region?, userDataStore: UserDataStore) -> Bool {
        RentalTripPlan.isTripPlanningAvailable(region: region, userDataStore: userDataStore)
    }

    /// Plans a trip starting *at* this vehicle, in bike-rental mode — which is
    /// what makes OTP rent it. See `RentalTripPlan`. Mirrors
    /// `MapViewController.rentalLayer(planTripUsing:)` on the UIKit surface,
    /// analytics event included.
    ///
    /// `nil` when the region cannot open a trip planner, which hides the button
    /// rather than disabling it — a dead primary action is worse than none.
    var planTripUsingRental: ((VehicleRental) -> Void)? {
        guard AppSheetViewFactory.offersTripPlanning(
            in: application.regionsService.currentRegion,
            userDataStore: application.userDataStore
        ) else {
            return nil
        }

        return { [weak application, coordinator] rental in
            application?.analytics?.reportEvent(
                pageURL: "app://localhost/bikeshare",
                label: AnalyticsLabels.rentalPlanTripTapped,
                value: rental.rentalNetwork?.networkId
            )
            coordinator.push(.tripPlanner(TripPlannerRequest(
                origin: RentalTripPlan.origin(for: rental),
                transportMode: RentalTripPlan.transportMode
            )))
        }
    }

    /// Opens a rental's deep link through `RentalLinkOpener`, the same opener the
    /// UIKit map uses — analytics and App Store fallback included. Shared by both
    /// rental sheets, which must behave identically: the cluster list is just a
    /// way of reaching the same vehicle.
    private var openRentalLink: (RentalDeepLink.Target, String?) -> Void {
        { [application, presentingController] target, networkID in
            RentalLinkOpener.live(application: application, presenter: presentingController)
                .open(target, networkID: networkID)
        }
    }

    /// Shown when a rental route outlives the vehicles it points at — the feed
    /// dropped them while the sheet was open, most often because someone else
    /// rented the vehicle. Distinct from the layer row's "Not available right
    /// now", which is about the server; this is about the vehicle.
    private var rentalGoneView: some View {
        Text(OBALoc(
            "map_layers.rental_gone",
            value: "This vehicle is no longer available",
            comment: "Shown on a rental vehicle's sheet when the vehicle has left the feed while the sheet was open, e.g. because someone else rented it"
        ))
        .font(.headline)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding()
    }

    /// The cluster counterpart: every member left the feed. Kept generic — the
    /// single-vehicle message would contradict a "3 vehicles here" sheet.
    private var rentalClusterGoneView: some View {
        Text(OBALoc(
            "map_layers.rental_unavailable",
            value: "Not available right now",
            comment: "Reason shown on a dimmed rental layer row when its server is unreachable"
        ))
        .font(.headline)
        .foregroundStyle(.secondary)
        .padding()
    }

    /// A zone's service page, hosted with its own refresh timer; the location
    /// row shows when the page was opened with a probe result.
    func onDemandServiceView(service: OnDemandService, locationCheck: OnDemandLocationCheck? = nil) -> OnDemandServiceHost {
        OnDemandServiceHost(
            application: application,
            service: service,
            locationCheck: locationCheck,
            geometry: onDemandProbeController.detailGeometry(forServiceID: service.id)
        )
    }

    /// The overlap picker (spec 3.5). A row highlights its zone through the
    /// probe controller and pushes the service page.
    func onDemandPickerView(payload: OnDemandPickerPayload) -> OnDemandPickerView {
        let model = OnDemandPickerModel(
            request: payload.request,
            locality: payload.locality,
            colors: layersModel.onDemandServiceColors,
            copy: onDemandProbeController.copy(for: payload.request.matches)
        )
        return OnDemandPickerView(
            model: model,
            onHighlight: { [onDemandProbeController] id in onDemandProbeController.highlightedServiceID = id },
            onSelect: { [coordinator] match, check in coordinator.push(.onDemandService(match.service, locationCheck: check)) },
            onClose: { [coordinator] in
                // `MapPanelRootView` clears the highlight when the picker
                // leaves the stack, so a swipe down clears it too (ruling F14).
                coordinator.pop()
            }
        )
    }

    func mapItemView(mapItem: MKMapItem) -> MapItemSheetView {
        MapItemSheetView(application: application, mapItem: mapItem, coverageProbe: onDemandProbeController.coverageProbe)
    }

    /// `AppSheetRoute.nearbyStops` — stops around a coordinate the user picked
    /// (a dropped pin, a map-item result). Same screen as `.nearbyAll`; only the
    /// source of the coordinate differs.
    func nearbyStopsView(coordinate: CLLocationCoordinate2D) -> NearbyStopsSheetView {
        NearbyStopsSheetView(application: application, coordinate: coordinate)
    }

    /// `AppSheetRoute.nearbyAll` — the home sheet's "Nearby Stops" header. The
    /// route carries no coordinate (it's pushed from a section header, not a
    /// tapped place), so the anchor is resolved here from what the app knows.
    func nearbyAllView() -> NearbyStopsSheetView {
        NearbyStopsSheetView(
            application: application,
            coordinate: NearbyCoordinateResolver.coordinate(
                viewportCenter: stopsObserver.unobservedViewportCenter,
                currentLocation: application.locationService.currentLocation,
                region: application.currentRegion
            )
        )
    }

    /// `AppSheetRoute.recentStopsAll` — the home sheet's "Recent Stops" header.
    func recentStopsAllView() -> RecentStopsSheetView {
        RecentStopsSheetView(application: application)
    }

    /// `AppSheetRoute.bookmarksAll` — the home sheet's "Bookmarks" header.
    func bookmarksAllView() -> BookmarksSheetView {
        BookmarksSheetView(application: application)
    }

    func routeStopsView(stopsForRoute: StopsForRoute) -> RouteStopsSheetView {
        RouteStopsSheetView(stopsForRoute: stopsForRoute, displayModel: searchDisplayModel, application: application)
    }

    func searchResultsView(response: SearchResponse) -> SearchResultsSheetView {
        SearchResultsSheetView(application: application, response: response, router: searchResultRouter)
    }

    func searchView() -> SearchSheetView {
        SearchSheetView(
            viewModel: SearchSheetViewModel(
                application: self.application,
                coordinator: self.coordinator,
                router: self.searchResultRouter,
                queryInbox: self.searchQueryInbox
            ),
            placeholder: SearchPlaceholder.text(for: self.application)
        )
    }

    func tripPlannerView(request: TripPlannerRequest) -> TripPlannerSheetView {
        TripPlannerSheetView(
            application: application,
            request: request,
            tripPlannerMapDisplayModel: tripPlannerMapDisplayModel
        )
    }

    /// Visible "coming soon" body used by `unimplementedView` in release builds.
    /// No route dispatches here directly: every index route now has a real view.
    func indexPlaceholderView(for route: AppSheetRoute) -> some View {
        VStack(spacing: 4) {
            Text(OBALoc(
                "app_sheet.unimplemented_route.placeholder",
                value: "This screen is coming soon.",
                comment: "Placeholder shown when a sheet route is pushed but its screen has not been built yet."
            ))
            .font(.headline)
            .foregroundStyle(.secondary)
            Text(route.id)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding()
    }

    /// Placeholder until each route gets its own real view. In debug builds we
    /// surface a visible label and fire an assertion so a stray `push(...)`
    /// during development can't silently render a blank sheet. In release we
    /// log and render a visible "coming soon" message — preferable to
    /// `EmptyView()`, which would leave an experimental tester staring at a
    /// blank sheet with no breadcrumb in the UI.
    @ViewBuilder
    private func unimplementedView(for route: AppSheetRoute) -> some View {
#if DEBUG
        // `let _` (not `_ =`) so SwiftUI's @ViewBuilder treats this as a
        // declaration rather than an expression statement — the latter fails
        // to build because `Void` doesn't conform to `View`.
        // swiftlint:disable:next redundant_discardable_let
        let _ = assertionFailure("AppSheetRoute.\(route.id) has no view registered yet.")
        Text("Unimplemented route: \(route.id)")
            .font(.headline)
            .foregroundStyle(.secondary)
            .padding()
#else
        // swiftlint:disable:next redundant_discardable_let
        let _ = Logger.error("AppSheetRoute.\(route.id) pushed but no view is registered — rendering placeholder.")
        indexPlaceholderView(for: route)
#endif
    }
}
