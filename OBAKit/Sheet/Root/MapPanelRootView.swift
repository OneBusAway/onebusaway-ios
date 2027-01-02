//
//  MapPanelRootView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OBAKitCore
import SwiftUI

/// A pure-SwiftUI alternative to `MapViewController`: a full-screen SwiftUI
/// `Map` with the persistent floating sheet system layered on top plus the
/// floating map-control overlays (bottom-trailing cluster, top-center pill).
struct MapPanelRootView: View {

    @StateObject private var coordinator: SheetCoordinator<AppSheetRoute>
    private let searchDisplay: MapSearchDisplayModel
    @StateObject private var mapViewModel: MapViewModel
    private let layersModel: MapPanelLayersModel
    private let stopsObserver: MapStopsObserver
    private let tripPlannerDisplay: TripPlannerMapDisplayModel
    private let tripFocusDisplay: TripFocusMapDisplayModel
    private let stopFocusDisplay: StopFocusMapDisplayModel
    @ObservedObject private var probeController: OnDemandProbeController

    /// In `@State` so a rebuilt view keeps the instance the planner's `onChange`
    /// started, rather than handing it a fresh one that never ran.
    @State private var tripPlanEmptyFallback: TripPlanEmptyFallback

    /// Presentation state only. The popup reads its data from
    /// `mapViewModel.weatherDisplay` so a refresh that finishes while the card
    /// is open updates the displayed forecast in place.
    @State private var isWeatherPopupPresented = false

    /// The pin the user tapped, if any. Bound to the `Map`'s `selection`;
    /// cleared after pushing so re-tapping the same pin pushes again.
    @State private var mapSelection: MapPinSelection?

    /// The rider's heading, for the cone on their location.
    @State private var headingObserver: MapPanelHeadingObserver

    @StateObject private var promptsOwner: ViewModelOwner<MapPanelPrompts>

    private var prompts: MapPanelPrompts { promptsOwner.viewModel }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var cameraPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    /// To keep the map still when a sheet settles; see `MapPanelCameraCompensation`.
    @State private var cameraSettle: MapPanelCameraCompensation.Settle?
    @State private var mapSize: CGSize = .zero
    @State private var visibleRegion: MKCoordinateRegion?

    // Measured height of the top-center status pill, used to offset the
    // weather button and trip focus framing so overlays don't overlap the pill.
    @State private var pillHeight: CGFloat = 0

    // Location-permission alert presentation state. Owned by the root.
    @State private var isLocationOffAlertPresented = false

    /// Incremented whenever the rider explicitly taps the current-location button,
    /// arming one VoiceOver transit summary announcement on the next settle.
    @State private var userRecenterCount = 0

    // Live sheet height, clamped to `[0, halfScreenHeight]`. Seeded to the
    // collapsed detent so overlays render at their resting position on the
    // first frame — before `.onGeometryChange` reports a value.
    @State private var sheetHeight: CGFloat = AppSheetRoute.homeCollapsedHeight
    /// Written by the home sheet; see `HomeSheetMetrics`.
    @State private var homeSheetMetrics = HomeSheetMetrics()
    @State private var toolbarsAnimationDuration: CGFloat = 0
    @State private var toolbarsOpacity: CGFloat = 1
    @State private var halfScreenHeight: CGFloat = 350

    private let application: Application
    private let factory: AppSheetViewFactory
    private let viewportRecorder: MapViewportRecorder

    init(
        application: Application,
        mapViewModel: MapViewModel,
        layersModel: MapPanelLayersModel,
        factory: AppSheetViewFactory,
        coordinator: SheetCoordinator<AppSheetRoute>,
        searchDisplayModel: MapSearchDisplayModel,
        stopsObserver: MapStopsObserver,
        tripPlannerMapDisplayModel: TripPlannerMapDisplayModel,
        tripFocusMapDisplayModel: TripFocusMapDisplayModel,
        stopFocusMapDisplayModel: StopFocusMapDisplayModel,
        probeController: OnDemandProbeController
    ) {
        _coordinator = StateObject(wrappedValue: coordinator)
        self.searchDisplay = searchDisplayModel
        self.stopsObserver = stopsObserver
        self.tripPlannerDisplay = tripPlannerMapDisplayModel
        self.tripFocusDisplay = tripFocusMapDisplayModel
        self.stopFocusDisplay = stopFocusMapDisplayModel
        _probeController = ObservedObject(wrappedValue: probeController)
        _mapViewModel = StateObject(wrappedValue: mapViewModel)
        self.layersModel = layersModel
        self.application = application
        self.factory = factory
        self.viewportRecorder = MapViewportRecorder(application: application)
        _headingObserver = State(initialValue: MapPanelHeadingObserver(locationService: application.locationService))
        _tripPlanEmptyFallback = State(initialValue: MapPanelOnDemandPlanner.makeFallback(
            probeController: probeController,
            notificationCenter: application.notificationCenter,
            coordinator: coordinator
        ))
        _promptsOwner = StateObject(wrappedValue: ViewModelOwner(MapPanelPrompts(
            application: application,
            mapViewModel: mapViewModel,
            presentingController: factory.presentingController
        )))
        _cameraPosition = State(initialValue: MapPanelCameraDriver.initialCameraPosition(application: application))
    }

    var body: some View {
        MapCanvasView(
            application: application,
            mapViewModel: mapViewModel,
            layersModel: layersModel,
            searchDisplay: searchDisplay,
            stopsObserver: stopsObserver,
            tripPlannerDisplay: tripPlannerDisplay,
            tripFocusDisplay: tripFocusDisplay,
            stopFocusDisplay: stopFocusDisplay,
            probeController: probeController,
            headingObserver: headingObserver,
            viewportRecorder: viewportRecorder,
            cameraPosition: $cameraPosition,
            cameraSettle: $cameraSettle,
            mapSelection: $mapSelection,
            visibleRegion: $visibleRegion,
            mapSize: mapSize,
            mapBottomPadding: mapBottomPadding,
            stopTakesMap: stopTakesMap,
            onDropPin: selectionHandler.dropPin(at:),
            onFollowStopVehicle: selectionHandler.followStopVehicle(_:),
            onFollowRouteVehicle: selectionHandler.followRouteVehicle(_:)
        )
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height / 2
        } action: { _, newValue in
            halfScreenHeight = newValue
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { _, newValue in
            mapSize = newValue
            // Clustering is computed in screen space, so it needs this size.
            layersModel.updateMapSize(newValue)
        }
        .overlay {
            MapOverlayControlsView(
                application: application,
                mapViewModel: mapViewModel,
                layersModel: layersModel,
                probeController: probeController,
                coordinator: coordinator,
                factory: factory,
                mapSize: mapSize,
                visibleRegion: visibleRegion,
                sheetHeight: sheetHeight,
                halfScreenHeight: halfScreenHeight,
                toolbarsOpacity: toolbarsOpacity,
                toolbarsAnimationDuration: toolbarsAnimationDuration,
                pillHeight: $pillHeight,
                isWeatherPopupPresented: weatherButtonPresentation,
                isLocationOffAlertPresented: $isLocationOffAlertPresented,
                onCenterOnUser: {
                    if cameraDriver.centerOnUser() {
                        userRecenterCount &+= 1
                    }
                },
                onZoomInForStops: cameraDriver.zoomInForStops,
                onPushMore: { pushUnlessOnTop(.more) },
                onMoveCamera: { cameraDriver.moveCamera(to: $0) }
            )
        }
        .onChange(of: mapSelection) {
            guard let selection = mapSelection else { return }
            selectionHandler.handle(selection)
            mapSelection = nil
        }
        .modifier(MapPanelCameraCoordinator(
            application: application,
            factory: factory,
            coordinator: coordinator,
            mapViewModel: mapViewModel,
            searchDisplay: searchDisplay,
            stopsObserver: stopsObserver,
            tripPlannerDisplay: tripPlannerDisplay,
            tripFocusDisplay: tripFocusDisplay,
            stopFocusDisplay: stopFocusDisplay,
            driver: cameraDriver
        ))
        .modifier(MapPanelVoiceOverModifier(
            application: application,
            coordinator: coordinator,
            stopsObserver: stopsObserver,
            userRecenterCount: userRecenterCount,
            presentingController: factory.presentingController
        ))
        .modifier(promptsModifier)
        .modifier(MapSheetPresentationHost(
            application: application,
            factory: factory,
            coordinator: coordinator,
            mapViewModel: mapViewModel,
            layersModel: layersModel,
            searchDisplay: searchDisplay,
            tripPlannerDisplay: tripPlannerDisplay,
            tripFocusDisplay: tripFocusDisplay,
            stopFocusDisplay: stopFocusDisplay,
            probeController: probeController,
            tripPlanEmptyFallback: tripPlanEmptyFallback,
            homeSheetMetrics: homeSheetMetrics,
            halfScreenHeight: halfScreenHeight,
            sheetHeight: $sheetHeight,
            toolbarsOpacity: $toolbarsOpacity,
            toolbarsAnimationDuration: $toolbarsAnimationDuration,
            isWeatherPopupPresented: $isWeatherPopupPresented,
            isLocationOffAlertPresented: $isLocationOffAlertPresented
        ))
    }

    // MARK: - Helpers

    private var selectionHandler: MapSelectionHandler {
        MapSelectionHandler(
            application: application,
            coordinator: coordinator,
            layersModel: layersModel,
            probeController: probeController,
            tripPlannerDisplay: tripPlannerDisplay,
            searchDisplay: searchDisplay,
            stopFocusDisplay: stopFocusDisplay
        )
    }

    private var cameraDriver: MapPanelCameraDriver {
        MapPanelCameraDriver(
            application: application,
            mapViewModel: mapViewModel,
            viewportRecorder: viewportRecorder,
            mapSize: mapSize,
            visibleRegion: visibleRegion,
            pillHeight: pillHeight,
            halfScreenHeight: halfScreenHeight,
            reduceMotion: reduceMotion,
            cameraPosition: $cameraPosition
        )
    }

    /// Dynamic un-clamped height of the tallest visible sheet on screen, computed from
    /// the settled detents of all visible sheets. Updates when a sheet snaps or transitions
    /// to a detent rather than on every drag frame, avoiding map viewport jitter.
    private var rawSheetHeight: CGFloat {
        let visible = [coordinator.currentRoute] + coordinator.stackedRoutes
        return MapPanelBottomPadding.tallestVisibleSheetHeight(
            visibleRoutes: visible,
            detentForRoute: { detent(for: $0) },
            halfScreenHeight: halfScreenHeight,
            totalMapHeight: mapSize.height,
            homeCollapsedHeight: homeSheetMetrics.collapsedHeight
        )
    }

    /// Dynamic bottom safe area padding for the Map, tracking the tallest visible sheet's height
    /// so map annotations and camera centers remain visible in the top portion above the sheet.
    private var mapBottomPadding: CGFloat {
        MapPanelBottomPadding.effectivePadding(
            sheetHeight: rawSheetHeight,
            totalMapHeight: mapSize.height
        )
    }

    private func detent(for route: AppSheetRoute) -> PresentationDetent {
        if route == coordinator.currentRoute {
            return coordinator.currentDetent
        }
        if let entry = coordinator.stackedEntries.first(where: { $0.route == route }) {
            return entry.detent
        }
        return route.detentConfiguration.initialDetent
    }

    /// Whether the open stop's routes draw rather than the open trip; see
    /// `StopFocusMapDisplayModel.stopTakesMap(stopOwner:tripOwner:routes:)`.
    private var stopTakesMap: Bool {
        StopFocusMapDisplayModel.stopTakesMap(
            stopOwner: stopFocusDisplay.owner,
            tripOwner: tripFocusDisplay.isShowingTrip ? tripFocusDisplay.owner : nil,
            routes: coordinator.allRoutes
        )
    }

    private var promptsModifier: MapPanelPromptsModifier {
        let stackedRoutes = coordinator.stackedRoutes
        let placement = MapPanelPromptsModifier.cardPlacement(
            sheetHeight: sheetHeight,
            toolbarsOpacity: toolbarsOpacity,
            showsCard: prompts.surveyTitle != nil && stackedRoutes.isEmpty
        )
        return MapPanelPromptsModifier(
            prompts: prompts,
            coordinator: coordinator,
            stackedRoutes: stackedRoutes,
            sheetHeight: placement.sheetHeight,
            toolbarsOpacity: placement.toolbarsOpacity,
            toolbarsAnimationDuration: toolbarsAnimationDuration
        )
    }

    /// What the map's weather button sets.
    ///
    /// The popup is normally a cover on the topmost sheet layer
    /// (`MapSheetPresentationHost`). The trip planner is the one layer that
    /// presents sheets the coordinator knows nothing about: OTPKit's directions
    /// sheet, once the rider taps Go. A layer that is already presenting can't
    /// present a cover, so the button highlighted and nothing appeared (#1441),
    /// and the state stayed set, so the popup turned up when the trip ended.
    /// With the planner on top the popup goes up from UIKit instead, on
    /// whichever controller is topmost, as the classic map does.
    private var weatherButtonPresentation: Binding<Bool> {
        Binding(
            get: { isWeatherPopupPresented },
            set: { isPresented in
                if isPresented, case .tripPlanner = topRoute, let presenter = factory.presentingController() {
                    presenter.present(WeatherDetailPopupHost.makeController(viewModel: mapViewModel), animated: true)
                } else {
                    isWeatherPopupPresented = isPresented
                }
            }
        )
    }

    /// The layer the rider is looking at: the last stacked sheet, or else the
    /// top of the base sheet's stack.
    private var topRoute: AppSheetRoute? {
        coordinator.stackedRoutes.last ?? coordinator.routeStack.last
    }

    /// The map buttons stay tappable while their own sheet is up, and a second tap
    /// stacked an identical copy on the first.
    private func pushUnlessOnTop(_ route: AppSheetRoute) {
        guard topRoute != route else { return }
        coordinator.push(route)
    }

    // MARK: - On-demand stack helpers

    static func isOnDemandDetailShown(in routes: [AppSheetRoute]) -> Bool {
        MapSheetPresentationHost.isOnDemandDetailShown(in: routes)
    }

    static func isOnDemandPickerShown(in routes: [AppSheetRoute]) -> Bool {
        MapSheetPresentationHost.isOnDemandPickerShown(in: routes)
    }

    static func onDemandPickerStackDidChange(wasShown: Bool, routes: [AppSheetRoute], probeController: OnDemandProbeController) {
        MapSheetPresentationHost.onDemandPickerStackDidChange(
            wasShown: wasShown,
            routes: routes,
            probeController: probeController
        )
    }
}
