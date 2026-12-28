//
//  ScheduleForStopViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Observation
import SwiftUI
import OBAKitCore

/// View model that manages schedule data for a specific stop
@MainActor
@Observable
class ScheduleForStopViewModel {

    // MARK: - Observed Properties

    var scheduleData: ScheduleForStop?
    var selectedRouteID: RouteID?
    var selectedDate: Date
    var isLoading: Bool = false
    private(set) var isStaticDataExpired = false
    var error: Error?
    private(set) var savedScheduleAt: Date?

    /// Bumped when `formatters.timeZone` changes so date controls and departure times stay aligned.
    private(set) var formattersTimeZoneGeneration = 0

    /// Listens for `formatters.timeZone` changes until this model goes away.
    @ObservationIgnored private(set) var timeZoneTask: Task<Void, Never>?

    // MARK: - Public Properties

    let stopID: StopID
    let application: Application

    /// Bumped at the start of each fetch so a cancelled or superseded request cannot clear
    /// `isLoading` or set `error` after a newer fetch has begun.
    @ObservationIgnored private var fetchGeneration = 0
    @ObservationIgnored private let apiServiceProvider: @MainActor () -> RESTAPIService?

    /// Calendar day (in `application.formatters.timeZone` at load time) for `scheduleData`.
    private var loadedScheduleDay: DateComponents?

    private static func calendarDay(for date: Date, timeZone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateComponents([.year, .month, .day], from: date)
    }

    /// Whether the currently loaded `scheduleData` matches `selectedDate` in the active time zone.
    private var hasScheduleForSelectedDate: Bool {
        _ = formattersTimeZoneGeneration
        guard scheduleData != nil, let loadedScheduleDay else { return false }
        return Self.calendarDay(for: selectedDate, timeZone: application.formatters.timeZone) == loadedScheduleDay
    }

    /// What the stop schedule screen shows.
    var contentState: ScheduleContentState {
        let hasCurrentContent = hasScheduleForSelectedDate
        let isSwitchingDate = scheduleData != nil && !hasCurrentContent && error == nil
        return ScheduleContentState(
            isLoading: isLoading || isSwitchingDate,
            hasContent: hasCurrentContent,
            error: error
        )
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

    /// A single departure (or arrival-only terminal stop time) for the selected stop and route
    struct ScheduledDeparture: Identifiable, Hashable {
        // Use a composite ID to prevent duplicates (Trip ID + Time + Arrival-only flag)
        var id: String {
            "\(tripID)-\(time.timeIntervalSince1970)-\(isArrivalOnly)"
        }
        let tripID: String
        let time: Date
        let headsign: String
        let isArrivalOnly: Bool

        init(tripID: String, time: Date, headsign: String, isArrivalOnly: Bool = false) {
            self.tripID = tripID
            self.time = time
            self.headsign = headsign
            self.isArrivalOnly = isArrivalOnly
        }
    }

    /// All departures at this stop for the currently selected route and date
    var departuresForSelectedRoute: [ScheduledDeparture] {
        guard
            hasScheduleForSelectedDate,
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
                // Skip non-revenue stop times where neither boarding nor alighting is enabled.
                guard stopTime.departureEnabled || stopTime.arrivalEnabled else { continue }

                let isArrivalOnly = !stopTime.departureEnabled && stopTime.arrivalEnabled
                let time = isArrivalOnly ? stopTime.arrivalDate : stopTime.departureDate
                let headsign = stopTime.stopHeadsign.isEmpty ? directionHeadsign : stopTime.stopHeadsign

                let departure = ScheduledDeparture(
                    tripID: stopTime.tripID,
                    time: time,
                    headsign: headsign,
                    isArrivalOnly: isArrivalOnly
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
    init(
        stopID: StopID,
        routeID: RouteID? = nil,
        application: Application,
        initialDate: Date = Date(),
        apiServiceProvider: (@MainActor () -> RESTAPIService?)? = nil
    ) {
        self.stopID = stopID
        self.selectedRouteID = routeID
        self.application = application
        self.selectedDate = initialDate
        self.apiServiceProvider = apiServiceProvider ?? { [weak application] in application?.apiService }

        let timeZoneChanges = NotificationCenter.default.notifications(named: .formattersTimeZoneDidChange, object: application.formatters)
        timeZoneTask = Task { [weak self] in
            for await _ in timeZoneChanges {
                guard !Task.isCancelled, let self else { return }
                self.formattersTimeZoneGeneration += 1
            }
        }
    }

    isolated deinit {
        timeZoneTask?.cancel()
    }

    // MARK: - Public Methods

    /// Fetches the schedule for the current stop and date
    func fetchSchedule() async {
        fetchGeneration += 1
        let generation = fetchGeneration
        defer {
            if generation == fetchGeneration {
                isLoading = false
            }
        }

        guard let apiService = apiServiceProvider() else {
            if !Task.isCancelled {
                error = UnstructuredError(Strings.locationUnavailable)
            }
            return
        }

        isLoading = true
        error = nil
        let requestedDate = selectedDate
        let requestedTimeZone = application.formatters.timeZone
        let requestedDay = Self.calendarDay(for: requestedDate, timeZone: requestedTimeZone)

        do {
            let (response, networkBody, savedAt) = try await loadSchedule(
                using: apiService,
                date: requestedDate,
                timeZone: requestedTimeZone
            )
            guard generation == fetchGeneration, !Task.isCancelled else { return }
            isStaticDataExpired = response.isStaticDataExpired
            loadedScheduleDay = requestedDay
            scheduleData = response.entry

            // Validation - If the previously selected route doesn't exist on this new date, switch to the first available one.
            if let routeID = selectedRouteID,
               !(response.entry.stopRouteSchedules.contains(where: { $0.routeID == routeID })) {
                selectedRouteID = response.entry.stopRouteSchedules.first?.routeID
            } else if selectedRouteID == nil {
                selectedRouteID = response.entry.stopRouteSchedules.first?.routeID
            }

            if let networkBody, let regionID = apiService.regionIdentifier,
               Self.calendarDay(for: response.entry.date, timeZone: requestedTimeZone) == requestedDay {
                application.savedArrivals?.save(networkBody, kind: .schedule, stopID: stopID, regionID: regionID)
            }
            savedScheduleAt = savedAt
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

    /// Formats a row's clock label, prefixing arrival-only rows so riders do not
    /// confuse drop-off-only terminal arrivals with boardable departures.
    func formatRowTime(for departure: ScheduledDeparture) -> String {
        let formattedTime = formatTime(departure.time)
        guard departure.isArrivalOnly else { return formattedTime }
        let format = OBALoc(
            "stop_schedule_view.arrives_at_fmt",
            value: "Arrives %@",
            comment: "Formatted arrival time shown in the stop schedule for arrival-only trips where boarding is not available. %@ is the formatted time, e.g. 'Arrives 8:15 AM'."
        )
        return String(format: format, formattedTime)
    }

    private func loadSchedule(
        using service: RESTAPIService,
        date: Date,
        timeZone: TimeZone
    ) async throws -> (RESTAPIResponse<ScheduleForStop>, networkBody: Data?, savedAt: Date?) {
        let day = Self.calendarDay(for: date, timeZone: timeZone)
        let now = Date()
        let store = application.savedArrivals
        do {
            // This cache has one slot per stop. Viewing another day cannot replace today's data.
            if store != nil, service.regionIdentifier != nil, day == Self.calendarDay(for: now, timeZone: timeZone) {
                let (response, body) = try await service.getScheduleForStopKeepingBody(stopID: stopID, date: date, timeZone: timeZone)
                return (response, body, nil)
            }
            return (try await service.getScheduleForStop(stopID: stopID, date: date, timeZone: timeZone), nil, nil)
        } catch {
            guard !Task.isCancelled, [.offline, .timeout].contains(ErrorClassifier.category(for: error)),
                  let regionID = service.regionIdentifier,
                  let cached = store?.load(kind: .schedule, stopID: stopID, regionID: regionID, maxAge: SavedArrivalsStore.defaultMaxScheduleAge),
                  let response = try? service.decodeKeptBody(ScheduleForStop.self, from: cached.body),
                  response.entry.stopID == stopID,
                  Self.calendarDay(for: response.entry.date, timeZone: timeZone) == day else {
                throw error
            }
            return (response, nil, cached.savedAt)
        }
    }
}
