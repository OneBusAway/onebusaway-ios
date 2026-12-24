//
//  CountdownTimelinePlanner.swift
//  OBAKitCore
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation

/// Plans the timeline of a widget whose main content is a countdown to the next
/// departure, such as the small bookmarks widget.
///
/// Lit, the countdown ticks by itself. Dimmed (Always-On, and StandBy at
/// night), WidgetKit draws a ticking `Text` as a placeholder, so the view draws
/// each countdown as it reads at its entry's date instead. For that to stay
/// right, the timeline needs an entry every time the next departure's whole
/// minute count changes, and one as each departure leaves, which takes it off
/// the screen. `WidgetTimelinePlanner` spaces its entries at least 5 minutes
/// apart, so a countdown drawn from it could be up to 5 minutes out.
///
/// The minutes are counted the way `ArrivalDeparture.arrivalDepartureMinutes`
/// counts them, rounded down: a bus at `d` reads `n` minutes until `d - n·60`,
/// and `n - 1` from just after it. So each entry is dated one second after such
/// an instant, and the one 59 seconds before `d` reads "NOW".
///
/// The reload interval is `WidgetTimelinePlanner`'s, so this costs no more of
/// WidgetKit's daily reload budget. Entries are capped at
/// `defaultMaximumEntries`; when the cap cuts the plan short, the reload is
/// moved in to the last entry, so the widget never runs out of entries and
/// keeps showing buses that have left.
public struct CountdownTimelinePlanner: Sendable {
    /// The most entries WidgetKit keeps from one timeline.
    public static let defaultMaximumEntries = 64

    private let maximumEntries: Int

    public init(maximumEntries: Int = defaultMaximumEntries) {
        self.maximumEntries = max(1, maximumEntries)
    }

    /// Computes the entry dates and the reload date.
    /// - Parameters:
    ///   - departureDates: Every departure the widget can show, as
    ///     `WidgetTimelinePlanner.plannedDepartureDates` returns them. The
    ///     earliest one after an entry's date is the one its countdown shows.
    ///   - now: The first entry's date.
    public func plan(departureDates: [Date], now: Date) -> WidgetTimelinePlanner.Plan {
        let upcoming = Set(departureDates.filter { $0 > now }).sorted()
        let interval = upcoming.isEmpty
            ? WidgetTimelinePlanner.reloadIntervalWithoutDepartures
            : WidgetTimelinePlanner.reloadIntervalWithDepartures
        let reloadDate = now.addingTimeInterval(interval)

        var entryDates = [now]
        // Between one departure and the next, the next one is the countdown on screen.
        var previous = now
        for departure in upcoming {
            guard previous < reloadDate else { break }

            // The instants after which this departure's countdown reads one minute
            // less, latest first: 59 seconds before it ("NOW"), then a minute apart.
            var changes = [Date]()
            var change = departure.addingTimeInterval(-59)
            while change > previous {
                if change < reloadDate {
                    changes.append(change)
                }
                change = change.addingTimeInterval(-60)
            }
            entryDates.append(contentsOf: changes.reversed())

            if departure < reloadDate {
                entryDates.append(departure)
            }
            previous = departure
        }

        guard entryDates.count > maximumEntries else {
            return WidgetTimelinePlanner.Plan(entryDates: entryDates, reloadDate: reloadDate)
        }
        let kept = Array(entryDates.prefix(maximumEntries))
        let lastEntry = kept[kept.count - 1]
        return WidgetTimelinePlanner.Plan(entryDates: kept, reloadDate: lastEntry > now ? lastEntry : reloadDate)
    }
}
