//
//  BookmarkRowViewModel.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// A section of the Bookmarks list: one bookmark group, the ungrouped bucket,
/// or the single distance-sorted bucket. `id` values match the section IDs
/// the old UIKit Bookmarks list used (group UUID string, `"unknown_group"`,
/// `"distance_sorted_group"`) so collapse state persisted by the old screen
/// carries over unchanged.
struct BookmarkListSection: Identifiable, Equatable {
    let id: String
    /// The header text, or `nil` for no header: the ungrouped bucket when it is
    /// the only section, where "Bookmarks" would repeat the sheet's title.
    let title: String?
    let rows: [BookmarkRowViewModel]
}

/// What a destination bookmark's card says about arriving at the destination.
enum BookmarkDestinationStatus: Equatable {
    /// The next departure's trip schedule hasn't loaded yet.
    case loading

    /// The next departure reaches the destination at this time.
    case arrives(DestinationArrival)

    /// None of the upcoming departures stop at the destination.
    case notServed
}

/// Immutable per-row snapshot for the Bookmarks list, built by
/// `BookmarksViewModel.rebuildSections()` from a `Bookmark` plus the data
/// loader's current arrival/departures. Views receive plain values only.
struct BookmarkRowViewModel: Identifiable, Equatable {
    /// The backing bookmark, kept for the navigation/edit/delete/track
    /// callbacks. Reference type — equality is never defined over this object,
    /// only over all of the copied value fields below.
    let bookmark: Bookmark

    let id: UUID
    let name: String
    let stopID: StopID
    let isTripBookmark: Bool
    let isFavorite: Bool

    /// Whether the user pinned this bookmark to the top of the home sheet's
    /// bookmarks section. Carried into the row so the cell can show the glyph and
    /// the context menu can offer the right verb.
    let isPinned: Bool

    let routeShortName: String?

    /// Upcoming arrival/departures: a trip bookmark's route, or every route at
    /// a whole-stop bookmark's stop, as `init(stopBookmark:loader:application:)`
    /// lists them. Empty until data lands.
    let arrivalDepartures: [ArrivalDeparture]

    /// `true` once an arrival fetch for this bookmark's stop has completed, so
    /// the card can distinguish "Loading…" from "loaded, but no upcoming
    /// departures".
    let hasLoadedArrivalData: Bool

    /// `true` when a whole-stop bookmark's latest fetch failed with nothing
    /// saved to show, so its row says so under the departures from the fetch
    /// before. Always `false` for trip bookmarks, whose cards leave the
    /// failure to the error alert.
    let fetchFailed: Bool

    /// Whether the row needs a periodic clock tick to keep countdowns current:
    /// any row showing departures (even online, when a refresh brings back equal
    /// schedule data and `sections` doesn't change), offline saved arrivals, or
    /// a failed whole-stop fetch.
    var redrawsWithClock: Bool {
        !arrivalDepartures.isEmpty || !scheduledDepartures.isEmpty || savedArrivalsDate != nil || fetchFailed
    }

    /// When the departures shown were saved, if the device couldn't reach the
    /// server and saved ones stand in for live data; `nil` while they're live.
    let savedArrivalsDate: Date?

    /// Departures from the stop's saved timetable, for once the saved
    /// real-time departures run out; see `upcomingScheduledDepartures`.
    /// Leaves out trips among the saved departures, which carry predictions
    /// the timetable doesn't. Always empty while online.
    let scheduledDepartures: [ScheduledDeparture]

    /// The timetable departures to show now: none while a saved real-time
    /// departure is still to come, and only those that haven't left. Worked
    /// out when drawn, so the card moves to the timetable the moment its last
    /// saved departure leaves, not at the next refresh.
    var upcomingScheduledDepartures: [ScheduledDeparture] {
        guard upcomingArrivalDepartures.isEmpty else { return [] }
        return scheduledDepartures.filter { $0.minutes >= 0 }
    }

    /// Whether the card shows the timetable rather than real-time departures.
    var isShowingTimetable: Bool { !upcomingScheduledDepartures.isEmpty }

    /// The departures to show now. Offline, the card redraws between refreshes
    /// as the minutes count down, so a saved departure can leave before the
    /// next refresh drops it; it goes as soon as it has. A stop bookmark's row
    /// never lists a departure that has left.
    var upcomingArrivalDepartures: [ArrivalDeparture] {
        guard savedArrivalsDate != nil || !isTripBookmark else { return arrivalDepartures }
        return arrivalDepartures.filter { $0.temporalState != .past }
    }

    /// Trip IDs whose displayed minutes changed in the latest refresh; the card
    /// flashes those badges when displayed.
    let highlightedTripIDs: Set<TripIdentifier>

    /// Formatted route list ("10, 21, 49") for whole-stop bookmark rows, shown
    /// while there are no departures to list; `nil` for trip bookmarks.
    let routesSubtitle: String?

    /// The destination stop's name for a bookmark that tracks one; `nil` otherwise.
    let destinationStopName: String?

    /// Arrival at the destination for the first departure in `arrivalDepartures`.
    /// `nil` for bookmarks without a destination, and while there are no departures.
    let destinationStatus: BookmarkDestinationStatus?

    /// The agency alerts active now that concern this bookmark, newest first;
    /// see `AgencyAlertIndex.alerts(for:showingRoute:activeAt:)`. Looked up
    /// again on every rebuild and whenever the store's alerts change, so one
    /// that has ended goes.
    private(set) var serviceAlerts: [AgencyAlert]

    /// - Parameter destinationLookup: For a bookmark with a destination, reports
    ///   whether each departure reaches it. Departures known not to reach it are
    ///   dropped, so the card never offers a bus that won't get the rider home.
    init(
        bookmark: Bookmark,
        arrivalDepartures: [ArrivalDeparture],
        highlightedTripIDs: Set<TripIdentifier>,
        hasLoadedArrivalData: Bool = false,
        fetchFailed: Bool = false,
        savedArrivalsDate: Date? = nil,
        scheduledDepartures: [ScheduledDeparture] = [],
        destinationLookup: ((ArrivalDeparture) -> DestinationArrivalLookup)? = nil,
        serviceAlerts: [AgencyAlert] = []
    ) {
        self.bookmark = bookmark
        self.id = bookmark.id
        self.name = bookmark.name
        self.stopID = bookmark.stopID
        self.isTripBookmark = bookmark.isTripBookmark
        self.isFavorite = bookmark.isFavorite
        self.isPinned = bookmark.isPinned
        self.routeShortName = bookmark.routeShortName

        if bookmark.hasDestination, let destinationLookup {
            let lookups = arrivalDepartures.map { ($0, destinationLookup($0)) }
            let reachable = lookups.filter { $0.1 != .notServed }
            self.arrivalDepartures = reachable.map(\.0)
            self.destinationStopName = bookmark.destinationStopName

            switch reachable.first?.1 {
            case _ where savedArrivalsDate != nil:
                // Offline: the schedule can't load until the connection is
                // back, so a spinner would never resolve, and a time cached
                // from an earlier fetch was worked out from live data.
                self.destinationStatus = nil
            case .arrives(let arrival):
                self.destinationStatus = .arrives(arrival)
            case .pending:
                self.destinationStatus = .loading
            case .unavailable:
                // The schedule couldn't be loaded; the departure still stands,
                // so show it without an arrival line rather than a spinner
                // that will never resolve.
                self.destinationStatus = nil
            case .notServed, nil:
                self.destinationStatus = lookups.isEmpty ? nil : .notServed
            }
        } else {
            self.arrivalDepartures = arrivalDepartures
            self.destinationStopName = bookmark.hasDestination ? bookmark.destinationStopName : nil
            self.destinationStatus = nil
        }
        self.hasLoadedArrivalData = hasLoadedArrivalData
        self.fetchFailed = !bookmark.isTripBookmark && fetchFailed
        self.savedArrivalsDate = savedArrivalsDate
        if savedArrivalsDate != nil {
            self.scheduledDepartures = ScheduledDeparture.excludingSavedVisits(
                matching: self.arrivalDepartures,
                from: scheduledDepartures
            )
        } else {
            self.scheduledDepartures = []
        }
        self.highlightedTripIDs = highlightedTripIDs
        self.routesSubtitle = bookmark.isTripBookmark ? nil : Formatters.formattedRoutes(bookmark.stop.routes)
        self.serviceAlerts = serviceAlerts
    }

    static func == (lhs: BookmarkRowViewModel, rhs: BookmarkRowViewModel) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.stopID == rhs.stopID &&
        lhs.isTripBookmark == rhs.isTripBookmark &&
        lhs.isFavorite == rhs.isFavorite &&
        lhs.isPinned == rhs.isPinned &&
        lhs.routeShortName == rhs.routeShortName &&
        lhs.arrivalDepartures == rhs.arrivalDepartures &&
        lhs.hasLoadedArrivalData == rhs.hasLoadedArrivalData &&
        lhs.fetchFailed == rhs.fetchFailed &&
        lhs.savedArrivalsDate == rhs.savedArrivalsDate &&
        lhs.scheduledDepartures == rhs.scheduledDepartures &&
        lhs.highlightedTripIDs == rhs.highlightedTripIDs &&
        lhs.routesSubtitle == rhs.routesSubtitle &&
        lhs.destinationStopName == rhs.destinationStopName &&
        lhs.destinationStatus == rhs.destinationStatus &&
        sameAlerts(lhs.serviceAlerts, rhs.serviceAlerts)
    }

    /// By identity: the store makes new alerts at each fetch, and an agency can
    /// change an alert's text and keep its ID, so equal IDs aren't enough.
    private static func sameAlerts(_ lhs: [AgencyAlert], _ rhs: [AgencyAlert]) -> Bool {
        lhs.elementsEqual(rhs) { $0 === $1 }
    }

    /// This row with `alerts` in place of its own: for when the store's alerts
    /// change and nothing else about the row has.
    func replacingServiceAlerts(_ alerts: [AgencyAlert]) -> BookmarkRowViewModel {
        var row = self
        row.serviceAlerts = alerts
        return row
    }

    /// Rider-facing text for the route pill on bookmark cards. Prefers a non-blank
    /// `routeShortName`, then falls back through the first upcoming live or saved
    /// departure's route name before using `name` so long-name-only routes don't
    /// render a blank badge.
    private static func nonBlank(_ value: String?) -> String? {
        String.nilifyBlankValue(value?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var routeBadgeName: String {
        if let shortName = Self.nonBlank(routeShortName) {
            return shortName
        }
        if let arrivalName = Self.nonBlank(upcomingArrivalDepartures.first?.routeDisplayName)
            ?? Self.nonBlank(arrivalDepartures.first?.routeDisplayName) {
            return arrivalName
        }
        if let scheduled = upcomingScheduledDepartures.first {
            return Self.nonBlank(scheduled.route?.displayName)
                ?? Self.nonBlank(scheduled.routeID)
                ?? name
        }
        return name
    }
}

// MARK: - Whole-Stop Bookmarks

/// One line of a whole-stop bookmark's departures: "8 - Downtown" and its
/// countdown, which wears the departure's adherence colour.
struct StopBookmarkDeparture {
    let routeAndHeadsign: String
    /// "7m", or "NOW".
    let countdown: String
    let status: DepartureStatus
    /// The line as VoiceOver says it, in the widget's words: "8 - Downtown,
    /// Departs in 7 min, departs 2 min late".
    let spokenText: String
}

extension BookmarkRowViewModel {
    /// A whole-stop bookmark's row: every route's next departures at the stop,
    /// as Siri lists them (`NextDeparturesLoader.boardable`), with the rider's
    /// arrival and departure filter and the stop's hidden routes. The saved
    /// timetable and the alerts leave out the same routes; the filter,
    /// real-time or schedule, has nothing to choose there. No departure flashes.
    init(stopBookmark bookmark: Bookmark, loader: BookmarkDataLoader, application: Application) {
        let stopID = bookmark.stopID
        let preferences = application.currentRegion.map { application.stopPreferencesDataStore.preferences(stopID: stopID, region: $0) } ?? StopPreferences()
        let stopRouteIDs = (bookmark.stop.routes ?? []).map(\.id)
        let isShown = NextDeparturesLoader.shownRoutes(preferences: preferences, stopRouteIDs: stopRouteIDs)
        self.init(
            bookmark: bookmark,
            arrivalDepartures: NextDeparturesLoader.boardable(
                loader.departures(forStopID: stopID),
                filter: application.effectiveArrivalDepartureFilter,
                preferences: preferences,
                stopRouteIDs: stopRouteIDs
            ),
            highlightedTripIDs: [],
            hasLoadedArrivalData: loader.hasFetchedData(forStopID: stopID),
            fetchFailed: loader.fetchFailed(forStopID: stopID),
            savedArrivalsDate: loader.savedArrivalsDate(forStopID: stopID),
            scheduledDepartures: loader.scheduledDepartures(forStopID: stopID).filter { isShown($0.routeID) },
            serviceAlerts: application.alertsStore.alertIndex.alerts(for: bookmark, showingRoute: isShown)
        )
    }

    /// The departure lines a whole-stop bookmark's row shows now, at most
    /// `limit`: its departures, or offline once those have left, the
    /// timetable's. Worked out when drawn, as the minutes count down. Empty
    /// for a trip bookmark.
    func stopDepartureLines(limit: Int, formatters: Formatters) -> [StopBookmarkDeparture] {
        guard !isTripBookmark else { return [] }
        if isShowingTimetable {
            return upcomingScheduledDepartures.prefix(limit).map { departure in
                StopBookmarkDeparture(
                    routeAndHeadsign: departure.routeAndHeadsign,
                    countdown: formatters.shortFormattedTime(until: departure),
                    status: BookmarkCardView.timetableStatus,
                    spokenText: "\(departure.routeAndHeadsign), \(formatters.explanation(from: departure)), \(Strings.scheduledNotRealTime)"
                )
            }
        }
        return upcomingArrivalDepartures.prefix(limit).map { departure in
            StopBookmarkDeparture(
                routeAndHeadsign: departure.routeAndHeadsign,
                countdown: formatters.shortFormattedTime(until: departure),
                status: DepartureStatus(arrivalDeparture: departure),
                spokenText: "\(departure.routeAndHeadsign), \(formatters.explanation(from: departure)), \(formatters.deviationLabel(for: departure))"
            )
        }
    }

    /// What a whole-stop bookmark's row says besides its departure lines:
    /// that the arrival times couldn't be loaded, under any lines left from
    /// the fetch before, or with no lines, "Loading..." or "No upcoming
    /// departures". `nil` offline, where the saved-departures line says it
    /// all, as on a trip bookmark's card.
    func stopStatusText(hasLines: Bool) -> String? {
        guard !isTripBookmark else { return nil }
        if fetchFailed {
            return ErrorReport.Subject.arrivalTimes.title
        }
        guard !hasLines, savedArrivalsDate == nil else { return nil }
        return BookmarkCardView.noDeparturesMessage(hasLoadedArrivalData: hasLoadedArrivalData)
    }
}
