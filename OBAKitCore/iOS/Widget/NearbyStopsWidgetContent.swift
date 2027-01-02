//
//  NearbyStopsWidgetContent.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import Foundation

/// A stop the nearby stops widget lists: all it needs to show the stop and
/// fetch its arrivals, and all it saves.
public struct NearbyStopsWidgetStop: Codable, Equatable, Sendable {
    public let id: StopID
    public let name: String

    public init(id: StopID, name: String) {
        self.id = id
        self.name = name
    }

    public init(stop: Stop) {
        self.init(id: stop.id, name: stop.name)
    }
}

/// What one load of the nearby stops widget found, before it is cut into
/// timeline entries.
public enum NearbyStopsWidgetState: Sendable {
    /// The app has no region yet.
    case noRegion
    /// The rider hasn't let widgets use their location, so it isn't asked for.
    case locationNotAllowed
    /// Allowed, but there is no recent location, now or saved.
    case noLocation
    case outsideRegion(regionName: String)
    /// Neither the stops nor their arrivals could be loaded, live or saved.
    case failed
    case loaded(NearbyStopsWidgetData)

    /// The departures that change what the widget shows, for planning its timeline.
    ///
    /// A stop keeps its place until its last departure, and only then does the
    /// next one take it. So a farther stop's departures count from when enough
    /// nearer stops have run out, and earlier ones would only spend entries.
    /// - Parameter maximumStops: As in `NearbyStopsWidgetContent.init`.
    public func departureDates(maximumStops: Int) -> [Date] {
        guard case .loaded(let data) = self else { return [] }
        var lastDepartures = [Date]()
        return data.stops.flatMap { stop in
            let dates = (data.arrivals[stop.id] ?? []).map(\.arrivalDepartureDate)
            let shown = dates.filter { date in lastDepartures.count(where: { $0 >= date }) < maximumStops }
            if let last = dates.max() {
                lastDepartures.append(last)
            }
            return shown
        }
    }
}

public struct NearbyStopsWidgetData: Sendable {
    public let regionID: RegionIdentifier
    /// Nearest first, at most `NearbyDepartures.stopLimit`. Empty when no stop is near.
    public let stops: [NearbyStopsWidgetStop]
    /// Live or saved arrivals of the stops whose arrivals loaded.
    public let arrivals: [StopID: [ArrivalDeparture]]
    public let loadedAt: Date
    /// When the server couldn't be reached and some arrivals are saved ones:
    /// the oldest save.
    public let savedAt: Date?
    /// When the rider was at the location the stops were picked for.
    public let locatedAt: Date
    /// Precise Location is off, so the stops are the closest to a point that
    /// can be miles from the rider.
    public let isApproximate: Bool

    public init(
        regionID: RegionIdentifier,
        stops: [NearbyStopsWidgetStop],
        arrivals: [StopID: [ArrivalDeparture]],
        loadedAt: Date,
        savedAt: Date?,
        locatedAt: Date,
        isApproximate: Bool
    ) {
        self.regionID = regionID
        self.stops = stops
        self.arrivals = arrivals
        self.loadedAt = loadedAt
        self.savedAt = savedAt
        self.locatedAt = locatedAt
        self.isApproximate = isApproximate
    }
}

/// What the nearby stops widget shows in one timeline entry: the nearest stops
/// with departures coming, each with its next departures.
///
/// A stop's departures are picked by Home's Nearby rule
/// (`NearbyDepartures.next`): the next one of each route and headsign.
/// Everything is worked out at the entry's date, as `SmallBookmarkWidgetContent`
/// is, because WidgetKit draws entries ahead of time.
public struct NearbyStopsWidgetContent: Equatable, Sendable {
    public struct StopDepartures: Equatable, Identifiable, Sendable {
        public let id: StopID
        public let name: String
        /// Soonest first, never empty.
        public let departures: [Departure]
    }

    public struct Departure: Equatable, Identifiable, Sendable {
        public let departure: SmallBookmarkWidgetContent.Departure
        /// How it's running, in words: "departs 2 min late", or that it is
        /// only scheduled. The countdown's color says it too, but never alone.
        public let status: String

        public var id: String { departure.id }
    }

    public enum Body: Equatable, Sendable {
        /// Nearest first, never empty.
        case stops([StopDepartures])
        case message(String)
    }

    /// A location older than this is worth a note: the stops are where the
    /// rider was then.
    static let locationNoteAge: TimeInterval = 5 * 60

    /// When the data was loaded, or why it can't be trusted as live or close:
    /// saved while offline, or picked for an older or approximate location. Nil
    /// without data.
    public let header: String?
    /// The header is about the data's age, not just when it loaded. The small
    /// widget, with no room for a header, shows a clock for it.
    public let isStale: Bool
    /// The header is about the location being approximate. The small widget
    /// shows a symbol for it, as it does for old data.
    public let isApproximate: Bool
    public let body: Body

    /// - Parameters:
    ///   - maximumStops: The small widget shows 1, the medium one 2.
    ///   - departuresPerStop: The most departures listed for each stop.
    public init(
        state: NearbyStopsWidgetState,
        maximumStops: Int,
        departuresPerStop: Int,
        at entryDate: Date,
        formatters: Formatters
    ) {
        guard case .loaded(let data) = state else {
            header = nil
            isStale = false
            isApproximate = false
            body = .message(Self.message(for: state))
            return
        }

        let time = { formatters.timeFormatter.string(from: $0) }
        if let savedAt = data.savedAt {
            header = WidgetStrings.offlineSaved(at: time(savedAt))
            isStale = true
        } else if data.loadedAt.timeIntervalSince(data.locatedAt) > Self.locationNoteAge {
            header = WidgetStrings.nearbyLocationFrom(time(data.locatedAt))
            isStale = true
        } else {
            header = data.isApproximate ? WidgetStrings.nearbyApproximateLocation : WidgetStrings.lastUpdated(at: time(data.loadedAt))
            isStale = false
        }
        isApproximate = data.isApproximate && !isStale

        // Nearest first, skipping a stop with nothing coming.
        let stops = Array(data.stops.lazy
            .compactMap { stop in
                Self.stop(stop, arrivals: data.arrivals[stop.id] ?? [], departures: departuresPerStop, at: entryDate, formatters: formatters)
            }
            .prefix(max(0, maximumStops)))
        if !stops.isEmpty {
            body = .stops(stops)
        } else if data.stops.isEmpty {
            body = .message(WidgetStrings.nearbyNoStops)
        } else if data.arrivals.isEmpty || data.savedAt != nil {
            // Saved arrivals can't say nothing is coming, so offline that
            // reads as no data, as it does on the bookmarks widget.
            body = .message(WidgetStrings.tapForMoreInformation)
        } else {
            body = .message(WidgetStrings.noDepartures(inNextMinutes: SmallBookmarkWidgetContent.noDeparturesWindowMinutes))
        }
    }

    private static func message(for state: NearbyStopsWidgetState) -> String {
        switch state {
        case .noRegion: Strings.noTransitRegion
        case .locationNotAllowed: WidgetStrings.nearbyLocationNotAllowed
        case .noLocation: Strings.locationUnavailable
        case .outsideRegion(let regionName): WidgetStrings.nearbyOutsideRegion(regionName)
        case .failed, .loaded: WidgetStrings.tapForMoreInformation
        }
    }

    /// The stop with its next departures, or nil when none is coming.
    private static func stop(
        _ stop: NearbyStopsWidgetStop,
        arrivals: [ArrivalDeparture],
        departures limit: Int,
        at entryDate: Date,
        formatters: Formatters
    ) -> StopDepartures? {
        // Strictly after the entry's date, as `WidgetTimelinePlanner` dates an
        // entry at a departure to take that bus off the screen.
        let upcoming = WidgetTimelinePlanner.departures(arrivals, visibleAt: entryDate)
        let departures = NearbyDepartures.next(from: upcoming, at: entryDate).prefix(max(0, limit)).map {
            Departure(
                departure: SmallBookmarkWidgetContent.departure($0, at: entryDate, formatters: formatters),
                status: formatters.deviationLabel(for: $0, now: entryDate)
            )
        }
        return departures.isEmpty ? nil : StopDepartures(id: stop.id, name: stop.name, departures: departures)
    }
}

#endif // os(iOS)
