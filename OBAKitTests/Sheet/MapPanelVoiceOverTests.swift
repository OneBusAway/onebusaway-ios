//
//  MapPanelVoiceOverTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import MapKit
import SwiftUI
import Testing
import UIKit
@testable import OBAKit
@testable import OBAKitCore

/// Tests VoiceOver home-sheet detent raising and rate-limited, deliberate-trigger
/// transit summary announcements on the SwiftUI map panel.
@Suite(.serialized)
final class MapPanelVoiceOverTests: OBATestCase {

    private let collapsed = AppSheetRoute.homeCollapsedDetent
    private var queue: OperationQueue!

    override init() async throws {
        try await super.init()

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    isolated deinit {
        queue.cancelAllOperations()
    }

    private func enBundle() throws -> Bundle {
        let path = try #require(Bundle.obaKitCore.path(forResource: "en", ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    private func makeStop(
        id: String,
        name: String,
        latitude: CLLocationDegrees,
        longitude: CLLocationDegrees,
        routeIDs: [String] = ["r1"]
    ) -> Stop {
        Stop(
            id: id,
            name: name,
            location: CLLocation(latitude: latitude, longitude: longitude),
            routeIDs: routeIDs
        )
    }

    private func makeLocation(
        latitude: CLLocationDegrees,
        longitude: CLLocationDegrees,
        timestampOffset: TimeInterval
    ) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            altitude: 0,
            horizontalAccuracy: 5,
            verticalAccuracy: 5,
            timestamp: Date().addingTimeInterval(timestampOffset)
        )
    }

    // MARK: - Home Detent

    @Test func `VoiceOver raises the collapsed home sheet`() {
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: true, expandsSheet: true, currentDetent: collapsed, isCovered: false) == .medium)
    }

    @Test func `The setting, VoiceOver off, or a sheet already moved leaves it alone`() {
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: true, expandsSheet: false, currentDetent: collapsed, isCovered: false) == nil)
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: false, expandsSheet: true, currentDetent: collapsed, isCovered: false) == nil)
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: true, expandsSheet: true, currentDetent: AppSheetRoute.largeDetent, isCovered: false) == nil)
    }

    /// #1623 follow-up: turning VoiceOver on with a stop open resized the home
    /// sheet hidden underneath it.
    @Test func `A home sheet under a stacked sheet stays where it is`() {
        #expect(MapPanelVoiceOver.homeDetent(isVoiceOverRunning: true, expandsSheet: true, currentDetent: collapsed, isCovered: true) == nil)
    }

    // MARK: - Summary Formatting & Stable Key

    @Test func `transitSummaryAnnouncement stays silent when VoiceOver is off and speaks bearing when on`() throws {
        let user = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let stop = makeStop(id: "s1", name: "3rd Ave & Pike St", latitude: 47.6062, longitude: -122.3221, routeIDs: ["r1", "r2"])

        #expect(MapPanelVoiceOver.transitSummaryAnnouncement(
            stops: [stop],
            userCoordinate: user,
            viewportCenter: nil,
            isVoiceOverRunning: false
        ) == nil)

        let announcement = MapPanelVoiceOver.transitSummaryAnnouncement(
            stops: [stop],
            userCoordinate: nil,
            viewportCenter: user,
            isVoiceOverRunning: true,
            locale: Locale(identifier: "en"),
            bundle: try enBundle()
        )

        #expect(announcement?.contains("1 nearby stop.") == true)
        #expect(announcement?.contains("Nearest stop: 3rd Ave & Pike St") == true)
        #expect(announcement?.contains("To the East") == true)
        #expect(announcement?.contains("2 routes") == true)
    }

    @Test func `announcementKey stays stable across GPS distance drift and accumulated stop count`() {
        let stopA = makeStop(id: "s1", name: "Pine St & 3rd Ave", latitude: 47.6112, longitude: -122.3321)
        let stopB = makeStop(id: "s2", name: "Far South Stop", latitude: 47.5900, longitude: -122.3321)

        let loc1 = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let loc2 = CLLocationCoordinate2D(latitude: 47.6075, longitude: -122.3321)

        let key1 = MapPanelVoiceOver.announcementKey(stops: [stopA], userCoordinate: loc1, viewportCenter: nil)
        let key2 = MapPanelVoiceOver.announcementKey(stops: [stopA, stopB], userCoordinate: loc2, viewportCenter: nil)

        #expect(key1 == .nearestStop(id: "s1", direction: .n))
        #expect(key1 == key2)

        // Walking past stopA flips its compass direction from North to South -> new key.
        let northOfStopA = CLLocationCoordinate2D(latitude: 47.6152, longitude: -122.3321)
        let key3 = MapPanelVoiceOver.announcementKey(stops: [stopA, stopB], userCoordinate: northOfStopA, viewportCenter: nil)
        #expect(key3 == .nearestStop(id: "s1", direction: .s))
        #expect(key3 != key1)
    }

    // MARK: - Rate Limiting, Deliberate Triggers, and Route Gating

    @Test func `Multiple renderVersion bumps with a moving location produce only a single announcement`() throws {
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let observer = MapStopsObserver(application: application)
        defer { observer.stopObserving() }
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let enBundle = try enBundle()
        let enLocale = Locale(identifier: "en")

        let stopA = makeStop(id: "s1", name: "Pine St & 3rd Ave", latitude: 47.6112, longitude: -122.3321, routeIDs: ["r1", "r2"])
        let stopB = makeStop(id: "s2", name: "Union St & 4th Ave", latitude: 47.6085, longitude: -122.3200, routeIDs: ["r3"])
        let stopC = makeStop(id: "s3", name: "Seneca St & 5th Ave", latitude: 47.6040, longitude: -122.3250, routeIDs: ["r4"])
        let stopD = makeStop(id: "s4", name: "Yesler Way & 2nd Ave", latitude: 47.6015, longitude: -122.3300, routeIDs: ["r5"])

        var state = MapPanelVoiceOver.AnnouncementState()
        var spoken: [String] = []
        var userCoord = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)

        func evaluateSettle() {
            state.announceIfNeeded(
                stops: observer.stops,
                userCoordinate: userCoord,
                viewportCenter: observer.viewportCenter,
                hasSettledOnce: observer.hasSettledOnce,
                isHomeShowing: MapPanelVoiceOver.isHomeShowing(coordinator: coordinator),
                isVoiceOverRunning: true,
                locale: enLocale,
                bundle: enBundle,
                announcer: { spoken.append($0) }
            )
        }

        // Deliberate trigger: VoiceOver is enabled on Home before first settle.
        state.voiceOverStatusChanged(isRunning: true, isHomeShowing: MapPanelVoiceOver.isHomeShowing(coordinator: coordinator))
        evaluateSettle()
        #expect(spoken.isEmpty)

        // Camera settles zoomed in before stops finish loading -> remains armed, no premature empty announcement.
        observer.updateViewport(MKCoordinateRegion(
            center: userCoord,
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        ))
        evaluateSettle()
        #expect(spoken.isEmpty)

        // First stop batch arrives -> renderVersion bumps -> announces once.
        let v0 = observer.renderVersion
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: [stopA])
        #expect(observer.renderVersion > v0)
        evaluateSettle()
        #expect(spoken.count == 1)
        #expect(spoken[0].contains("Pine St & 3rd Ave"))
        #expect(spoken[0].contains("To the North"))

        // Drive several more renderVersion bumps with moving GPS locations and growing stop set.
        let movingSteps: [(CLLocationCoordinate2D, [Stop])] = [
            (CLLocationCoordinate2D(latitude: 47.6068, longitude: -122.3321), [stopA, stopB]),
            (CLLocationCoordinate2D(latitude: 47.6074, longitude: -122.3321), [stopA, stopB, stopC]),
            // Even moving right next to a different stop (stopD) must stay silent without a deliberate trigger.
            (CLLocationCoordinate2D(latitude: 47.6012, longitude: -122.3300), [stopA, stopB, stopC, stopD]),
        ]

        var previousVersion = observer.renderVersion
        for (coord, batch) in movingSteps {
            userCoord = coord
            observer.mapRegionManager(application.mapRegionManager, stopsUpdated: batch)
            #expect(observer.renderVersion > previousVersion)
            previousVersion = observer.renderVersion
            evaluateSettle()
        }

        #expect(spoken.count == 1)
    }

    @Test func `Non-home routes suppress announcements across base and stacked sheets`() throws {
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let enBundle = try enBundle()
        let enLocale = Locale(identifier: "en")
        let origin = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        let stop = makeStop(id: "s1", name: "Westlake", latitude: 47.6112, longitude: -122.3321)

        var state = MapPanelVoiceOver.AnnouncementState()
        var spoken: [String] = []

        func attemptTriggersAndSettle() {
            let isHome = MapPanelVoiceOver.isHomeShowing(coordinator: coordinator)
            state.voiceOverStatusChanged(isRunning: true, isHomeShowing: isHome)
            state.userDidRecenter(isVoiceOverRunning: true, isHomeShowing: isHome)
            state.announceIfNeeded(
                stops: [stop],
                userCoordinate: origin,
                viewportCenter: origin,
                hasSettledOnce: true,
                isHomeShowing: isHome,
                isVoiceOverRunning: true,
                locale: enLocale,
                bundle: enBundle,
                announcer: { spoken.append($0) }
            )
        }

        // Stacked Stop Page: `currentRoute` is still `.home`, but `stackedRoutes` covers it.
        coordinator.push(.stopDetails(stopID: stop.id))
        #expect(!MapPanelVoiceOver.isHomeShowing(coordinator: coordinator))
        attemptTriggersAndSettle()
        #expect(spoken.isEmpty)

        // Stacked Trip Planner over Home.
        coordinator.popToRoot()
        coordinator.push(.tripPlanner(TripPlannerRequest()))
        #expect(!MapPanelVoiceOver.isHomeShowing(coordinator: coordinator))
        attemptTriggersAndSettle()
        #expect(spoken.isEmpty)

        // Base-layer Search route (`currentRoute == .search`).
        coordinator.popToRoot()
        coordinator.push(.search)
        #expect(!MapPanelVoiceOver.isHomeShowing(coordinator: coordinator))
        attemptTriggersAndSettle()
        #expect(spoken.isEmpty)

        // Leaving Home before a pending armed settle cancels the pending trigger.
        coordinator.popToRoot()
        #expect(MapPanelVoiceOver.isHomeShowing(coordinator: coordinator))
        state.voiceOverStatusChanged(isRunning: false, isHomeShowing: true)
        state.voiceOverStatusChanged(isRunning: true, isHomeShowing: true)
        #expect(state.isArmed)

        coordinator.push(.stopDetails(stopID: stop.id))
        state.routeDidLeaveHome()
        #expect(!state.isArmed)

        // Returning to Home later does not blurt out the stale armed announcement.
        coordinator.popToRoot()
        state.announceIfNeeded(
            stops: [stop],
            userCoordinate: origin,
            viewportCenter: origin,
            hasSettledOnce: true,
            isHomeShowing: MapPanelVoiceOver.isHomeShowing(coordinator: coordinator),
            isVoiceOverRunning: true,
            locale: enLocale,
            bundle: enBundle,
            announcer: { spoken.append($0) }
        )
        #expect(spoken.isEmpty)
    }

    @Test func `Deliberate triggers announce cleanly and dedupe on stable key`() throws {
        let enBundle = try enBundle()
        let enLocale = Locale(identifier: "en")
        let stopA = makeStop(id: "s1", name: "Pine St & 3rd Ave", latitude: 47.6112, longitude: -122.3321, routeIDs: ["r1"])
        let stopB = makeStop(id: "s2", name: "Broadway & Pike", latitude: 47.6140, longitude: -122.3200, routeIDs: ["r2", "r3"])

        var state = MapPanelVoiceOver.AnnouncementState()
        var spoken: [String] = []

        // 1. VoiceOver turns on while on Home -> announces stopA North.
        let loc1 = CLLocationCoordinate2D(latitude: 47.6062, longitude: -122.3321)
        state.voiceOverStatusChanged(isRunning: true, isHomeShowing: true)
        state.announceIfNeeded(
            stops: [stopA],
            userCoordinate: loc1,
            viewportCenter: loc1,
            hasSettledOnce: true,
            isHomeShowing: true,
            isVoiceOverRunning: true,
            locale: enLocale,
            bundle: enBundle,
            announcer: { spoken.append($0) }
        )
        #expect(spoken.count == 1)
        #expect(spoken[0].contains("Pine St & 3rd Ave"))
        #expect(spoken[0].contains("To the North"))

        // 2. User moves slightly closer (different distance + more accumulated stops),
        //    taps recenter -> same (stopID, direction) key deduplicates it.
        let loc1SlightlyCloser = CLLocationCoordinate2D(latitude: 47.6072, longitude: -122.3321)
        state.userDidRecenter(isVoiceOverRunning: true, isHomeShowing: true)
        state.announceIfNeeded(
            stops: [stopA, stopB],
            userCoordinate: loc1SlightlyCloser,
            viewportCenter: loc1SlightlyCloser,
            hasSettledOnce: true,
            isHomeShowing: true,
            isVoiceOverRunning: true,
            locale: enLocale,
            bundle: enBundle,
            announcer: { spoken.append($0) }
        )
        #expect(spoken.count == 1)

        // 3. User walks near stopB (to the East) and taps recenter -> new key announces cleanly.
        let locNearB = CLLocationCoordinate2D(latitude: 47.6140, longitude: -122.3240)
        state.userDidRecenter(isVoiceOverRunning: true, isHomeShowing: true)
        state.announceIfNeeded(
            stops: [stopA, stopB],
            userCoordinate: locNearB,
            viewportCenter: locNearB,
            hasSettledOnce: true,
            isHomeShowing: true,
            isVoiceOverRunning: true,
            locale: enLocale,
            bundle: enBundle,
            announcer: { spoken.append($0) }
        )
        #expect(spoken.count == 2)
        #expect(spoken[1].contains("Broadway & Pike"))
        #expect(spoken[1].contains("To the East"))

        // 4. Turning VoiceOver off then back on clears dedupe state and announces cleanly again.
        state.voiceOverStatusChanged(isRunning: false, isHomeShowing: true)
        state.voiceOverStatusChanged(isRunning: true, isHomeShowing: true)
        state.announceIfNeeded(
            stops: [stopA, stopB],
            userCoordinate: locNearB,
            viewportCenter: locNearB,
            hasSettledOnce: true,
            isHomeShowing: true,
            isVoiceOverRunning: true,
            locale: enLocale,
            bundle: enBundle,
            announcer: { spoken.append($0) }
        )
        #expect(spoken.count == 3)
    }

    /// End-to-end SwiftUI modifier test driving real `MapStopsObserver` `renderVersion` bumps,
    /// moving `LocationService` fixes, route transitions, and deliberate recenter / VoiceOver triggers.
    @Test func `Hosted modifier announces once across renderVersion bumps and honors recenter and route gating`() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let application = buildApplication(queue: queue, dataLoader: MockDataLoader(testName: name))
        let observer = MapStopsObserver(application: application)
        defer { observer.stopObserving() }
        let coordinator = SheetCoordinator<AppSheetRoute>(root: .home)
        let triggers = VoiceOverTestTriggers(isVoiceOverRunning: true)
        let center = NotificationCenter()
        var spoken: [String] = []

        // Seed moving location 1.
        let loc1 = makeLocation(latitude: 47.6062, longitude: -122.3321, timestampOffset: 10)
        application.locationService.locationManager(CLLocationManager(), didUpdateLocations: [loc1])

        let harness = VoiceOverModifierHarness(
            application: application,
            coordinator: coordinator,
            stopsObserver: observer,
            triggers: triggers,
            presentingController: { nil },
            isVoiceOverRunning: { triggers.isVoiceOverRunning },
            notificationCenter: center,
            announcer: { spoken.append($0) }
        )
        let host = UIHostingController(rootView: harness)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.rootViewController = nil
            window.isHidden = true
        }

        let stopA = makeStop(id: "s1", name: "Pine St & 3rd Ave", latitude: 47.6112, longitude: -122.3321, routeIDs: ["r1"])
        let stopB = makeStop(id: "s2", name: "Westlake Station", latitude: 47.6115, longitude: -122.3180, routeIDs: ["r2", "r3"])
        let stopC = makeStop(id: "s3", name: "Capitol Hill", latitude: 47.6180, longitude: -122.3200, routeIDs: ["r4"])

        // Let onAppear run so the initial VoiceOver-on trigger is armed.
        try await Task.sleep(for: .milliseconds(50))

        // First settle + initial stops -> single announcement fires.
        observer.updateViewport(MKCoordinateRegion(
            center: loc1.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        ))
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: [stopA])
        await poll(until: { spoken.count == 1 }, "expected initial VoiceOver summary announcement")
        #expect(spoken[0].contains("Pine St & 3rd Ave"))

        // Subsequent renderVersion bumps with moving GPS locations must NOT fire additional announcements.
        let loc2 = makeLocation(latitude: 47.6070, longitude: -122.3321, timestampOffset: 20)
        application.locationService.locationManager(CLLocationManager(), didUpdateLocations: [loc2])
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: [stopA, stopB])

        let loc3 = makeLocation(latitude: 47.6115, longitude: -122.3210, timestampOffset: 30)
        application.locationService.locationManager(CLLocationManager(), didUpdateLocations: [loc3])
        observer.mapRegionManager(application.mapRegionManager, stopsUpdated: [stopA, stopB, stopC])
        try await Task.sleep(for: .milliseconds(50))
        #expect(spoken.count == 1)

        // Arm a recenter on Home, then push a Stop Page before settle: the modifier itself
        // must observe `coordinator` and disarm so returning later does not fire a stale summary.
        triggers.recenterCount += 1
        try await Task.sleep(for: .milliseconds(30))
        coordinator.push(.stopDetails(stopID: stopB.id))
        try await Task.sleep(for: .milliseconds(30))
        coordinator.popToRoot()
        try await Task.sleep(for: .milliseconds(30))
        observer.updateViewport(MKCoordinateRegion(
            center: loc3.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        ))
        try await Task.sleep(for: .milliseconds(50))
        #expect(spoken.count == 1)

        // Opening a Stop Page suppresses announcements even on a deliberate recenter + settle.
        coordinator.push(.stopDetails(stopID: stopB.id))
        try await Task.sleep(for: .milliseconds(30))
        triggers.recenterCount += 1
        observer.updateViewport(MKCoordinateRegion(
            center: loc2.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        ))
        try await Task.sleep(for: .milliseconds(50))
        #expect(spoken.count == 1)

        // Returning to Home and performing a user-initiated recenter near stopB announces once.
        coordinator.popToRoot()
        try await Task.sleep(for: .milliseconds(30))
        triggers.recenterCount += 1
        try await Task.sleep(for: .milliseconds(30))
        let loc4 = makeLocation(latitude: 47.6115, longitude: -122.3205, timestampOffset: 40)
        application.locationService.locationManager(CLLocationManager(), didUpdateLocations: [loc4])
        observer.updateViewport(MKCoordinateRegion(
            center: loc4.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        ))
        await poll(until: { spoken.count == 2 }, "expected announcement after deliberate user recenter on Home")
        #expect(spoken[1].contains("Westlake Station"))

        // Toggling VoiceOver off then back on announces again cleanly.
        triggers.isVoiceOverRunning = false
        center.post(name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(30))
        triggers.isVoiceOverRunning = true
        center.post(name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)
        await poll(until: { spoken.count == 3 }, "expected announcement after toggling VoiceOver back on")
        #expect(spoken.count == 3)
    }
}

@MainActor
private final class VoiceOverTestTriggers: ObservableObject {
    var isVoiceOverRunning: Bool
    @Published var recenterCount = 0

    init(isVoiceOverRunning: Bool) {
        self.isVoiceOverRunning = isVoiceOverRunning
    }
}

private struct VoiceOverModifierHarness: View {
    let application: Application
    /// Intentionally plain `let` (not `@ObservedObject`) so the hosted test proves
    /// `MapPanelVoiceOverModifier` itself observes `coordinator` and `stopsObserver`.
    let coordinator: SheetCoordinator<AppSheetRoute>
    let stopsObserver: MapStopsObserver
    @ObservedObject var triggers: VoiceOverTestTriggers
    let presentingController: () -> UIViewController?
    let isVoiceOverRunning: @MainActor () -> Bool
    let notificationCenter: NotificationCenter
    let announcer: @MainActor (String) -> Void

    var body: some View {
        Color.clear.modifier(MapPanelVoiceOverModifier(
            application: application,
            coordinator: coordinator,
            stopsObserver: stopsObserver,
            userRecenterCount: triggers.recenterCount,
            presentingController: presentingController,
            isVoiceOverRunning: isVoiceOverRunning,
            notificationCenter: notificationCenter,
            announcer: announcer
        ))
    }
}
