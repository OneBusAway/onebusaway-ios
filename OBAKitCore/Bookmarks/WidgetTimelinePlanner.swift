//
//  WidgetTimelinePlanner.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Decides *when* a departures widget shows a new entry and *when* it asks
/// WidgetKit for fresh data. Pure date arithmetic: no WidgetKit, no network.
///
/// The two are different things, and conflating them is expensive. WidgetKit
/// budgets a widget 40–70 reloads a **day**. A reload keyed to the next
/// departure asks for one every few minutes on a frequent route and is
/// throttled within the hour. So: reload on a slow, fixed cadence, and have
/// each reload emit an entry at every departure boundary it already knows
/// about. The display advances as buses leave, at no cost to the budget.
public struct WidgetTimelinePlanner: Sendable {
    public struct Plan: Equatable, Sendable {
        /// When each timeline entry takes effect. Always starts with `now`.
        /// An entry dated `d` shows only departures strictly after `d` — see
        /// `departures(_:visibleAt:)`.
        /// Departure boundaries are placed first (deferred to
        /// `minimumEntrySpacing` when closer, so a departed bus clears promptly);
        /// relevance threshold entries (15 and 5 minutes before a departure) are
        /// then added only where they fit at least `minimumEntrySpacing` from
        /// neighboring entries without delaying any departure boundary, all
        /// capped at `maximumEntries` before `reloadDate`.
        public let entryDates: [Date]

        /// When to ask WidgetKit for a reload (`.after(reloadDate)`).
        public let reloadDate: Date

        /// An empty widget entry needs to drop its time claim at the end of
        /// verified coverage even if the next network reload is later.
        public func entryDates(includingDepartureWindowExpiry expiry: Date?) -> [Date] {
            guard let expiry, let first = entryDates.first,
                  first < expiry, expiry <= reloadDate,
                  !entryDates.contains(expiry) else { return entryDates }
            return (entryDates + [expiry]).sorted()
        }
    }

    public struct Relevance: Equatable, Sendable {
        /// Smart Stack priority score (`0` = irrelevant, up to `100` = imminent departure).
        public let score: Float

        /// How long from the timeline entry date this relevance remains valid (`0` when `score == 0`).
        public let duration: TimeInterval

        public init(score: Float, duration: TimeInterval) {
            self.score = score
            self.duration = duration
        }
    }

    /// Maximum lead time before departure that yields non-zero Smart Stack relevance (30 minutes).
    static let relevanceHorizon: TimeInterval = 30 * 60
    /// Lead-time threshold marking high Smart Stack relevance (15 minutes).
    static let highRelevanceWindow: TimeInterval = 15 * 60
    /// Lead-time threshold marking imminent Smart Stack relevance (5 minutes).
    static let imminentRelevanceWindow: TimeInterval = 5 * 60

    private static let relevanceEntryLeadTimes: [TimeInterval] = [
        highRelevanceWindow,
        imminentRelevanceWindow
    ]

    /// 30 min × 18 waking hours = 36 reloads a day, under the 40–70 budget
    /// with room left for reloads the app triggers itself.
    static let reloadIntervalWithDepartures: TimeInterval = 30 * 60

    /// Nothing is coming in the fetched window, so look again less often.
    static let reloadIntervalWithoutDepartures: TimeInterval = 60 * 60

    public static let requestedDepartureWindowMinutes: UInt = 90
    public static let noDeparturesMessageWindowMinutes = 60

    /// A 90-minute request can establish an empty next hour for 30 minutes.
    public static func departureWindowExpiry(requestedAt: Date) -> Date {
        let coveredMinutes = Int(requestedDepartureWindowMinutes) - noDeparturesMessageWindowMinutes
        return requestedAt.addingTimeInterval(TimeInterval(coveredMinutes * 60))
    }

    private let minimumEntrySpacing: TimeInterval
    private let maximumEntries: Int

    /// - Parameter minimumEntrySpacing: Apple recommends entries "at least
    ///   about 5 minutes apart". A multi-bookmark widget has dense boundaries
    ///   and keeps the default; pass 0 for one entry per departure.
    public init(minimumEntrySpacing: TimeInterval = 5 * 60, maximumEntries: Int = 12) {
        self.minimumEntrySpacing = max(0, minimumEntrySpacing)
        self.maximumEntries = max(1, maximumEntries)
    }

    /// Computes timeline entry dates and the reload date.
    /// Works purely on absolute instants (`Date` / `TimeInterval`), independent of timezones or calendars.
    public func plan(departureDates: [Date], now: Date) -> Plan {
        let upcoming = Set(departureDates.filter { $0 > now }).sorted()

        let interval = upcoming.isEmpty ? Self.reloadIntervalWithoutDepartures : Self.reloadIntervalWithDepartures
        let reloadDate = now.addingTimeInterval(interval)

        // 1. Place departure boundaries first so relevance thresholds never delay
        // removing a departed bus.
        var entryDates = [now]
        for departure in upcoming {
            guard entryDates.count < maximumEntries, let last = entryDates.last else { break }

            // An entry at or after this boundary already passes it.
            guard departure > last else { continue }

            // Too soon after the last entry: defer to the spacing rather than
            // drop the boundary, so a bus that has left lingers for at most
            // `minimumEntrySpacing` — not until some later departure happens
            // to clear the threshold.
            let entry = max(departure, last.addingTimeInterval(minimumEntrySpacing))
            guard entry < reloadDate else { break }
            entryDates.append(entry)
        }

        // 2. Insert relevance threshold entries only where they fit at least
        // `minimumEntrySpacing` from neighboring entries without shifting any departure.
        var thresholds = Set<Date>()
        for (index, departure) in upcoming.enumerated() {
            let previousDeparture = index > 0 ? upcoming[index - 1] : nil
            for leadTime in Self.relevanceEntryLeadTimes {
                let threshold = departure.addingTimeInterval(-leadTime)
                guard threshold > now, threshold < reloadDate else { continue }
                if let previousDeparture, previousDeparture > threshold { continue }
                thresholds.insert(threshold)
            }
        }

        for threshold in thresholds.sorted() {
            guard entryDates.count < maximumEntries else { break }
            if entryDates.contains(threshold) { continue }

            guard let insertionIndex = entryDates.firstIndex(where: { $0 > threshold }) else {
                guard let last = entryDates.last else { continue }
                let entry = max(threshold, last.addingTimeInterval(minimumEntrySpacing))
                guard entry < reloadDate else { continue }
                entryDates.append(entry)
                continue
            }

            let left = entryDates[insertionIndex - 1]
            let right = entryDates[insertionIndex]
            let entry = max(threshold, left.addingTimeInterval(minimumEntrySpacing))
            guard entry < reloadDate, right.timeIntervalSince(entry) >= minimumEntrySpacing else { continue }
            entryDates.insert(entry, at: insertionIndex)
        }

        return Plan(entryDates: entryDates, reloadDate: reloadDate)
    }
}

extension WidgetTimelinePlanner {
    /// The departures a timeline entry dated `entryDate` should show: those
    /// strictly after it.
    ///
    /// Strictly, because an undeferred entry is dated exactly at a departure —
    /// that entry exists to take that bus off the screen. `>=` would keep it
    /// there until the next boundary, which on a sparse route is the whole
    /// reload interval. Departures at or before `entryDate` are considered
    /// expired for this timeline entry.
    public static func departures(_ departures: [ArrivalDeparture], visibleAt entryDate: Date) -> [ArrivalDeparture] {
        departures.filter { $0.arrivalDepartureDate > entryDate }
    }

    /// Returns the departure dates across bookmarks that contribute to timeline planning
    /// after `now`.
    ///
    /// Per bookmark, `WidgetRowView` displays saved/live `departures` exclusively while
    /// any remain upcoming, falling back to `scheduledDepartures` only once the last
    /// saved arrival has passed.
    public static func plannedDepartureDates(
        departures: [UUID: [ArrivalDeparture]],
        scheduledDepartures: [UUID: [ScheduledDeparture]],
        after now: Date
    ) -> [Date] {
        let bookmarkIDs = Set(departures.keys).union(scheduledDepartures.keys)
        var result: [Date] = []

        for bookmarkID in bookmarkIDs {
            let liveOrSaved = (departures[bookmarkID] ?? [])
                .map(\.arrivalDepartureDate)
                .filter { $0 > now }
            let cutoff = liveOrSaved.max()

            result.append(contentsOf: liveOrSaved)

            let timetable = (scheduledDepartures[bookmarkID] ?? [])
                .map(\.date)
                .filter { date in
                    guard date > now else { return false }
                    if let cutoff {
                        return date > cutoff
                    }
                    return true
                }
            result.append(contentsOf: timetable)
        }

        return result
    }

    /// Computes Smart Stack relevance for an entry at `entryDate` from the departures
    /// actually visible across bookmarks.
    ///
    /// Per bookmark, `scheduledDepartures` are ignored while `departures` has at least
    /// one arrival strictly after `entryDate` (matching `WidgetRowView`).
    public static func relevance(
        departures: [UUID: [ArrivalDeparture]],
        scheduledDepartures: [UUID: [ScheduledDeparture]],
        at entryDate: Date
    ) -> Relevance {
        let bookmarkIDs = Set(departures.keys).union(scheduledDepartures.keys)
        var visibleDates: [Date] = []

        for bookmarkID in bookmarkIDs {
            let liveOrSaved = Self.departures(departures[bookmarkID] ?? [], visibleAt: entryDate)
                .map(\.arrivalDepartureDate)
            if !liveOrSaved.isEmpty {
                visibleDates.append(contentsOf: liveOrSaved)
            } else {
                let timetable = (scheduledDepartures[bookmarkID] ?? [])
                    .map(\.date)
                    .filter { $0 > entryDate }
                visibleDates.append(contentsOf: timetable)
            }
        }

        return relevance(departureDates: visibleDates, at: entryDate)
    }

    /// Computes Smart Stack relevance for an entry at `entryDate` from the nearest upcoming departure.
    ///
    /// Past/expired (`<= entryDate`) or distant (`> 30 min`) departures yield `0`.
    /// Within 30 minutes, the score increases monotonically toward `100` as arrival approaches:
    /// `(0, 40)` from `30` down to `15` min, `[40, 80)` from `15` down to `5` min, and
    /// `[80, 100)` inside `5` min.
    public static func relevance(departureDates: [Date], at entryDate: Date) -> Relevance {
        guard let nextDeparture = departureDates.filter({ $0 > entryDate }).min() else {
            return Relevance(score: 0, duration: 0)
        }
        return relevance(leadTime: nextDeparture.timeIntervalSince(entryDate))
    }

    /// Computes Smart Stack relevance directly from seconds remaining until the next departure.
    public static func relevance(leadTime: TimeInterval) -> Relevance {
        guard leadTime > 0, leadTime <= relevanceHorizon else {
            return Relevance(score: 0, duration: 0)
        }

        let score: Double
        if leadTime <= imminentRelevanceWindow {
            score = 80 + 20 * (1 - leadTime / imminentRelevanceWindow)
        } else if leadTime <= highRelevanceWindow {
            score = 40 + 40 * (1 - (leadTime - imminentRelevanceWindow) / (highRelevanceWindow - imminentRelevanceWindow))
        } else {
            score = 40 * (1 - (leadTime - highRelevanceWindow) / (relevanceHorizon - highRelevanceWindow))
        }

        return Relevance(
            score: Float(max(0, min(100, score))),
            duration: min(leadTime, reloadIntervalWithDepartures)
        )
    }
}
