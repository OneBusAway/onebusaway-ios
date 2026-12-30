//
//  TransitAlertTimeframe.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// One stretch of time in which a service alert is in effect.
public struct TransitAlertActivePeriod: Hashable, Sendable {
    /// When the alert takes effect, or `nil` when the feed gives no start.
    public let start: Date?

    /// When the alert stops applying, or `nil` when it has no end.
    public let end: Date?

    /// Returns `nil` for a period that ends before it starts, which some feeds send.
    init?(start: Date?, end: Date?) {
        if let start, let end, end < start {
            return nil
        }
        self.start = start
        self.end = end
    }
}

/// Says when a service alert applies, in the words a rider reads on the alert page.
///
/// Times are shown in `timeZone`, the zone the app shows every clock time in: the
/// region's, when the rider has turned that on. A time gets the same zone badge an
/// arrival time does when the phone's offset differs. See
/// docs/region-timezone-display.md.
public struct TransitAlertTimeframe {
    private let timeZone: TimeZone
    private let deviceTimeZone: TimeZone
    private let locale: Locale
    private let calendar: Calendar

    public init(timeZone: TimeZone, locale: Locale = .current, deviceTimeZone: TimeZone = .current) {
        self.timeZone = timeZone
        self.deviceTimeZone = deviceTimeZone
        self.locale = locale

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    /// One line for each period that is in effect or still to come, earliest first.
    ///
    /// A period in effect now reads "In effect until" its end, or "In effect since"
    /// its start when it has no end. A later one reads as a date range, or "Starts"
    /// when it has no end. When every period is over, the one line says when the
    /// last one ended. Empty when the alert gives no time at all.
    public func lines(for periods: [TransitAlertActivePeriod], now: Date) -> [String] {
        // A period open at both ends says nothing a rider can use.
        var seen: Set<TransitAlertActivePeriod> = []
        let bounded = periods
            .filter { ($0.start != nil || $0.end != nil) && seen.insert($0).inserted }
            .sorted { ($0.start ?? .distantPast, $0.end ?? .distantFuture) < ($1.start ?? .distantPast, $1.end ?? .distantFuture) }
        guard !bounded.isEmpty else { return [] }

        let remaining = bounded.filter { period in
            guard let end = period.end else { return true }
            return now < end
        }

        guard !remaining.isEmpty else {
            // An open-ended period keeps the alert active, so never say it ended.
            if periods.contains(where: { $0.start == nil && $0.end == nil }) {
                return []
            }
            // Every period here has an end, or it would still be remaining.
            let lastEnd = bounded.compactMap(\.end).max() ?? now
            return [String(format: Self.endedFormat, dateText(lastEnd, now: now))]
        }

        return remaining.map { line(for: $0, now: now) }
    }

    private func line(for period: TransitAlertActivePeriod, now: Date) -> String {
        if let start = period.start, start > now {
            guard let end = period.end else {
                return String(format: Self.startsFormat, dateText(start, now: now))
            }
            return rangeText(from: start, to: end, now: now)
        }

        if let end = period.end {
            return String(format: Self.untilFormat, dateText(end, now: now))
        }

        // In effect with no end: `lines(for:now:)` keeps only periods with a start here.
        return String(format: Self.sinceFormat, dateText(period.start ?? now, now: now))
    }

    // MARK: - Dates

    private func dateText(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate(template(for: [date], now: now))
        return badged(formatter.string(from: date), at: date)
    }

    private func rangeText(from start: Date, to end: Date, now: Date) -> String {
        let dateTemplate = template(for: [start, end], now: now)
        if timeZone.secondsFromGMT(for: start) != timeZone.secondsFromGMT(for: end) {
            // An interval formatter can collapse equal clock readings during
            // the repeated hour, even when the template includes a zone.
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.setLocalizedDateFormatFromTemplate(dateTemplate + "O")
            let first = Formatters.isolateBidirectionalSegment(formatter.string(from: start), locale: locale)
            let last = Formatters.isolateBidirectionalSegment(formatter.string(from: end), locale: locale)
            return Formatters.isolateRTLString("\(first) – \(last)", locale: locale)
        }

        let formatter = DateIntervalFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateTemplate = dateTemplate
        return badged(formatter.string(from: start, to: end), at: start)
    }

    /// Weekday, date and time, in English "Thu, Dec 24 at 3:00 AM"; with the year
    /// when a date falls outside the current one.
    private func template(for dates: [Date], now: Date) -> String {
        let thisYear = calendar.component(.year, from: now)
        let showsYear = dates.contains { calendar.component(.year, from: $0) != thisYear }
        return showsYear ? "yMMMEdjmm" : "MMMEdjmm"
    }

    private func badged(_ text: String, at date: Date) -> String {
        Formatters.appendingScheduleBadge(
            to: text,
            at: date,
            timeZone: timeZone,
            deviceTimeZone: deviceTimeZone,
            locale: locale
        )
    }

    // MARK: - Strings

    private static var untilFormat: String {
        OBALoc(
            "transit_alert.timeframe.until_fmt",
            value: "In effect until %@",
            comment: "When a service alert that applies now stops applying. The argument is a date and time, e.g. Sat, Dec 26 at 3:00 AM."
        )
    }

    private static var sinceFormat: String {
        OBALoc(
            "transit_alert.timeframe.since_fmt",
            value: "In effect since %@",
            comment: "When a service alert with no end date started applying. The argument is a date and time, e.g. Sat, Dec 26 at 3:00 AM."
        )
    }

    private static var startsFormat: String {
        OBALoc(
            "transit_alert.timeframe.starts_fmt",
            value: "Starts %@",
            comment: "When a future service alert with no end date starts applying. The argument is a date and time, e.g. Sat, Dec 26 at 3:00 AM."
        )
    }

    private static var endedFormat: String {
        OBALoc(
            "transit_alert.timeframe.ended_fmt",
            value: "Ended %@",
            comment: "When a service alert that no longer applies stopped applying. The argument is a date and time, e.g. Sat, Dec 26 at 3:00 AM."
        )
    }
}
