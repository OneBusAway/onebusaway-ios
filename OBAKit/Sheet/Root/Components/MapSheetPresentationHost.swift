//
//  MapSheetPresentationHost.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI
import UIKit

// MARK: - MapPanelBottomPadding

/// Computes detent-aware bottom safe-area padding for `MapPanelRootView`'s Map,
/// ensuring map annotations, user location, and camera viewports remain visible above
/// the currently active sheet without slipping underneath.
///
/// That holds for the sheet's height when something is framed. Once the camera
/// has settled, a sheet that grows later keeps the map still
/// (`MapPanelCameraCompensation`) rather than refitting it, so an earlier
/// framing can end up partly under the sheet.
struct MapPanelBottomPadding {
    /// Minimum height (in points) of visible map retained at the top of the screen
    /// when the sheet is expanded to `.large` or `largeDetent`, avoiding viewport collapse.
    static let minimumVisibleMapHeight: CGFloat = 120

    /// Minimum bottom padding floor (in points) applied to the map at collapsed sheet detents
    /// to ensure Apple's logo and Legal link remain completely visible and tappable above
    /// floating controls (such as the current-location button).
    static let minimumPaddingFloor: CGFloat = 180

    /// Calculates effective bottom safe area padding for the map given the
    /// height of the tallest sheet and total map height.
    static func effectivePadding(
        sheetHeight: CGFloat,
        totalMapHeight: CGFloat,
        floor: CGFloat = minimumPaddingFloor
    ) -> CGFloat {
        guard totalMapHeight > 0 else {
            return floor
        }
        let maxAllowed = max(floor, totalMapHeight - minimumVisibleMapHeight)
        return min(max(sheetHeight, floor), maxAllowed)
    }

    /// Selects the largest sheet height among all currently visible sheets on screen.
    ///
    /// When sheets are stacked (e.g. `.tripPlanner` or `.stopDetails` opened over `.home` or `.mapItem`),
    /// the base sheet remains visible peeking beneath. If the top sheet is at a small detent
    /// (e.g. 80pt tip), the map's safe area padding must follow the tallest visible sheet so map
    /// annotations and camera framing do not slip under the taller underlying sheet.
    ///
    /// Updates padding when the sheet detent settles rather than on every frame of a drag, preventing
    /// viewport jitter, unnecessary body re-evaluations, and stop reload churn while the sheet is in motion.
    static func tallestVisibleSheetHeight<Route: Hashable>(
        visibleRoutes: [Route],
        detentForRoute: (Route) -> PresentationDetent,
        halfScreenHeight: CGFloat,
        totalMapHeight: CGFloat,
        homeCollapsedHeight: CGFloat,
        defaultHeight: CGFloat = minimumPaddingFloor
    ) -> CGFloat {
        guard !visibleRoutes.isEmpty else {
            return defaultHeight
        }
        let heights = visibleRoutes.map { route in
            estimatedHeight(
                for: detentForRoute(route),
                halfScreenHeight: halfScreenHeight,
                totalMapHeight: totalMapHeight,
                homeCollapsedHeight: homeCollapsedHeight
            )
        }
        return heights.max() ?? defaultHeight
    }

    /// Resolves the height in points for a given `PresentationDetent`.
    ///
    /// - Parameter homeCollapsedHeight: The collapsed home sheet as drawn, from
    ///   `HomeSheetMetrics`, which redraws the map when the search row's measured
    ///   height changes.
    static func estimatedHeight(
        for detent: PresentationDetent,
        halfScreenHeight: CGFloat,
        totalMapHeight: CGFloat,
        homeCollapsedHeight: CGFloat
    ) -> CGFloat {
        if detent == AppSheetRoute.homeCollapsedDetent {
            return homeCollapsedHeight
        } else if detent == AppSheetRoute.stopCollapsedDetent {
            // The collapsed stop sheet (#1751), not half the screen: without this
            // it fell to the default below and padded the map as if at `.medium`.
            let measurements = StopCollapsedDetent.measured.withLock { $0 }
            return StopCollapsedDetent.height(measurements, maxDetentValue: totalMapHeight > 0 ? totalMapHeight : halfScreenHeight * 2)
        } else if detent == .height(AppSheetRoute.tripPlannerTipHeight) {
            return AppSheetRoute.tripPlannerTipHeight
        } else if detent == .medium {
            return halfScreenHeight
        } else if detent == AppSheetRoute.largeDetent || detent == .large {
            return totalMapHeight > 0 ? totalMapHeight * 0.99 : halfScreenHeight * 2
        } else {
            return halfScreenHeight
        }
    }
}

// MARK: - MapSheetPresentationHost

/// Hosts the persistent `.floatingSheet` stack, sheet-level modal presentations
/// (weather popup and location-permission alert), sheet height/toolbar-opacity
/// measurements, and stacked-route cleanup/on-demand observers.
struct MapSheetPresentationHost: ViewModifier {

    /// Points of fade band immediately below the clamp ceiling. Toolbar
    /// opacity ramps from 1 → 0 across this window as the sheet approaches `halfScreenHeight`.
    static let toolbarFadeRange: CGFloat = 50

    let application: Application
    let factory: AppSheetViewFactory
    @ObservedObject var coordinator: SheetCoordinator<AppSheetRoute>
    @ObservedObject var mapViewModel: MapViewModel
    @ObservedObject var layersModel: MapPanelLayersModel
    @ObservedObject var searchDisplay: MapSearchDisplayModel
    @ObservedObject var tripPlannerDisplay: TripPlannerMapDisplayModel
    @ObservedObject var tripFocusDisplay: TripFocusMapDisplayModel
    @ObservedObject var stopFocusDisplay: StopFocusMapDisplayModel
    @ObservedObject var probeController: OnDemandProbeController
    let tripPlanEmptyFallback: TripPlanEmptyFallback
    let homeSheetMetrics: HomeSheetMetrics
    let halfScreenHeight: CGFloat

    @Binding var sheetHeight: CGFloat
    @Binding var toolbarsOpacity: CGFloat
    @Binding var toolbarsAnimationDuration: CGFloat
    @Binding var isWeatherPopupPresented: Bool
    @Binding var isLocationOffAlertPresented: Bool

    /// Sheet content ignores the safe area (see `buildSheetContent`), so it's
    /// measured here and handed down; see `EnvironmentValues.screenBottom`.
    @State private var screenBottom = ScreenBottom()

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content
            // Measured on a view that ignores the keyboard, so a keyboard raised from
            // a sheet's search field doesn't read as a home indicator 300 pt tall.
            .background {
                Color.clear
                    .ignoresSafeArea(.keyboard)
                    .onGeometryChange(for: ScreenBottom.self) { proxy in
                        let inset = proxy.safeAreaInsets.bottom
                        return ScreenBottom(edge: proxy.frame(in: .global).maxY + inset, inset: inset)
                    } action: { old, new in
                        screenBottom = new
                        // A new screen, not the first measurement of this one.
                        if old.edge != nil, old != new {
                            HomeCollapsedDetent.forgetSheetExtra()
                        }
                    }
            }
            .floatingSheet(coordinator: coordinator) { route in
                buildSheetContent(for: route)
            }
            // A searched result, a trip plan and an open trip stay drawn for exactly as
            // long as the sheet that owns them is on the stack. Watching the stack —
            // rather than clearing from the owning sheet's `onDisappear` — keeps the
            // drawing alive across the content teardowns the sheet system performs
            // without dismissing anything, and still clears on a real exit, including
            // the drag-down the OS routes through `dismissStackedLayer`.
            .onChange(of: coordinator.stackedRoutes) { _, _ in
                clearAbsentMapDisplays()
            }
            .onChange(of: sheetRoutes.map(\.id)) { _, _ in
                // The focus hides the dock, and leaving the bar drops the highlight;
                // a zone detail page keeps it until the page closes (spec 2.3, ruling F15).
                let heldHighlight = probeController.highlightedServiceID
                probeController.setSurfaceFocus(coordinator.currentRoute != .home || !coordinator.stackedRoutes.isEmpty)
                if isOnDemandDetailShown {
                    probeController.highlightedServiceID = heldHighlight
                }
            }
            .onChange(of: isOnDemandDetailShown) { wasShown, isShown in
                guard wasShown, !isShown, !isOnDemandPickerShown else { return }
                probeController.highlightedServiceID = nil
            }
            .onChange(of: isOnDemandPickerShown) { wasShown, _ in
                Self.onDemandPickerStackDidChange(wasShown: wasShown, routes: sheetRoutes, probeController: probeController)
            }
            .onChange(of: plannerEntry?.request, initial: true) { _, request in
                MapPanelOnDemandPlanner.plannerDidChange(
                    to: request,
                    fallback: tripPlanEmptyFallback,
                    currentLocation: application.locationService.currentLocation
                )
            }
            .onChange(of: sheetHeight) { _, newValue in
                probeController.setMapMostlyCovered(newValue >= halfScreenHeight)
            }
            .onChange(of: layersModel.isOnDemandLayerEnabled, initial: true) { _, enabled in
                probeController.setLayerEnabled(enabled)
            }
            .onChange(of: probeController.highlightedServiceID) { _, id in
                layersModel.setHighlightedService(id)
            }
    }

    // MARK: - Sheet content

    /// `binding` on the topmost sheet, and a constant `false` on every other
    /// layer, so a presentation shared by all layers has exactly one host and
    /// that host can present. See `TopmostSheetLayerReader`.
    private func topmostBinding(_ binding: Binding<Bool>, isTopmost: Bool) -> Binding<Bool> {
        isTopmost ? binding : .constant(false)
    }

    /// Extracted from the `.floatingSheet` closure to keep `body` under Swift's
    /// type-check budget — inlining causes a "compiler unable to type-check this
    /// expression in reasonable time" error after `.onMapCameraChange` and
    /// `.onChange(of: selectedStopID)` were added.
    @ViewBuilder
    private func buildSheetContent(for route: AppSheetRoute) -> some View {
        TopmostSheetLayerReader { isTopmost in
            layerContent(for: route, isTopmost: isTopmost)
        }
    }

    @ViewBuilder
    private func layerContent(for route: AppSheetRoute, isTopmost: Bool) -> some View {
        factory.view(for: route)
            // Settings writes display preferences (compact mode, reduced colors)
            // to the app's defaults suite; without this, sheet content reading
            // them through `@AppStorage` saw `.standard` and ignored them.
            .defaultAppStorage(application.userDefaults)
            .environment(\.screenBottom, screenBottom)
            .environment(homeSheetMetrics)
            .environment(\.showsHomeTabs, HomeTabs.showsTabs(horizontalSizeClass: horizontalSizeClass))
            // Both presentations bind only on the topmost sheet. The builder runs
            // for every layer, so binding everywhere had several layers present
            // the same cover at once; and a layer with a sheet over it can't
            // present at all, so the alert, bound to the base layer, silently
            // failed whenever a stop or other stacked sheet was open.
            .fullScreenCover(isPresented: topmostBinding($isWeatherPopupPresented, isTopmost: isTopmost)) {
                WeatherDetailPopup(
                    display: mapViewModel.weatherDisplay,
                    isPresented: $isWeatherPopupPresented
                )
                .presentationBackground(.clear)
            }
            .mapPermissionAlert(
                isPresented: topmostBinding($isLocationOffAlertPresented, isTopmost: isTopmost),
                onOpenSettings: openSettings
            )
            .onGeometryChange(for: CGFloat.self) { [halfScreenHeight] proxy in
                // The transform closure is @Sendable; snapshot the @State value
                // instead of reading main-actor view state inside it.
                max(min(proxy.size.height, halfScreenHeight), 0)
            } action: { oldValue, newValue in
                guard !route.prefersStacking else { return }

                sheetHeight = newValue

                // Settled at the collapsed detent, the home sheet's height is the
                // system's doing; see `HomeCollapsedDetent`. Measured here, on the
                // whole sheet: the home view's own frame falls a few points short.
                if route == .home, coordinator.currentDetent == AppSheetRoute.homeCollapsedDetent {
                    HomeCollapsedDetent.learn(sheetHeight: newValue)
                }

                toolbarsOpacity = Self.toolbarOpacity(
                    sheetHeight: newValue,
                    halfScreenHeight: halfScreenHeight
                )
                toolbarsAnimationDuration = Self.toolbarAnimationDuration(
                    oldHeight: oldValue,
                    newHeight: newValue
                )
            }
            .ignoresSafeArea()
    }

    // MARK: - Toolbar fade & stack helpers

    static func toolbarOpacity(
        sheetHeight: CGFloat,
        halfScreenHeight: CGFloat,
        fadeRange: CGFloat = toolbarFadeRange
    ) -> CGFloat {
        let fadeStart = halfScreenHeight - fadeRange
        let progress = max(min((sheetHeight - fadeStart) / fadeRange, 1), 0)
        return 1 - progress
    }

    static func toolbarAnimationDuration(oldHeight: CGFloat, newHeight: CGFloat) -> CGFloat {
        let diff = abs(newHeight - oldHeight)
        return max(min(diff / 100, 0.3), 0)
    }

    private func clearAbsentMapDisplays() {
        searchDisplay.clearIfOwnerAbsent(from: coordinator.allRoutes)
        // Clear the trip planner when `.tripPlanner` is no longer on the stack.
        // Unlike searchDisplay which uses `.clearIfOwnerAbsent`, the trip planner
        // has no owner concept — it has a plain `clear()`. The check is simple: if
        // the trip planner route isn't on the stack, clear the model.
        let hasActiveTripPlanner = coordinator.allRoutes
            .contains { route in
                if case .tripPlanner = route {
                    return true
                }
                return false
            }
        if !hasActiveTripPlanner {
            tripPlannerDisplay.clear()
        }
        tripFocusDisplay.clearIfOwnerAbsent(from: coordinator.allRoutes)
        stopFocusDisplay.clearIfOwnerAbsent(from: coordinator.allRoutes)
    }

    private var sheetRoutes: [AppSheetRoute] { coordinator.routeStack + coordinator.stackedRoutes }

    private var plannerEntry: (request: TripPlannerRequest, detent: PresentationDetent)? {
        MapPanelOnDemandPlanner.plannerEntry(in: coordinator.stackedEntries)
    }

    /// Whether a zone detail page is on the sheet stack (spec 2.3 highlight).
    private var isOnDemandDetailShown: Bool { Self.isOnDemandDetailShown(in: sheetRoutes) }

    /// The picker owns the highlight while it is on the stack: popping its
    /// detail back to it keeps the row's highlight, and closing it clears
    /// (ruling F14), as in the classic shell.
    private var isOnDemandPickerShown: Bool { Self.isOnDemandPickerShown(in: sheetRoutes) }

    static func isOnDemandDetailShown(in routes: [AppSheetRoute]) -> Bool {
        routes.contains { route in
            if case .onDemandService = route { return true }
            return false
        }
    }

    static func isOnDemandPickerShown(in routes: [AppSheetRoute]) -> Bool {
        routes.contains { route in
            if case .onDemandPicker = route { return true }
            return false
        }
    }

    /// Ruling F14: the picker leaving the stack by any path, its close
    /// button or a swipe down, clears the highlight unless a zone detail
    /// page is still up to hold it.
    static func onDemandPickerStackDidChange(
        wasShown: Bool,
        routes: [AppSheetRoute],
        probeController: OnDemandProbeController
    ) {
        guard wasShown, !isOnDemandPickerShown(in: routes), !isOnDemandDetailShown(in: routes) else { return }
        probeController.highlightedServiceID = nil
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Topmost sheet layer

/// Hands a sheet layer's content whether it is the topmost layer, the one no
/// other sheet covers. Every layer runs the same builder, so its route can't
/// tell which layer is on top when the same route is stacked twice. The
/// container sets `isCoveredBySheet` from each layer's place in the pile.
private struct TopmostSheetLayerReader<Content: View>: View {
    @Environment(\.isCoveredBySheet) private var isCoveredBySheet
    @ViewBuilder let content: (_ isTopmost: Bool) -> Content

    var body: some View {
        content(!isCoveredBySheet)
    }
}
