//
//  Formatters+Departures.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import MapKit

extension Formatters {
    // MARK: - ArrivalDeparture
    // MARK: Full attributed explanation
    public func fullAttributedExplanation(from arrivalDeparture: ArrivalDeparture) -> NSAttributedString {
        return fullAttributedArrivalDepartureExplanation(
            arrivalDepartureDate: arrivalDeparture.arrivalDepartureDate,
            scheduleStatus: arrivalDeparture.scheduleStatus,
            temporalState: arrivalDeparture.temporalState,
            arrivalDepartureStatus: arrivalDeparture.arrivalDepartureStatus,
            scheduleDeviationInMinutes: arrivalDeparture.deviationFromScheduleInMinutes)
    }

    public func fullAttributedArrivalDepartureExplanation(
        arrivalDepartureDate: Date,
        scheduleStatus: ScheduleStatus,
        temporalState: TemporalState,
        arrivalDepartureStatus: ArrivalDepartureStatus,
        scheduleDeviationInMinutes: Int) -> NSAttributedString {

        let arrDepTime = formattedClockTime(arrivalDepartureDate)

        let explanationText = deviationLabel(
            scheduleStatus: scheduleStatus,
            temporalState: temporalState,
            arrivalDepartureStatus: arrivalDepartureStatus,
            scheduleDeviation: scheduleDeviationInMinutes)

        let scheduleStatusColor = colorForScheduleStatus(scheduleStatus)
        let timeExplanationFont = UIFont.preferredFont(forTextStyle: .footnote)

        let attributedExplanation = NSMutableAttributedString(
            string: "\(arrDepTime) - ",
            attributes: [NSAttributedString.Key.font: timeExplanationFont])

        let explanation = NSAttributedString(
            string: explanationText,
            attributes: [NSAttributedString.Key.font: timeExplanationFont,
                         NSAttributedString.Key.foregroundColor: scheduleStatusColor])

        attributedExplanation.append(explanation)

        return attributedExplanation
    }

    // MARK: Accessibility label
    /// Creates a localized string appropriate for using in UIAccessibility.accessibilityLabel. Example: "Route 49 - University District Broadway"
    public func accessibilityLabel(for arrivalDeparture: ArrivalDeparture) -> String {
        return accessibilityLabelForArrivalDeparture(routeAndHeadsign: arrivalDeparture.routeAndHeadsign)
    }

    /// Creates a localized string appropriate for using in UIAccessibility.accessibilityLabel. Example: "Route 49 - University District Broadway"
    public func accessibilityLabelForArrivalDeparture(routeAndHeadsign: String) -> String {
        return String(format: OBALoc("voiceover.arrivaldeparture_route_fmt", value: "Route %@", comment: "VoiceOver text describing the name of a route in a verbose fashion to compensate for no visuals."), routeAndHeadsign)
    }

    /// Creates a localized string appropriate for using in UIAccessibility.accessibilityValue.
    /// - Note: This does not include schedule deviation information.
    /// ## Examples
    /// - "arriving in 3 minutes at 9:57pm"
    /// - "scheduled to arrive in 3 minutes at 9:57pm"
    public func accessibilityValue(for arrivalDeparture: ArrivalDeparture) -> String {
        return accessibilityValueForArrivalDeparture(
            arrivalDepartureDate: arrivalDeparture.arrivalDepartureDate,
            arrivalDepartureMinutes: arrivalDeparture.arrivalDepartureMinutes,
            arrivalDepartureStatus: arrivalDeparture.arrivalDepartureStatus,
            temporalState: arrivalDeparture.temporalState,
            scheduleStatus: arrivalDeparture.scheduleStatus)
    }

    /// Creates a localized string appropriate for using in UIAccessibility.accessibilityValue.
    /// - Note: This does not include schedule deviation information.
    /// ## Examples
    /// - "arriving in 3 minutes at 9:57pm"
    /// - "scheduled to arrive in 3 minutes at 9:57pm"
    public func accessibilityValueForArrivalDeparture(arrivalDepartureDate: Date, arrivalDepartureMinutes: Int, arrivalDepartureStatus: ArrivalDepartureStatus, temporalState: TemporalState, scheduleStatus: ScheduleStatus) -> String {
        let arrDepTime = formattedClockTime(arrivalDepartureDate)

        // Always the locale, unlike `formattingLocale(for:)`: these keys are plurals in
        // Localizable.stringsdict, and without a locale `String(format:)` applies the
        // root plural rule, which never reaches Slavic few/many or Arabic two/few.
        // The digit grouping a locale adds is inaudible; these strings are only spoken.
        let apply: (String) -> String = {
            Self.isolateRTLString(String(format: $0, locale: self.locale, abs(arrivalDepartureMinutes), arrDepTime), locale: self.locale)
        }

        let scheduleStatusString: String
        switch (arrivalDepartureStatus,
                temporalState,
                scheduleStatus == .unknown) {

        // Is a past event, regardless of realtime data availability.
        case (.arriving, .past, _):
            scheduleStatusString = apply(OBALoc("voiceover.arrivaldeparture_arrived_x_minutes_ago_fmt",
                                                value: "arrived %d minutes ago at %@.",
                                                comment: "VoiceOver text describing a route that has already arrived, regardless of realtime data availability."))

        case (.departing, .past, _):
            scheduleStatusString = apply(OBALoc("voiceover.arrivaldeparture_departed_x_minutes_ago_fmt",
                                                value: "departed %d minutes ago at %@.",
                                                comment: "VoiceOver text describing a route that has already departed, regardless of realtime data availability."))

        // Is a current event, regardless of realtime data availability.
        case (.arriving, .present, _):
            scheduleStatusString = OBALoc("voiceover.arrivaldeparture_arriving_now",
                                          value: "arriving now!",
                                          comment: "VoiceOver text describing a route that is arriving now, regardless of realtime data availability.")
        case (.departing, .present, _):
            scheduleStatusString = OBALoc("voiceover.arrivaldeparture_departing_now",
                                          value: "departing now!",
                                          comment: "VoiceOver text describing a route that is departing now, regardless of realtime data availability.")

        // Has realtime data and is a future event.
        case (.arriving, .future, false):
            scheduleStatusString = apply(OBALoc("voiceover.arrivaldeparture_arriving_in_x_minutes",
                                          value: "arriving in %d minutes at %@.",
                                          comment: "VoiceOver text describing a future arrival that is based off realtime data."))
        case (.departing, .future, false):
            scheduleStatusString = apply(OBALoc("voiceover.arrivaldeparture_departing_in_x_minutes_fmt",
                                          value: "departing in %d minutes at %@.",
                                          comment: "VoiceOver text describing a future departure that is based off realtime data."))

        // No realtime data and is a future event.
        case (.arriving, .future, true):
            scheduleStatusString = apply(OBALoc("voiceover.arrivaldeparture_scheduled_arrives_in_x_minutes_fmt",
                                          value: "scheduled to arrive in %d minutes at %@.",
                                          comment: "VoiceOver text describing a route that is scheduled to arrive (no realtime data was available)."))
        case (.departing, .future, true):
            scheduleStatusString = apply(OBALoc("voiceover.arrivaldeparture_scheduled_departs_in_x_minutes_fmt",
                                          value: "scheduled to depart in %d minutes at %@.",
                                          comment: "VoiceOver text describing a route that is scheduled to depart. (no realtime data was available)"))
        }

        return scheduleStatusString
    }

    /// Creates a string that explains when the `ArrivalDeparture` arrives or departs.
    /// For example, it might generate a string that says "Arrived 3 min ago", "Departing now", or "Departs in 8 min".
    ///
    /// - Parameters:
    ///   - arrivalDeparture: The ArrivalDeparture object representing the string.
    ///   - now: The reference date to compute minutes and temporal state against. Defaults to `Date()`.
    /// - Returns: A localized string explaining the arrival/departure status.
    public func explanation(from arrivalDeparture: ArrivalDeparture, now: Date = Date()) -> String {
        return explanationForArrivalDeparture(
            tempuraState: arrivalDeparture.temporalState(at: now),
            arrivalDepartureStatus: arrivalDeparture.arrivalDepartureStatus,
            arrivalDepartureMinutes: arrivalDeparture.arrivalDepartureMinutes(from: now)
        )
    }

    /// Creates a string that explains when the `ArrivalDeparture` arrives or departs.
    /// For example, it might generate a string that says "Arrived 3 min ago", "Departing now", or "Departs in 8 min".
    ///
    /// - Returns: A localized string explaining the arrival/departure status.
    public func explanationForArrivalDeparture(tempuraState: TemporalState, arrivalDepartureStatus: ArrivalDepartureStatus, arrivalDepartureMinutes: Int) -> String {
        let apply: (String) -> String = {
            Self.isolateRTLString(String(format: $0, locale: Self.formattingLocale(for: self.locale), abs(arrivalDepartureMinutes)), locale: self.locale)
        }

        switch (tempuraState, arrivalDepartureStatus) {
        case (.past, .arriving):
            return apply(OBALoc("formatters.arrived_x_min_ago_fmt", value: "Arrived %d min ago", comment: "Use for vehicles that arrived X minutes ago."))
        case (.past, .departing):
            return apply(OBALoc("formatters.departed_x_min_ago_fmt", value: "Departed %d min ago", comment: "Use for vehicles that departed X minutes ago."))
        case (.present, .arriving):
            return OBALoc("formatters.arriving_now", value: "Arriving now", comment: "Use for vehicles arriving now.")
        case (.present, .departing):
            return OBALoc("formatters.departing_now", value: "Departing now", comment: "Use for vehicles departing now.")
        case (.future, .arriving):
            return apply(OBALoc("formatters.arrives_in_x_min_fmt", value: "Arrives in %d min", comment: "Use for vehicles arriving in X minutes."))
        case (.future, .departing):
            return apply(OBALoc("formatters.departs_in_x_min_fmt", value: "Departs in %d min", comment: "Use for vehicles departing in X minutes."))
        }
    }

    /// One-word caption under the minutes countdown so a layover/first stop
    /// is readable at a glance (#447). The explanation line already says
    /// Arrives/Departs; the minutes badge did not.
    public func arrivalDepartureCaption(for status: ArrivalDepartureStatus, temporalState: TemporalState = .future) -> String {
        switch (temporalState, status) {
        case (.past, .arriving):
            return OBALoc("formatters.caption.arrived", value: "Arrived", comment: "Short caption under a past stop-page countdown for a vehicle that already arrived.")
        case (.past, .departing):
            return OBALoc("formatters.caption.departed", value: "Departed", comment: "Short caption under a past stop-page countdown for a vehicle that already left.")
        case (_, .arriving):
            return OBALoc("formatters.caption.arrives", value: "Arrives", comment: "Short caption under a stop-page countdown for a vehicle arriving at this stop.")
        case (_, .departing):
            return OBALoc("formatters.caption.departs", value: "Departs", comment: "Short caption under a stop-page countdown for a vehicle departing this stop (first stop or layover).")
        }
    }

    // MARK: - ArrivalDeparture Schedule Deviation

    /// Creates a formatted string representing the deviation from schedule described by `arrivalDeparture`
    ///
    /// For example, if an `ArrivalDeparture` object representing an arrival is one minute late, it will
    /// return the string `"arrives 1 min late"`.
    ///
    /// - Parameter arrivalDeparture: The object used to determine the schedule deviation.
    /// - Returns: A formatted string representing the schedule deviation.
    public func formattedScheduleDeviation(for arrivalDeparture: ArrivalDeparture) -> String {
        return formattedScheduleDeviation(temporalState: arrivalDeparture.temporalState, arrivalDepartureStatus: arrivalDeparture.arrivalDepartureStatus, scheduleDeviation: arrivalDeparture.deviationFromScheduleInMinutes)
    }

    /// The schedule-adherence half of a "time · status" line: the deviation phrase
    /// (e.g. `"departs 3 min late"`) when a real-time prediction exists, or
    /// `Strings.scheduledNotRealTime` when the trip is schedule-only.
    ///
    /// Prefer this over `formattedScheduleDeviation(for:)` anywhere the string
    /// stands alone as a status: a schedule-only trip has a deviation of zero by
    /// definition, so the raw deviation phrase would falsely claim the trip is
    /// "on time" when no vehicle has reported at all. Mirrors the gate
    /// `TripActivityPresenter.deviationLabel(for:now:)` applies for Live
    /// Activity content states.
    public func deviationLabel(for arrivalDeparture: ArrivalDeparture, now: Date = Date()) -> String {
        deviationLabel(
            scheduleStatus: arrivalDeparture.scheduleStatus,
            temporalState: arrivalDeparture.temporalState(at: now),
            arrivalDepartureStatus: arrivalDeparture.arrivalDepartureStatus,
            scheduleDeviation: arrivalDeparture.deviationFromScheduleInMinutes)
    }

    /// The component form, for callers holding a view model rather than the
    /// `ArrivalDeparture` it came from. `DepartureTimeBadge.Configuration` takes
    /// these four values into its initializer and stores only the derived label,
    /// display text, and background color.
    ///
    /// Gating on `scheduleStatus == .unknown` rather than `predicted` is the same
    /// condition, not a looser one: `ArrivalDeparture.scheduleStatus` opens with
    /// `guard predicted else { return .unknown }`. Expressing it once here is what
    /// stops the two forms drifting apart.
    public func deviationLabel(
        scheduleStatus: ScheduleStatus,
        temporalState: TemporalState,
        arrivalDepartureStatus: ArrivalDepartureStatus,
        scheduleDeviation: Int
    ) -> String {
        guard scheduleStatus != .unknown else { return Strings.scheduledNotRealTime }

        return formattedScheduleDeviation(
            temporalState: temporalState,
            arrivalDepartureStatus: arrivalDepartureStatus,
            scheduleDeviation: scheduleDeviation)
    }

    public func formattedScheduleDeviation(temporalState: TemporalState, arrivalDepartureStatus: ArrivalDepartureStatus, scheduleDeviation: Int) -> String {
        switch (temporalState, arrivalDepartureStatus) {
        case (.past, .arriving):
            return explanationOfDeviationForPastArrival(minutes: scheduleDeviation)
        case (.past, .departing):
            return explanationOfDeviationForPastDeparture(minutes: scheduleDeviation)
        case (_, .arriving):
            return explanationOfDeviationForFutureArrival(minutes: scheduleDeviation)
        case (_, .departing):
            fallthrough // swiftlint:disable:this no_fallthrough_only
        default:
            return explanationOfDeviationForFutureDeparture(minutes: scheduleDeviation)
        }
    }

    private func explanationOfDeviationForPastArrival(minutes: Int) -> String {
        if minutes > 0 {
            let str = OBALoc("formatters.deviation.arrival_past_late_fmt", value: "arrived %d min late", comment: "Format string for describing a late arrival schedule deviation. e.g. Arrived 3 min late. Note that the abbrevation for 'minutes' should make sense for both singular and plural forms.")
            return Self.isolateRTLString(String(format: str, locale: Self.formattingLocale(for: locale), minutes), locale: locale)
        }
        else if minutes < 0 {
            let str = OBALoc("formatters.deviation.arrival_past_early_fmt", value: "arrived %d min early", comment: "Format string for describing an early arrival schedule deviation. e.g. Arrived 3 min early. Note that the abbrevation for 'minutes' should make sense for both singular and plural forms.")
            return Self.isolateRTLString(String(format: str, locale: Self.formattingLocale(for: locale), abs(minutes)), locale: locale)
        }
        else {
            return OBALoc("formatters.deviation.arrival_past_on_time", value: "arrived on time", comment: "Describes an on-time arrival. e.g. arrived on time.")
        }
    }

    private func explanationOfDeviationForPastDeparture(minutes: Int) -> String {
        if minutes > 0 {
            let str = OBALoc("formatters.deviation.departure_past_late_fmt", value: "departed %d min late", comment: "Format string for describing a late departure schedule deviation. e.g. Departed 3 min late. Note that the abbrevation for 'minutes' should make sense for both singular and plural forms.")
            return Self.isolateRTLString(String(format: str, locale: Self.formattingLocale(for: locale), minutes), locale: locale)
        }
        else if minutes < 0 {
            let str = OBALoc("formatters.deviation.departure_past_early_fmt", value: "departed %d min early", comment: "Format string for describing an early departure schedule deviation. e.g. Departed 3 min early. Note that the abbrevation for 'minutes' should make sense for both singular and plural forms.")
            return Self.isolateRTLString(String(format: str, locale: Self.formattingLocale(for: locale), abs(minutes)), locale: locale)
        }
        else {
            return OBALoc("formatters.deviation.departure_past_on_time", value: "departed on time", comment: "Describes an on-time departure. e.g. departed on time.")
        }
    }

    private func explanationOfDeviationForFutureArrival(minutes: Int) -> String {
        if minutes > 0 {
            let str = OBALoc("formatters.deviation.arrival_future_late_fmt", value: "arrives %d min late", comment: "Format string for describing a late future arrival schedule deviation. e.g. arrives 3 min late. Note that the abbrevation for 'minutes' should make sense for both singular and plural forms.")
            return Self.isolateRTLString(String(format: str, locale: Self.formattingLocale(for: locale), minutes), locale: locale)
        }
        else if minutes < 0 {
            let str = OBALoc("formatters.deviation.arrival_future_early_fmt", value: "arrives %d min early", comment: "Format string for describing an early future arrival schedule deviation. e.g. arrives 3 min early. Note that the abbrevation for 'minutes' should make sense for both singular and plural forms.")
            return Self.isolateRTLString(String(format: str, locale: Self.formattingLocale(for: locale), abs(minutes)), locale: locale)
        }
        else {
            return OBALoc("formatters.deviation.arrival_future_on_time", value: "arrives on time", comment: "Describes an on-time arrival. e.g. arrives on time.")
        }
    }

    private func explanationOfDeviationForFutureDeparture(minutes: Int) -> String {
        if minutes > 0 {
            let str = OBALoc("formatters.deviation.departure_future_late_fmt", value: "departs %d min late", comment: "Format string for describing a late future departure schedule deviation. e.g. departs 3 min late. Note that the abbrevation for 'minutes' should make sense for both singular and plural forms.")
            return Self.isolateRTLString(String(format: str, locale: Self.formattingLocale(for: locale), minutes), locale: locale)
        }
        else if minutes < 0 {
            let str = OBALoc("formatters.deviation.departure_future_early_fmt", value: "departs %d min early", comment: "Format string for describing an early future departure schedule deviation. e.g. departs 3 min early. Note that the abbrevation for 'minutes' should make sense for both singular and plural forms.")
            return Self.isolateRTLString(String(format: str, locale: Self.formattingLocale(for: locale), abs(minutes)), locale: locale)
        }
        else {
            return OBALoc("formatters.deviation.departs_future_on_time", value: "departs on time", comment: "Describes an on-time departure. e.g. departs on time.")
        }
    }

    /// Creates a formatted string from the `ArrivalDeparture` object that shows the short formatted time until this event occurs.
    ///
    /// For example, if the `ArrivalDeparture` happens 7 minutes in the future, this will return the string `"7m"`.
    /// 7 minutes in the past: `"-7m"`. If the `ArrivalDeparture` event occurs now, then this will return `"NOW"`.
    ///
    /// - Parameters:
    ///   - arrivalDeparture: The event for which a formatted time distance is to be calculated.
    ///   - now: The reference date to compute minutes and temporal state against. Defaults to `Date()`.
    /// - Returns: The short formatted string representing the time until the `arrivalDeparture` event occurs.
    public func shortFormattedTime(until arrivalDeparture: ArrivalDeparture, now: Date = Date()) -> String {
        return shortFormattedTime(
            untilMinutes: arrivalDeparture.arrivalDepartureMinutes(from: now),
            temporalState: arrivalDeparture.temporalState(at: now)
        )
    }

    /// Creates a formatted string from the `ArrivalDeparture` object that shows the short formatted time until this event occurs.
    ///
    /// For example, if the `ArrivalDeparture` happens 7 minutes in the future, this will return the string `"7m"`.
    /// 7 minutes in the past: `"-7m"`. If the `ArrivalDeparture` event occurs now, then this will return `"NOW"`.
    ///
    /// - Returns: The short formatted string representing the time until the `arrivalDeparture` event occurs.
    public func shortFormattedTime(untilMinutes: Int, temporalState: TemporalState) -> String {
        switch temporalState {
        case .present:
            return Self.isolateRTLString(OBALoc("formatters.now", value: "NOW", comment: "Short formatted time text for arrivals/departures occurring now."), locale: locale)
        default:
            return Self.shortMinutesText(untilMinutes, locale: locale)
        }
    }

    /// The localized abbreviated minute count, e.g. "7m" — the suffix differs
    /// per locale, so never interpolate a literal `m`. Visual only: VoiceOver
    /// reads "7m" as meters, so spoken text uses `formattedTimeUntilArrivalDeparture`.
    public static func shortMinutesText(_ minutes: Int, locale: Locale = .autoupdatingCurrent) -> String {
        let formatString = OBALoc("formatters.short_time_fmt", value: "%dm", comment: "Short formatted time text for arrivals/departures. Example: 7m means that this event happens 7 minutes in the future. -7m means 7 minutes in the past.")
        return isolateRTLString(String(format: formatString, locale: formattingLocale(for: locale), minutes), locale: locale)
    }


    /// Creates a string that describes the time since `date`.
    ///
    /// Pass in a date that is less than 5 seconds old, and it will return "Just Now".
    /// Pass in a date older than that, and it will return a string like "31 seconds ago".
    ///
    /// - Parameter date: The date to calculate the time ago in words from.
    /// - Returns: A human-readable, localized representation of the time ago in words.
    public func timeAgoInWords(date: Date) -> String {
        if abs(date.timeIntervalSinceNow) < 5 {
            return OBALoc("formatters.time_ago_just_now", value: "Just Now", comment: "Indicates that an event just took place.")
        }

        return relativeDateTimeFormatter.localizedString(for: date, relativeTo: Date())
    }

    /// "Updated: 2 min. ago", for a page that shows when it last loaded.
    public func updatedText(since date: Date) -> String {
        String(format: Strings.updatedAtFormat, timeAgoInWords(date: date))
    }

    /// Creates a formatted string from the `ArrivalDeparture` object that shows the  formatted time until this event occurs.
    ///
    /// For example, if the `ArrivalDeparture` happens 7 minutes in the future, this will return the string `"7 minutes"`.
    /// 7 minutes in the past: `"-7 minutes"`. If the `ArrivalDeparture` event occurs now, then this will return `"NOW"`.
    /// Special casing is applied for times that occur -1/+1 minute from now: "One minute ago" and "One minute".
    /// This method is meant to be used as the value of `accessibilityLabel` properties, for instance, where the "m" suffix on
    /// `shortFormattedTime()` will be misinterpreted by VoiceOver.
    ///
    /// - Parameter arrivalDeparture: The event for which a formatted time distance is to be calculated.
    /// - Returns: The formatted string representing the time until the `arrivalDeparture` event occurs.
    public func formattedTime(until arrivalDeparture: ArrivalDeparture) -> String {
        return formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: arrivalDeparture.arrivalDepartureMinutes, temporalState: arrivalDeparture.temporalState)
    }

    /// Creates a formatted string from the `ArrivalDeparture` object that shows the  formatted time until this event occurs.
    ///
    /// For example, if the `ArrivalDeparture` happens 7 minutes in the future, this will return the string `"7 minutes"`.
    /// 7 minutes in the past: `"-7 minutes"`. If the `ArrivalDeparture` event occurs now, then this will return `"NOW"`.
    /// Special casing is applied for times that occur -1/+1 minute from now: "One minute ago" and "One minute".
    /// This method is meant to be used as the value of `accessibilityLabel` properties, for instance, where the "m" suffix on
    /// `shortFormattedTime()` will be misinterpreted by VoiceOver.
    ///
    /// - Returns: The formatted string representing the time until the `arrivalDeparture` event occurs.
    public func formattedTimeUntilArrivalDeparture(arrivalDepartureMinutes: Int, temporalState: TemporalState) -> String {
        switch (abs(arrivalDepartureMinutes), temporalState) {
        case (_, .present):
            return OBALoc("formatters.now", value: "NOW", comment: "Short formatted time text for arrivals/departures occurring now.")
        case (1, .past):
            return OBALoc("formatters.one_minute_ago", value: "One minute ago", comment: "Formatted time text for arrivals/departures that occurred one minute ago.")
        case (1, .future):
            return OBALoc("formatters.one_minute", value: "One minute", comment: "Formatted time text for arrivals/departures that occur in one minute.")
        default:
            let formatString = OBALoc("formatters.time_fmt", value: "%d minutes", comment: "Formatted time text for arrivals/departures. Used for accessibility labels, so be sure to spell out the word for 'minute'. Example: 7 minutes means that this event happens 7 minutes in the future. -7 minutes means 7 minutes in the past.")
            return Self.isolateRTLString(String(format: formatString, locale: Self.formattingLocale(for: locale), arrivalDepartureMinutes), locale: locale)
        }
    }

    /// Retrieves the appropriate background color for the passed-in `ScheduleStatus` value.
    /// - Parameter status: The schedule status to map to a color.
    /// - Returns: The background color corresponding to the passed-in status.
    public func backgroundColorForScheduleStatus(_ status: ScheduleStatus) -> UIColor {
        switch status {
        case .onTime: return themeColors.departureOnTimeBackground
        case .early: return themeColors.departureEarlyBackground
        case .delayed: return themeColors.departureLateBackground
        default: return themeColors.departureUnknownBackground
        }
    }

    /// Retrieves the appropriate color for the passed-in `ScheduleStatus` value.
    /// - Parameter status: The schedule status to map to a color.
    /// - Returns: The color corresponding to the passed-in status.
    public func colorForScheduleStatus(_ status: ScheduleStatus) -> UIColor {
        switch status {
        case .onTime: return themeColors.departureOnTime
        case .early: return themeColors.departureEarly
        case .delayed: return themeColors.departureLate
        default: return themeColors.departureUnknown
        }
    }
}
