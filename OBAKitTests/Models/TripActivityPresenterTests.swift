//
//  TripActivityPresenterTests.swift
//  OBAKitTests
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import Testing
@testable import OBAKitCore

@MainActor
@Suite(.serialized)
final class TripActivityPresenterTests {
    private static let formatters = Formatters(locale: Locale(identifier: "en_US"), calendar: Calendar(identifier: .gregorian), themeColors: ThemeColors.shared)
    private let formatters = TripActivityPresenterTests.formatters
    private let presenter = TripActivityPresenter(formatters: TripActivityPresenterTests.formatters)

    private func arrival(
        offsetSeconds: Int,
        status: TripAttributes.ContentState.ScheduleStatusValue = .onTime,
        deviation: Int = 0,
        isArrival: Bool = false,
        now: Date
    ) -> TripAttributes.ContentState.ArrivalInfo {
        TripAttributes.ContentState.ArrivalInfo(
            departureTime: Int(now.timeIntervalSince1970) + offsetSeconds,
            scheduleStatus: status,
            scheduleDeviation: deviation,
            isArrival: isArrival
        )
    }

    /// Whole-second epoch date so departureTime (an Int of epoch seconds)
    /// represents the offset exactly — a fractional `now` would truncate to
    /// just under the offset and shift the minute math down by one.
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func `Minute text for future departure`() {
        let text = presenter.minuteText(for: arrival(offsetSeconds: 300, now: now), now: now)
        #expect(text.contains("5"), "expected a 5-minute chip, got \(text)")
    }

    @Test func `Color matches formatters schedule status color`() {
        #expect(presenter.color(for: arrival(offsetSeconds: 300, status: .delayed, now: now)) == formatters.colorForScheduleStatus(.delayed))
    }

    @Test func `Status text for unknown status says scheduled`() {
        let text = presenter.statusText(for: arrival(offsetSeconds: 300, status: .unknown, now: now), now: now)
        #expect(text.contains(Strings.scheduledNotRealTime))
    }

    /// Server-pushed deviations are raw seconds (e.g. 95s). Truncating division
    /// would report "1 min late"; the app-wide convention (see
    /// ArrivalDeparture.deviationFromScheduleInMinutes) is to round, which for
    /// 95s should report "2 min late".
    @Test func `Status text rounds deviation minutes`() {
        let text = presenter.statusText(for: arrival(offsetSeconds: 300, status: .delayed, deviation: 95, now: now), now: now)
        #expect(text.contains("2 min late"), "95s should round to 2 min late, got \(text)")
    }

    @Test func `Primary color for empty arrivals is unknown status color`() {
        let state = TripAttributes.ContentState(arrivals: [])
        #expect(presenter.primaryColor(for: state) == formatters.colorForScheduleStatus(.unknown))
    }

    // MARK: - deviationLabel

    @Test func `Deviation label formats arriving, departing, and past departed variants`() {
        let arrivingLate = arrival(offsetSeconds: 480, status: .delayed, deviation: 180, isArrival: true, now: now)
        #expect(presenter.deviationLabel(for: arrivingLate, now: now) == "arrives 3 min late")

        let departingLate = arrival(offsetSeconds: 480, status: .delayed, deviation: 180, isArrival: false, now: now)
        #expect(presenter.deviationLabel(for: departingLate, now: now) == "departs 3 min late")

        let departedOnTime = arrival(offsetSeconds: -120, status: .onTime, deviation: 0, isArrival: false, now: now)
        #expect(presenter.deviationLabel(for: departedOnTime, now: now) == "departed on time")

        let departedLate = arrival(offsetSeconds: -180, status: .delayed, deviation: 120, isArrival: false, now: now)
        #expect(presenter.deviationLabel(for: departedLate, now: now) == "departed 2 min late")
    }

    // MARK: - timeDisplay

    /// `ContentState` doesn't carry the scheduled instant, so `timeDisplay`
    /// derives it by walking the deviation back off the departure time: five
    /// minutes late means the timetable said five minutes earlier.
    @Test func `Time display derives scheduled time from deviation`() {
        let display = presenter.timeDisplay(for: arrival(offsetSeconds: 600, status: .delayed, deviation: 300, now: now))

        #expect(display.expectedTimeText == formatters.timeFormatter.string(from: now.addingTimeInterval(600)))
        #expect(display.scheduledTimeText == formatters.timeFormatter.string(from: now.addingTimeInterval(300)))
    }

    /// The inverse direction: an early arrival's timetable time sits *after*
    /// the prediction (negative deviation walks forward).
    @Test func `Time display early derives scheduled time after predicted`() {
        let display = presenter.timeDisplay(for: arrival(offsetSeconds: 300, status: .early, deviation: -240, now: now))

        #expect(display.expectedTimeText == formatters.timeFormatter.string(from: now.addingTimeInterval(300)))
        #expect(display.scheduledTimeText == formatters.timeFormatter.string(from: now.addingTimeInterval(540)))
    }

    /// `.unknown` means the feed offered no prediction; a struck-through time
    /// would imply a correction that never happened — even when a stale
    /// deviation value rides along.
    @Test func `Time display unknown status shows no strikethrough`() {
        let display = presenter.timeDisplay(for: arrival(offsetSeconds: 600, status: .unknown, deviation: 300, now: now))

        #expect(display.scheduledTimeText == nil)
        #expect(display.expectedTimeText == formatters.timeFormatter.string(from: now.addingTimeInterval(600)))
    }

    /// A deviation that lands in the same clock minute must not strike
    /// anything: "10:42 10:42" with one struck through reads as a bug.
    ///
    /// `now` sits at :20 past the minute (1_700_000_000 % 60 == 20), so a 20s
    /// deviation walks the schedule back to exactly :00 of the *same* minute —
    /// the largest deviation that stays same-minute from this epoch. Changing
    /// either constant moves the test off this boundary.
    @Test func `Time display same minute deviation shows one time`() {
        let display = presenter.timeDisplay(for: arrival(offsetSeconds: 600, status: .onTime, deviation: 20, now: now))

        #expect(display.scheduledTimeText == nil)
        #expect(display.expectedTimeText == formatters.timeFormatter.string(from: now.addingTimeInterval(600)))
    }

    // MARK: - Accessibility label

    private let staticData = TripAttributes.StaticData(routeShortName: "49", routeHeadsign: "Downtown Seattle", stopID: "1_75403")

    private func spokenLabel(arrivals: [TripAttributes.ContentState.ArrivalInfo], isStale: Bool = false) -> String {
        let segments = presenter.accessibilitySegments(
            staticData: staticData,
            contentState: TripAttributes.ContentState(arrivals: arrivals),
            isStale: isStale,
            now: now
        )
        return TripActivityPresenter.spokenString(segments, now: now)
    }

    /// The card is one VoiceOver element, so its label has to carry everything
    /// the card shows, in reading order, with the minutes spelled out — the
    /// visible "8m" is read as meters.
    @Test func `Card label reads route, headsign, minutes, time and adherence in order`() throws {
        let label = spokenLabel(arrivals: [arrival(offsetSeconds: 510, status: .delayed, deviation: 120, now: now)])

        let route = try #require(label.range(of: "Route 49"))
        let headsign = try #require(label.range(of: "Downtown Seattle"))
        // 8½ minutes out. The system style rounds, so it says 9 (#1583).
        let minutes = try #require(label.range(of: "in 9 minutes"))
        let lateness = try #require(label.range(of: "2 min late"))
        #expect(route.lowerBound < headsign.lowerBound)
        #expect(headsign.lowerBound < minutes.lowerBound)
        #expect(minutes.lowerBound < lateness.lowerBound)
        #expect(label.contains(formatters.timeFormatter.string(from: now.addingTimeInterval(510))))
        #expect(!label.contains("8m"))
    }

    /// The departure chips tick independently, so they stay symbolic countdowns
    /// rather than strings baked at render time.
    @Test func `Card label lists later departures as ticking countdowns`() {
        let segments = presenter.accessibilitySegments(
            staticData: staticData,
            contentState: TripAttributes.ContentState(arrivals: [
                arrival(offsetSeconds: 300, now: now),
                arrival(offsetSeconds: 900, now: now),
                arrival(offsetSeconds: 1_320, now: now)
            ]),
            isStale: false,
            now: now
        )

        let countdowns = segments.filter { if case .countdown = $0 { true } else { false } }
        #expect(countdowns == [
            .countdown(now.addingTimeInterval(300)),
            .countdown(now.addingTimeInterval(900)),
            .countdown(now.addingTimeInterval(1_320))
        ])
        let label = TripActivityPresenter.spokenString(segments, now: now)
        #expect(label.hasSuffix("later departures, in 15 minutes, in 22 minutes"))
    }

    @Test func `Card label ends with the stale warning when stale`() {
        let label = spokenLabel(arrivals: [arrival(offsetSeconds: 300, now: now)], isStale: true)
        #expect(label.hasSuffix(LiveActivityStaleChrome.warningText))
    }

    @Test func `Accessibility segments append stale warning preserving preceding order`() {
        let state = TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: 300, now: now)])
        let freshSegments = presenter.accessibilitySegments(
            staticData: staticData,
            contentState: state,
            isStale: false,
            now: now
        )
        let staleSegments = presenter.accessibilitySegments(
            staticData: staticData,
            contentState: state,
            isStale: true,
            now: now
        )

        #expect(freshSegments.last != .text(LiveActivityStaleChrome.warningText))
        #expect(staleSegments == freshSegments + [.text(LiveActivityStaleChrome.warningText)])
    }

    /// Every arrival has left: the card still names the trip rather than going silent.
    @Test func `Card label with no upcoming arrivals still names the route`() {
        let label = spokenLabel(arrivals: [arrival(offsetSeconds: -120, now: now)])
        #expect(label == "Route 49, Downtown Seattle")
    }

    /// An unresolved route has a blank short name. The card reads the display
    /// name instead so VoiceOver doesn't say just "Route" (#2094).
    @Test func `Card label reads the display name, not the raw short name`() {
        let unresolved = TripAttributes.StaticData(
            routeShortName: "",
            routeDisplayName: "Link Light Rail",
            routeHeadsign: "Downtown Seattle",
            stopID: "1_75403"
        )
        let segments = presenter.accessibilitySegments(
            staticData: unresolved,
            contentState: TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: -120, now: now)]),
            isStale: false,
            now: now
        )
        #expect(TripActivityPresenter.spokenString(segments, now: now) == "Route Link Light Rail, Downtown Seattle")
    }

    @Test func `Card label for a schedule-only trip says so`() {
        let label = spokenLabel(arrivals: [arrival(offsetSeconds: 300, status: .unknown, now: now)])
        #expect(label.contains(Strings.scheduledNotRealTime))
    }

    // MARK: - Dynamic Island empty & elapsed fallback

    @Test func `Empty and elapsed arrivals suppress status dot and show fallback status`() {
        let emptyState = TripAttributes.ContentState(arrivals: [])
        #expect(!presenter.shouldShowStatusDot(for: emptyState, now: now))
        #expect(presenter.statusText(for: emptyState, now: now) == presenter.emptyStateStatusText)
        #expect(presenter.emptyStateStatusText == "No upcoming departures")

        let pastState = TripAttributes.ContentState(arrivals: [
            arrival(offsetSeconds: -300, now: now),
            arrival(offsetSeconds: -60, now: now)
        ])
        #expect(!presenter.shouldShowStatusDot(for: pastState, now: now))
        #expect(presenter.statusText(for: pastState, now: now) == presenter.emptyStateStatusText)
    }

    @Test func `Transition from active arrival to elapsed departures suppresses dot and switches to fallback`() {
        let first = arrival(offsetSeconds: 120, status: .onTime, deviation: 0, now: now)
        let second = arrival(offsetSeconds: 300, status: .delayed, deviation: 120, now: now)
        let state = TripAttributes.ContentState(arrivals: [first, second])

        // Active on first arrival
        #expect(presenter.shouldShowStatusDot(for: state, now: now))
        #expect(presenter.statusText(for: state, now: now) != presenter.emptyStateStatusText)
        #expect(presenter.trailingState(for: state, now: now) == .countdown(first))

        // First elapsed, second becomes primary (exact boundary departureDate == now stays upcoming)
        let atSecondDeparture = now.addingTimeInterval(300)
        #expect(presenter.shouldShowStatusDot(for: state, now: atSecondDeparture))
        #expect(presenter.trailingState(for: state, now: atSecondDeparture) == .countdown(second))

        // All departures elapsed
        let afterAllDeparted = now.addingTimeInterval(301)
        #expect(!presenter.shouldShowStatusDot(for: state, now: afterAllDeparted))
        #expect(presenter.statusText(for: state, now: afterAllDeparted) == presenter.emptyStateStatusText)
        #expect(presenter.primaryColor(for: state, now: afterAllDeparted) == formatters.colorForScheduleStatus(.unknown))
        #expect(
            presenter.trailingState(for: state, now: afterAllDeparted)
                == .fallback(text: "--", accessibilityLabel: presenter.emptyStateStatusText)
        )
    }

    @Test func `Dynamic Island trailing and minimal states cover active and elapsed departures`() {
        let upcoming = arrival(offsetSeconds: 300, status: .onTime, deviation: 0, now: now)
        let activeState = TripAttributes.ContentState(arrivals: [upcoming])
        let elapsedState = TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: -30, now: now)])

        #expect(presenter.trailingState(for: activeState, now: now) == .countdown(upcoming))
        #expect(presenter.minimalState(for: activeState, isStale: false, now: now) == .countdown(upcoming))
        #expect(presenter.minimalState(for: activeState, isStale: true, now: now) == .countdown(upcoming))
        #expect(presenter.minimalCountdownAccessibilityLabel(for: upcoming, isStale: false, now: now) == nil)
        #expect(
            presenter.minimalCountdownAccessibilityLabel(for: upcoming, isStale: true, now: now)
                == "\(LiveActivityStaleChrome.warningText), in 5 minutes"
        )

        let expectedFallback = TripActivityPresenter.DynamicIslandTrailingState.fallback(
            text: "--",
            accessibilityLabel: presenter.emptyStateStatusText
        )
        #expect(presenter.trailingState(for: elapsedState, now: now) == expectedFallback)
        #expect(presenter.minimalState(for: elapsedState, isStale: false, now: now) == expectedFallback)
        #expect(
            presenter.minimalState(for: elapsedState, isStale: true, now: now)
                == .fallback(
                    text: "--",
                    accessibilityLabel: "\(LiveActivityStaleChrome.warningText), \(presenter.emptyStateStatusText)"
                )
        )
    }

    @Test func `Dynamic Island accessibility segments announce fallback when all departures elapse`() {
        let elapsedState = TripAttributes.ContentState(arrivals: [arrival(offsetSeconds: -60, now: now)])

        let freshSegments = presenter.dynamicIslandAccessibilitySegments(
            staticData: staticData,
            contentState: elapsedState,
            isStale: false,
            now: now
        )
        #expect(freshSegments == [
            .text("Route 49"),
            .text("Downtown Seattle"),
            .text(presenter.emptyStateStatusText)
        ])
        #expect(
            TripActivityPresenter.spokenString(freshSegments, now: now)
                == "Route 49, Downtown Seattle, No upcoming departures"
        )

        let staleSegments = presenter.dynamicIslandAccessibilitySegments(
            staticData: staticData,
            contentState: elapsedState,
            isStale: true,
            now: now
        )
        #expect(staleSegments == freshSegments + [.text(LiveActivityStaleChrome.warningText)])
        #expect(
            TripActivityPresenter.spokenString(staleSegments, now: now)
                == "Route 49, Downtown Seattle, No upcoming departures, \(LiveActivityStaleChrome.warningText)"
        )

        let emptySegments = presenter.dynamicIslandAccessibilitySegments(
            staticData: staticData,
            contentState: TripAttributes.ContentState(arrivals: []),
            isStale: false,
            now: now
        )
        #expect(emptySegments == freshSegments)
    }

    @Test func `Dynamic Island accessibility segments preserve active countdown and later departures`() {
        let state = TripAttributes.ContentState(arrivals: [
            arrival(offsetSeconds: 300, status: .onTime, deviation: 0, now: now),
            arrival(offsetSeconds: 900, status: .onTime, deviation: 0, now: now)
        ])
        let segments = presenter.dynamicIslandAccessibilitySegments(
            staticData: staticData,
            contentState: state,
            isStale: false,
            now: now
        )
        let spoken = TripActivityPresenter.spokenString(segments, now: now)
        #expect(!spoken.contains(presenter.emptyStateStatusText))
        #expect(spoken.contains("in 5 minutes"))
        #expect(spoken.contains("later departures, in 15 minutes"))
    }

    @Test func `Presenter selects soonest arrival from unsorted ContentState`() {
        let later = arrival(offsetSeconds: 900, status: .onTime, deviation: 0, now: now)
        let soonest = arrival(offsetSeconds: 180, status: .delayed, deviation: 120, now: now)
        let state = TripAttributes.ContentState(arrivals: [later, soonest])

        #expect(presenter.trailingState(for: state, now: now) == .countdown(soonest))
        #expect(presenter.primaryColor(for: state, now: now) == formatters.colorForScheduleStatus(.delayed))
    }
}
