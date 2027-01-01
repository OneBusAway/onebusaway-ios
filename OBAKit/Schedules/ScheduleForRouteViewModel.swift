//
//  ScheduleForRouteViewModel.swift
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

/// View model that manages schedule data for a specific route
@MainActor
@Observable
class ScheduleForRouteViewModel {

    // MARK: - Observed Properties

    var scheduleData: ScheduleForRoute? {
        didSet {
            let resolvedIndex = resolvedDirectionIndex(afterReplacing: oldValue?.stopTripGroupings ?? [])
            if selectedDirectionIndex != resolvedIndex {
                selectedDirectionIndex = resolvedIndex
            }
        }
    }
    var selectedDate: Date
    var selectedDirectionIndex: Int = 0
    var isLoading: Bool = false
    private(set) var isStaticDataExpired = false
    var error: Error?

    /// Bumped when `formatters.timeZone` lands so timetable cells redraw.
    private(set) var formattersTimeZoneGeneration = 0

    /// Listens for `formatters.timeZone` changes until this model goes away.
    @ObservationIgnored private(set) var timeZoneTask: Task<Void, Never>?

    // MARK: - Public Properties

    let routeID: RouteID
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

    /// What the route timetable section renders when `contentState` is `.content`.
    enum TimetableState: Equatable {
        case noStops
        case noTrips
        case timetable
    }

    /// What the route schedule screen shows.
    var contentState: ScheduleContentState {
        let hasCurrentContent = hasScheduleForSelectedDate
        let isSwitchingDate = scheduleData != nil && !hasCurrentContent && error == nil
        return ScheduleContentState(
            isLoading: isLoading || isSwitchingDate,
            hasContent: hasCurrentContent,
            error: error
        )
    }

    /// What the timetable body renders once `contentState` is `.content`.
    var timetableState: TimetableState {
        if stopNames.isEmpty {
            return .noStops
        }
        if departureTimesDisplay.isEmpty {
            return .noTrips
        }
        return .timetable
    }

    /// The route name, if available from schedule data
    var routeName: String {
        if let route = scheduleData?.route {
            return route.displayName
        }
        return routeID
    }

    /// The available directions for the current schedule
    var directions: [ScheduleForRoute.StopTripGrouping] {
        return scheduleData?.stopTripGroupings ?? []
    }

    /// The currently selected direction
    var currentDirection: ScheduleForRoute.StopTripGrouping? {
        guard directions.indices.contains(selectedDirectionIndex) else {
            return nil
        }
        return directions[selectedDirectionIndex]
    }

    /// Reconciles `selectedDirectionIndex` after `scheduleData` is replaced.
    ///
    /// When the previously selected grouping has a non-empty, unique `directionID`,
    /// follow that direction into the new schedule (so reordered directions keep the
    /// same selection, and a removed direction resets to `0`). When `directionID` is
    /// empty or duplicated across groupings, fall back to keeping the index if it is
    /// still in bounds, otherwise reset to `0`.
    private func resolvedDirectionIndex(
        afterReplacing previousGroupings: [ScheduleForRoute.StopTripGrouping]
    ) -> Int {
        if previousGroupings.indices.contains(selectedDirectionIndex) {
            let previousDirectionID = previousGroupings[selectedDirectionIndex].directionID
            if !previousDirectionID.isEmpty,
               previousGroupings.filter({ $0.directionID == previousDirectionID }).count == 1 {
                let matchingIndices = directions.indices.filter { directions[$0].directionID == previousDirectionID }
                if matchingIndices.count == 1 {
                    return matchingIndices[0]
                }
                if matchingIndices.isEmpty {
                    return 0
                }
            }
        }

        return directions.indices.contains(selectedDirectionIndex) ? selectedDirectionIndex : 0
    }

    /// The headsign for the current direction
    var currentHeadsign: String {
        return currentDirection?.tripHeadsigns.first ?? ""
    }

    /// Stop names for the current direction, aligned 1:1 with `stopIDs` and `departureTimes` columns.
    ///
    /// `StopTripGrouping.stops` omits any stop ID missing from `references`, so mapping
    /// `direction.stops` directly would shift subsequent column headers onto the wrong stop's times.
    var stopNames: [String] {
        guard let direction = currentDirection else { return [] }
        let namesByID = Dictionary(
            direction.stops.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        return direction.stopIDs.map { namesByID[$0] ?? $0 }
    }

    /// Stop IDs for the current direction
    var stopIDs: [StopID] {
        guard let direction = currentDirection else { return [] }
        return direction.stopIDs
    }

    struct TimetableCell {
        let time: Date
        let isArrivalOnly: Bool
    }

    /// Returns a matrix of scheduled visits: rows = trips, columns = stops.
    ///
    /// Matches each trip's ordered `stopTimes` against `direction.stopIDs` in
    /// sequence so circular/loop routes that visit a stop more than once map
    /// each visit to its own column (and short-turn trips leave unvisited
    /// columns `nil`).
    var departureTimes: [[TimetableCell?]] {
        guard hasScheduleForSelectedDate,
              let direction = currentDirection,
              let scheduleDate = scheduleData?.scheduleDate else {
            return []
        }

        var positionsByStopID: [StopID: [Int]] = [:]
        positionsByStopID.reserveCapacity(direction.stopIDs.count)
        for (column, stopID) in direction.stopIDs.enumerated() {
            positionsByStopID[stopID, default: []].append(column)
        }

        let columnCount = direction.stopIDs.count
        let timeZone = application.formatters.timeZone

        return direction.tripsWithStopTimes.map { tripWithStopTimes in
            var visits = [ScheduleForRoute.RouteScheduleStopTime?](repeating: nil, count: columnCount)
            var nextColumn = 0
            let orderedStopTimes = Self.orderedScheduleVisits(tripWithStopTimes.stopTimes)

            for stopTime in orderedStopTimes {
                guard let candidateColumns = positionsByStopID[stopTime.stopID] else {
                    continue
                }

                if let column = candidateColumns.first(where: { $0 >= nextColumn }) {
                    visits[column] = stopTime
                    nextColumn = column + 1
                } else if let column = candidateColumns.first(where: { visits[$0] == nil }) {
                    // Preserve out-of-order stop times (e.g. branch variations) without
                    // overwriting an earlier column or rewinding the forward cursor.
                    visits[column] = stopTime
                }
            }

            // A visit without pickup or drop-off still occupies its column so
            // a later visit to the same stop stays under the right heading.
            return visits.map { visit in
                guard let visit, visit.departureEnabled || visit.arrivalEnabled else { return nil }
                return TimetableCell(
                    time: Self.effectiveDate(for: visit, on: scheduleDate, timeZone: timeZone),
                    isArrivalOnly: !visit.departureEnabled
                )
            }
        }
    }

    /// Returns a sorted list of departure times for display
    /// Each row represents a trip, sorted by the trip's actual start time (earliest departure across all stops)
    var sortedDepartureTimes: [[TimetableCell?]] {
        guard let direction = currentDirection,
              let scheduleDate = scheduleData?.scheduleDate else {
            return []
        }
        let indexedTrips: [(times: [TimetableCell?], startTime: Date?)] = departureTimes.enumerated().map { index, times in
            let trip = direction.tripsWithStopTimes[index]
            return (times, actualStartTime(for: trip, scheduleDate: scheduleDate))
        }
        let sorted = indexedTrips.sorted { trip1, trip2 in
            switch (trip1.startTime, trip2.startTime) {
            case (let t1?, let t2?):
                return t1 < t2
            case (nil, _):
                return false
            case (_, nil):
                return true
            }
        }
        return sorted.map { $0.times }
    }

    /// Returns timetable cells in display order.
    /// All trips shown in one continuous list without AM/PM grouping
    var departureTimesDisplay: [[TimetableCell?]] {
        return sortedDepartureTimes
    }

    /// Calculates the actual start time for a trip by finding the earliest effective time across enabled stops.
    /// This is used for sorting trips chronologically, since some trips may not serve the first stop.
    private func actualStartTime(for trip: ScheduleForRoute.TripWithStopTimes, scheduleDate: Date) -> Date? {
        trip.stopTimes
            .filter { $0.departureEnabled || $0.arrivalEnabled }
            .min(by: { Self.effectiveScheduleSeconds(for: $0) < Self.effectiveScheduleSeconds(for: $1) })
            .map { Self.effectiveDate(for: $0, on: scheduleDate, timeZone: application.formatters.timeZone) }
    }

    private static func orderedScheduleVisits(
        _ visits: [ScheduleForRoute.RouteScheduleStopTime]
    ) -> [ScheduleForRoute.RouteScheduleStopTime] {
        func isUntimed(_ visit: ScheduleForRoute.RouteScheduleStopTime) -> Bool {
            !visit.arrivalEnabled && !visit.departureEnabled &&
                visit.arrivalTime == 0 && visit.departureTime == 0
        }

        // Servers encode an unserved visit with two zero times. Keep its
        // position in the payload while sorting timed visits chronologically.
        var timed = visits.filter { !isUntimed($0) }
            .sorted { effectiveScheduleSeconds(for: $0) < effectiveScheduleSeconds(for: $1) }
            .makeIterator()
        return visits.map { isUntimed($0) ? $0 : timed.next() ?? $0 }
    }

    private static func effectiveScheduleSeconds(for stopTime: ScheduleForRoute.RouteScheduleStopTime) -> Int {
        stopTime.departureEnabled || !stopTime.arrivalEnabled ? stopTime.departureTime : stopTime.arrivalTime
    }

    private static func effectiveDate(
        for stopTime: ScheduleForRoute.RouteScheduleStopTime,
        on scheduleDate: Date,
        timeZone: TimeZone
    ) -> Date {
        stopTime.departureEnabled || !stopTime.arrivalEnabled
            ? stopTime.departureDate(for: scheduleDate, timeZone: timeZone)
            : stopTime.arrivalDate(for: scheduleDate, timeZone: timeZone)
    }

    // MARK: - Time Formatters

    /// Follows the user's 12/24-hour setting. Internal, not private, so tests can pin a locale.
    @ObservationIgnored lazy var timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.timeZone = application.formatters.timeZone
        return formatter
    }()

    @ObservationIgnored private lazy var accessibilityTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.locale = .current
        formatter.timeZone = application.formatters.timeZone
        return formatter
    }()

    // MARK: - Initialization

    init(
        routeID: RouteID,
        application: Application,
        initialDate: Date = Date(),
        apiServiceProvider: (@MainActor () -> RESTAPIService?)? = nil
    ) {
        self.routeID = routeID
        self.application = application
        self.selectedDate = initialDate
        self.apiServiceProvider = apiServiceProvider ?? { [weak application] in application?.apiService }

        timeZoneTask = NotificationCenter.default.observeOnMainActor(
            named: .formattersTimeZoneDidChange,
            object: application.formatters
        ) { [weak self] in
            guard let self else { return }
            self.timeFormatter.timeZone = self.application.formatters.timeZone
            self.accessibilityTimeFormatter.timeZone = self.application.formatters.timeZone
            self.formattersTimeZoneGeneration += 1
        }
    }

    isolated deinit {
        timeZoneTask?.cancel()
    }

    // MARK: - Public Methods

    /// Fetches the schedule for the current route and date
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
            let response = try await apiService.getScheduleForRoute(
                routeID: routeID,
                date: requestedDate,
                timeZone: requestedTimeZone
            )
            guard generation == fetchGeneration, !Task.isCancelled else { return }
            isStaticDataExpired = response.isStaticDataExpired
            loadedScheduleDay = requestedDay
            scheduleData = response.entry
        } catch let apiError as APIError {
            guard generation == fetchGeneration, !Task.isCancelled else { return }
            if case .requestNotFound = apiError {
                if application.currentRegion?.supportsScheduleForRoute == false {
                    self.error = UnstructuredError(
                        OBALoc(
                            "schedule_view.feature_not_supported",
                            value: "The timetable feature is not available for this region. The transit agency's server does not support this feature.",
                            comment: "Error message shown when the schedule-for-route API endpoint is not available on the server."
                        )
                    )
                } else {
                    self.error = apiError // Let the generic error show for actual 404s
                }
            } else {
                self.error = apiError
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

    func cellLabel(_ cell: TimetableCell?, accessible: Bool = false) -> String {
        let time = accessible ? formatTimeAccessible(cell?.time) : formatTime(cell?.time)
        guard cell?.isArrivalOnly == true else { return time }
        return ScheduleStrings.arrives(at: time)
    }

    /// Formats a time for display in the timetable
    func formatTime(_ date: Date?) -> String {
        guard let date = date else { return "-" }
        timeFormatter.timeZone = application.formatters.timeZone
        return timeFormatter.string(from: date)
    }

    /// Formats a time with AM/PM for accessibility
    func formatTimeAccessible(_ date: Date?) -> String {
        guard let date = date else {
            return OBALoc("schedule_view.no_departure", value: "No departure", comment: "Accessibility text when there is no departure time")
        }
        accessibilityTimeFormatter.timeZone = application.formatters.timeZone
        return accessibilityTimeFormatter.string(from: date)
    }
}
