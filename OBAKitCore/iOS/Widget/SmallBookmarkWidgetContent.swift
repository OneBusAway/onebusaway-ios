//
//  SmallBookmarkWidgetContent.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

#if os(iOS)

import Foundation

/// What the small bookmarks widget shows for its bookmark in one timeline entry:
/// the next few departures, or a line saying why there are none.
///
/// It chooses the way the larger widget's rows (`WidgetRowView`) do. Real-time
/// or saved departures come first. Offline, once the saved ones have all left,
/// the saved timetable takes over. A fetch that worked and found nothing says
/// so, but saved data can't say nothing is coming, so offline it reads as no
/// data, as a failed fetch does.
///
/// Everything is worked out at the entry's date, not when the view is drawn:
/// WidgetKit draws entries ahead of time.
public struct SmallBookmarkWidgetContent: Equatable, Sendable {
    public struct Departure: Equatable, Identifiable, Sendable {
        public let id: String
        /// "44 - Ballard", or whichever of the two is known.
        public let routeAndHeadsign: String
        /// When it leaves, or arrives at a drop-off only stop.
        public let date: Date
        public let scheduleStatus: ScheduleStatus
        public let isRealTime: Bool
        /// The countdown as it reads at the entry's date, such as "8m" or "NOW".
        /// What the dimmed screen draws, where a ticking `Text` shows a placeholder.
        public let countdownText: String
        /// In its final minute at the entry's date, so `countdownText` reads "NOW".
        /// The lit screen draws `countdownText` then too: a ticking `Text` would
        /// read "0m", and the two screens would disagree.
        public let isDue: Bool
        /// What VoiceOver reads at the entry's date: the route, when, and how it's running.
        public let accessibilityLabel: String
    }

    public enum Body: Equatable, Sendable {
        /// Soonest first, at most `maximumDepartures`, never empty.
        case departures([Departure])
        case message(String)
    }

    /// One large countdown and the two after it fill a small widget.
    public static let maximumDepartures = 3

    public let title: String
    public let body: Body

    /// - Parameters:
    ///   - title: The bookmark's name.
    ///   - departures: The bookmark's departures from the entry: absent when
    ///     there is no data, empty when the fetch found nothing.
    ///   - scheduledDepartures: Offline only, nil while live: the bookmark's
    ///     saved timetable.
    ///   - entryDate: The timeline entry's date.
    ///   - hasVerifiedDepartureWindow: Whether the request still covers the hour after `entryDate`.
    public init(
        title: String,
        departures: [ArrivalDeparture]?,
        scheduledDepartures: [ScheduledDeparture]?,
        at entryDate: Date,
        formatters: Formatters,
        hasVerifiedDepartureWindow: Bool = true
    ) {
        self.title = title

        let upcoming = (departures ?? [])
            .filter { $0.arrivalDepartureDate > entryDate }
            .sorted { $0.arrivalDepartureDate < $1.arrivalDepartureDate }
        if !upcoming.isEmpty {
            body = .departures(upcoming.prefix(Self.maximumDepartures).map {
                Self.departure($0, at: entryDate, formatters: formatters)
            })
            return
        }

        let timetable = (scheduledDepartures ?? [])
            .filter { $0.date > entryDate }
            .sorted { $0.date < $1.date }
        if !timetable.isEmpty {
            body = .departures(timetable.prefix(Self.maximumDepartures).map {
                Self.departure($0, at: entryDate, formatters: formatters)
            })
            return
        }

        if departures != nil, scheduledDepartures == nil, hasVerifiedDepartureWindow {
            body = .message(WidgetStrings.noDepartures(inNextMinutes: WidgetTimelinePlanner.noDeparturesMessageWindowMinutes))
        } else {
            body = .message(WidgetStrings.tapForMoreInformation)
        }
    }

    private static func departure(_ arrivalDeparture: ArrivalDeparture, at entryDate: Date, formatters: Formatters) -> Departure {
        let explanation = formatters.explanation(from: arrivalDeparture, now: entryDate)
        let deviation = formatters.deviationLabel(for: arrivalDeparture, now: entryDate)
        let temporalState = arrivalDeparture.temporalState(at: entryDate)
        return Departure(
            id: "\(arrivalDeparture.tripID)-\(arrivalDeparture.arrivalDepartureDate.timeIntervalSince1970)",
            routeAndHeadsign: arrivalDeparture.routeAndHeadsign,
            date: arrivalDeparture.arrivalDepartureDate,
            scheduleStatus: arrivalDeparture.scheduleStatus,
            isRealTime: arrivalDeparture.predicted,
            countdownText: formatters.shortFormattedTime(
                untilMinutes: arrivalDeparture.arrivalDepartureMinutes(from: entryDate),
                temporalState: temporalState
            ),
            isDue: temporalState == .present,
            accessibilityLabel: "\(arrivalDeparture.routeAndHeadsign), \(explanation), \(deviation)"
        )
    }

    /// Gray and never real-time: nothing tracks a timetable time.
    private static func departure(_ scheduled: ScheduledDeparture, at entryDate: Date, formatters: Formatters) -> Departure {
        let routeAndHeadsign = [scheduled.route?.shortName, scheduled.tripHeadsign]
            .compactMap { String.nilifyBlankValue($0) }
            .joined(separator: " - ")
        let minutes = scheduled.minutes(from: entryDate)
        let temporalState: TemporalState = minutes < 0 ? .past : (minutes == 0 ? .present : .future)
        let explanation = formatters.explanationForArrivalDeparture(
            tempuraState: temporalState,
            arrivalDepartureStatus: .departing,
            arrivalDepartureMinutes: minutes
        )
        return Departure(
            id: "\(scheduled.tripID)-\(scheduled.date.timeIntervalSince1970)",
            routeAndHeadsign: routeAndHeadsign,
            date: scheduled.date,
            scheduleStatus: .unknown,
            isRealTime: false,
            countdownText: formatters.shortFormattedTime(untilMinutes: minutes, temporalState: temporalState),
            isDue: temporalState == .present,
            accessibilityLabel: "\(routeAndHeadsign), \(explanation), \(Strings.scheduledNotRealTime)"
        )
    }
}

#endif // os(iOS)
