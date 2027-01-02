//
//  StopPageListBuilder.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// The list-shape abstraction over `ArrivalDeparture` that the Stop page's
/// pure transforms operate on; production code passes `ArrivalDeparture`,
/// tests pass lightweight stubs (the real type only decodes from JSON).
protocol DepartureListEntry {
    var id: String { get }
    var routeID: RouteID { get }
    var tripHeadsign: String? { get }
    var arrivalDepartureMinutes: Int { get }
    var temporalState: TemporalState { get }
}

extension ArrivalDeparture: DepartureListEntry {}

/// Pure transforms shared by both Stop page list modes. Both modes are
/// projections of the same filtered departure list (spec §3); callers apply
/// `filter(preferences:)` for hidden routes before calling in.
enum StopPageListBuilder {

    // MARK: - Chronological

    struct ChronologicalPartition<D: DepartureListEntry> {
        /// Already departed. Rendered dimmed, no strikethrough (§4.2).
        let past: [D]
        /// Upcoming, but arriving sooner than the user can walk to the stop.
        /// Rendered dimmed + struck-through (§4.2).
        let missed: [D]
        /// Catchable on foot: `arrivalDepartureMinutes >= walkMinutes` (§4.5).
        let reachable: [D]

        /// Every departure has left, so the list is blank while the past ones
        /// are collapsed. False when there are no departures at all.
        var isAllPast: Bool { !past.isEmpty && missed.isEmpty && reachable.isEmpty }
    }

    static func chronologicalPartition<D: DepartureListEntry>(_ departures: [D], walkMinutes: Int?) -> ChronologicalPartition<D> {
        let sorted = departures.sorted { $0.arrivalDepartureMinutes < $1.arrivalDepartureMinutes }
        let past = sorted.filter { $0.temporalState == .past }
        let upcoming = sorted.filter { $0.temporalState != .past }

        guard let walkMinutes else {
            return ChronologicalPartition(past: past, missed: [], reachable: upcoming)
        }

        let missed = upcoming.filter { WalkTimeInfo.isMissed(minutesAway: $0.arrivalDepartureMinutes, walkMinutes: walkMinutes) }
        let reachable = upcoming.filter { !WalkTimeInfo.isMissed(minutesAway: $0.arrivalDepartureMinutes, walkMinutes: walkMinutes) }
        return ChronologicalPartition(past: past, missed: missed, reachable: reachable)
    }

    // MARK: - Grouped ("By route")

    struct RouteGroup<D: DepartureListEntry> {
        let routeID: RouteID
        /// Every departure in the group shares this headsign, so the card
        /// header's destination is true for all of its chips and rows.
        let headsign: String?
        /// Stable card identity: one route can have a card per destination.
        var id: String { StopPageListBuilder.groupID(routeID: routeID, headsign: headsign) }
        /// Time-sorted; never empty. `[0]` is the card-header "next" departure.
        let departures: [D]

        var next: D { departures[0] }
        var upcoming: [D] { Array(departures.dropFirst()) }
        /// The small status-tinted pills
        var chips: [D] { Array(departures.dropFirst().prefix(3)) }
    }

    /// Groups by route and headsign, preserving first-appearance order after
    /// the time sort, so groups rank by their soonest departure (§4.9). A route
    /// whose trips alternate destinations gets one card per destination, so a
    /// card never shows its next trip's headsign over trips going elsewhere.
    /// Past departures are excluded — grouped mode has no past block.
    static func routeGroups<D: DepartureListEntry>(_ departures: [D]) -> [RouteGroup<D>] {
        let sorted = departures
            .filter { $0.temporalState != .past }
            .sorted { $0.arrivalDepartureMinutes < $1.arrivalDepartureMinutes }

        var order: [String] = []
        var buckets: [String: [D]] = [:]
        for departure in sorted {
            let id = groupID(routeID: departure.routeID, headsign: departure.tripHeadsign)
            if buckets[id] == nil { order.append(id) }
            buckets[id, default: []].append(departure)
        }
        return order.map { id in
            let departures = buckets[id]!
            return RouteGroup(routeID: departures[0].routeID, headsign: departures[0].tripHeadsign, departures: departures)
        }
    }

    /// Unit separator keeps a route ID and headsign from running together.
    static func groupID(routeID: RouteID, headsign: String?) -> String {
        "\(routeID)\u{1F}\(headsign ?? "")"
    }
}
