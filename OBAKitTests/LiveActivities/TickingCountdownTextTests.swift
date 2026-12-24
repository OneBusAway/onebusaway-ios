//
//  TickingCountdownTextTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OSLog
import SwiftUI
import Testing
@testable import OBAKitCore

/// The Live Activity countdown ticks through `Text(_:format:)` with a time
/// data source. The Lock Screen draws that out of process, and at full
/// brightness it drew our own custom `DiscreteFormatStyle` as a redacted
/// placeholder card: raise the phone and every field went grey (#1583). Only
/// Apple's own format styles are safe there.
@Suite(.serialized)
struct TickingCountdownTextTests {

    private let departure = Date(timeIntervalSince1970: 1_700_000_000)
    private let english = Locale(identifier: "en_US")

    // MARK: - Visible: "8m"

    @Test func `The ticking countdown uses a SwiftUI system format style`() {
        let style = TickingCountdownText.tickingFormat(departure: departure, locale: english)
        #expect(String(reflecting: type(of: style)).hasPrefix("SwiftUI."))
    }

    /// SwiftUI redraws a ticking `Text` at the instant its style says the text
    /// next changes. Each must come within a minute, at the minute the static
    /// snapshot changes too, so lit and dim screens agree.
    @Test func `The countdown asks to be redrawn as each minute passes`() throws {
        let style = TickingCountdownText.tickingFormat(departure: departure, locale: english)
        var now = departure.addingTimeInterval(-510)
        for _ in 0..<6 {
            let next = try #require(style.discreteInput(after: now))
            #expect(next > now && next.timeIntervalSince(now) <= 60)
            let before = next.addingTimeInterval(-0.001), after = next.addingTimeInterval(0.001)
            #expect(style.format(before) != style.format(after))
            #expect(TickingCountdownText.snapshot(departure: departure, now: before, locale: english)
                != TickingCountdownText.snapshot(departure: departure, now: after, locale: english))
            now = after
        }
        #expect(TickingCountdownText.snapshot(departure: departure, now: now, locale: english) == "2m")
    }

    /// In the final minute, and after a departed bus stays on the card until
    /// the next push, it reads 0 and asks for no more redraws.
    @Test(arguments: [-30.0, 0, 90, 7200])
    func `From the final minute on it reads 0 and stops`(offset: TimeInterval) {
        let style = TickingCountdownText.tickingFormat(departure: departure, locale: english)
        let now = departure.addingTimeInterval(offset)
        #expect(String(style.format(now).characters).hasPrefix("0"))
        #expect(style.discreteInput(after: now) == nil)
    }

    /// SwiftUI checks a ticking `Text`'s source against its style as it draws
    /// it, and stops one whose next value the source can't give: the old
    /// `.dateRange(endingAt:)` with `visibleFormat` froze at its first value.
    @MainActor
    @Test func `Drawn, the countdown can tick`() throws {
        let start = Date()
        let view = TickingCountdownText(departure: Date().addingTimeInterval(510), font: .title, color: .primary)
        _ = try HostedRender(view, size: CGSize(width: 160, height: 60))
        // Lets the fault, if any, reach the log store.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let faults = try store.getEntries(
            at: store.position(date: start),
            matching: NSPredicate(format: "subsystem == 'com.apple.SwiftUI' AND composedMessage CONTAINS 'Misconfigured Text'")
        )
        #expect(Array(faults).isEmpty)
    }

    /// Truncates like the Stop page's `8m`, so the two agree.
    @Test func `Eight and a half minutes out reads 8m`() {
        #expect(TickingCountdownText.snapshot(departure: departure, now: departure.addingTimeInterval(-510), locale: english) == "8m")
    }

    @Test func `Under a minute reads 0m`() {
        #expect(TickingCountdownText.snapshot(departure: departure, now: departure.addingTimeInterval(-30), locale: english) == "0m")
    }

    /// A departed arrival can sit on the card until the next push; the static
    /// snapshot must not build a backwards range, which traps.
    @Test func `Past departure the snapshot reads 0m`() {
        #expect(TickingCountdownText.snapshot(departure: departure, now: departure.addingTimeInterval(90), locale: english) == "0m")
    }

    // MARK: - Spoken: "in 8 minutes"

    /// VoiceOver reads a bare "8m" as "8 meters", so it hears the spelled-out form.
    @Test func `The spoken countdown uses a SwiftUI system format style`() {
        let style = TickingCountdownText.spokenFormat(departure: departure, locale: english)
        #expect(String(reflecting: type(of: style)).hasPrefix("SwiftUI."))
    }

    @Test func `Eight minutes out is spoken as in 8 minutes`() {
        #expect(TickingCountdownText.spokenSnapshot(departure: departure, now: departure.addingTimeInterval(-485), locale: english) == "in 8 minutes")
    }

    /// Stays in minutes past the hour: a `.hour` threshold would round 90
    /// minutes to "in 2 hours".
    @Test func `Ninety minutes out is spoken in minutes`() {
        #expect(TickingCountdownText.spokenSnapshot(departure: departure, now: departure.addingTimeInterval(-5400), locale: english) == "in 90 minutes")
    }

    @Test func `At departure it is spoken as now`() {
        #expect(TickingCountdownText.spokenSnapshot(departure: departure, now: departure, locale: english) == "now")
    }

    // MARK: - Boundary & Large Past Offsets

    @Test func `Exact boundary of sixty seconds reads 1m`() {
        #expect(TickingCountdownText.snapshot(departure: departure, now: departure.addingTimeInterval(-60), locale: english) == "1m")
    }

    @Test func `Large past departure offset does not crash and stably reads 0m`() {
        // Even 2 hours past departure (backwards range trap protection)
        let twoHoursPast = departure.addingTimeInterval(7200)
        #expect(TickingCountdownText.snapshot(departure: departure, now: twoHoursPast, locale: english) == "0m")
    }
}
