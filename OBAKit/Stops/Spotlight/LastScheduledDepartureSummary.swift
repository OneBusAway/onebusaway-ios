//
//  LastScheduledDepartureSummary.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

nonisolated enum LastScheduledDepartureSummary {
    struct Departure: Equatable {
        let date: Date
        let routeName: String
        let headsign: String?
    }

    /// An explicit date comes from the user's calendar picker, while an omitted date means
    /// today in the transit region. Preserve the selected calendar day across time zones.
    static func requestDate(_ date: Date?, now: Date, transitTimeZone: TimeZone, deviceTimeZone: TimeZone = .current) -> Date {
        guard let date else { return now }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = deviceTimeZone
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = 12
        calendar.timeZone = transitTimeZone
        return calendar.date(from: components) ?? date
    }

    /// A service day can have trips after midnight. Compare the boardable departures from the
    /// response without clipping them to the calendar day or treating a terminal arrival as a departure.
    static func lastDeparture(schedule: ScheduleForStop, route filter: String?) -> Departure? {
        let query = String.normalizedSearchQuery(filter)
        var last: Departure?
        for route in schedule.stopRouteSchedules {
            let name = route.route?.displayName ?? route.routeID
            if let query, ![route.routeID, name].contains(where: { $0.localizedCaseInsensitiveCompare(query) == .orderedSame }) {
                continue
            }
            for direction in route.stopRouteDirectionSchedules {
                for stopTime in direction.scheduleStopTimes where stopTime.departureEnabled {
                    let date = stopTime.departureDate
                    guard date >= ArrivalDeparture.earliestPlausibleDate, last.map({ $0.date < date }) ?? true else { continue }
                    let headsign = String.nilifyBlankValue(stopTime.stopHeadsign) ?? String.nilifyBlankValue(direction.tripHeadsign)
                    last = Departure(date: date, routeName: name, headsign: headsign)
                }
            }
        }
        return last
    }

    static func text(schedule: ScheduleForStop, stopName: String, route: String?, timeZone: TimeZone, locale: Locale = .current) -> String {
        guard let departure = lastDeparture(schedule: schedule, route: route) else {
            let format = OBALoc("last_departure_intent.no_departures_fmt", value: "No matching scheduled departures from %@ on that service day.", comment: "Siri response when the selected stop and route have no boardable departures. %@ is the stop name.")
            return String(format: format, stopName)
        }

        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        // Giving the date explicitly is important for trips that leave after midnight.
        formatter.setLocalizedDateFormatFromTemplate("MMMdjmz")
        let routeLabel = [departure.routeName, departure.headsign].compactMap { $0 }.joined(separator: " · ")
        let format = OBALoc("last_departure_intent.result_fmt", value: "The last scheduled departure from %1$@ is %2$@ at %3$@.", comment: "Siri answer naming the last scheduled departure. Arguments are stop name, route and destination, and date/time.")
        return String(format: format, stopName, routeLabel, formatter.string(from: departure.date))
    }
}
