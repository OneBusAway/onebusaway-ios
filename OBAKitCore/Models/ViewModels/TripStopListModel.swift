//
//  TripStopListModel.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import CoreLocation
import Foundation

/// Abstraction over `TripStopTime` so this logic is testable with stubs — the
/// real type only decodes from JSON. Mirrors `ApproachTimelineStop`, which does
/// the same for the stop page's 5-stop window.
protocol TripStopListEntry {
    var stopID: StopID { get }
    var stopName: String { get }
    var scheduledArrival: Date? { get }
    /// Stop distance in the server's measure of the trip.
    var distanceAlongTrip: Double? { get }
    /// Where to draw this stop's dot. Optional so a feed that omits a stop's
    /// location costs one marker rather than the whole trip.
    var stopCoordinate: CLLocationCoordinate2D? { get }
}

extension TripStopListEntry {
    var distanceAlongTrip: Double? { nil }
}

/// Every stop on a trip, each tagged with what the timeline needs to draw it.
///
/// This is the whole-trip counterpart to `ApproachSlice`. That type answers "what
/// are the few stops leading up to mine", which is a stop-page question; this one
/// answers "what does this entire trip look like, and where is the bus on it",
/// which is the trip page's. They deliberately stay separate: `ApproachSlice`
/// windows the trip down to a few stops, where this keeps every stop and only
/// folds runs of them behind rows the rider can expand (see `groups`).
public struct TripStopListModel: Sendable {

    public struct Row: Identifiable, Sendable {
        /// Position-qualified rather than the bare stop ID: a loop route visits
        /// the same stop more than once, and `ForEach` collapses rows that share
        /// an id.
        public let id: String
        /// The stop itself. Carried rather than parsed back out of `id`: that
        /// string is a rendering identity, and reversing it to recover data it
        /// happens to embed is the kind of coupling that breaks silently the
        /// first time the identity format changes.
        public let stopID: StopID
        public let name: String
        public let coordinate: CLLocationCoordinate2D?
        /// Optional because `TripStopTime.arrivalDate` is, once it crosses the
        /// module boundary. A row with no time renders without one.
        public let date: Date?
        /// Strictly behind the vehicle. The vehicle's own stop is not passed —
        /// it renders active, matching `ApproachTimelineView`.
        public let isPassed: Bool
        public let isVehicleHere: Bool
        public let isUserStop: Bool
        /// Where the rider got on, when a shared link named where they step off.
        /// When set, this row carries the boarding stop marker and `isUserStop`
        /// marks the destination. See `RiderStops.boardingMarkerIndex`.
        public let isBoardingStop: Bool
        /// Whether this stop is outside the shared ride (before boarding or after
        /// stepping off). Faded like a passed stop. See `RiderStops.rideIndices`.
        public let isOutsideRide: Bool
        /// The end of the line. Carries the terminal marker on the map and the
        /// end cap on the list's connector.
        public let isTerminal: Bool
        /// Optional predicted arrival/departure time when real-time data is available.
        public let predictedDate: Date?
        /// Optional inbound transfer context when this stop is a transfer connection.
        public let transferContext: TransferContext?

        /// Feasibility of transferring at this stop when both `transferContext` and a departure time are known.
        /// Prefers real-time predicted time when available, falling back to scheduled `date`.
        public var transferFeasibility: TransferContext.Feasibility? {
            guard let transferContext, let targetDate = predictedDate ?? date else { return nil }
            return transferContext.feasibility(for: targetDate)
        }

        init(
            id: String,
            stopID: StopID,
            name: String,
            coordinate: CLLocationCoordinate2D?,
            date: Date?,
            predictedDate: Date? = nil,
            isPassed: Bool,
            isVehicleHere: Bool,
            isUserStop: Bool,
            isBoardingStop: Bool = false,
            isOutsideRide: Bool = false,
            isTerminal: Bool,
            transferContext: TransferContext? = nil
        ) {
            self.id = id
            self.stopID = stopID
            self.name = name
            self.coordinate = coordinate
            self.date = date
            self.predictedDate = predictedDate
            self.isPassed = isPassed
            self.isVehicleHere = isVehicleHere
            self.isUserStop = isUserStop
            self.isBoardingStop = isBoardingStop
            self.isOutsideRide = isOutsideRide
            self.isTerminal = isTerminal
            self.transferContext = transferContext
        }
    }

    public let rows: [Row]
    /// Where the vehicle is, or `nil` on a trip with no live position — in which
    /// case no stop is passed, because nothing is known to have happened yet.
    public let vehicleIndex: Int?
    /// The row marked as the rider's stop, if any.
    let userIndex: Int?
    /// The row marked as the boarding stop on a shared trip, if any.
    let boardingIndex: Int?

    init(
        rows: [Row],
        vehicleIndex: Int?,
        userIndex: Int?,
        boardingIndex: Int? = nil
    ) {
        self.rows = rows
        self.vehicleIndex = vehicleIndex
        self.userIndex = userIndex
        self.boardingIndex = boardingIndex ?? rows.firstIndex { $0.isBoardingStop }
    }

    /// The stop list the trip page shows for `convertible`. Its list and its
    /// map's dots are both built from this, so they can't disagree about which
    /// stop is the rider's on a shared trip.
    public static func make(
        convertible: TripConvertible,
        details: TripDetails?,
        sharedDestinationStopID: StopID? = nil,
        transferContext: TransferContext? = nil
    ) -> TripStopListModel {
        let departure = convertible.arrivalDeparture
        let tripStatus = convertible.tripStatus
        let deviationStatus = details?.status ?? tripStatus
        let predictedUserStopDate: Date? = {
            guard let departure, departure.predicted else { return nil }
            return departure.arrivalDepartureDate
        }()
        // Never attach an inbound transfer context to the inbound trip itself.
        let connectingTransferContext = transferContext?.forConnectingTrip(convertible.tripID)
        return make(
            stopTimes: details?.stopTimes ?? [],
            userStopID: departure?.stopID,
            userStopSequence: departure?.stopSequence,
            closestStopID: tripStatus?.closestStopID,
            vehicleDistance: tripStatus?.activeTripID == convertible.tripID ? tripStatus?.distanceAlongTrip : nil,
            sharedDestinationStopID: sharedDestinationStopID,
            transferContext: connectingTransferContext,
            scheduleDeviation: (deviationStatus?.isRealTime == true) ? deviationStatus?.scheduleDeviation : nil,
            predictedUserStopDate: predictedUserStopDate
        )
    }

    static func make<S: TripStopListEntry>(
        stopTimes: [S],
        userStopID: StopID?,
        userStopSequence: Int?,
        closestStopID: StopID?,
        vehicleDistance: Double? = nil,
        sharedDestinationStopID: StopID? = nil,
        transferContext: TransferContext? = nil,
        scheduleDeviation: TimeInterval? = nil,
        predictedUserStopDate: Date? = nil
    ) -> TripStopListModel {
        let riderStops: RiderStops? = userStopID.map {
            Self.riderStops(
                in: stopTimes,
                userStopID: $0,
                userStopSequence: userStopSequence,
                sharedDestinationStopID: sharedDestinationStopID
            )
        }

        let userIndex: Int?
        let boardingIndex: Int?

        if let riderStops {
            userIndex = riderStops.userStopIndex
            boardingIndex = riderStops.boardingMarkerIndex
        } else if let sharedDestinationStopID {
            userIndex = destinationStopIndex(in: stopTimes, destinationStopID: sharedDestinationStopID, boardingIndex: nil)
            boardingIndex = nil
        } else {
            userIndex = nil
            boardingIndex = nil
        }

        let rideIndices = riderStops?.rideIndices
        // Anchored on where the rider boards even when the marker has moved to a
        // shared destination. The trip arrives as the boarding stop's
        // `ArrivalDeparture`, so that is the one stop the shared trip's own data
        // is about.
        let vehicleIndex = vehicleIndex(
            in: stopTimes,
            closestStopID: closestStopID,
            vehicleDistance: vehicleDistance,
            userIndex: riderStops?.boardingIndex ?? userIndex
        )
        let transferIndex = riderStops?.boardingIndex ?? userIndex

        let rows = stopTimes.enumerated().map { index, stopTime in
            let scheduledDate = stopTime.scheduledArrival
            let isTransferStop = index == transferIndex
            let predictedDate: Date?
            if isTransferStop, let predictedUserStopDate {
                predictedDate = predictedUserStopDate
            } else if let scheduleDeviation, let scheduledDate {
                predictedDate = scheduledDate.addingTimeInterval(scheduleDeviation)
            } else {
                predictedDate = nil
            }

            return Row(
                id: "\(index)-\(stopTime.stopID)",
                stopID: stopTime.stopID,
                name: stopTime.stopName,
                coordinate: stopTime.stopCoordinate,
                date: scheduledDate,
                predictedDate: predictedDate,
                isPassed: vehicleIndex.map { index < $0 } ?? false,
                isVehicleHere: index == vehicleIndex,
                isUserStop: index == userIndex,
                isBoardingStop: index == boardingIndex,
                isOutsideRide: rideIndices.map { !$0.contains(index) } ?? false,
                isTerminal: index == stopTimes.count - 1,
                transferContext: isTransferStop ? transferContext : nil
            )
        }

        return TripStopListModel(
            rows: rows,
            vehicleIndex: vehicleIndex,
            userIndex: userIndex,
            boardingIndex: boardingIndex
        )
    }

    /// The rider's rows on a trip. One resolution feeds the stop list and the
    /// trip's other readers, so none of them can disagree about which row is
    /// "your stop".
    public struct RiderStops: Sendable {
        /// Where the rider boards: the row the trip's own `ArrivalDeparture` is
        /// for, so its `arrivalDepartureMinutes` count down to this row.
        let boardingIndex: Int?
        /// Where a shared trip link says the rider steps off. `nil` when the
        /// link named no destination, or the trip never reaches it after
        /// boarding.
        public let destinationIndex: Int?

        /// The row that carries the rider's-stop marker. On a shared trip that
        /// is the destination: the recipient is being shown someone else's
        /// journey, and its end is what the marker has always claimed to point
        /// at. With no destination to mark, the boarding stop stays the rider's
        /// stop, exactly as on a trip that was never shared. See #449.
        var userStopIndex: Int? { destinationIndex ?? boardingIndex }

        /// The row that carries the boarding marker: the boarding stop, only once
        /// the rider's-stop marker has moved off it to a destination. `nil`
        /// otherwise — on a trip that was never shared the boarding stop already
        /// carries the rider's-stop marker, and a second badge on the same row
        /// would say two things about one stop.
        var boardingMarkerIndex: Int? { destinationIndex == nil ? nil : boardingIndex }

        /// The rows of a shared trip's ride, boarding through destination. The
        /// list fades every row outside them. See #449.
        ///
        /// `nil` unless both ends are known: with no exit there is no "after the
        /// ride", so a trip that was never shared fades nothing. The ordering
        /// check keeps a hand-built value from forming an invalid range, which
        /// traps; `riderStops` always finds the destination after boarding.
        var rideIndices: ClosedRange<Int>? {
            guard let boardingIndex, let destinationIndex, boardingIndex < destinationIndex else { return nil }
            return boardingIndex...destinationIndex
        }
    }

    /// Resolves the rider's rows from the trip's `ArrivalDeparture`.
    /// `sharedDestinationStopID` is set when the trip was opened from a shared
    /// link that named where the sharer steps off. See #449.
    public static func riderStops(
        in stopTimes: [TripStopTime],
        arrivalDeparture: ArrivalDeparture?,
        sharedDestinationStopID: StopID?
    ) -> RiderStops {
        guard let arrivalDeparture else {
            return RiderStops(boardingIndex: nil, destinationIndex: nil)
        }
        return riderStops(
            in: stopTimes,
            userStopID: arrivalDeparture.stopID,
            userStopSequence: arrivalDeparture.stopSequence,
            sharedDestinationStopID: sharedDestinationStopID
        )
    }

    /// `riderStops(in:arrivalDeparture:sharedDestinationStopID:)` for callers
    /// that only have IDs, which is what lets the tests drive it with stubs.
    static func riderStops<S: TripStopListEntry>(
        in stopTimes: [S],
        userStopID: StopID,
        userStopSequence: Int?,
        sharedDestinationStopID: StopID?
    ) -> RiderStops {
        let boardingIndex = index(in: stopTimes, stopID: userStopID, stopSequence: userStopSequence)
        return RiderStops(
            boardingIndex: boardingIndex,
            destinationIndex: destinationStopIndex(
                in: stopTimes,
                destinationStopID: sharedDestinationStopID,
                boardingIndex: boardingIndex
            )
        )
    }

    /// Which row is the stop a shared trip link says the rider will step off at.
    ///
    /// The link carries `destination_stop_id` and no stop sequence
    /// (`AppLinksRouter.encode`), so a loop route that calls at that stop twice
    /// offers two candidate rows. The exit is the first call *after* boarding —
    /// a rider cannot leave a vehicle before boarding it — which is the rule
    /// `DestinationStopPickerController` already used to offer the choice on the
    /// sending side. Returns `nil` when the link named no destination, or when
    /// the trip never reaches that stop after boarding.
    static func destinationStopIndex<S: TripStopListEntry>(
        in stopTimes: [S],
        destinationStopID: StopID?,
        boardingIndex: Int?
    ) -> Int? {
        guard let destinationStopID else { return nil }

        // Boarding at row `n` puts the earliest possible exit at `n + 1`.
        // Clamped to `count`: the two indices are resolved by separate lookups,
        // and a feed that renumbered stop times between them would otherwise
        // slice out of bounds.
        let searchStart = min((boardingIndex.map { $0 + 1 }) ?? 0, stopTimes.count)
        return stopTimes[searchStart...].firstIndex { $0.stopID == destinationStopID }
    }

    /// The vehicle's position, resolved from a stop ID that a loop route can
    /// match more than once.
    ///
    /// Use distances along the trip to distinguish repeated visits. If the feed
    /// has no usable distances, fall back to the last visit at or before the
    /// rider's stop, or the first visit when there is no such anchor.
    private static func vehicleIndex<S: TripStopListEntry>(
        in stopTimes: [S],
        closestStopID: StopID?,
        vehicleDistance: Double?,
        userIndex: Int?
    ) -> Int? {
        guard let closestStopID else { return nil }
        if let vehicleDistance, vehicleDistance.isFinite, vehicleDistance > 0,
           let index = closestVisit(in: stopTimes, stopID: closestStopID, vehicleDistance: vehicleDistance) {
            return index
        }

        if let userIndex {
            if let index = stopTimes[...userIndex].lastIndex(where: { $0.stopID == closestStopID }) {
                return index
            }
            // Every occurrence is downstream of the rider's stop: the vehicle has
            // already been through. Fall through to the unanchored search rather
            // than reporting no vehicle — the trip page still draws the whole
            // trip, including the part the rider has missed.
        }

        return stopTimes.firstIndex { $0.stopID == closestStopID }
    }

    private static func closestVisit<S: TripStopListEntry>(in stopTimes: [S], stopID: StopID, vehicleDistance: Double) -> Int? {
        var bestIndex: Int?
        var bestGap = Double.infinity
        for index in stopTimes.indices where stopTimes[index].stopID == stopID {
            guard let distance = stopTimes[index].distanceAlongTrip, distance.isFinite, distance >= 0 else { return nil }
            let gap = abs(vehicleDistance - distance)
            if gap < bestGap {
                bestIndex = index
                bestGap = gap
            } else if gap == bestGap {
                bestIndex = nil
            }
        }
        return bestIndex
    }

    /// Resolves a stop ID to a row. `stopSequence` indexes the trip's stop times,
    /// so it picks the right occurrence when a loop route calls at the stop more
    /// than once; the stop-ID search is the fallback for callers and feeds that
    /// don't supply one.
    private static func index<S: TripStopListEntry>(in stopTimes: [S], stopID: StopID, stopSequence: Int?) -> Int? {
        if let stopSequence, stopTimes.indices.contains(stopSequence), stopTimes[stopSequence].stopID == stopID {
            return stopSequence
        }
        return stopTimes.firstIndex { $0.stopID == stopID }
    }
}

// MARK: - Collapsed runs

/// The trip page hides the stops a rider rarely needs behind one expandable row
/// each (#1576): the stops the vehicle has already passed, and a long stretch
/// between the vehicle and the rider's stop. The vehicle's stop and the
/// rider's stop are never inside a run.
extension TripStopListModel {

    public enum CollapsedGroupKind: Sendable {
        /// Behind the vehicle. Drawn gray, like the stops inside it.
        case passed
        /// Between the vehicle and the rider's stop. Drawn in the route color.
        case approaching
    }

    /// Consecutive rows drawn as one expandable row.
    public struct CollapsedGroup: Identifiable, Sendable {
        /// Names the run by what it is, not where it starts, so a run the rider
        /// expanded stays expanded as the vehicle moves along and the run grows.
        public let id: String
        public let kind: CollapsedGroupKind
        /// Where the run sits in the model's rows. Never empty.
        let range: Range<Int>
        public let rows: ArraySlice<Row>

        public var isPassed: Bool { kind == .passed }
        public var firstDate: Date? { rows.lazy.compactMap(\.date).first }
        public var lastDate: Date? { rows.reversed().lazy.compactMap(\.date).first }
    }

    /// One line of the list as drawn: a stop, or a run with its stops listed
    /// beneath it when expanded.
    public enum Item: Identifiable, Sendable {
        case stop(Row)
        case group(CollapsedGroup, isExpanded: Bool)

        public var id: String {
            switch self {
            case .stop(let row): row.id
            case .group(let group, _): "group-\(group.id)"
            }
        }

        /// Whether the line leaving this item's foot is behind the vehicle.
        public var isPassed: Bool {
            switch self {
            case .stop(let row): row.isPassed
            case .group(let group, _): group.isPassed
            }
        }
    }

    /// A run of passed stops shorter than this stays listed: one stop folded
    /// into a row saying "1 stop" saves nothing.
    static let minimumPassedRun = 2

    /// More stops than this between the vehicle and the rider's stop collapse.
    static let maximumApproachingStops = 3

    /// The runs to collapse, in list order.
    ///
    /// Neither the vehicle marker nor the rider's stops (the destination and the
    /// boarding stop on a shared trip) are ever collapsed into a run.
    var groups: [CollapsedGroup] {
        guard let vehicleIndex else { return [] }

        // Passed stops, split around rider stops (boarding and destination)
        // when the vehicle has already been through them. The run that ends at
        // the vehicle is named the same either way: it is the run that grows as
        // the vehicle moves.
        let passedSplits = [boardingIndex, userIndex]
            .compactMap { $0 }
            .filter { $0 < vehicleIndex }
            .sorted()

        let passedRuns: [(id: String, range: Range<Int>)]
        switch passedSplits.count {
        case 0:
            passedRuns = [(id: "passed", range: 0..<vehicleIndex)]
        case 1:
            let split = passedSplits[0]
            passedRuns = [
                (id: "passed-before-your-stop", range: 0..<split),
                (id: "passed", range: (split + 1)..<vehicleIndex)
            ]
        case 2:
            let first = passedSplits[0]
            let second = passedSplits[1]
            passedRuns = [
                (id: "passed-before-your-stop", range: 0..<first),
                (id: "passed-between-your-stops", range: (first + 1)..<second),
                (id: "passed", range: (second + 1)..<vehicleIndex)
            ]
        default:
            passedRuns = []
        }

        var groups = passedRuns
            .filter { $0.range.count >= Self.minimumPassedRun }
            .map { group(id: $0.id, kind: .passed, range: $0.range) }

        // Approaching stops ahead of the vehicle, split around the boarding stop
        // if the vehicle hasn't reached it yet.
        if let boardingIndex, vehicleIndex < boardingIndex {
            if boardingIndex - vehicleIndex - 1 > Self.maximumApproachingStops {
                groups.append(group(id: "approaching-boarding", kind: .approaching, range: (vehicleIndex + 1)..<boardingIndex))
            }
            if let userIndex, userIndex - boardingIndex - 1 > Self.maximumApproachingStops {
                groups.append(group(id: "approaching", kind: .approaching, range: (boardingIndex + 1)..<userIndex))
            }
        } else if let userIndex, userIndex - vehicleIndex - 1 > Self.maximumApproachingStops {
            groups.append(group(id: "approaching", kind: .approaching, range: (vehicleIndex + 1)..<userIndex))
        }

        return groups
    }

    /// The list as drawn, given which runs the rider has expanded.
    public func items(expanded: Set<CollapsedGroup.ID>) -> [Item] {
        var items: [Item] = []
        var next = 0
        for group in groups {
            items += rows[next..<group.range.lowerBound].map(Item.stop)
            let isExpanded = expanded.contains(group.id)
            items.append(.group(group, isExpanded: isExpanded))
            if isExpanded {
                items += group.rows.map(Item.stop)
            }
            next = group.range.upperBound
        }
        items += rows[next...].map(Item.stop)
        return items
    }

    private func group(id: String, kind: CollapsedGroupKind, range: Range<Int>) -> CollapsedGroup {
        CollapsedGroup(id: id, kind: kind, range: range, rows: rows[range])
    }
}

/// Adapts the real REST model.
///
/// `scheduledArrival` exists rather than the protocol just requiring
/// `arrivalDate`: that property is declared `Date!`, which other modules see as
/// `Date?` and which therefore cannot witness a non-optional requirement. Naming
/// the protocol member separately keeps the optionality visible at the call site
/// instead of hiding it behind an implicit unwrap that traps on a feed that
/// omits the time.
extension TripStopTime: TripStopListEntry {
    /// Reads through the resolved `stop` reference. A feed that omits the stop
    /// leaves it nil; the row falls back to the stop ID for the name and shows
    /// no marker rather than trapping, mirroring how a missing location costs
    /// one marker.
    var stopName: String { stop?.name ?? stopID }
    var scheduledArrival: Date? { arrivalDate }
    var stopCoordinate: CLLocationCoordinate2D? { stop?.location.coordinate }
}
