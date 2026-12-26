//
//  WatchTripModel.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation
import Observation

/// Drives the watch's trip screen: the stops of the trip behind one departure,
/// fetched with trip-details and polled while the screen is on the wrist.
///
/// One request per poll, at the stop screen's cadence
/// (`StopPollingCadencePolicy`): 30 seconds, slower in Low Power Mode or on a
/// flapping connection, backing off after errors.
@MainActor
@Observable
public final class WatchTripModel {
    public enum Phase {
        case loading
        case offline
        case failed(String)
        /// The server has no stop list for this trip.
        case unavailable
        /// `stale` is set when a later fetch failed or the watch left the
        /// trip's region; the stops and `updatedAt` are the last good ones.
        case loaded(WatchTripStops, updatedAt: Date, stale: Bool)
    }

    public typealias APIServiceProvider = @MainActor () -> RESTAPIService?
    public typealias PowerStateProvider = @Sendable () -> Bool

    public let departure: ArrivalDeparture
    public private(set) var phase: Phase = .loading
    public private(set) var lastRefreshOutcome: WatchRefreshOutcome?
    /// The trip's route line, for the map: `nil` until the map first asks for
    /// it, and when the trip has no shape or the request failed.
    public private(set) var shape: [CLLocationCoordinate2D]?

    public var shapeID: String? {
        guard case .loaded(let stops, _, _) = phase, let shapeID = stops.shapeID, !shapeID.isEmpty else { return nil }
        return shapeID
    }

    /// Set once the trip has ended or the watch is outside the trip's region.
    /// Nothing more will be fetched on the cadence.
    @ObservationIgnored private(set) var isFinished = false

    @ObservationIgnored private let apiServiceProvider: APIServiceProvider
    @ObservationIgnored private let cadencePolicy: StopPollingCadencePolicy
    @ObservationIgnored private let clock: any Clock<Duration> & Sendable
    @ObservationIgnored private let powerStateProvider: PowerStateProvider
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// Whether the screen wants the cadence: set by `startPolling()`, cleared
    /// by `stopPolling()`. Kept apart from `pollTask`, which a refresh clears
    /// while it is out: with two refreshes overlapping, the second would find
    /// no task and never hand the cadence back.
    @ObservationIgnored private var wantsPolling = false
    @ObservationIgnored private var stabilityTracker = PollingStabilityTracker()
    /// Bumped by every fetch and whenever the loop is cancelled. A response
    /// that comes back for an older value is dropped.
    @ObservationIgnored private var currentRefreshID = 0
    @ObservationIgnored private var refreshSequence: UInt64 = 0
    /// The service the trip was first fetched with. The trip belongs to its
    /// region; another region's server knows nothing about it.
    @ObservationIgnored private var tripService: RESTAPIService?
    @ObservationIgnored private var shapeRequestID: UUID?

    public init(
        departure: ArrivalDeparture,
        apiServiceProvider: @escaping APIServiceProvider,
        cadencePolicy: StopPollingCadencePolicy = .standard,
        clock: any Clock<Duration> & Sendable = ContinuousClock(),
        powerStateProvider: @escaping PowerStateProvider = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    ) {
        self.departure = departure
        self.apiServiceProvider = apiServiceProvider
        self.cadencePolicy = cadencePolicy
        self.clock = clock
        self.powerStateProvider = powerStateProvider
    }

    /// Fetches now, then again on the cadence until `stopPolling()`.
    public func startPolling() {
        wantsPolling = true
        startPolling(fetchingFirst: true)
    }

    /// Stops the cadence and drops any response still on its way.
    public func stopPolling() {
        wantsPolling = false
        cancelPollTask()
    }

    /// Fetches now and returns once the result is applied: Retry, the refresh
    /// button and pull-to-refresh. A running poll picks its cadence up again
    /// from here.
    public func refresh() async {
        cancelPollTask()
        switch phase {
        case .failed, .offline:
            phase = .loading
        case .loading, .unavailable, .loaded:
            break
        }
        let refreshID = await fetch()
        // Not if the screen stopped polling, or another refresh started,
        // while this one was out: the newest one restarts it.
        if wantsPolling, refreshID == currentRefreshID {
            startPolling(fetchingFirst: false)
        }
    }

    /// Fetches a new shape when the map asks. The map watches `shapeID`, so
    /// repeated trip polls with the same shape don't make extra requests.
    public func loadShapeIfNeeded() async {
        guard shape == nil, shapeRequestID == nil, let shapeID, let tripService else { return }

        let requestID = UUID()
        shapeRequestID = requestID
        defer {
            if shapeRequestID == requestID { shapeRequestID = nil }
        }
        do {
            let polyline = try await tripService.getShape(id: shapeID).entry
            guard !Task.isCancelled, shapeRequestID == requestID else { return }
            shape = Polyline(encodedPolyline: polyline.points).coordinates
        } catch {
            guard !error.isCancellation, shapeRequestID == requestID else { return }
            // The map draws without a line, as the phone's does.
            Logger.error("WatchTripModel: shape \(shapeID) for trip \(departure.tripID) failed to load: \(error)")
        }
    }

    // MARK: - Polling

    /// Ends the running loop and drops any response still on its way, without
    /// changing whether the screen wants the cadence.
    private func cancelPollTask() {
        pollTask?.cancel()
        pollTask = nil
        currentRefreshID += 1
    }

    private func startPolling(fetchingFirst: Bool) {
        guard pollTask == nil, !isFinished else { return }
        pollTask = Task { [weak self] in
            await self?.runPollingLoop(fetchingFirst: fetchingFirst)
        }
    }

    private func runPollingLoop(fetchingFirst: Bool) async {
        var fetchesNow = fetchingFirst
        while !Task.isCancelled, !isFinished {
            if fetchesNow {
                await fetch()
                guard !Task.isCancelled, !isFinished else { return }
            }
            fetchesNow = true

            let interval = cadencePolicy.interval(
                isLowPower: powerStateProvider(),
                isFlapping: stabilityTracker.isFlapping,
                consecutiveErrors: stabilityTracker.consecutiveErrors
            )
            do {
                try await clock.sleep(for: interval)
            } catch {
                return
            }
        }
    }

    /// One trip-details request. Returns the refresh ID it ran under.
    @discardableResult
    private func fetch() async -> Int {
        currentRefreshID += 1
        let refreshID = currentRefreshID

        guard let apiService = serviceForFetch() else { return refreshID }

        do {
            let response = try await apiService.getTrip(
                tripID: departure.tripID,
                vehicleID: departure.vehicleID,
                serviceDate: departure.serviceDate
            )
            guard !Task.isCancelled, currentRefreshID == refreshID else { return refreshID }
            apply(response.entry, serverTime: response.serverClock?.serverTime)
        } catch {
            guard !Task.isCancelled, currentRefreshID == refreshID else { return refreshID }
            apply(error)
        }
        return refreshID
    }

    /// The service for the next request, or `nil` when there is none or it now
    /// serves another region than the trip's.
    private func serviceForFetch() -> RESTAPIService? {
        guard let service = apiServiceProvider() else {
            // No region yet; a later poll asks again.
            showUnreachable(otherwise: .failed(Strings.noTransitRegion))
            return nil
        }
        guard let tripService else {
            // A screen left over from the previous region still offers its
            // departures, and that trip means nothing to this region's server.
            if let departureRegion = departure.regionIdentifier,
               let serviceRegion = service.regionIdentifier,
               departureRegion != serviceRegion {
                stopOutsideTripRegion()
                return nil
            }
            tripService = service
            return service
        }
        guard Self.isSameRegion(tripService, service) else {
            // The watch has left the trip's region, for good as far as this
            // screen goes: keep what it showed and stop asking.
            stopOutsideTripRegion()
            return nil
        }
        return service
    }

    private func stopOutsideTripRegion() {
        isFinished = true
        pollTask?.cancel()
        pollTask = nil
        showUnreachable(otherwise: .unavailable)
    }

    /// Keeps loaded rows, marked stale; with nothing loaded, shows `phase`.
    private func showUnreachable(otherwise phase: Phase) {
        if case .loaded(let stops, let updatedAt, _) = self.phase {
            self.phase = .loaded(stops, updatedAt: updatedAt, stale: true)
        } else {
            self.phase = phase
        }
        recordRefreshOutcome(succeeded: false)
    }

    /// The rule `RouteDirectionModel` uses: the region ID when the service has
    /// one, else the base URL without its query.
    private static func isSameRegion(_ lhs: RESTAPIService, _ rhs: RESTAPIService) -> Bool {
        if let lhsID = lhs.regionIdentifier, let rhsID = rhs.regionIdentifier {
            return lhsID == rhsID
        }
        var lhsURL = URLComponents(url: lhs.baseURL, resolvingAgainstBaseURL: false)
        lhsURL?.query = nil
        var rhsURL = URLComponents(url: rhs.baseURL, resolvingAgainstBaseURL: false)
        rhsURL?.query = nil
        return lhsURL?.url == rhsURL?.url
    }

    // MARK: - Applying results

    private func apply(_ details: TripDetails, serverTime: Date?) {
        let previousShapeID = shapeID
        stabilityTracker.recordSuccess()
        if let stops = WatchTripStops(details: details, departure: departure, serverTime: serverTime) {
            phase = .loaded(stops, updatedAt: Date(), stale: false)
            if stops.progress == .ended {
                // The vehicle is on a later trip; this one won't change again.
                isFinished = true
            }
        } else {
            phase = .unavailable
        }
        if shapeID != previousShapeID {
            shape = nil
            shapeRequestID = nil
        }
        recordRefreshOutcome(succeeded: true)
    }

    private func apply(_ error: Error) {
        // A cancellation from below (URLSession can report one without this
        // task being cancelled) is nobody's failure.
        guard !error.isCancellation else { return }

        stabilityTracker.recordFailure()
        let category = ErrorClassifier.category(for: error)
        switch phase {
        case .loaded(let stops, let updatedAt, _):
            phase = .loaded(stops, updatedAt: updatedAt, stale: true)
        case .unavailable:
            break
        case .loading, .offline, .failed:
            switch category {
            case .offline:
                phase = .offline
            case .decoding:
                // Trip-details that can't be read are shown like one without
                // stops. Logged, so a real decoding bug doesn't pass as a trip
                // the server simply has no stops for.
                Logger.error("WatchTripModel: trip \(departure.tripID) could not be decoded; showing it as unavailable: \(error)")
                phase = .unavailable
            case .timeout, .server, .authentication, .unknown:
                phase = .failed(error.localizedDescription)
            }
        }
        recordRefreshOutcome(succeeded: false)
    }

    private func recordRefreshOutcome(succeeded: Bool) {
        refreshSequence &+= 1
        lastRefreshOutcome = WatchRefreshOutcome(id: refreshSequence, succeeded: succeeded)
    }
}
