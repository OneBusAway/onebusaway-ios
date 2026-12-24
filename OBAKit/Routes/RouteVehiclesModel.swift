//
//  RouteVehiclesModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore
import SwiftUI
import UIKit

/// The vehicles running a route, kept current while its stop list is on screen.
///
/// Polls trips-for-route every 30 seconds while the page is on screen and the app
/// is active, backing off as `StopPollingCadencePolicy` does on failure. A pause
/// keeps what was loaded, and coming back waits out only what is left of the
/// period. A failed load shows nothing new; a second one in a row clears the
/// vehicles, as what was shown is then a minute old, and the stop list reads as
/// it does without them.
@MainActor
@Observable
final class RouteVehiclesModel {
    typealias Loader = @Sendable (RouteID) async throws -> RESTAPIResponse<[TripDetails]>

    let stopsForRoute: StopsForRoute

    /// Every direction's, so switching direction filters rather than fetching.
    private(set) var vehicles: [RouteVehicle] = []

    /// Whether the page showing the route is the one on screen.
    var isOnScreen = false {
        didSet { updatePolling() }
    }

    @ObservationIgnored private let load: Loader
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let startStopwatch: () -> () -> Duration
    @ObservationIgnored private let cadence = StopPollingCadencePolicy.standard
    @ObservationIgnored private var isAppActive: Bool
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    /// The delay after the last load, and the time since it.
    @ObservationIgnored private var nextDelay: Duration = .zero
    @ObservationIgnored private var sinceLastLoad: (() -> Duration)?
    @ObservationIgnored private var sinceLastSuccess: (() -> Duration)?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let notificationCenter: NotificationCenter

    init<C: Clock<Duration> & Sendable>(
        stopsForRoute: StopsForRoute,
        isAppActive: Bool = UIApplication.shared.applicationState == .active,
        notificationCenter: NotificationCenter = .default,
        clock: C = ContinuousClock(),
        load: @escaping Loader
    ) {
        self.stopsForRoute = stopsForRoute
        self.isAppActive = isAppActive
        self.notificationCenter = notificationCenter
        self.load = load
        self.sleep = { try await clock.sleep(for: $0) }
        self.startStopwatch = {
            let start = clock.now
            return { start.duration(to: clock.now) }
        }
        let transitions: [(Notification.Name, Bool)] = [
            (UIApplication.didBecomeActiveNotification, true),
            (UIApplication.willResignActiveNotification, false)
        ]
        observers = transitions.map { name, isActive in
            notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setAppActive(isActive) }
            }
        }
    }

    /// Reads trips-for-route from the region's server, as fresh as the stop page's arrivals.
    convenience init(stopsForRoute: StopsForRoute, application: Application) {
        let request: @MainActor () -> (RESTAPIService, URLRequest.CachePolicy)? = { [weak application] in
            guard let application, let apiService = application.apiService else { return nil }
            return (apiService, FeatureFlags.realtimeCachePolicy(userDefaults: application.userDefaults))
        }
        self.init(stopsForRoute: stopsForRoute) { routeID in
            guard let (apiService, cachePolicy) = await request() else { throw CancellationError() }
            return try await apiService.getTripsForRoute(routeID: routeID, cachePolicy: cachePolicy)
        }
    }

    /// Builds the vehicles of each route the map panel draws, from `application`'s server.
    static func maker(application: Application) -> (StopsForRoute) -> RouteVehiclesModel? {
        { [weak application] stopsForRoute in
            application.map { RouteVehiclesModel(stopsForRoute: stopsForRoute, application: $0) }
        }
    }

    isolated deinit {
        pollTask?.cancel()
        for observer in observers { notificationCenter.removeObserver(observer) }
    }

    /// The vehicles running `directionID`, or all of them on a route with no directions.
    func vehicles(in directionID: StopsForRoute.Direction.ID?) -> [RouteVehicle] {
        vehicles.filter { $0.directionID == directionID }
    }

    /// Stops polling for good and drops the vehicles: the page closed or another
    /// result replaced its route.
    func stop() {
        isStopped = true
        updatePolling()
        vehicles = []
    }

    func setAppActive(_ isActive: Bool) {
        isAppActive = isActive
        updatePolling()
    }

    // MARK: - Polling

    private func updatePolling() {
        guard isOnScreen, isAppActive, !isStopped else {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }

        let elapsed = sinceLastLoad?()
        if let since = sinceLastSuccess?(), since > cadence.activeInterval * 2 {
            // Too old to show while the next load runs.
            vehicles = []
        }
        var wait = elapsed.map { max(.zero, nextDelay - $0) } ?? .zero
        let sleep = sleep
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if wait > .zero {
                    do { try await sleep(wait) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                wait = await self.poll()
            }
        }
    }

    /// One load. Returns how long to wait before the next.
    private func poll() async -> Duration {
        do {
            let response = try await load(stopsForRoute.id)
            guard !Task.isCancelled else { return .zero }
            failures = 0
            sinceLastSuccess = startStopwatch()
            let serverTime = response.currentTime.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) } ?? Date()
            show(RouteVehicle.vehicles(from: response.list, on: stopsForRoute, serverTime: serverTime))
        } catch {
            guard !Task.isCancelled else { return .zero }
            failures += 1
            Logger.info("Route vehicles for \(stopsForRoute.id) failed to load: \(error)")
            if failures > 1 { show([]) }
        }
        sinceLastLoad = startStopwatch()
        nextDelay = cadence.interval(isLowPower: false, consecutiveErrors: failures)
        return nextDelay
    }

    /// Markers glide to their new places, unless Reduce Motion is on.
    private func show(_ next: [RouteVehicle]) {
        guard !UIAccessibility.isReduceMotionEnabled, !vehicles.isEmpty else {
            vehicles = next
            return
        }
        withAnimation(.easeInOut(duration: 1)) { vehicles = next }
    }
}
