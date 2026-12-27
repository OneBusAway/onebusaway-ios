//
//  ArrivalDeparture+Deduplication.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

// MARK: - Terminal Duplicate Filtering

/// A composite key grouping candidate entries for the same trip run at the same
/// stop. Includes `serviceDate` alongside `(tripID, stopID, routeID)` (matching
/// `ArrivalDeparture.id`) so a delayed previous-day run and today's run of the
/// same trip are not collapsed together. Entries sharing a `VisitIdentity` become
/// candidate slots; matching uses each slot's non-zero sequence and terminal-entry
/// state, so loop routes that visit a stop at multiple sequences keep each visit.
private struct VisitIdentity: Hashable {
    let tripID: TripIdentifier
    let stopID: StopID
    let routeID: RouteID
    let serviceDate: Date
    let frequencyVehicleID: String?
}

/// One distinct visit at a stop while `filteringTerminalDuplicates()` runs.
/// `entry` is the row shown to riders, which a terminal departure can replace;
/// `nonZeroSequence` stays the visit's own sequence and `hasTerminalEntry`
/// says the slot already holds the sequence-0 entry, so the slot never matches
/// a different loop pass.
private struct VisitSlot {
    var entry: ArrivalDeparture
    var nonZeroSequence: Int?
    var hasTerminalEntry: Bool
}

extension Sequence where Element == ArrivalDeparture {

    /// Drops entries whose best available arrival/departure time is before
    /// `ArrivalDeparture.earliestPlausibleDate` — typically Unix epoch sentinels
    /// with no usable predicted time. Without this filter such entries sort to the
    /// top of departure lists as millions of minutes early.
    public func filteringImplausibleDates() -> [ArrivalDeparture] {
        filter(\.hasPlausibleArrivalDepartureDate)
    }

    /// Collapses entries that describe the same arrival/departure — identical `id`
    /// (stop, trip, route, service date, stop sequence, arrival/departure status,
    /// and the vehicle for a frequency-based run) —
    /// into a single entry, keeping the most recently updated report.
    ///
    /// Real-time feeds occasionally assign two vehicles to one trip (e.g. an AVL ghost
    /// alongside the actual coach), and the server then emits one entry per vehicle for
    /// the same trip visit. For frequency-based service, distinct vehicles can be
    /// distinct runs of one trip template. Riders should see one row per visit, and duplicate
    /// `id`s also break identity-keyed UI downstream (SwiftUI `ForEach`, alarm indexes),
    /// so this runs at ingestion when `StopArrivals` is decoded.
    ///
    /// Unlike `filteringTerminalDuplicates()`, entries that differ in stop sequence or
    /// arrival/departure status are never merged, so loop-route double visits and
    /// terminal arrival/departure pairs pass through untouched.
    ///
    /// - Returns: A filtered array preserving the original order, with each duplicate's
    ///   first-occurrence position retained.
    public func filteringDuplicateVehicleReports() -> [ArrivalDeparture] {
        var seen = [String: Int]()
        var result: [ArrivalDeparture] = []

        for arrDep in self {
            if let existingIndex = seen[arrDep.id] {
                if arrDep.lastUpdated > result[existingIndex].lastUpdated {
                    result[existingIndex] = arrDep
                }
            } else {
                seen[arrDep.id] = result.count
                result.append(arrDep)
            }
        }

        return result
    }

    /// Filters out visually duplicate arrival/departure entries that occur at terminal or loop stops.
    ///
    /// At terminal stops, the OBA API returns two separate `ArrivalDeparture` objects for the
    /// same vehicle on the same trip at the same stop: one for the arrival (drop-off, `stopSequence > 0`)
    /// and one for the departure (pick-up, `stopSequence == 0`). These have different internal IDs
    /// (the `id` property includes `arrivalDepartureStatus`) but display nearly identically to the
    /// user, causing confusing duplicate rows.
    ///
    /// This method groups entries by trip, stop, route, service date and, for frequency
    /// service, the vehicle ID. It keeps a slot per
    /// distinct visit. A slot remembers the non-zero sequence it started with and whether
    /// it already holds a terminal (`stopSequence == 0`) entry, so duplicate reports for
    /// one visit merge while different non-zero sequences stay separate. A slot pairs
    /// with at most one terminal entry and never absorbs a second loop pass. When merging,
    /// the entry kept is decided by:
    /// 1. Prefer entries with real-time data (`predicted == true`) over scheduled-only entries.
    /// 2. If both or neither have real-time data, prefer the **departure** (pick-up), since that's
    ///    the more actionable information for a rider waiting at the stop.
    ///
    /// - Important: This does **not** merge entries that differ by `tripID`, `stopID`, or `routeID`.
    ///   Two entries for different trips, or for the same trip at different stops, are always preserved.
    ///
    /// - Returns: A filtered array with terminal duplicates removed, preserving the original order.
    public func filteringTerminalDuplicates() -> [ArrivalDeparture] {
        var seen = [VisitIdentity: [Int]]()
        var slots: [VisitSlot] = []

        for arrDep in self {
            let identity = VisitIdentity(
                tripID: arrDep.tripID,
                stopID: arrDep.stopID,
                routeID: arrDep.routeID,
                serviceDate: arrDep.serviceDate,
                frequencyVehicleID: arrDep.frequencyVehicleID
            )

            let candidates = seen[identity] ?? []
            if let existingIndex = candidateIndex(for: arrDep, in: candidates, slots: slots) {
                // A duplicate exists for the same vehicle visit at this stop.
                // Decide which entry provides more useful information to the rider.
                var slot = slots[existingIndex]
                if shouldReplace(existing: slot.entry, with: arrDep) {
                    slot.entry = arrDep
                }
                if arrDep.stopSequence == 0 {
                    slot.hasTerminalEntry = true
                } else if slot.nonZeroSequence == nil {
                    slot.nonZeroSequence = arrDep.stopSequence
                }
                slots[existingIndex] = slot
            } else {
                seen[identity, default: []].append(slots.count)
                slots.append(VisitSlot(
                    entry: arrDep,
                    nonZeroSequence: arrDep.stopSequence == 0 ? nil : arrDep.stopSequence,
                    hasTerminalEntry: arrDep.stopSequence == 0
                ))
            }
        }

        return slots.map(\.entry)
    }

    /// Finds the slot an entry belongs to. A non-zero stop sequence names one
    /// loop visit: it matches a slot created from that same sequence, or a
    /// terminal-only slot waiting for its partner. A sequence-0 entry merges
    /// into the slot that already holds a terminal entry, or pairs with the
    /// first arrival still waiting for one. A paired slot keeps its own
    /// non-zero sequence, so it never matches a different loop pass.
    private func candidateIndex(
        for arrDep: ArrivalDeparture,
        in candidates: [Int],
        slots: [VisitSlot]
    ) -> Int? {
        if arrDep.stopSequence == 0 {
            return candidates.first { slots[$0].hasTerminalEntry }
                ?? candidates.first { slots[$0].nonZeroSequence != nil }
        }

        if let exact = candidates.first(where: { slots[$0].nonZeroSequence == arrDep.stopSequence }) {
            return exact
        }

        return candidates.first { slots[$0].hasTerminalEntry && slots[$0].nonZeroSequence == nil }
    }

    /// Determines whether `candidate` should replace `existing` when both represent
    /// the same vehicle visit at a terminal stop.
    ///
    /// Preference order:
    /// 1. Real-time data wins over scheduled-only.
    /// 2. If tied on real-time availability, departure wins over arrival.
    private func shouldReplace(existing: ArrivalDeparture, with candidate: ArrivalDeparture) -> Bool {
        // Prefer real-time data over scheduled-only.
        if !existing.predicted && candidate.predicted {
            return true
        }

        if existing.predicted && !candidate.predicted {
            return false
        }

        // Both have the same real-time status. Prefer the departure
        // (stopSequence == 0 → departing) since riders care about when
        // the vehicle leaves, not when it arrived.
        if existing.arrivalDepartureStatus == .arriving && candidate.arrivalDepartureStatus == .departing {
            return true
        }

        // Otherwise keep the existing entry (first-in wins).
        return false
    }
}
