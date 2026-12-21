//
//  CarPlayFormatting.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if canImport(CarPlay)
import CarPlay
import CoreLocation
import Foundation
import OBAKitCore
import UIKit

/// Display state for a single bookmark row in the CarPlay Favorites template.
struct CarPlayBookmarkRowState {
    let bookmark: Bookmark
    let arrivals: [ArrivalDeparture]
    let scheduledDepartures: [ScheduledDeparture]
    let hasFetchedData: Bool
    let hasFailed: Bool
    let savedAt: Date?

    init(
        bookmark: Bookmark,
        arrivals: [ArrivalDeparture] = [],
        scheduledDepartures: [ScheduledDeparture] = [],
        hasFetchedData: Bool = false,
        hasFailed: Bool = false,
        savedAt: Date? = nil
    ) {
        self.bookmark = bookmark
        self.arrivals = arrivals
        self.scheduledDepartures = scheduledDepartures
        self.hasFetchedData = hasFetchedData
        self.hasFailed = hasFailed
        self.savedAt = savedAt
    }
}

/// Display state for a stop's live departures screen on CarPlay.
struct CarPlayStopDeparturesState {
    let stop: Stop
    let arrivals: [ArrivalDeparture]
    let scheduledDepartures: [ScheduledDeparture]
    let savedAt: Date?
    let lastUpdated: Date?
    let isLoading: Bool
    let error: Error?

    init(
        stop: Stop,
        arrivals: [ArrivalDeparture] = [],
        scheduledDepartures: [ScheduledDeparture] = [],
        savedAt: Date? = nil,
        lastUpdated: Date? = nil,
        isLoading: Bool = false,
        error: Error? = nil
    ) {
        self.stop = stop
        self.arrivals = arrivals
        self.scheduledDepartures = scheduledDepartures
        self.savedAt = savedAt
        self.lastUpdated = lastUpdated
        self.isLoading = isLoading
        self.error = error
    }
}

/// Formats transit models into concise, glanceable CarPlay strings.
struct CarPlayFormatter {
    let formatters: Formatters
    let now: @Sendable () -> Date

    init(formatters: Formatters, now: @escaping @Sendable () -> Date = { Date() }) {
        self.formatters = formatters
        self.now = now
    }

    /// Maps a transit route type to an SF Symbol suitable for CarPlay list rows.
    func symbolName(for routeType: Route.RouteType) -> String {
        switch routeType {
        case .ferry:
            return "ferry.fill"
        case .lightRail, .subway, .rail, .cableCar, .gondola, .funicular:
            return "tram.fill"
        case .bus, .unknown:
            return "bus.fill"
        @unknown default:
            return "bus.fill"
        }
    }

    /// Formats the subtitle for a bookmark item, surfacing live countdowns or offline saved state.
    func bookmarkDetailText(for state: CarPlayBookmarkRowState) -> String {
        let currentTime = now()

        guard state.bookmark.isTripBookmark else {
            return Formatters.formattedRoutes(state.bookmark.stop.routes, limit: 4)
                ?? Formatters.formattedCodeAndDirection(stop: state.bookmark.stop)
        }

        let upcomingArrivals = state.arrivals
            .filter { $0.temporalState(at: currentTime) != .past }
            .sorted { $0.arrivalDepartureDate < $1.arrivalDepartureDate }

        if let firstArrival = upcomingArrivals.first {
            let countdowns = upcomingArrivals
                .prefix(2)
                .map { formatters.shortFormattedTime(until: $0, now: currentTime) }
                .joined(separator: ", ")

            if let savedAt = state.savedAt {
                let savedTime = formatters.formattedClockTime(savedAt)
                return "\(countdowns) · \(CarPlayStrings.offlineSaved(time: savedTime))"
            }

            let nextClockTime = formatters.formattedClockTime(firstArrival.arrivalDepartureDate)
            return "\(countdowns) · \(nextClockTime)"
        }

        if let savedAt = state.savedAt {
            let upcomingScheduled = state.scheduledDepartures
                .filter { $0.minutes(from: currentTime) >= 0 }
                .sorted { $0.date < $1.date }

            if let nextScheduled = upcomingScheduled.first {
                let countdown = Formatters.shortMinutesText(nextScheduled.minutes(from: currentTime))
                return "\(countdown) · \(CarPlayStrings.offlineTimetable)"
            }

            let savedTime = formatters.formattedClockTime(savedAt)
            return CarPlayStrings.offlineSaved(time: savedTime)
        }

        if state.hasFetchedData {
            return CarPlayStrings.noUpcomingDepartures
        }

        if state.hasFailed {
            return CarPlayStrings.arrivalsUnavailable
        }

        return Strings.loading
    }

    /// Formats distance and served routes for a nearby stop item.
    func nearbyStopDetailText(for stop: Stop, distance: CLLocationDistance?) -> String {
        var parts: [String] = []
        if let distance {
            parts.append(formatters.distanceFormatter.string(fromDistance: distance))
        }

        if let routes = Formatters.formattedRoutes(stop.routes, limit: 4) {
            parts.append(routes)
        } else {
            parts.append(Formatters.formattedCodeAndDirection(stop: stop))
        }

        return parts.joined(separator: " · ")
    }

    /// Formats the primary title for a live `ArrivalDeparture` row.
    func departureTitle(for arrivalDeparture: ArrivalDeparture) -> String {
        let routeAndHeadsign = arrivalDeparture.routeAndHeadsign
        return routeAndHeadsign.isEmpty ? arrivalDeparture.routeDisplayName : routeAndHeadsign
    }

    /// Formats the countdown, clock time, and schedule adherence for a live `ArrivalDeparture` row.
    func departureDetailText(for arrivalDeparture: ArrivalDeparture) -> String {
        let currentTime = now()
        let countdown = formatters.shortFormattedTime(until: arrivalDeparture, now: currentTime)
        let clock = formatters.formattedClockTime(arrivalDeparture.arrivalDepartureDate)
        let deviation = formatters.deviationLabel(for: arrivalDeparture, now: currentTime)
        return "\(countdown) (\(clock)) · \(deviation)"
    }

    /// Formats the primary title for an offline timetable `ScheduledDeparture` row.
    func scheduledDepartureTitle(for departure: ScheduledDeparture) -> String {
        if let shortName = departure.route?.shortName, !shortName.isEmpty {
            return departure.tripHeadsign.isEmpty ? shortName : "\(shortName) - \(departure.tripHeadsign)"
        }
        return departure.tripHeadsign.isEmpty ? departure.routeID : departure.tripHeadsign
    }

    /// Formats the countdown, clock time, and scheduled label for an offline timetable row.
    func scheduledDepartureDetailText(for departure: ScheduledDeparture) -> String {
        let currentTime = now()
        let countdown = Formatters.shortMinutesText(departure.minutes(from: currentTime))
        let clock = formatters.formattedClockTime(departure.date)
        return "\(countdown) (\(clock)) · \(Strings.scheduledNotRealTime)"
    }
}

/// Builds `CPListSection` and `CPListItem` hierarchies for CarPlay list templates.
struct CarPlayListBuilder {
    let formatter: CarPlayFormatter

    /// Builds Favorites/Bookmarks sections preserving groups and pinned-first ordering.
    func buildFavoritesSections(
        groups: [BookmarkGroup],
        groupedBookmarks: [UUID?: [Bookmark]],
        rowStates: [UUID: CarPlayBookmarkRowState],
        onSelectBookmark: @escaping (Bookmark) -> Void
    ) -> [CPListSection] {
        var sections: [CPListSection] = []

        for group in groups {
            let bookmarks = prioritizedBookmarks(groupedBookmarks[group.id] ?? [])
            guard !bookmarks.isEmpty else { continue }
            let items = bookmarks.map { bookmarkListItem(for: $0, state: rowStates[$0.id], onSelect: onSelectBookmark) }
            sections.append(CPListSection(items: items, header: group.name, sectionIndexTitle: nil))
        }

        let ungrouped = prioritizedBookmarks(groupedBookmarks[nil] ?? [])
        if !ungrouped.isEmpty {
            let items = ungrouped.map { bookmarkListItem(for: $0, state: rowStates[$0.id], onSelect: onSelectBookmark) }
            let header = sections.isEmpty ? nil : CarPlayStrings.otherBookmarksSectionTitle
            sections.append(CPListSection(items: items, header: header, sectionIndexTitle: nil))
        }

        return sections
    }

    /// Builds the Nearby Stops section sorted as provided by `NearbyStopsLoader`.
    func buildNearbyStopSections(
        stops: [Stop],
        origin: CLLocation?,
        onSelectStop: @escaping (Stop) -> Void
    ) -> [CPListSection] {
        guard !stops.isEmpty else { return [] }

        let items = stops.map { stop in
            let distance = origin.map { stop.location.distance(from: $0) }
            let item = CPListItem(
                text: Formatters.formattedTitle(stop: stop),
                detailText: formatter.nearbyStopDetailText(for: stop, distance: distance),
                image: UIImage(systemName: formatter.symbolName(for: stop.prioritizedRouteTypeForDisplay)),
                accessoryImage: nil,
                accessoryType: .disclosureIndicator
            )
            item.userInfo = stop.id
            item.handler = { _, completion in
                onSelectStop(stop)
                completion()
            }
            return item
        }

        return [CPListSection(items: items)]
    }

    /// Builds live (and optional offline timetable) departure sections for a stop.
    func buildStopDepartureSections(
        state: CarPlayStopDeparturesState,
        filter: ArrivalDepartureFilter
    ) -> [CPListSection] {
        let currentTime = formatter.now()
        let visibleArrivals = state.arrivals
            .filter(by: filter)
            .filter { $0.temporalState(at: currentTime) != .past }
            .sorted { $0.arrivalDepartureDate < $1.arrivalDepartureDate }

        let visibleScheduled: [ScheduledDeparture] = if filter == .estimatedOnly {
            []
        } else {
            state.scheduledDepartures
                .filter { $0.minutes(from: currentTime) >= 0 }
                .sorted { $0.date < $1.date }
        }

        var sections: [CPListSection] = []

        if !visibleArrivals.isEmpty {
            let header: String = if let savedAt = state.savedAt {
                CarPlayStrings.offlineSaved(time: formatter.formatters.formattedClockTime(savedAt))
            } else {
                Formatters.formattedCodeAndDirection(stop: state.stop)
            }

            let items = visibleArrivals.map { arrival in
                let routeType = arrival.route?.routeType ?? state.stop.prioritizedRouteTypeForDisplay
                let item = CPListItem(
                    text: formatter.departureTitle(for: arrival),
                    detailText: formatter.departureDetailText(for: arrival),
                    image: UIImage(systemName: formatter.symbolName(for: routeType)),
                    accessoryImage: nil,
                    accessoryType: .none
                )
                item.userInfo = arrival.id
                return item
            }

            sections.append(CPListSection(items: items, header: header, sectionIndexTitle: nil))
        }

        if !visibleScheduled.isEmpty && (visibleArrivals.isEmpty || state.savedAt != nil) {
            let items = visibleScheduled.map { departure in
                let routeType = departure.route?.routeType ?? state.stop.prioritizedRouteTypeForDisplay
                let item = CPListItem(
                    text: formatter.scheduledDepartureTitle(for: departure),
                    detailText: formatter.scheduledDepartureDetailText(for: departure),
                    image: UIImage(systemName: formatter.symbolName(for: routeType)),
                    accessoryImage: nil,
                    accessoryType: .none
                )
                item.userInfo = departure.tripID
                return item
            }

            sections.append(CPListSection(items: items, header: CarPlayStrings.offlineTimetable, sectionIndexTitle: nil))
        }

        return sections
    }

    private func prioritizedBookmarks(_ bookmarks: [Bookmark]) -> [Bookmark] {
        let pinned = bookmarks.filter(\.isPinned)
        let regular = bookmarks.filter { !$0.isPinned }
        return pinned + regular
    }

    private func bookmarkListItem(
        for bookmark: Bookmark,
        state: CarPlayBookmarkRowState?,
        onSelect: @escaping (Bookmark) -> Void
    ) -> CPListItem {
        let resolvedState = state ?? CarPlayBookmarkRowState(bookmark: bookmark)
        let item = CPListItem(
            text: bookmark.name,
            detailText: formatter.bookmarkDetailText(for: resolvedState),
            image: UIImage(systemName: formatter.symbolName(for: bookmark.stop.prioritizedRouteTypeForDisplay)),
            accessoryImage: nil,
            accessoryType: .disclosureIndicator
        )
        item.userInfo = bookmark.id.uuidString
        item.handler = { _, completion in
            onSelect(bookmark)
            completion()
        }
        return item
    }
}
#endif
