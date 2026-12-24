//
//  LiveActivityUpdateCoalescer.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import ActivityKit
import Foundation

public enum LiveActivityCompletionDecision: Equatable, Sendable {
    case active
    case stale(staleSince: Date)
    case completed(dismissAt: Date)
}

/// Evaluates when a Live Activity's departures have elapsed and when it should
/// transition to a completed state and auto-end.
public struct LiveActivityLifecyclePolicy: Sendable, Equatable {
    public let completionGraceInterval: TimeInterval
    public let dismissalDelay: TimeInterval
    public let maxStaleDuration: TimeInterval

    public init(
        completionGraceInterval: TimeInterval = 120,
        dismissalDelay: TimeInterval = 300,
        maxStaleDuration: TimeInterval = 1800
    ) {
        self.completionGraceInterval = completionGraceInterval
        self.dismissalDelay = dismissalDelay
        self.maxStaleDuration = maxStaleDuration
    }

    public func evaluate(
        contentState: TripAttributes.ContentState,
        lastUpdateAt: Date?,
        now: Date
    ) -> LiveActivityCompletionDecision {
        let upcoming = contentState.upcomingArrivals(now: now)
        if upcoming.isEmpty {
            let latestDeparture = contentState.arrivals.map(\.departureDate).max() ?? lastUpdateAt ?? now
            if now.timeIntervalSince(latestDeparture) >= completionGraceInterval {
                return .completed(dismissAt: now.addingTimeInterval(dismissalDelay))
            }
            return .stale(staleSince: latestDeparture)
        }

        if let lastUpdateAt, now.timeIntervalSince(lastUpdateAt) >= maxStaleDuration {
            return .completed(dismissAt: now.addingTimeInterval(dismissalDelay))
        }
        return .active
    }

    public func completionContentState() -> TripAttributes.ContentState {
        TripAttributes.ContentState(arrivals: [])
    }
}

/// Serializes Live Activity content refreshes per activity ID (#1197).
///
/// `BookmarksViewController.updateRunningLiveActivities` used to spawn an
/// unbounded `Task.detached` per activity on every poll. Two rapid cycles could
/// apply an older `ContentState` after a newer one. This coalescer keeps only
/// the latest pending state per ID and applies states for that ID serially.
public actor LiveActivityUpdateCoalescer {
    public typealias Apply = @Sendable (String, TripAttributes.ContentState) async -> Void
    public typealias EndActivity = @Sendable (String) async -> Void

    private var mailbox = LiveActivityUpdateMailbox()
    private var draining: Set<String> = []
    private var pendingPromotions: Set<String> = []
    private var scheduledAutoEnds: [String: Task<Void, Never>] = [:]
    private var autoEndGenerations: [String: UInt64] = [:]
    private var completionStateQueued: Set<String> = []
    private let applyState: Apply
    private let applyPromotion: Apply
    private let clock: any Clock<Duration>
    public let lifecyclePolicy: LiveActivityLifecyclePolicy

    public init(
        clock: any Clock<Duration> = ContinuousClock(),
        lifecyclePolicy: LiveActivityLifecyclePolicy = LiveActivityLifecyclePolicy()
    ) {
        self.clock = clock
        self.lifecyclePolicy = lifecyclePolicy
        self.applyState = Self.applyToActivity
        self.applyPromotion = Self.promoteActivity
    }

    public init(
        clock: any Clock<Duration> = ContinuousClock(),
        lifecyclePolicy: LiveActivityLifecyclePolicy = LiveActivityLifecyclePolicy(),
        promote: Apply? = nil,
        apply: @escaping Apply
    ) {
        self.clock = clock
        self.lifecyclePolicy = lifecyclePolicy
        self.applyState = apply
        self.applyPromotion = promote ?? apply
    }

    /// Enqueue a content refresh. Only the latest state per `activityID` is kept.
    /// Any pending auto-end timer for `activityID` is cancelled when active arrivals arrive.
    public func schedule(activityID: String, state: TripAttributes.ContentState, now: Date = Date()) {
        if !state.upcomingArrivals(now: now).isEmpty {
            cancelAutoEnd(activityID: activityID)
        }
        updateCompletionStateMarker(activityID: activityID, for: state)
        enqueue(activityID: activityID, state: state)
    }

    /// Promotes an existing Live Activity to the Dynamic Island and installs `state`
    /// through the same per-activity mailbox and drain as `schedule()`, so a pending
    /// completion update cannot overwrite promoted content after auto-end is cancelled.
    public func promote(activityID: String, state: TripAttributes.ContentState?, now: Date = Date()) {
        guard let state else {
            Task {
                await Activity<TripAttributes>.promoteToDynamicIsland(activityID: activityID)
            }
            return
        }
        if !state.upcomingArrivals(now: now).isEmpty {
            cancelAutoEnd(activityID: activityID)
        }
        updateCompletionStateMarker(activityID: activityID, for: state)
        pendingPromotions.insert(activityID)
        enqueue(activityID: activityID, state: state)
    }

    private func updateCompletionStateMarker(activityID: String, for state: TripAttributes.ContentState) {
        if state == lifecyclePolicy.completionContentState() {
            if scheduledAutoEnds[activityID] != nil {
                completionStateQueued.insert(activityID)
            }
        } else {
            completionStateQueued.remove(activityID)
        }
    }

    /// Schedules automatic completion and dismissal when `lifecyclePolicy` evaluates
    /// the activity as `.completed`. Completion state updates are routed through the
    /// same per-activity drain as `schedule()` so cancellation and ordering stay serialized.
    /// Returns the decision that was evaluated.
    @discardableResult
    public func evaluateAndScheduleAutoEnd(
        activityID: String,
        contentState: TripAttributes.ContentState,
        lastUpdateAt: Date?,
        now: Date,
        onEnd: @escaping EndActivity = LiveActivityUpdateCoalescer.endActivity
    ) -> LiveActivityCompletionDecision {
        let decision = lifecyclePolicy.evaluate(contentState: contentState, lastUpdateAt: lastUpdateAt, now: now)
        switch decision {
        case .active:
            cancelAutoEnd(activityID: activityID)
        case .stale:
            break
        case .completed(let dismissAt):
            let completionState = lifecyclePolicy.completionContentState()
            if scheduledAutoEnds[activityID] != nil {
                // Keep the original deadline, but re-enqueue completion content if a
                // later refresh (such as a stale update) replaced it.
                if !completionStateQueued.contains(activityID) {
                    enqueue(activityID: activityID, state: completionState)
                    completionStateQueued.insert(activityID)
                }
                break
            }
            let delay = max(0, dismissAt.timeIntervalSince(now))
            let generation = nextAutoEndGeneration(for: activityID)
            enqueue(activityID: activityID, state: completionState)
            completionStateQueued.insert(activityID)
            scheduledAutoEnds[activityID] = Task { [weak self, clock] in
                do {
                    try Task.checkCancellation()
                    try await clock.sleep(for: .seconds(delay))
                    try Task.checkCancellation()
                    guard let self, await self.isCurrentAutoEnd(activityID: activityID, generation: generation) else {
                        await self?.finishAutoEnd(activityID: activityID, generation: generation)
                        return
                    }
                    await onEnd(activityID)
                } catch {
                    // Cancelled or clock threw; clean up below.
                }
                await self?.finishAutoEnd(activityID: activityID, generation: generation)
            }
        }
        return decision
    }

    public func cancelAutoEnd(activityID: String) {
        autoEndGenerations[activityID, default: 0] &+= 1
        scheduledAutoEnds.removeValue(forKey: activityID)?.cancel()
        completionStateQueued.remove(activityID)
    }

    func hasScheduledAutoEnd(activityID: String) -> Bool {
        scheduledAutoEnds[activityID] != nil
    }

    private func nextAutoEndGeneration(for activityID: String) -> UInt64 {
        let next = autoEndGenerations[activityID, default: 0] &+ 1
        autoEndGenerations[activityID] = next
        return next
    }

    private func isCurrentAutoEnd(activityID: String, generation: UInt64) -> Bool {
        autoEndGenerations[activityID] == generation
    }

    private func finishAutoEnd(activityID: String, generation: UInt64) {
        guard autoEndGenerations[activityID] == generation else { return }
        scheduledAutoEnds.removeValue(forKey: activityID)
        completionStateQueued.remove(activityID)
    }

    private func enqueue(activityID: String, state: TripAttributes.ContentState) {
        mailbox.enqueue(activityID: activityID, state: state)
        Task { await drain(activityID: activityID) }
    }

    private func drain(activityID: String) async {
        guard !draining.contains(activityID) else { return }
        draining.insert(activityID)
        defer { draining.remove(activityID) }

        while let state = mailbox.take(activityID: activityID) {
            if pendingPromotions.remove(activityID) != nil {
                await applyPromotion(activityID, state)
            } else {
                await applyState(activityID, state)
            }
        }
    }

    /// Promotes the activity through ActivityKit on the serial per-activity drain.
    nonisolated private static func promoteActivity(
        activityID: String,
        state: TripAttributes.ContentState
    ) async {
        await Activity<TripAttributes>.promoteToDynamicIsland(activityID: activityID, state: state)
    }

    /// Ends the matching Live Activity immediately when auto-end dismissal fires.
    nonisolated public static func endActivity(activityID: String) async {
        guard let activity = Activity<TripAttributes>.activities.first(where: { $0.id == activityID }) else {
            return
        }
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    /// Re-fetches the activity by ID, preserves its current relevance score, and
    /// applies `state`.
    nonisolated private static func applyToActivity(
        activityID: String,
        state: TripAttributes.ContentState
    ) async {
        guard let activity = Activity<TripAttributes>.activities.first(where: { $0.id == activityID }) else {
            Logger.info("Live Activity \(activityID) is no longer running; skipping coalesced update.")
            return
        }

        let existing = activity.content
        // `staleDate` stays nil here on purpose: unlike the score-only
        // promote/demote touches (which must carry the push-set marker
        // through), this installs fresh local content. Carrying a possibly
        // past stale date forward could mark it stale on arrival; the next
        // push re-arms it.
        await activity.update(
            TripLiveActivityRelevance.contentPreservingRelevance(
                state: state,
                staleDate: nil,
                existing: existing
            )
        )
        Logger.info(
            "Updated Live Activity \(activityID) stop=\(activity.attributes.staticData.stopID) route=\(activity.attributes.staticData.routeShortName) relevanceScore=\(existing.relevanceScore)"
        )
    }
}

/// Pending content state keyed by Live Activity ID.
public struct LiveActivityUpdateMailbox: Sendable {
    public private(set) var pending: [String: TripAttributes.ContentState] = [:]

    public init() {}

    public mutating func enqueue(activityID: String, state: TripAttributes.ContentState) {
        pending[activityID] = state
    }

    public mutating func take(activityID: String) -> TripAttributes.ContentState? {
        pending.removeValue(forKey: activityID)
    }
}

#endif // os(iOS)
