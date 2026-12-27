//
//  Formatters.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit

public extension Notification.Name {
    /// Posted after `Formatters.timeZone` changes so on-screen clock rows can
    /// redraw when the region zone lands asynchronously.
    static let formattersTimeZoneDidChange = Notification.Name("OBAFormattersTimeZoneDidChange")
}

public class Formatters: NSObject {
    let locale: Locale
    let themeColors: ThemeColors
    var calendar: Calendar

    /// Zone used for clock times (arrivals, trip times, transfer banners).
    ///
    /// Defaults to the device zone so existing tests and pre-region-load UI stay
    /// stable. When the rider opts in, `CoreApplication` replaces this with the
    /// region's dominant agency zone once `agencies-with-coverage` returns.
    public var timeZone: TimeZone = .autoupdatingCurrent {
        didSet {
            guard oldValue != timeZone else { return }
            applyTimeZoneToFormatters()
            NotificationCenter.default.post(name: .formattersTimeZoneDidChange, object: self)
        }
    }

    /// Creates a new `Formatters` object that will use the provided `Calendar` and `Locale` for locale-specific customization.
    ///
    /// - Note: You probably should pass in the `autoupdatingCurrent` instances of `Locale` and `Calendar` to this method.
    ///
    /// - Parameter locale: The current locale of the user's device.
    public init(locale: Locale, calendar: Calendar, themeColors: ThemeColors) {
        self.locale = locale
        self.calendar = calendar
        self.themeColors = themeColors
    }

    // MARK: - Bidirectional Text Helpers

    /// Returns `true` when `locale` uses a right-to-left character direction (such as Arabic or Hebrew).
    public static func isRightToLeft(locale: Locale) -> Bool {
        locale.language.characterDirection == .rightToLeft
    }

    /// Whether this formatter's `locale` uses a right-to-left character direction.
    public var isRightToLeft: Bool {
        Self.isRightToLeft(locale: locale)
    }

    /// Wraps an embedded token in Unicode First Strong Isolate markers (`FSI` ... `PDI`)
    /// when `locale` is right-to-left so mixed LTR/RTL runs (timezone badges, route codes)
    /// do not reorder surrounding punctuation under the Unicode Bidirectional Algorithm.
    public static func isolateBidirectionalSegment(_ text: String, locale: Locale) -> String {
        guard isRightToLeft(locale: locale), !text.isEmpty else { return text }
        if text.hasPrefix("\u{2068}") && text.hasSuffix("\u{2069}") {
            return text
        }
        return "\u{2068}\(text)\u{2069}"
    }

    /// Wraps a formatted string in Unicode Right-to-Left Isolate markers (`RLI` ... `PDI`)
    /// when `locale` is right-to-left so leading signs, shaped digits, and units stay anchored.
    public static func isolateRTLString(_ text: String, locale: Locale) -> String {
        guard isRightToLeft(locale: locale), !text.isEmpty else { return text }
        if text.hasPrefix("\u{2067}") && text.hasSuffix("\u{2069}") {
            return text
        }
        return "\u{2067}\(text)\u{2069}"
    }

    /// Applies RTL isolation using this formatter's locale.
    public func isolateRTLString(_ text: String) -> String {
        Self.isolateRTLString(text, locale: locale)
    }

    /// Passes `locale` to `String(format:)` only for RTL locales so Arabic numerals shape
    /// while LTR `%d` counts keep ungrouped digits (e.g. `Arrived 12345 min ago`).
    static func formattingLocale(for locale: Locale) -> Locale? {
        isRightToLeft(locale: locale) ? locale : nil
    }

    // MARK: - Distance Formatting

    /// Formats distances into human-readable strings that conform to the user's locale.
    public lazy var distanceFormatter: MKDistanceFormatter = {
        let formatter = MKDistanceFormatter()
        formatter.locale = locale
        return formatter
    }()

    /// Spells the unit out ("3.4 miles", never "3.4 mi") for VoiceOver, which
    /// reads an abbreviation letter by letter, or not at all. The nearby list
    /// and the rental sheets share it. `distanceFormatter` is for the screen.
    @MainActor public static let spokenDistanceFormatter: MKDistanceFormatter = {
        let formatter = MKDistanceFormatter()
        formatter.unitStyle = .full
        return formatter
    }()

    // MARK: - Formatted Times

    /// Returns a representation of `date` that varies depending on whether `date` happens to be from today or another day
    /// in ``timeZone``.
    ///
    /// For instance, if `date` is from today, the `String` returned will simply be the time. If `date` is from any other day, then
    /// the `String` returned will look something like "Formatted short date, 9:41".
    /// - Parameters:
    ///   - date: The date from which the return value will be created.
    ///   - now: Reference date for the today check. Defaults to the current date.
    ///   - deviceTimeZone: Time zone of the rider's device for schedule badge comparisons. Defaults to `.current`.
    public func contextualDateTimeString(
        _ date: Date,
        now: Date = Date(),
        deviceTimeZone: TimeZone = .current
    ) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return formattedClockTime(date, deviceTimeZone: deviceTimeZone)
        }
        else {
            return appendingScheduleBadge(to: shortDateTimeFormatter.string(from: date), at: date, deviceTimeZone: deviceTimeZone)
        }
    }

    /// Clock time in `timeZone`, with a parenthetical badge when the device
    /// offset differs. Same-offset riders see a bare time — issue #332.
    public func formattedClockTime(_ date: Date, deviceTimeZone: TimeZone = .current) -> String {
        appendingScheduleBadge(to: timeFormatter.string(from: date), at: date, deviceTimeZone: deviceTimeZone)
    }

    public func appendingScheduleBadge(to clock: String, at date: Date, deviceTimeZone: TimeZone = .current) -> String {
        Self.appendingScheduleBadge(to: clock, at: date, timeZone: timeZone, deviceTimeZone: deviceTimeZone, locale: locale)
    }

    /// The badge for a time formatted in `timeZone` by something other than a `Formatters`.
    static func appendingScheduleBadge(
        to clock: String,
        at date: Date,
        timeZone: TimeZone,
        deviceTimeZone: TimeZone,
        locale: Locale
    ) -> String {
        guard let badge = timeZone.scheduleBadge(at: date, versus: deviceTimeZone) else {
            return Self.isolateRTLString(clock, locale: locale)
        }
        return appendingScheduleBadge(to: clock, badge: badge, locale: locale)
    }

    static func appendingScheduleBadge(to clock: String, badge: String, locale: Locale) -> String {
        let isolatedClock = Self.isolateBidirectionalSegment(clock, locale: locale)
        let isolatedBadge = Self.isolateBidirectionalSegment(badge, locale: locale)
        let formatted = String(
            format: OBALoc(
                "timezone.clock_with_badge_fmt",
                value: "%1$@ (%2$@)",
                comment: "Clock time with a timezone badge, e.g. 4:00 PM (PST). First argument is the clock. Second is the badge."
            ),
            locale: Self.formattingLocale(for: locale),
            isolatedClock,
            isolatedBadge
        )
        return Self.isolateRTLString(formatted, locale: locale)
    }

    private func applyTimeZoneToFormatters() {
        calendar.timeZone = timeZone
        timeFormatter.timeZone = timeZone
        shortDateTimeFormatter.timeZone = timeZone
        dateIntervalFormatter.timeZone = timeZone
    }

    /// Converts a date into a human-readable date/time string that conforms to the user's locale.
    public lazy var shortDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.locale = locale
        formatter.timeZone = timeZone

        return formatter
    }()

    /// Converts a date into a human-readable time string that conforms to the user's locale.
    ///
    /// Zoned to the region, and deliberately unbadged. Reach for
    /// ``formattedClockTime(_:deviceTimeZone:)`` instead whenever a clock stands on
    /// its own — a single arrival, a row a rider reads without surrounding times —
    /// because there a region-zone time is indistinguishable from a local one.
    ///
    /// Using this directly is right for a run of times that share one context and
    /// establish the zone between them: the stop lists in `TripStopListView` and
    /// `DestinationStopPickerController` are all times along a single trip, where a
    /// badge on every row would be noise. Audited for #1438.
    public lazy var timeFormatter: DateFormatter = {
        let timeFormatter = DateFormatter()
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short
        timeFormatter.locale = locale
        timeFormatter.timeZone = timeZone

        return timeFormatter
    }()

    public lazy var dateIntervalFormatter: DateIntervalFormatter = {
        let formatter = DateIntervalFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.locale = locale
        formatter.timeZone = timeZone
        return formatter
    }()

    public func formattedDateRange(_ interval: DateInterval) -> String? {
        return dateIntervalFormatter.string(from: interval)
    }

    public func formattedDateRange(from: Date, to: Date) -> String {
        return dateIntervalFormatter.string(from: from, to: to)
    }

    lazy var relativeDateTimeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        f.locale = locale
        return f
    }()
}
