//
//  DestinationStopPickerModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore

/// Loads the stops after the rider's boarding stop for
/// `DestinationStopPickerController`, and holds what the picker shows.
///
/// The controller stays the delegate's sender: the model reports a pick or a
/// skip through `onSelect` and `onSkip`, and every state change through
/// `onStateChange`, which keeps the navigation bar's buttons current.
@MainActor
@Observable
final class DestinationStopPickerModel {

    enum State {
        case loading
        case empty
        case data([TripStopTime])
        case error(Error)
    }

    private(set) var state: State = .loading {
        didSet { onStateChange?() }
    }

    @ObservationIgnored let application: Application

    @ObservationIgnored let arrivalDeparture: ArrivalDeparture

    /// Whether the picker offers to continue without a destination ("Share
    /// Anyway"). Sharing works without one; a destination bookmark doesn't, so
    /// the bookmark flow turns this off and leaves Cancel as the only exit.
    @ObservationIgnored let allowsSkippingDestination: Bool

    /// Called with the stop the rider picked.
    @ObservationIgnored var onSelect: ((TripStopTime) -> Void)?

    /// Called when the rider shares without a destination.
    @ObservationIgnored var onSkip: (() -> Void)?

    /// Called after every change to `state`.
    @ObservationIgnored var onStateChange: (() -> Void)?

    @ObservationIgnored private var fetchTask: Task<Void, Never>?

    init(application: Application, arrivalDeparture: ArrivalDeparture, allowsSkippingDestination: Bool) {
        self.application = application
        self.arrivalDeparture = arrivalDeparture
        self.allowsSkippingDestination = allowsSkippingDestination
    }

    isolated deinit {
        fetchTask?.cancel()
    }

    // MARK: - Empty State

    /// Whether the empty state offers "Share Without Destination". Without it
    /// the empty state would be a dead end: the only exit is Cancel, with no
    /// way to share the trip at all. The bookmark flow can't skip, so there
    /// Cancel is meant to be the only exit.
    var offersShareFromEmptyState: Bool {
        allowsSkippingDestination
    }

    /// Matches the published name or code while leaving every visit in trip order.
    func matchingStops(in stops: [TripStopTime], query: String) -> [TripStopTime] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return stops }
        let code = text.hasPrefix("#") ? String(text.dropFirst()) : text
        return stops.filter { stopTime in
            guard let stop = stopTime.stop else { return false }
            return stop.name.localizedStandardContains(text)
                || (!code.isEmpty && stop.code.localizedStandardContains(code))
        }
    }

    // MARK: - Actions

    func select(_ stopTime: TripStopTime) {
        onSelect?(stopTime)
    }

    /// The empty state's share button and the navigation bar's Share Anyway
    /// both end here, so both escapes converge on one path.
    func skipDestination() {
        onSkip?()
    }

    func retry() {
        load()
    }

    // MARK: - Data Loading

    func load() {
        // Cancel before any early return: if the service guard below fails, a
        // prior in-flight fetch must not survive to overwrite the `.error` state.
        fetchTask?.cancel()

        guard let apiService = application.apiService else {
            let error = NSError(
                domain: "DestinationStopPickerController",
                code: 0,
                userInfo: [NSLocalizedDescriptionKey: OBALoc(
                    "destination_stop_picker.error_no_service",
                    value: "Unable to connect to the transit service.",
                    comment: "Error shown when the API service is unavailable in the destination stop picker."
                )]
            )
            Logger.error("API service unavailable in DestinationStopPickerController for trip \(arrivalDeparture.tripID).")
            state = .error(error)
            return
        }

        state = .loading

        // Capture what the request needs up front rather than binding `self`
        // strongly across the await — otherwise the in-flight request keeps the
        // picker alive and `deinit`'s `fetchTask?.cancel()` can never run.
        let tripID = arrivalDeparture.tripID
        let vehicleID = arrivalDeparture.vehicleID
        let serviceDate = arrivalDeparture.serviceDate
        let boardingStopID = arrivalDeparture.stopID
        let boardingSequence = arrivalDeparture.stopSequence

        fetchTask = Task { [weak self] in
            do {
                let response = try await apiService.getTrip(
                    tripID: tripID,
                    vehicleID: vehicleID,
                    serviceDate: serviceDate
                )

                // A cancelled task (retry or dismissal) must not overwrite
                // state that a newer load may have already set.
                guard let self, !Task.isCancelled else { return }
                self.applyLoadedStopTimes(
                    response.entry.stopTimes,
                    boardingStopID: boardingStopID,
                    boardingSequence: boardingSequence,
                    tripID: tripID
                )
            } catch {
                // The task's flag, not the error: a `URLError.cancelled` this
                // task didn't ask for is an ordinary failure that must still
                // offer Try Again, not a spinner that never ends.
                if Task.isCancelled { return }
                guard let self else { return }
                Logger.error("Failed to load trip \(tripID) stop times: \(error)")
                self.state = .error(
                    ErrorClassifier.classify(error, regionName: self.application.currentRegion?.name)
                )
            }
        }
    }

    /// Filters `allStopTimes` down to the stops after the boarding stop and
    /// transitions to the matching state.
    ///
    /// The boarding stop is located by `boardingSequence`
    /// (`ArrivalDeparture.stopSequence`, the index of the stop within the trip's
    /// stop sequence) rather than by searching for `boardingStopID`: on a loop
    /// trip that visits the same stop twice, an ID search matches the first
    /// occurrence and would offer stops the rider has already passed. The stopID
    /// cross-check fails closed to `.error` if the sequence and the stop list
    /// disagree — showing every stop instead would let the user share a
    /// destination that is behind them.
    private func applyLoadedStopTimes(_ allStopTimes: [TripStopTime], boardingStopID: StopID, boardingSequence: Int, tripID: String) {
        guard boardingSequence >= 0,
              boardingSequence < allStopTimes.count,
              allStopTimes[boardingSequence].stopID == boardingStopID else {
            let error = NSError(
                domain: "DestinationStopPickerController",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: OBALoc(
                    "destination_stop_picker.error_boarding_stop_not_found",
                    value: "Couldn't determine your boarding point on this trip.",
                    comment: "Error shown when the boarding stop cannot be found in the trip's stop list."
                )]
            )
            Logger.error("Boarding stop \(boardingStopID) at sequence \(boardingSequence) not found in trip \(tripID) stop times (count: \(allStopTimes.count)).")
            state = .error(error)
            return
        }

        let forwardStops = Array(allStopTimes.suffix(from: allStopTimes.index(after: boardingSequence)))
        // A stop time whose stop reference did not resolve has no name to offer,
        // so it is left out before choosing the state — otherwise the list can
        // end up in `.data` with nothing to show and no empty-state escape.
        let resolvedStops = forwardStops.filter { $0.stop?.name != nil }
        state = resolvedStops.isEmpty ? .empty : .data(resolvedStops)
    }
}
