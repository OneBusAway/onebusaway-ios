//
//  FloatingSheetContainer.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import OBAKitCore
import SwiftUI

// MARK: - FloatingSheetContainer

/// A `ViewModifier` that presents a persistent, never-dismissed bottom sheet
/// and hosts an optional stacked sheet on top.
///
/// Hosting the stacked sheet here (rather than on any one content view) keeps
/// it alive across base-sheet push/pop — its lifetime is the whole sheet system,
/// not any single route.
struct FloatingSheetContainer<Route: SheetRouteable, SheetContent: View>: ViewModifier {
    @ObservedObject var coordinator: SheetCoordinator<Route>
    let sheetContent: (Route) -> SheetContent

    /// SwiftUI keeps the sheet's bindings in its environment, which can outlive the sheet
    /// (see `SheetCoordinatorReference`), so they hold the coordinator weakly.
    private var isPresented: Binding<Bool> {
        Binding(
            get: { [weak coordinator] in coordinator?.isFloatingSheetPresented ?? false },
            set: { [weak coordinator] in coordinator?.isFloatingSheetPresented = $0 }
        )
    }

    private var detent: Binding<PresentationDetent> {
        let fallback = coordinator.currentDetent
        return Binding(
            get: { [weak coordinator] in coordinator?.currentDetent ?? fallback },
            set: { [weak coordinator] in coordinator?.currentDetent = $0 }
        )
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: isPresented) {
                sheetContent(coordinator.currentRoute)
                    .sheetBackground(coordinator.currentRoute.sheetBackground)
                    .applyDetentConfig(
                        coordinator.currentRoute.detentConfiguration,
                        selection: detent,
                        interactiveDismissDisabled: coordinator.currentRoute.detentConfiguration.isDismissDisabled
                    )
                    .environmentObject(coordinator.environmentReference)
                    .environment(\.isCoveredBySheet, !coordinator.stackedRoutes.isEmpty)
                    .modifier(
                        StackedSheetLayer(
                            coordinator: coordinator,
                            depth: 0,
                            sheetContent: sheetContent
                        )
                    )
            }
    }
}

// MARK: - StackedSheetLayer

/// Recursive layer of the stacked-sheet pile. Layer `depth` attaches a
/// `.sheet(item:)` whose `item` is `coordinator.stackedRoutes[depth]`. When
/// presented, that sheet's content carries the next layer (`depth + 1`) — so
/// each stacked route gets its own physical `UISheetPresentationController`
/// with the previous sheet peeking beneath.
///
/// Implemented as a `ViewModifier` (not a `View`) so the `.sheet` modifier attaches directly to the host content
/// Keys SwiftUI `.sheet(item:)` on the full `Route` value (`Equatable`/`Hashable`)
/// rather than `Route.id`. Some routes (such as `.tripPlanner`) keep coordinates out of
/// `id` for analytics privacy, so different payloads share an analytics `id` while still
/// comparing unequal as routes and needing a fresh sheet identity.
struct SheetRouteItem<Route: SheetRouteable>: Identifiable {
    let route: Route
    var id: Route { route }
}

struct StackedSheetLayer<Route: SheetRouteable, SheetContent: View>: ViewModifier {
    @ObservedObject var coordinator: SheetCoordinator<Route>
    let depth: Int
    let sheetContent: (Route) -> SheetContent

    @State private var presentedEntryID: UUID?

    static func makeRouteBinding(
        coordinator: SheetCoordinator<Route>,
        depth: Int,
        presentedEntryID: UUID?
    ) -> Binding<SheetRouteItem<Route>?> {
        let activeEntryID = coordinator.stackedEntryID(at: depth)
        return Binding(
            get: { [weak coordinator] in
                coordinator?.stackedRoute(at: depth).map(SheetRouteItem.init)
            },
            set: { [weak coordinator] newValue in
                guard newValue == nil, let coordinator else { return }
                guard let expectedID = presentedEntryID ?? activeEntryID else { return }
                coordinator.dismissStackedLayer(atDepth: depth, expectedEntryID: expectedID)
            }
        )
    }

    private var routeBinding: Binding<SheetRouteItem<Route>?> {
        Self.makeRouteBinding(
            coordinator: coordinator,
            depth: depth,
            presentedEntryID: presentedEntryID
        )
    }

    private func detentBinding(for route: Route) -> Binding<PresentationDetent> {
        let fallback = route.detentConfiguration.initialDetent
        return Binding(
            get: { [weak coordinator, depth] in coordinator?.stackedDetent(at: depth, fallback: fallback) ?? fallback },
            set: { [weak coordinator, depth] newValue in
                coordinator?.setStackedDetent(newValue, at: depth)
            }
        )
    }

    /// Runs once the dismissal has finished, so the sheet revealed — the one hosting
    /// this layer — is frontmost, and a `nil` argument puts VoiceOver on its first
    /// element. See `SheetCoordinator.claimUnwindFocus(atDepth:)`.
    private func handleDismiss() {
        presentedEntryID = nil
        guard coordinator.claimUnwindFocus(atDepth: depth) else { return }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    func body(content: Content) -> some View {
        content.sheet(item: routeBinding, onDismiss: handleDismiss) { item in
            let route = item.route
            sheetContent(route)
                .sheetBackground(route.sheetBackground)
                .applyDetentConfig(
                    route.detentConfiguration,
                    selection: detentBinding(for: route),
                    // See `SheetCoordinator.isStackedSheetCovered(atDepth:)`.
                    interactiveDismissDisabled: route.detentConfiguration.isDismissDisabled
                        || coordinator.isStackedSheetCovered(atDepth: depth)
                )
                .environmentObject(coordinator.environmentReference)
                .environment(\.isCoveredBySheet, coordinator.isStackedSheetCovered(atDepth: depth))
                .onAppear {
                    presentedEntryID = coordinator.stackedEntryID(at: depth)
                }
                .onChange(of: item.route) { _, _ in
                    presentedEntryID = coordinator.stackedEntryID(at: depth)
                }
                .modifier(StackedSheetLayer(
                    coordinator: coordinator,
                    depth: depth + 1,
                    sheetContent: sheetContent
                ))
        }
    }
}

// MARK: - Sheet background

extension SheetBackground {
    /// The colour behind the sheet where its glass doesn't show, or `nil` for a
    /// sheet that sets its own.
    var opaqueColor: Color? {
        switch self {
        case .grouped: .searchSheetBackground
        case .plain: Color(uiColor: .systemBackground)
        case .custom: nil
        }
    }

    /// Adaptive opaque background matching this surface role across appearance
    /// and accessibility settings, or `nil` for `.custom`.
    func adaptiveOpaqueColor(
        colorScheme: ColorScheme,
        contrast: ColorSchemeContrast,
        reduceTransparency: Bool
    ) -> Color? {
        guard opaqueColor != nil else { return nil }
        let isGrouped: Bool = {
            if case .grouped = self { return true }
            return false
        }()
        let adaptive = ThemeColors.shared.adaptiveSurfaceFill(
            isDark: colorScheme == .dark,
            increaseContrast: contrast == .increased,
            reduceTransparency: reduceTransparency,
            isGrouped: isGrouped
        )
        return Color(uiColor: adaptive)
    }
}

extension View {
    /// Every sheet in the pile gets its route's background here, so a route can't
    /// miss it; see `SheetBackground`.
    func sheetBackground(_ background: SheetBackground) -> some View {
        modifier(SheetBackgroundModifier(background: background))
    }
}

private struct SheetBackgroundModifier: ViewModifier {
    let background: SheetBackground
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// `background` never changes while a sheet is up, so branching on
    /// `opaqueColor` doesn't reset the sheet's state. Accessibility settings
    /// can change live, so they choose a color passed into a single
    /// `sheetGlassBackground(opaque:)` call instead of wrapping `content`.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let adaptive = background.adaptiveOpaqueColor(
            colorScheme: colorScheme,
            contrast: colorSchemeContrast,
            reduceTransparency: reduceTransparency
        ) {
            content.sheetGlassBackground(opaque: adaptive)
        } else {
            content
        }
    }
}

// MARK: - Covered by a sheet

private struct IsCoveredBySheetKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether another sheet in the pile is presented over this one.
    ///
    /// A covered sheet stays in the hierarchy, so `.onDisappear` and
    /// `viewWillDisappear` never run for it. Screens that poll read this to stop
    /// while nobody can see them, and refresh when they're uncovered.
    var isCoveredBySheet: Bool {
        get { self[IsCoveredBySheetKey.self] }
        set { self[IsCoveredBySheetKey.self] = newValue }
    }
}

// MARK: - Detent configuration helper

extension SheetDetentConfiguration {
    /// `true` when the current detent matches `fullScreenDetent` and background
    /// interaction must therefore be forced to `.disabled` — the sheet covers
    /// the screen (common on iPhone landscape with the full-coverage detent),
    /// so nothing remains behind to touch.
    ///
    /// Extracted from the view-modifier body so it's directly unit-testable;
    /// `PresentationBackgroundInteraction` is opaque and not `Equatable`, so
    /// the modifier itself can't be asserted against — this predicate is the
    /// thing that actually decides the override.
    func shouldDisableBackgroundForFullScreen(at currentDetent: PresentationDetent) -> Bool {
        guard let fullScreen = fullScreenDetent else { return false }
        return currentDetent == fullScreen
    }

    /// Evaluates presentation drag indicator visibility for `applyDetentConfig`,
    /// hiding the grabber when interactive dismissal is disabled unless
    /// `showDragIndicator` was explicitly configured.
    func dragIndicatorVisibility(interactiveDismissDisabled: Bool) -> Visibility {
        if let explicitShowDragIndicator {
            return explicitShowDragIndicator ? .visible : .hidden
        }
        return (interactiveDismissDisabled || isDismissDisabled) ? .hidden : .visible
    }
}

private extension View {
    func applyDetentConfig(
        _ config: SheetDetentConfiguration,
        selection: Binding<PresentationDetent>,
        interactiveDismissDisabled: Bool
    ) -> some View {
        let effectiveBackgroundInteraction: PresentationBackgroundInteraction =
            config.shouldDisableBackgroundForFullScreen(at: selection.wrappedValue)
                ? .disabled
                : config.backgroundInteraction
        let dragIndicator = config.dragIndicatorVisibility(interactiveDismissDisabled: interactiveDismissDisabled)

        return self
            .presentationDetents(config.detents, selection: selection)
            .presentationDragIndicator(dragIndicator)
            .interactiveDismissDisabled(interactiveDismissDisabled)
            .presentationBackgroundInteraction(effectiveBackgroundInteraction)
            // On iPad / regular size class, force the sheet shape instead of
            // adapting to a popover — the map panel is map-first, and a
            // popover wouldn't preserve the floating-over-the-map model.
            .presentationCompactAdaptation(.none)
            .leadingPanelPlacement()
            .verticalBarDisabled()
            .legacyFloatingCornerRadius()
    }
}

// MARK: - Placement and bars

private extension View {
    /// On iOS 27, puts the panel on the leading edge where there's room for it,
    /// as Maps does. In regular width a detented `.sheet` is otherwise a form
    /// sheet: a card floating in the middle of the map, which clips its content
    /// when collapsed and covers what the rider is looking at when expanded.
    /// `presentationCompactAdaptation(.none)` doesn't change that. Earlier iPads
    /// get the classic interface instead; see `MapPanelAvailability`.
    @ViewBuilder
    func leadingPanelPlacement() -> some View {
        if #available(iOS 27.0, *) {
            self.presentationPlacement(.leading)
        } else {
            self
        }
    }

    /// Keeps the sheets' bars horizontal on iPhone Duo. The panel's sheets draw
    /// their own headers, so the vertical bar column a sheet reserves by default
    /// was an empty strip, and the system Close and mic glyphs moved into it
    /// beside the header's own. `preferredVerticalBarBehavior` is the UIKit
    /// equivalent (`SheetControllers.swift`); this is the presentation-level
    /// SwiftUI one Apple's iPhone Duo guide points sheets to.
    @ViewBuilder
    func verticalBarDisabled() -> some View {
        if #available(iOS 27.1, *) {
            self.toolbarVerticalBehavior(.disabled)
        } else {
            self
        }
    }
}

// MARK: - Legacy corner radius

private extension View {
    /// On iOS 26+, sheets render as floating rounded cards natively. On older
    /// systems they're flush with the screen and corner radius is more conservative,
    /// so we bump it up to approximate the iOS 26 look (especially noticeable on
    /// small detents like `.height(80)` where the default radius reads as square).
    @ViewBuilder
    func legacyFloatingCornerRadius() -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            self.presentationCornerRadius(24)
        }
    }
}

// MARK: - View Extension

extension View {
    /// Attaches a persistent floating sheet driven by `coordinator`.
    func floatingSheet<Route: SheetRouteable, Content: View>(
        coordinator: SheetCoordinator<Route>,
        @ViewBuilder content: @escaping (Route) -> Content
    ) -> some View {
        modifier(FloatingSheetContainer(coordinator: coordinator, sheetContent: content))
    }
}
