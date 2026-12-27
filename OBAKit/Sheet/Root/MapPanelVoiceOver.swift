//
//  MapPanelVoiceOver.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import SwiftUI
import UIKit
import OBAKitCore

/// What the map panel does for VoiceOver, as `MapViewController.updateVoiceover()`
/// does on the UIKit map: raises the home sheet off its search-bar-only detent,
/// says so once, loads stops a little wider around the map, and speaks
/// compass-bearing and structured transit summaries as stops settle.
///
/// Without it a VoiceOver rider landed on a 75 pt sheet holding a search field,
/// over a map whose pins VoiceOver reads one by one.
enum MapPanelVoiceOver {
    /// Where the home sheet goes, or nil to leave it. Only off its collapsed
    /// detent, so a sheet the rider moved stays where they put it, and not
    /// while a stacked sheet covers it: resizing a sheet the rider can't see
    /// only moves it under the one they're reading.
    static func homeDetent(
        isVoiceOverRunning: Bool,
        expandsSheet: Bool,
        currentDetent: PresentationDetent,
        isCovered: Bool
    ) -> PresentationDetent? {
        guard isVoiceOverRunning, expandsSheet, !isCovered,
              currentDetent == AppSheetRoute.homeCollapsedDetent else { return nil }
        return .medium
    }

    /// Builds a structured VoiceOver transit summary announcement using `BearingFormatter`,
    /// or `nil` when VoiceOver is inactive.
    static func transitSummaryAnnouncement(
        stops: [Stop],
        userCoordinate: CLLocationCoordinate2D?,
        viewportCenter: CLLocationCoordinate2D?,
        isVoiceOverRunning: Bool = UIAccessibility.isVoiceOverRunning,
        locale: Locale = .current,
        bundle: Bundle? = nil
    ) -> String? {
        guard isVoiceOverRunning else { return nil }
        let reference = userCoordinate ?? viewportCenter
        return BearingFormatter.transitSummary(
            stops: stops,
            referenceCoordinate: reference,
            locale: locale,
            bundle: bundle
        )
    }

    /// Builds a compass-bearing VoiceOver summary for `stop` relative to the rider's
    /// location (falling back to `viewportCenter`).
    static func stopBearingAnnouncement(
        for stop: Stop,
        userCoordinate: CLLocationCoordinate2D?,
        viewportCenter: CLLocationCoordinate2D?,
        locale: Locale = .current,
        bundle: Bundle? = nil
    ) -> String? {
        guard let origin = userCoordinate ?? viewportCenter else { return nil }
        return BearingFormatter.stopBearingSummary(
            stop: stop,
            from: origin,
            locale: locale,
            bundle: bundle
        )
    }

    /// Posts a transit summary announcement only when VoiceOver is running and the
    /// announcement text changed since `previousSummary`.
    @discardableResult
    static func announceTransitSummaryIfNeeded(
        stops: [Stop],
        userCoordinate: CLLocationCoordinate2D?,
        viewportCenter: CLLocationCoordinate2D?,
        previousSummary: String?,
        isVoiceOverRunning: Bool = UIAccessibility.isVoiceOverRunning,
        locale: Locale = .current,
        bundle: Bundle? = nil,
        announcer: (String) -> Void = { AccessibilityAnnouncement.post($0) }
    ) -> String? {
        guard let summary = transitSummaryAnnouncement(
            stops: stops,
            userCoordinate: userCoordinate,
            viewportCenter: viewportCenter,
            isVoiceOverRunning: isVoiceOverRunning,
            locale: locale,
            bundle: bundle
        ), summary != previousSummary else {
            return previousSummary
        }
        announcer(summary)
        return summary
    }
}

struct MapPanelVoiceOverModifier: ViewModifier {
    let application: Application
    /// Read when VoiceOver changes, not rendered from, so not observed.
    let coordinator: SheetCoordinator<AppSheetRoute>
    let stopsObserver: MapStopsObserver?
    let presentingController: () -> UIViewController?
    let announcer: @MainActor (String) -> Void

    @State private var lastAnnouncedSummary: String?

    init(
        application: Application,
        coordinator: SheetCoordinator<AppSheetRoute>,
        stopsObserver: MapStopsObserver? = nil,
        presentingController: @escaping () -> UIViewController?,
        announcer: @escaping @MainActor (String) -> Void = { AccessibilityAnnouncement.post($0) }
    ) {
        self.application = application
        self.coordinator = coordinator
        self.stopsObserver = stopsObserver
        self.presentingController = presentingController
        self.announcer = announcer
    }

    func body(content: Content) -> some View {
        content
            .onAppear(perform: update)
            .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
                update()
            }
            .onChange(of: stopsObserver?.renderVersion ?? 0) {
                announceIfSettled()
            }
            .onChange(of: stopsObserver?.hasSettledOnce ?? false) {
                announceIfSettled()
            }
    }

    private func update() {
        let defaults = application.userDefaults
        OBAFloatingPanelController.registerVoiceOverDefaults(in: defaults)
        let isRunning = UIAccessibility.isVoiceOverRunning

        application.mapRegionManager.preferredLoadDataRegionFudgeFactor = isRunning
            ? MapRegionManager.VoiceOverLoadDataRegionFudgeFactor
            : MapRegionManager.DefaultLoadDataRegionFudgeFactor

        announceIfSettled()

        guard coordinator.currentRoute == .home,
              let detent = MapPanelVoiceOver.homeDetent(
                isVoiceOverRunning: isRunning,
                expandsSheet: defaults.bool(forKey: OBAFloatingPanelController.AlwaysShowFullSheetOnVoiceoverUserDefaultsKey),
                currentDetent: coordinator.currentDetent,
                isCovered: !coordinator.stackedRoutes.isEmpty
              ) else { return }
        coordinator.currentDetent = detent

        let seenKey = OBAFloatingPanelController.UserHasSeenFullSheetVoiceoverChangeUserDefaultsKey
        guard !defaults.bool(forKey: seenKey), let host = presentingController() else { return }
        defaults.set(true, forKey: seenKey)
        host.present(OBAFloatingPanelController.fullSheetVoiceoverAlert(), animated: true)
    }

    private func announceIfSettled() {
        guard let stopsObserver, stopsObserver.hasSettledOnce else { return }
        lastAnnouncedSummary = MapPanelVoiceOver.announceTransitSummaryIfNeeded(
            stops: stopsObserver.stops,
            userCoordinate: application.locationService.currentLocation?.coordinate,
            viewportCenter: stopsObserver.viewportCenter,
            previousSummary: lastAnnouncedSummary,
            announcer: announcer
        )
    }
}
