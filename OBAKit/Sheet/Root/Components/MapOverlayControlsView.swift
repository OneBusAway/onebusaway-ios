//
//  MapOverlayControlsView.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import MapKit
import OBAKitCore
import SwiftUI

/// Floating overlay chrome layered over ``MapCanvasView``: weather button,
/// top status pill, More button, trip suggestion card, current-location button,
/// and the on-demand dock.
struct MapOverlayControlsView: View {

    let application: Application
    @ObservedObject var mapViewModel: MapViewModel
    @ObservedObject var layersModel: MapPanelLayersModel
    @ObservedObject var probeController: OnDemandProbeController
    @ObservedObject var coordinator: SheetCoordinator<AppSheetRoute>
    let factory: AppSheetViewFactory

    let mapSize: CGSize
    let visibleRegion: MKCoordinateRegion?
    let sheetHeight: CGFloat
    let halfScreenHeight: CGFloat
    let toolbarsOpacity: CGFloat
    let toolbarsAnimationDuration: CGFloat

    @Binding var pillHeight: CGFloat
    @Binding var isWeatherPopupPresented: Bool
    @Binding var isLocationOffAlertPresented: Bool

    let onCenterOnUser: () -> Void
    let onZoomInForStops: () -> Void
    let onPushMore: () -> Void
    let onMoveCamera: (MapCameraPosition) -> Void

    /// The on-demand dock's measured height; zero while it shows nothing. The
    /// control stack rides above it (spec 2.4).
    @State private var dockHeight: CGFloat = 0

    /// The trip suggestion card's height; zero while it's hidden.
    @State private var tripSuggestionHeight: CGFloat = 0

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        ZStack {
            // Non-interactive sizing anchor so empty overlay space passes touches to the map.
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) {
            weatherButton
        }
        .overlay(alignment: .top) {
            statusPill
        }
        .overlay(alignment: .bottomTrailing) {
            currentLocationButton
        }
        .overlay(alignment: .topTrailing) {
            // On iPhone, More is a row in the home sheet's Settings and More section.
            if !HomeTabs.showsTabs(horizontalSizeClass: horizontalSizeClass) {
                moreButton
            }
        }
        .overlay(alignment: .bottom) {
            onDemandDock
        }
        .overlay(alignment: .top) {
            tripSuggestionOverlay
        }
    }

    // MARK: - Controls

    @ViewBuilder
    private var weatherButton: some View {
        if mapViewModel.isWeatherFeatureAvailable {
            WeatherButton(display: mapViewModel.weatherDisplay) { _ in
                isWeatherPopupPresented = true
            }
            .padding(ThemeMetrics.controllerMargin)
            .padding(.top, pillHeight + tripSuggestionLift)
            .animation(.smooth(duration: 0.3), value: pillHeight)
            .animation(.smooth(duration: 0.3), value: tripSuggestionLift)
        }
    }

    private var statusPill: some View {
        MapStatusPill(
            state: mapViewModel.topPillState,
            onZoomInForStops: onZoomInForStops,
            onPermissionTap: handlePermissionTap
        )
        .padding(.top, ThemeMetrics.padding)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { _, newValue in
            // The pill collapses to `EmptyView` for `.hidden`, but the
            // enclosing padding modifier can still report a non-zero
            // height — force to zero here so overlays that offset off
            // `pillHeight` don't get a phantom top gap.
            pillHeight = mapViewModel.topPillState == .hidden ? 0 : newValue
        }
    }

    private var moreButton: some View {
        MoreButton(action: onPushMore)
            .padding(ThemeMetrics.controllerMargin)
            .padding(.top, pillHeight)
            .animation(.smooth(duration: 0.3), value: pillHeight)
    }

    private var currentLocationButton: some View {
        CurrentLocationButton(
            isVisible: application.locationService.isLocationUseAuthorized,
            onTap: onCenterOnUser
        )
        .padding(.trailing, ThemeMetrics.controllerMargin)
        .padding(.bottom, controlsDockOffset)
        .floatingOverSheet(height: sheetHeight, opacity: toolbarsOpacity, duration: toolbarsAnimationDuration)
    }

    // MARK: - Permission Tap

    /// Follows `MapStatusTapAction`, which holds the App Review rule. Offering
    /// Settings sets `isLocationOffAlertPresented`, and the alert attached inside
    /// the floating sheet offers it. `.hidden` and `.zoomInForStops` are routed
    /// elsewhere by `MapStatusPill` and never reach this handler.
    private func handlePermissionTap(_ state: MapViewModel.TopPillState) {
        switch MapStatusTapAction(state) {
        case .requestAuthorization:
            mapViewModel.requestLocationAuthorization()
        case .requestFullAccuracy:
            mapViewModel.requestTemporaryFullAccuracy(purposeKey: MapStatusView.fullAccuracyPurposeKey)
        case .offerSettings:
            isLocationOffAlertPresented = true
        case .nothing:
            break
        }
    }

    // MARK: - Trip suggestion

    /// Moves the weather button down below a showing suggestion card. At regular
    /// width the card is centered and narrow, clear of the leading corner.
    private var tripSuggestionLift: CGFloat {
        Self.tripSuggestionLift(
            horizontalSizeClass: horizontalSizeClass,
            tripSuggestionHeight: tripSuggestionHeight
        )
    }

    static func tripSuggestionLift(
        horizontalSizeClass: UserInterfaceSizeClass?,
        tripSuggestionHeight: CGFloat
    ) -> CGFloat {
        guard horizontalSizeClass != .regular, tripSuggestionHeight > 0 else { return 0 }
        return tripSuggestionHeight + ThemeMetrics.padding
    }

    /// Suggestions show only in the foreground, over the home sheet: any other
    /// sheet is the rider doing something else, and a stop or trip page already
    /// covers the map.
    private var isTripSuggestionActive: Bool {
        Self.isTripSuggestionActive(
            scenePhase: scenePhase,
            currentRoute: coordinator.currentRoute,
            stackedRoutes: coordinator.stackedRoutes
        )
    }

    static func isTripSuggestionActive(
        scenePhase: ScenePhase,
        currentRoute: AppSheetRoute,
        stackedRoutes: [AppSheetRoute]
    ) -> Bool {
        scenePhase == .active && currentRoute == .home && stackedRoutes.isEmpty
    }

    private var tripSuggestionOverlay: some View {
        TripSuggestionOverlay(
            controller: factory.tripSuggestions,
            isActive: isTripSuggestionActive,
            onTrack: factory.trackTripSuggestion,
            onChoose: { candidates in
                // Dismissed as it opens: backing out of Choose a Bus is a no.
                factory.tripSuggestions.dismiss()
                coordinator.push(.tripSuggestions(candidates))
            },
            onHeightChange: { tripSuggestionHeight = $0 }
        )
        // At the top, under the status pill: clear of the sheet at every detent,
        // and of a regular-width side panel when centered.
        .frame(maxWidth: horizontalSizeClass == .regular ? OnDemandDockPlacement.floatingMaxWidth : .infinity)
        .padding(.horizontal, ThemeMetrics.controllerMargin)
        .padding(.top, ThemeMetrics.padding + pillHeight)
        .animation(.smooth(duration: 0.3), value: pillHeight)
    }

    // MARK: - On-demand dock

    private var controlsDockOffset: CGFloat {
        Self.controlsDockOffset(dockOpacity: dockPlacement.opacity, dockHeight: dockHeight)
    }

    static func controlsDockOffset(dockOpacity: CGFloat?, dockHeight: CGFloat) -> CGFloat {
        // A planner card rides on the planner sheet, not on the base sheet the
        // controls float over, so it leaves them where they were.
        guard dockOpacity == nil else { return 0 }
        return dockHeight > 0 ? dockHeight + OnDemandDockPlacement.gap : 0
    }

    private var plannerEntry: (request: TripPlannerRequest, detent: PresentationDetent)? {
        MapPanelOnDemandPlanner.plannerEntry(in: coordinator.stackedEntries)
    }

    private var dockPlacement: (height: CGFloat, opacity: CGFloat?) {
        MapPanelOnDemandPlanner.dockPlacement(
            dockState: probeController.dockState,
            plannerDetent: plannerEntry?.detent,
            sheetHeight: sheetHeight,
            halfScreenHeight: halfScreenHeight,
            totalMapHeight: mapSize.height
        )
    }

    /// Spec 2.4: above the sheet, 16 pt gutters in compact width, at most
    /// 360 pt bottom-leading in regular width; its height lifts the controls.
    private var onDemandDock: some View {
        let isRegular = horizontalSizeClass == .regular
        let placement = dockPlacement
        return OnDemandDockView(
            controller: probeController,
            actions: onDemandDockActions,
            serviceColors: { [layersModel] in layersModel.onDemandServiceColors }
        )
        .frame(maxWidth: isRegular ? OnDemandDockPlacement.floatingMaxWidth : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: isRegular ? .leading : .center)
        .padding(.horizontal, OnDemandDockPlacement.gutter)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { _, newValue in
            dockHeight = newValue
        }
        .floatingOverSheet(height: placement.height, opacity: placement.opacity ?? toolbarsOpacity, duration: toolbarsAnimationDuration)
        .allowsHitTesting(placement.opacity != 0)
    }

    private var onDemandDockActions: OnDemandDockActions {
        OnDemandDockActions(
            openDetail: { match, check in
                // The dock's check has no locality; resolve it within the 1 s bound.
                Task {
                    let locality = await OnDemandLocalityResolver().locality(for: check.coordinate)
                    coordinator.push(.onDemandService(match.service, locationCheck: check.withLocality(locality)))
                }
            },
            openPicker: { request in
                Task {
                    let locality = await OnDemandLocalityResolver().locality(for: request.coordinate)
                    coordinator.push(.onDemandPicker(OnDemandPickerPayload(request: request, locality: locality)))
                }
            },
            call: { url in application.open(url, options: [:], completionHandler: nil) },
            openURL: { url in application.open(url, options: [:], completionHandler: nil) },
            zoomOut: { matches in
                guard let rect = probeController.zoomOutRect(for: matches, viewportSize: mapSize) else { return }
                onMoveCamera(.rect(rect))
            },
            panTo: { point in
                guard let span = visibleRegion?.span else { return }
                onMoveCamera(.region(MKCoordinateRegion(center: point, span: span)))
            }
        )
    }
}
