//
//  ScheduleForStopViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Combine
import SwiftUI
import OBAKitCore

/// View model that manages schedule data for a specific stop
@MainActor
class ScheduleForStopViewModel: ObservableObject {

    // MARK: - Published Properties

    @Published var scheduleData: ScheduleForStop?
    @Published var selectedRouteID: RouteID?
    @Published var selectedDate: Date
    @Published var isLoading: Bool = false
    @Published var error: Error?

    /// Bumped when `formatters.timeZone` changes so date controls and departure times stay aligned.
    @Published private(set) var formattersTimeZoneGeneration = 0

    private var formattersTimeZoneCancellable: AnyCancellable?

    // MARK: - Public Properties

    let stopID: StopID
    let application: Application

    /// Bumped at the start of each fetch so a cancelled request cannot clear
    /// `isLoading` or set `error` after a newer fetch has begun.
    private var fetchGeneration = 0

    /// What the stop schedule screen shows.
    var contentState: ScheduleContentState {
        ScheduleContentState(isLoading: isLoading, hasContent: scheduleData != nil, error: error)
    }

    /// The stop name, if available from schedule data
    var stopName: String {
        return scheduleData?.stop?.name ?? stopID
    }

    /// Available routes at this stop
    var availableRoutes: [(id: RouteID, name: String)] {
        guard let scheduleData = scheduleData else { return [] }
        return scheduleData.stopRouteSchedules.compactMap { routeSchedule in
            if let route = routeSchedule.route {
                return (id: routeSchedule.routeID, name: route.displayName)
            }
            return (id: routeSchedule.routeID, name: routeSchedule.routeID)
        }
    }

    // MARK: - Stop-Focused Schedule

    /// A single departure for the selected stop and route
    struct ScheduledDeparture: Identifiable, Hashable {
        // Use a composite ID to prevent duplicates (Trip ID + Time)
        var id: String {
            "\(tripID)-\(time.timeIntervalSince1970)"
        }
        let tripID: String
        let time: Date
        let headsign: String
    }

    /// All departures at this stop for the currently selected route and date
    var departuresForSelectedRoute: [ScheduledDeparture] {
        guard
            let scheduleData = scheduleData,
            let routeID = selectedRouteID,
            let routeSchedule = scheduleData.stopRouteSchedules.first(where: { $0.routeID == routeID })
        else {
            return []
        }

        var departures: [ScheduledDeparture] = []

        for directionSchedule in routeSchedule.stopRouteDirectionSchedules {
            let directionHeadsign = directionSchedule.tripHeadsign

            for stopTime in directionSchedule.scheduleStopTimes {
                let headsign = stopTime.stopHeadsign.isEmpty ? directionHeadsign : stopTime.stopHeadsign

                let departure = ScheduledDeparture(
                    tripID: stopTime.tripID,
                    time: stopTime.departureDate,
                    headsign: headsign
                )
                departures.append(departure)
            }
        }

        return departures.sorted { $0.time < $1.time }
    }

    // MARK: - Initialization

    /// Initializes a view model for a stop's schedule.
    /// - Parameters:
    ///   - stopID: The stop ID to display schedules for.
    ///   - routeID: Optional route ID to pre-select upon opening.
    ///   - application: The application environment object.
    ///   - initialDate: The date to load the schedule for, defaulting to today.
    init(stopID: StopID, routeID: RouteID? = nil, application: Application, initialDate: Date = Date()) {
        self.stopID = stopID
        self.selectedRouteID = routeID
        self.application = application
        self.selectedDate = initialDate

        formattersTimeZoneCancellable = NotificationCenter.default
            .publisher(for: .formattersTimeZoneDidChange, object: application.formatters)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.formattersTimeZoneGeneration += 1
            }
    }

    // MARK: - Public Methods

    /// Fetches the schedule for the current stop and date
    func fetchSchedule() async {
        guard let apiService = application.apiService else {
            error = UnstructuredError(Strings.locationUnavailable)
            return
        }

        fetchGeneration += 1
        let generation = fetchGeneration
        isLoading = true
        error = nil
        defer {
            if generation == fetchGeneration {
                isLoading = false
            }
        }

        do {
            let response = try await apiService.getScheduleForStop(
                stopID: stopID,
                date: selectedDate,
                timeZone: application.formatters.timeZone
            )
            guard generation == fetchGeneration, !Task.isCancelled else { return }
            scheduleData = response.entry

            // Validation - If the previously selected route doesn't exist on this new date, switch to the first available one.
            if let routeID = selectedRouteID,
               !(response.entry.stopRouteSchedules.contains(where: { $0.routeID == routeID })) {
                selectedRouteID = response.entry.stopRouteSchedules.first?.routeID
            } else if selectedRouteID == nil {
                selectedRouteID = response.entry.stopRouteSchedules.first?.routeID
            }
        } catch {
            guard generation == fetchGeneration else { return }
            // The task's flag, not the error: a `URLError.cancelled` this task
            // didn't ask for is an ordinary failure. Returning on it would show
            // "no schedule" with no Retry, or keep the last date's timetable.
            guard !Task.isCancelled else { return }
            self.error = error
        }
    }

    /// Select a specific route
    func selectRoute(_ routeID: RouteID) {
        selectedRouteID = routeID
    }

    /// Formats a departure time using the application's configured time zone.
    func formatTime(_ date: Date) -> String {
        application.formatters.timeFormatter.string(from: date)
    }
}
