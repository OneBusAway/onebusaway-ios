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
/// says so once, loads stops a little wider around the map, and speaks a
/// deduplicated transit summary on deliberate triggers (VoiceOver turning on or
/// a user-initiated recenter) while the home route is showing.
///
/// Without it a VoiceOver rider landed on a 75 pt sheet holding a search field,
/// over a map whose pins VoiceOver reads one by one.
enum MapPanelVoiceOver {
    /// Stable dedupe key for a VoiceOver transit summary.
    ///
    /// Keyed on the nearest stop's ID and compass direction — not on the
    /// formatted summary string, which varies with live GPS distance and the
    /// accumulated stop count across viewports.
    enum AnnouncementKey: Equatable, Sendable {
        case noStops
        case nearestStop(id: StopID, direction: Direction?)
    }

    /// Tracks deliberate VoiceOver summary triggers and deduplicates against
    /// the last announced ``AnnouncementKey``.
    struct AnnouncementState: Equatable, Sendable {
        /// `true` when a deliberate event (VoiceOver turning on or a
        /// user-initiated recenter) has armed a single summary announcement for
        /// the next settle.
        private(set) var isArmed = false

        /// Stable key of the last spoken announcement, preventing redundant
        /// repeats when the rider's nearest stop and compass direction have not
        /// changed.
        private(set) var lastAnnouncedKey: AnnouncementKey?

        /// Tracks the previous VoiceOver state so we detect off-to-on transitions
        /// and reset dedupe state when VoiceOver turns off.
        private var wasVoiceOverRunning = false

        /// Updates state when VoiceOver status is checked on appear or change.
        /// Arms a single announcement when VoiceOver transitions from off to on
        /// while the home route is showing; resets state when VoiceOver turns off.
        mutating func voiceOverStatusChanged(isRunning: Bool, isHomeShowing: Bool) {
            guard isRunning else {
                wasVoiceOverRunning = false
                isArmed = false
                lastAnnouncedKey = nil
                return
            }
            let didTurnOn = !wasVoiceOverRunning
            wasVoiceOverRunning = true
            if didTurnOn && isHomeShowing {
                isArmed = true
            }
        }

        /// Arms a single announcement for the next settle after the rider
        /// explicitly requests to recenter on their location.
        mutating func userDidRecenter(isVoiceOverRunning: Bool, isHomeShowing: Bool) {
            guard isVoiceOverRunning, isHomeShowing else { return }
            isArmed = true
        }

        /// Disarms any pending announcement when navigating away from the home
        /// route so a deferred settle does not speak over another sheet or after
        /// returning later.
        mutating func routeDidLeaveHome() {
            isArmed = false
        }

        /// Posts one transit summary announcement if armed, VoiceOver is active,
        /// the home route is showing, the map has settled with stops, and the
        /// stable ``AnnouncementKey`` differs from ``lastAnnouncedKey``.
        @discardableResult
        mutating func announceIfNeeded(
            stops: [Stop],
            userCoordinate: CLLocationCoordinate2D?,
            viewportCenter: CLLocationCoordinate2D?,
            hasSettledOnce: Bool,
            isHomeShowing: Bool,
            isVoiceOverRunning: Bool = UIAccessibility.isVoiceOverRunning,
            locale: Locale = .current,
            bundle: Bundle? = nil,
            announcer: (String) -> Void = { AccessibilityAnnouncement.post($0) }
        ) -> String? {
            guard isVoiceOverRunning, isHomeShowing else {
                isArmed = false
                return nil
            }
            guard isArmed, hasSettledOnce, !stops.isEmpty else {
                return nil
            }

            let key = MapPanelVoiceOver.announcementKey(
                stops: stops,
                userCoordinate: userCoordinate,
                viewportCenter: viewportCenter
            )
            // Consume the armed trigger on this settle even when deduped so
            // subsequent ambient renderVersion bumps stay silent until the next
            // deliberate trigger.
            isArmed = false

            guard key != lastAnnouncedKey else {
                return nil
            }

            guard let summary = MapPanelVoiceOver.transitSummaryAnnouncement(
                stops: stops,
                userCoordinate: userCoordinate,
                viewportCenter: viewportCenter,
                isVoiceOverRunning: isVoiceOverRunning,
                locale: locale,
                bundle: bundle
            ) else {
                return nil
            }

            lastAnnouncedKey = key
            announcer(summary)
            return summary
        }
    }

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

    /// Whether the home route is active and uncovered by any stacked sheet
    /// (Stop Page, Trip Planner, Search Results, More, etc.).
    @MainActor
    static func isHomeShowing(coordinator: SheetCoordinator<AppSheetRoute>) -> Bool {
        coordinator.currentRoute == .home && coordinator.stackedRoutes.isEmpty
    }

    /// Computes the stable dedupe key for the current stops and reference location.
    static func announcementKey(
        stops: [Stop],
        userCoordinate: CLLocationCoordinate2D?,
        viewportCenter: CLLocationCoordinate2D?
    ) -> AnnouncementKey {
        let reference = userCoordinate ?? viewportCenter
        guard let nearest = BearingFormatter.nearestStop(in: stops, to: reference) else {
            return .noStops
        }
        let direction = reference.flatMap {
            BearingFormatter.cardinalDirection(from: $0, to: nearest.location.coordinate)
        }
        return .nearestStop(id: nearest.id, direction: direction)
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
}

private struct CoordinateKey: Equatable {
    let latitude: Double
    let longitude: Double

    init?(_ coordinate: CLLocationCoordinate2D?) {
        guard let coordinate else { return nil }
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
    }
}

struct MapPanelVoiceOverModifier: ViewModifier {
    let application: Application
    /// Observed so `.onChange(of: isHomeShowing)` fires when sheets push or pop,
    /// disarming pending announcements if the rider leaves Home before settle.
    @ObservedObject var coordinator: SheetCoordinator<AppSheetRoute>
    /// `@Observable` — SwiftUI tracks reads of `renderVersion`, `hasSettledOnce`,
    /// and `viewportCenter` in `body` directly without `@ObservedObject`.
    let stopsObserver: MapStopsObserver
    let userRecenterCount: Int
    let presentingController: () -> UIViewController?
    let isVoiceOverRunning: @MainActor () -> Bool
    let notificationCenter: NotificationCenter
    let announcer: @MainActor (String) -> Void

    @State private var announcementState = MapPanelVoiceOver.AnnouncementState()

    init(
        application: Application,
        coordinator: SheetCoordinator<AppSheetRoute>,
        stopsObserver: MapStopsObserver,
        userRecenterCount: Int = 0,
        presentingController: @escaping () -> UIViewController?,
        isVoiceOverRunning: @escaping @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning },
        notificationCenter: NotificationCenter = .default,
        announcer: @escaping @MainActor (String) -> Void = { AccessibilityAnnouncement.post($0) }
    ) {
        self.application = application
        _coordinator = ObservedObject(wrappedValue: coordinator)
        self.stopsObserver = stopsObserver
        self.userRecenterCount = userRecenterCount
        self.presentingController = presentingController
        self.isVoiceOverRunning = isVoiceOverRunning
        self.notificationCenter = notificationCenter
        self.announcer = announcer
    }

    private var isHomeShowing: Bool {
        MapPanelVoiceOver.isHomeShowing(coordinator: coordinator)
    }

    func body(content: Content) -> some View {
        content
            .onAppear(perform: update)
            .onReceive(notificationCenter.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
                update()
            }
            .onChange(of: userRecenterCount) {
                announcementState.userDidRecenter(
                    isVoiceOverRunning: isVoiceOverRunning(),
                    isHomeShowing: isHomeShowing
                )
            }
            .onChange(of: isHomeShowing) { _, showing in
                if !showing {
                    announcementState.routeDidLeaveHome()
                }
            }
            .onChange(of: stopsObserver.renderVersion) {
                announceIfSettled()
            }
            .onChange(of: stopsObserver.hasSettledOnce) {
                announceIfSettled()
            }
            .onChange(of: CoordinateKey(stopsObserver.viewportCenter)) {
                announceIfSettled()
            }
    }

    private func update() {
        let defaults = application.userDefaults
        OBAFloatingPanelController.registerVoiceOverDefaults(in: defaults)
        let isRunning = isVoiceOverRunning()

        application.mapRegionManager.preferredLoadDataRegionFudgeFactor = isRunning
            ? MapRegionManager.VoiceOverLoadDataRegionFudgeFactor
            : MapRegionManager.DefaultLoadDataRegionFudgeFactor

        announcementState.voiceOverStatusChanged(
            isRunning: isRunning,
            isHomeShowing: isHomeShowing
        )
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
        announcementState.announceIfNeeded(
            stops: stopsObserver.stops,
            userCoordinate: application.locationService.currentLocation?.coordinate,
            viewportCenter: stopsObserver.viewportCenter,
            hasSettledOnce: stopsObserver.hasSettledOnce,
            isHomeShowing: isHomeShowing,
            isVoiceOverRunning: isVoiceOverRunning(),
            announcer: announcer
        )
    }
}
