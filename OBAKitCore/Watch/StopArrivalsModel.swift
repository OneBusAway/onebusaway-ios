//
//  StopArrivalsModel.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation

/// Cadence and error-backoff policy governing stop arrival polling on Apple Watch.
public struct StopPollingCadencePolicy: Sendable, Equatable {
    public var activeInterval: Duration
    public var lowPowerInterval: Duration
    public var flappingInterval: Duration
    public var maxBackoffInterval: Duration

    public static let standard = StopPollingCadencePolicy(
        activeInterval: .seconds(30),
        lowPowerInterval: .seconds(120),
        flappingInterval: .seconds(120),
        maxBackoffInterval: .seconds(240)
    )

    public init(
        activeInterval: Duration = .seconds(30),
        lowPowerInterval: Duration = .seconds(120),
        flappingInterval: Duration = .seconds(120),
        maxBackoffInterval: Duration = .seconds(240)
    ) {
        self.activeInterval = activeInterval
        self.lowPowerInterval = lowPowerInterval
        self.flappingInterval = flappingInterval
        self.maxBackoffInterval = maxBackoffInterval
    }

    /// Computes the next polling delay from power mode, network flapping state, and
    /// consecutive fetch error count.
    public func interval(
        isLowPower: Bool,
        isFlapping: Bool = false,
        consecutiveErrors: Int = 0
    ) -> Duration {
        let throttledFloor = max(
            isLowPower ? lowPowerInterval : activeInterval,
            isFlapping ? flappingInterval : activeInterval
        )
        guard consecutiveErrors > 0 else {
            return throttledFloor
        }
        let shift = min(consecutiveErrors, 6)
        let backoff = min(activeInterval * (1 << shift), maxBackoffInterval)
        return max(throttledFloor, backoff)
    }
}

/// Drives the stop screen: power-aware polling (30s active, 120s Low Power / flapping)
/// with exponential error backoff while the scene is active.
@MainActor
@Observable
public final class StopArrivalsModel {
    public enum Phase: Equatable {
        case loading
        case empty(updatedAt: Date)
        case offline
        case failed(String)
        /// `stale` is set when a later poll failed; the list and its
        /// `updatedAt` are the last good ones.
        case loaded([ArrivalDeparture], updatedAt: Date, stale: Bool)
    }

    public typealias APIServiceProvider = @MainActor () -> RESTAPIService?
    public typealias PowerStateProvider = @Sendable () -> Bool

    public static let maxScheduledDepartures = 5

    public let stop: Stop
    /// Set when the screen is a trip bookmark's: only that trip's departures
    /// are shown. `nil` shows every departure at the stop.
    public let tripKey: TripBookmarkKey?
    public private(set) var phase: Phase
    public private(set) var scheduledDepartures: [ScheduledDeparture] = []
    public private(set) var offlineSavedAt: Date?
    public private(set) var lastErrorCategory: ErrorClassifier.Category?
    public private(set) var lastRefreshOutcome: WatchRefreshOutcome?

    public var isShowingOfflineFallback: Bool {
        offlineSavedAt != nil
    }

    /// True when the list should display the offline "Connection unavailable"
    /// banner: either showing saved offline fallback data, or a refresh failed
    /// specifically due to `.offline` connectivity rather than server/decoding errors.
    public var showsOfflineBanner: Bool {
        isShowingOfflineFallback || lastErrorCategory == .offline
    }

    @ObservationIgnored private var refreshSequence: UInt64 = 0

    @ObservationIgnored private let apiServiceProvider: APIServiceProvider
    @ObservationIgnored public let cadencePolicy: StopPollingCadencePolicy
    @ObservationIgnored private let poller: StopArrivalsPoller
    @ObservationIgnored private let clock: any Clock<Duration> & Sendable
    @ObservationIgnored private let powerStateProvider: PowerStateProvider
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let maxCachedAge: TimeInterval?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let networkPathPolicy: NetworkPathPolicy?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    /// Continuations for the streams forwarded to the running poller. These
    /// are created fresh on every startPolling(): an AsyncStream whose
    /// iteration was cancelled cannot be iterated again, so a stream must
    /// never be reused across a retry() — the poller iterates them directly,
    /// and its cancellation ends their iteration. `.bufferingNewest(1)`
    /// keeps only the latest phase /
    /// coalesces repeated refreshes into one.
    @ObservationIgnored private var scenePhaseContinuation: AsyncStream<PollerScenePhase>.Continuation?
    @ObservationIgnored private var refreshContinuation: AsyncStream<Void>.Continuation?
    /// Latest scene phase, replayed into a fresh stream when polling starts
    /// so a poll started while backgrounded begins paused.
    @ObservationIgnored private var currentPhase: PollerScenePhase = .active
    @ObservationIgnored private var pendingRefreshContinuations: [UUID: CheckedContinuation<Void, Never>] = [:]

    public init(
        stop: Stop,
        tripKey: TripBookmarkKey? = nil,
        apiServiceProvider: @escaping APIServiceProvider,
        interval: Duration = .seconds(30),
        cadencePolicy: StopPollingCadencePolicy? = nil,
        poller: StopArrivalsPoller = StopArrivalsPoller(),
        clock: any Clock<Duration> & Sendable = ContinuousClock(),
        powerStateProvider: @escaping PowerStateProvider = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        notificationCenter: NotificationCenter = .default,
        maxCachedAge: TimeInterval? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        networkPathPolicy: NetworkPathPolicy? = nil
    ) {
        self.stop = stop
        self.tripKey = tripKey
        self.apiServiceProvider = apiServiceProvider
        if let cadencePolicy {
            self.cadencePolicy = cadencePolicy
        } else {
            var policy = StopPollingCadencePolicy.standard
            policy.activeInterval = interval
            self.cadencePolicy = policy
        }
        self.poller = poller
        self.clock = clock
        self.powerStateProvider = powerStateProvider
        self.notificationCenter = notificationCenter
        self.maxCachedAge = maxCachedAge
        self.now = now
        self.networkPathPolicy = networkPathPolicy
        self.phase = .loading
    }

    public convenience init(
        stop: Stop,
        tripKey: TripBookmarkKey? = nil,
        apiService: RESTAPIService?,
        interval: Duration = .seconds(30),
        cadencePolicy: StopPollingCadencePolicy? = nil,
        poller: StopArrivalsPoller = StopArrivalsPoller(),
        clock: any Clock<Duration> & Sendable = ContinuousClock(),
        powerStateProvider: @escaping PowerStateProvider = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        notificationCenter: NotificationCenter = .default,
        maxCachedAge: TimeInterval? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        networkPathPolicy: NetworkPathPolicy? = nil
    ) {
        self.init(
            stop: stop,
            tripKey: tripKey,
            apiServiceProvider: { apiService },
            interval: interval,
            cadencePolicy: cadencePolicy,
            poller: poller,
            clock: clock,
            powerStateProvider: powerStateProvider,
            notificationCenter: notificationCenter,
            maxCachedAge: maxCachedAge,
            now: now,
            networkPathPolicy: networkPathPolicy
        )
    }

    public func startPolling() {
        guard pollTask == nil else { return }
        guard let apiService = apiServiceProvider() else {
            lastErrorCategory = nil
            phase = .failed(Strings.noTransitRegion)
            recordRefreshOutcome(succeeded: false)
            return
        }

        // Fresh streams per poll: a stream whose iteration was cancelled
        // cannot be iterated again, so these must not be reused across a
        // retry(). The current phase is replayed first so a poll started
        // while backgrounded begins paused.
        let (scenePhaseStream, scenePhaseContinuation) = AsyncStream<PollerScenePhase>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.scenePhaseContinuation = scenePhaseContinuation
        let (refreshStream, refreshContinuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.refreshContinuation = refreshContinuation
        scenePhaseContinuation.yield(currentPhase)

        let policy = cadencePolicy
        let stream = poller.arrivals(
            for: stop.id,
            every: policy.activeInterval,
            using: apiService,
            clock: clock,
            powerStateProvider: powerStateProvider,
            scenePhaseStream: scenePhaseStream,
            refreshSignal: refreshStream,
            notificationCenter: notificationCenter,
            initialScenePhase: currentPhase,
            cadenceResolver: { isLowPower, consecutiveErrors, isFlapping in
                policy.interval(
                    isLowPower: isLowPower,
                    isFlapping: isFlapping,
                    consecutiveErrors: consecutiveErrors
                )
            },
            recomputesSleepOnPowerChange: true,
            networkPathPolicy: networkPathPolicy
        )
        pollTask = Task { [weak self] in
            for await result in stream {
                guard let self, !Task.isCancelled else { return }
                self.apply(result)
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        // The streams die with the cancelled poller; fresh ones are created
        // on the next startPolling().
        scenePhaseContinuation = nil
        refreshContinuation = nil
        resumeAllPendingRefreshes()
    }

    public func retry() {
        lastErrorCategory = nil
        // Refresh in place when already polling instead of restarting the
        // poll: the refresh signal triggers an immediate fetch.
        if pollTask != nil {
            phase = .loading
            triggerRefresh()
        } else {
            phase = .loading
            startPolling()
        }
    }

    /// Forwards a scene phase change to the poller so it can pause in the
    /// background and resume with an immediate fetch on foregrounding. The
    /// phase is remembered so a later poll starts with the right one.
    public func setScenePhase(_ phase: PollerScenePhase) {
        currentPhase = phase
        scenePhaseContinuation?.yield(phase)
    }

    /// Triggers an immediate fetch on the running poller (pull-to-refresh /
    /// Retry), without waiting for the timer and without restarting the poll.
    /// No-op when not polling.
    public func triggerRefresh() {
        refreshContinuation?.yield()
    }

    /// Triggers an immediate fetch and suspends until the next arrivals result
    /// arrives or polling stops/cancels. Used by `.refreshable` so the refresh
    /// indicator stays visible until data is updated.
    public func refreshAndWait() async {
        let requestID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pendingRefreshContinuations[requestID] = continuation
                if pollTask == nil {
                    startPolling()
                } else {
                    triggerRefresh()
                }
                if pollTask == nil {
                    resumePendingRefresh(id: requestID)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumePendingRefresh(id: requestID)
            }
        }
    }

    private func resumePendingRefresh(id: UUID) {
        pendingRefreshContinuations.removeValue(forKey: id)?.resume()
    }

    private func resumeAllPendingRefreshes() {
        let continuations = pendingRefreshContinuations.values
        pendingRefreshContinuations.removeAll()
        for continuation in continuations {
            continuation.resume()
        }
    }

    func apply(_ result: Result<[ArrivalDeparture], Error>) {
        defer { resumeAllPendingRefreshes() }
        let currentNow = now()
        switch result {
        case .success(let arrivals):
            let shown = shownArrivals(arrivals, at: currentNow)
            scheduledDepartures = []
            offlineSavedAt = nil
            lastErrorCategory = nil
            phase = shown.isEmpty ? .empty(updatedAt: currentNow) : .loaded(shown, updatedAt: currentNow, stale: false)
            recordRefreshOutcome(succeeded: true)
        case .failure(let fallback as SavedArrivalsFallback):
            let errorCategory = ErrorClassifier.category(for: fallback.underlyingError)
            let shown = shownArrivals(fallback.arrivals, at: currentNow)
            let shownScheduled = shownScheduledDepartures(
                fallback.scheduledDepartures,
                timetableHeadsigns: fallback.timetableHeadsigns
            )
            if !shown.isEmpty || !shownScheduled.isEmpty {
                scheduledDepartures = shown.isEmpty
                    ? Array(shownScheduled.prefix(Self.maxScheduledDepartures))
                    : []
                offlineSavedAt = fallback.savedAt
                lastErrorCategory = errorCategory
                phase = .loaded(shown, updatedAt: fallback.savedAt, stale: true)
            } else {
                // Saved fallback returned zero live and zero scheduled departures
                // (every saved departure has already left): drop stale rows so
                // departed buses never reappear and "Offline, scheduled times" is
                // never shown with an empty list.
                scheduledDepartures = []
                offlineSavedAt = nil
                lastErrorCategory = errorCategory
                if errorCategory == .offline || errorCategory == .timeout {
                    phase = .offline
                } else {
                    phase = .failed(fallback.underlyingError.localizedDescription)
                }
            }
            recordRefreshOutcome(succeeded: false)
        case .failure(let error):
            let errorCategory = ErrorClassifier.category(for: error)
            let isConnectivityFailure = errorCategory == .offline || errorCategory == .timeout
            offlineSavedAt = nil
            switch phase {
            case .loaded(let arrivals, let updatedAt, _):
                if arrivals.isEmpty {
                    scheduledDepartures = []
                    lastErrorCategory = errorCategory
                    phase = isConnectivityFailure ? .offline : .failed(error.localizedDescription)
                } else if let maxCachedAge,
                          isConnectivityFailure,
                          currentNow.timeIntervalSince(updatedAt) > maxCachedAge {
                    scheduledDepartures = []
                    lastErrorCategory = errorCategory
                    phase = .offline
                } else {
                    scheduledDepartures = []
                    lastErrorCategory = errorCategory
                    phase = .loaded(arrivals, updatedAt: updatedAt, stale: true)
                }
            case .empty:
                if isConnectivityFailure {
                    scheduledDepartures = []
                    lastErrorCategory = errorCategory
                    phase = .offline
                }
            case .loading, .failed, .offline:
                scheduledDepartures = []
                lastErrorCategory = errorCategory
                if isConnectivityFailure {
                    phase = .offline
                } else {
                    phase = .failed(error.localizedDescription)
                }
            }
            recordRefreshOutcome(succeeded: false)
        }
    }

    /// A trip bookmark's screen keeps that trip's departures, matched the way
    /// its bookmark row matches them, so the two can't disagree. A stop's
    /// screen shows the answer as it came.
    private func shownArrivals(_ arrivals: [ArrivalDeparture], at date: Date) -> [ArrivalDeparture] {
        guard let tripKey else { return arrivals }
        return BookmarkArrivalsRequest(stopID: stop.id, tripKey: tripKey).matching(arrivals, at: date)
    }

    private func shownScheduledDepartures(
        _ departures: [ScheduledDeparture],
        timetableHeadsigns: [TripBookmarkKey: Set<String>]
    ) -> [ScheduledDeparture] {
        guard let tripKey else { return departures }
        return departures.filter { $0.matches(tripKey, timetableHeadsigns: timetableHeadsigns[tripKey] ?? []) }
    }

    private func recordRefreshOutcome(succeeded: Bool) {
        refreshSequence &+= 1
        lastRefreshOutcome = WatchRefreshOutcome(id: refreshSequence, succeeded: succeeded)
    }
}
