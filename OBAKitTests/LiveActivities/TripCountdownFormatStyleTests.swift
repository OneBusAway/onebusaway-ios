//
//  TripCountdownFormatStyleTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

/// `discreteInput(after:)` is how SwiftUI knows when to redraw the watch's
/// countdown `Text`. Wrong boundaries → the card never ticks, or it re-renders constantly.
/// Minute boundaries are anchored on `departure`, not on wall-clock minutes.
/// See: https://github.com/OneBusAway/onebusaway-ios/issues/1187
@Suite(.serialized)
struct TripCountdownFormatStyleTests {

    private let departure = Date(timeIntervalSince1970: 1_700_000_000)
    private var style: TripCountdownFormatStyle { TripCountdownFormatStyle(departure: departure) }

    @Test func `Eight and a half minutes formats as 8m`() {
        let now = departure.addingTimeInterval(-510)
        #expect(style.format(now) == "8m")
    }

    /// Same `formatters.short_time_fmt` path as `Formatters.shortFormattedTime`,
    /// so ar/fr/ko/ru/vi/zh keep localized suffixes and RTL isolation.
    @Test func `Future minutes match Formatters.shortFormattedTime`() {
        let now = departure.addingTimeInterval(-510)
        let formatters = Formatters(
            locale: Locale(identifier: "en_US"),
            calendar: Calendar(identifier: .gregorian),
            themeColors: ThemeColors.shared
        )
        #expect(style.format(now) == formatters.shortFormattedTime(untilMinutes: 8, temporalState: .future))
    }

    @Test func `Under a minute formats as NOW`() {
        #expect(style.format(departure.addingTimeInterval(-30)) == "NOW")
        #expect(style.format(departure) == "NOW")
        #expect(style.format(departure.addingTimeInterval(90)) == "NOW")
    }

    @Test func `Arabic NOW is wrapped in RTL isolates`() {
        let style = TripCountdownFormatStyle(departure: departure, locale: Locale(identifier: "ar_SA"))
        let text = style.format(departure)
        #expect(text.hasPrefix("\u{2067}"))
        #expect(text.hasSuffix("\u{2069}"))
    }

    @Test func `Arabic minutes match Formatters.shortMinutesText`() {
        let arabic = Locale(identifier: "ar_SA")
        let style = TripCountdownFormatStyle(departure: departure, locale: arabic)
        #expect(style.format(departure.addingTimeInterval(-510)) == Formatters.shortMinutesText(8, locale: arabic))
    }

    /// Next redraw is the instant `Int(remaining/60)` drops, i.e. remaining == 8*60.
    @Test func `discreteInput after a city-block wait is the next whole minute before departure`() {
        let now = departure.addingTimeInterval(-510)
        let next = style.discreteInput(after: now)
        #expect(next == departure.addingTimeInterval(-480))
    }

    /// Already on a boundary: `after` must step into the lower truncating
    /// bucket so `format` flips. Returning the next whole-minute floor left
    /// TimeDataSource showing N while remaining was already in N-1.
    @Test func `discreteInput after an exact minute boundary flips format immediately`() {
        let now = departure.addingTimeInterval(-480)
        #expect(style.format(now) == "8m")
        let next = style.discreteInput(after: now)
        #expect(next == now.addingTimeInterval(1))
        #expect(style.format(next!) == "7m")
    }

    @Test func `discreteInput after NOW is nil so it does not count up past departure`() {
        #expect(style.discreteInput(after: departure.addingTimeInterval(-30)) == nil)
        #expect(style.discreteInput(after: departure.addingTimeInterval(10)) == nil)
    }

    /// At remaining == 60s the label is still `1m`. The next flip is NOW.
    @Test func `discreteInput after the 1m boundary advances into NOW`() {
        let now = departure.addingTimeInterval(-60)
        let next = style.discreteInput(after: now)
        #expect(next != nil)
        #expect(next! > now)
        #expect(style.format(next!) == "NOW")
    }

    /// The rider-facing bug: with 61s left the card must already read `1m`,
    /// not sit on a precomputed `2m` until the 60s floor.
    @Test func `discreteInput after the 2m boundary flips to 1m not the next floor`() {
        let now = departure.addingTimeInterval(-120)
        #expect(style.format(now) == "2m")
        let next = style.discreteInput(after: now)
        #expect(next != nil)
        #expect(style.format(next!) == "1m")
        #expect(next! < departure.addingTimeInterval(-60))
    }

    // MARK: - discreteInput(before:)

    @Test func `discreteInput before dates sixty seconds or more past departure returns start of NOW interval`() {
        let sixtySecondsPast = departure.addingTimeInterval(60)
        let twoMinutesPast = departure.addingTimeInterval(120)
        #expect(style.discreteInput(before: sixtySecondsPast) == departure.addingTimeInterval(-60))
        #expect(style.discreteInput(before: twoMinutesPast) == departure.addingTimeInterval(-60))
    }

    @Test func `discreteInput before within first minute past departure returns start of NOW interval`() {
        // Within 0..<60s past departure, Int(remaining/60.0) truncates to 0, returning departure - 60s
        let thirtySecondsPast = departure.addingTimeInterval(30)
        #expect(style.discreteInput(before: thirtySecondsPast) == departure.addingTimeInterval(-60))
    }

    @Test func `discreteInput before NOW boundary returns start of NOW interval`() {
        // When remaining is 30s (minutes == 0), the boundary is departure - 60s
        let now = departure.addingTimeInterval(-30)
        let prev = style.discreteInput(before: now)
        #expect(prev == departure.addingTimeInterval(-60))
    }

    @Test func `discreteInput before exact floor boundary returns previous interval boundary`() {
        // At departure - 60s, minutes == 1, startOfCurrent = departure - 2*60 = departure - 120s
        let exactOneMinuteBoundary = departure.addingTimeInterval(-60)
        #expect(style.discreteInput(before: exactOneMinuteBoundary) == departure.addingTimeInterval(-120))
    }

    @Test func `discreteInput before mid-minute returns previous minute boundary`() {
        // At remaining 510s (8m 30s), minutes == 8, previous minute boundary is departure - (8+1)*60 = departure - 540s (9m)
        let now = departure.addingTimeInterval(-510)
        let prev = style.discreteInput(before: now)
        #expect(prev == departure.addingTimeInterval(-540))
        #expect(style.format(prev!) == "9m")
    }
}
