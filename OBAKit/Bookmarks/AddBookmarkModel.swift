//
//  AddBookmarkModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore

/// Loads a stop's upcoming departures for `AddBookmarkViewController` and
/// turns them into the trips the rider can bookmark.
///
/// The controller stays the one that navigates: the model reports a pick
/// through `onSelectStop` and `onSelectTrip`.
@MainActor
@Observable
final class AddBookmarkModel {

    /// A route and headsign the rider can bookmark, with the departure the
    /// bookmark editor starts from.
    struct TripChoice: Identifiable {
        let key: TripBookmarkKey
        /// The earliest departure for `key`.
        let arrivalDeparture: ArrivalDeparture

        var id: TripBookmarkKey { key }

        var title: String { key.routeAndHeadsign }
    }

    enum State {
        case loading
        case loaded([TripChoice])
        case failed(Error)
    }

    private(set) var state: State = .loading

    @ObservationIgnored let application: Application

    @ObservationIgnored let stop: Stop

    /// Departures a parent screen already has. When set, even to an empty
    /// array, `load()` uses them and makes no request.
    @ObservationIgnored let preloadedArrivals: [ArrivalDeparture]?

    /// Called when the rider picks the whole stop.
    @ObservationIgnored var onSelectStop: (() -> Void)?

    /// Called with the departure of the trip the rider picked.
    @ObservationIgnored var onSelectTrip: ((ArrivalDeparture) -> Void)?

    /// The fetch in flight, if any. Not private so tests can await it.
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    init(application: Application, stop: Stop, preloadedArrivals: [ArrivalDeparture]?) {
        self.application = application
        self.stop = stop
        self.preloadedArrivals = preloadedArrivals
    }

    isolated deinit {
        loadTask?.cancel()
    }

    // MARK: - Rows

    var stopTitle: String {
        Formatters.formattedTitle(stop: stop)
    }

    /// The trips to offer, or `nil` while loading.
    var tripChoices: [TripChoice]? {
        switch state {
        case .loading: nil
        case .loaded(let choices): choices
        case .failed: []
        }
    }

    /// Whether the trip section shows the "only available when there are
    /// upcoming departures" row instead of trips. A failed fetch shows it
    /// too: the stop can still be bookmarked, so the screen is never only an
    /// error.
    var showsTripUnavailable: Bool {
        tripChoices?.isEmpty ?? false
    }

    /// One choice per key, each with the key's earliest departure. A key with
    /// no departures in `groupedElements` is left out rather than offered
    /// with nothing to open (#2160).
    static func tripChoices(
        for tripKeys: [TripBookmarkKey],
        groupedElements: [TripBookmarkKey: [ArrivalDeparture]]
    ) -> [TripChoice] {
        tripKeys.compactMap { key in
            guard let arrivalDeparture = groupedElements[key]?.first else { return nil }
            return TripChoice(key: key, arrivalDeparture: arrivalDeparture)
        }
    }

    static func tripChoices(for arrivals: [ArrivalDeparture]) -> [TripChoice] {
        tripChoices(for: arrivals.uniqueTripKeys, groupedElements: arrivals.tripKeyGroupedElements)
    }

    // MARK: - Actions

    func selectStop() {
        onSelectStop?()
    }

    func select(_ choice: TripChoice) {
        onSelectTrip?(choice.arrivalDeparture)
    }

    // MARK: - Data Loading

    func load() {
        loadTask?.cancel()
        loadTask = nil

        if let preloadedArrivals {
            state = .loaded(Self.tripChoices(for: preloadedArrivals))
            return
        }

        guard let apiService = application.apiService else {
            Logger.error("No API service to load arrivals for stop \(stop.id) in Add Bookmark.")
            state = .failed(UnstructuredError("No API Service"))
            return
        }

        state = .loading

        // Captured up front so the request doesn't hold the model: a rider
        // who cancels mid-fetch frees the screen, and `deinit` cancels this.
        let stopID = stop.id
        loadTask = Task { [weak self] in
            do {
                let arrivals = try await apiService.getArrivalsAndDeparturesForStop(
                    id: stopID,
                    minutesBefore: 30,
                    minutesAfter: 30
                ).entry.arrivalsAndDepartures
                guard let self, !Task.isCancelled else { return }
                self.state = .loaded(Self.tripChoices(for: arrivals))
            } catch {
                // The task's flag, not the error: a `URLError.cancelled` this
                // task didn't ask for is an ordinary failure. Returning on it
                // would leave the screen blank, without the stop to bookmark.
                if Task.isCancelled { return }
                Logger.error("Failed to load arrivals for stop \(stopID) in Add Bookmark: \(error)")
                self?.state = .failed(error)
            }
        }
    }
}
