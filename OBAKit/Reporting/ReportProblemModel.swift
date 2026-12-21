//
//  ReportProblemModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import OBAKitCore

/// Loads a stop's departures for `ReportProblemViewController`, and holds
/// what the hub shows: the stop to report, and the trips at it.
///
/// The controller stays the one that navigates: the model reports a pick
/// through `onSelectStop` and `onSelectDeparture`.
@MainActor
@Observable
final class ReportProblemModel {

    enum State {
        case loading
        case loaded([ArrivalDeparture])
        case failed(Error)
    }

    /// The hub's sections, in the order they appear.
    enum Section: Hashable {
        case stopProblem
        case tripProblem
    }

    private(set) var state: State = .loading

    @ObservationIgnored let application: Application

    @ObservationIgnored let stop: Stop

    /// Shows the loading indicator while departures load. Injectable so tests
    /// can check it without putting an overlay on the test host's window.
    @ObservationIgnored private let loadingOverlay: LoadingOverlayPresenter

    /// Called when the rider picks the stop.
    @ObservationIgnored var onSelectStop: (() -> Void)?

    /// Called with the departure of the trip the rider picked.
    @ObservationIgnored var onSelectDeparture: ((ArrivalDeparture) -> Void)?

    /// The fetch in flight, if any. Not private so tests can await it.
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    init(application: Application, stop: Stop, loadingOverlay: LoadingOverlayPresenter = .shared) {
        self.application = application
        self.stop = stop
        self.loadingOverlay = loadingOverlay
    }

    isolated deinit {
        loadTask?.cancel()
    }

    // MARK: - Sections

    /// Empty while the departures load: the stop and the trips arrive
    /// together, under the loading indicator. The trip section is left out
    /// when there are no departures, and when they failed to load, so the
    /// stop can still be reported.
    var sections: [Section] {
        switch state {
        case .loading: []
        case .loaded(let departures): departures.isEmpty ? [.stopProblem] : [.stopProblem, .tripProblem]
        case .failed: [.stopProblem]
        }
    }

    /// The trips to offer, in the order the server sent them.
    var departures: [ArrivalDeparture] {
        if case .loaded(let departures) = state { departures } else { [] }
    }

    var stopRowTitle: String {
        let fmt = OBALoc(
            "report_problem_controller.report_stop_problem_fmt",
            value: "Report a problem with the stop at %@",
            comment: "Report a problem with the stop at {Stop Name}"
        )
        return String(format: fmt, stop.name)
    }

    // MARK: - Actions

    func selectStop() {
        onSelectStop?()
    }

    func select(_ departure: ArrivalDeparture) {
        onSelectDeparture?(departure)
    }

    // MARK: - Data Loading

    func load() {
        loadTask?.cancel()
        loadTask = nil

        guard let apiService = application.apiService else {
            Logger.error("No API service to load arrivals for stop \(stop.id) in Report a Problem.")
            state = .failed(UnstructuredError("No API Service"))
            return
        }

        state = .loading

        // Captured up front so the request doesn't hold the model: a rider
        // who cancels mid-fetch frees the screen, and `deinit` cancels this.
        // The overlay is dismissed by the task, so it goes even then.
        let stopID = stop.id
        let overlay = loadingOverlay
        let loadingToken = overlay.show()
        loadTask = Task { [weak self] in
            defer { overlay.dismiss(token: loadingToken) }
            do {
                let departures = try await apiService.getArrivalsAndDeparturesForStop(
                    id: stopID,
                    minutesBefore: 30,
                    minutesAfter: 30
                ).entry.arrivalsAndDepartures
                guard let self, !Task.isCancelled else { return }
                self.state = .loaded(departures)
            } catch {
                // The task's flag, not the error: a `URLError.cancelled` this
                // task didn't ask for is an ordinary failure. Returning on it
                // would leave the screen blank, without the stop to report.
                if Task.isCancelled { return }
                Logger.error("Failed to load arrivals for stop \(stopID) in Report a Problem: \(error)")
                self?.state = .failed(error)
            }
        }
    }
}
