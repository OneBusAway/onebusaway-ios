//
//  AgencyAlertTimingFilter.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

nonisolated enum AgencyAlertTimingFilter: CaseIterable, Hashable {
    case all, current, upcoming

    var title: String {
        switch self {
        case .all:
            return OBALoc("agency_alerts_controller.timing.all", value: "All", comment: "Shows all service alerts regardless of time")
        case .current:
            return OBALoc("agency_alerts_controller.timing.current", value: "Current", comment: "Shows service alerts that are in effect now")
        case .upcoming:
            return OBALoc("agency_alerts_controller.timing.upcoming", value: "Upcoming", comment: "Shows service alerts with a future period")
        }
    }

    var emptyTitle: String {
        switch self {
        case .all:
            return Strings.emptyAlertTitle
        case .current:
            return OBALoc("agency_alerts_controller.timing.empty_current", value: "No current alerts", comment: "Empty state for current service alerts")
        case .upcoming:
            return OBALoc("agency_alerts_controller.timing.empty_upcoming", value: "No upcoming alerts", comment: "Empty state for upcoming service alerts")
        }
    }

    func includes(_ alert: AgencyAlert, at date: Date) -> Bool {
        switch self {
        case .all: return true
        case .current: return alert.isActive(at: date)
        case .upcoming:
            return alert.activePeriods.contains { period in
                guard let start = period.start, start > date else { return false }
                return period.end.map { start < $0 } ?? true
            }
        }
    }

    /// The next instants that can change what the selected time filter shows.
    /// These trigger a local redraw and do not require fetching alerts again.
    static func transitionDates(for alerts: [AgencyAlert], now: Date) -> [Date] {
        let future = alerts.flatMap(\.activePeriods)
            .flatMap { [$0.start, $0.end].compactMap { $0 } }
            .filter { $0 > now }
        return [now] + Set(future).sorted()
    }
}
