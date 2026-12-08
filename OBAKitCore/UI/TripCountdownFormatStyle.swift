//
//  TripCountdownFormatStyle.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import SwiftUI

/// The `8m` / `NOW` countdown, ticking in-process: the watch's arrival rows.
///
/// Not for a Live Activity. The Lock Screen renders a ticking `Text` out of
/// process, and at full brightness it drew this custom style as a redacted
/// placeholder card (#1583); `TickingCountdownText` ticks there with Apple's
/// format styles instead, which can't say `NOW`. In the app's own process this
/// one works, `NOW` included.
///
/// A custom `DiscreteFormatStyle` is how SwiftUI schedules the next redraw:
/// minute boundaries *anchored on `departure`*, not on the wall clock. Past
/// departure it stays `NOW` rather than counting up.
///
/// See: https://github.com/OneBusAway/onebusaway-ios/issues/1187
public struct TripCountdownFormatStyle: DiscreteFormatStyle, Sendable {
    public typealias FormatInput = Date
    public typealias FormatOutput = String

    public var departure: Date
    public var locale: Locale

    public init(departure: Date, locale: Locale = .autoupdatingCurrent) {
        self.departure = departure
        self.locale = locale
    }

    public func format(_ now: Date) -> String {
        let minutes = Int(departure.timeIntervalSince(now) / 60.0)
        if minutes <= 0 {
            let now = OBALoc(
                "stop_page.countdown.now",
                value: "NOW",
                comment: "Shown in place of the minutes countdown when the vehicle is departing now"
            )
            return Formatters.isolateRTLString(now, locale: locale)
        }

        // Same key as `Formatters.shortFormattedTime` so it keeps localized
        // suffixes and RTL isolation instead of a hardcoded English `m`.
        return Formatters.shortMinutesText(minutes, locale: locale)
    }

    public func discreteInput(after date: Date) -> Date? {
        let minutes = Int(departure.timeIntervalSince(date) / 60.0)
        guard minutes > 0 else { return nil }

        // Truncating `format` flips from N → N-1 the instant remaining drops
        // *below* N*60, i.e. just after `departure - N*60`. Returning the
        // floor itself leaves TimeDataSource displaying `format(floor)` (== N)
        // for a full minute — so 2m shows while only 61s remain (#1187 follow-up).
        let boundary = departure.addingTimeInterval(-TimeInterval(minutes) * 60)
        if boundary > date { return boundary }

        // On the floor: step one second into the lower bucket so `format` flips
        // (same treatment for every N, including 1m → NOW).
        return date.addingTimeInterval(1)
    }

    public func discreteInput(before date: Date) -> Date? {
        let minutes = Int(departure.timeIntervalSince(date) / 60.0)

        // NOW holds from a minute before departure on, however late, so going
        // back it always gives way to 1m at departure - 60.
        if minutes <= 0 {
            let start = departure.addingTimeInterval(-60)
            return start < date ? start : nil
        }

        let startOfCurrent = departure.addingTimeInterval(-TimeInterval(minutes + 1) * 60)
        return startOfCurrent < date ? startOfCurrent : nil
    }
}
