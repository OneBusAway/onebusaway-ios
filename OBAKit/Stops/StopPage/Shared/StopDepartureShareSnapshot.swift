//
//  StopDepartureShareSnapshot.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// A shareable snapshot of the next boardable departures in the stop page's current filters.
struct StopDepartureShareSnapshot {
    static let title = OBALoc("stop_page.share.title", value: "Share Departures", comment: "Action that opens the share sheet with upcoming departures for this stop")
    static let maximumDepartures = 5

    let stopName: String
    let updatedAt: Date
    let departures: [Departure]

    struct Departure: Equatable {
        let date: Date
        let routeName: String
        let headsign: String?
        let isLive: Bool
    }

    init?(stopName: String, updatedAt: Date, arrivals: [ArrivalDeparture], now: Date, filter: ArrivalDepartureFilter = .all) {
        let boardable = arrivals.filter { arrival in
            guard arrival.departureEnabled, arrival.tripStatus?.statusModifier != .canceled,
                  arrival.status.caseInsensitiveCompare("canceled") != .orderedSame else { return false }
            let hasPrediction = Self.predictedDeparture(for: arrival) != nil
            switch filter {
            case .all: return true
            case .estimatedOnly: return hasPrediction
            case .scheduledOnly: return !hasPrediction
            }
        }
        let next = boardable.filteringTerminalDuplicates().compactMap { arrival -> Departure? in
            let prediction = Self.predictedDeparture(for: arrival)
            let date = prediction ?? arrival.scheduledDeparture
            guard date >= now, date >= ArrivalDeparture.earliestPlausibleDate else { return nil }
            return Departure(date: date, routeName: arrival.routeDisplayName, headsign: String.nilifyBlankValue(arrival.tripHeadsign), isLive: prediction != nil)
        }
        guard !next.isEmpty else { return nil }

        self.stopName = stopName
        self.updatedAt = updatedAt
        departures = Array(next.sorted { $0.date < $1.date }.prefix(Self.maximumDepartures))
    }

    private static func predictedDeparture(for arrival: ArrivalDeparture) -> Date? {
        arrival.predicted ? arrival.predictedDeparture : nil
    }

    init?(viewModel: StopViewModel, content: StopPageContent? = nil, now: Date = Date()) {
        guard let stop = viewModel.stop, let updatedAt = viewModel.lastUpdated,
              viewModel.stopArrivals != nil, viewModel.operationError == nil else { return nil }
        self.init(
            stopName: stop.nameWithLocalizedDirectionAbbreviation,
            updatedAt: updatedAt,
            arrivals: (content ?? StopPageContent(viewModel: viewModel)).routeVisibleDepartures,
            now: now,
            filter: StopPageContent.appliedDepartureFilter(for: viewModel)
        )
    }

    func text(timeZone: TimeZone, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        // A recipient can read the snapshot after midnight or from a different time zone.
        formatter.setLocalizedDateFormatFromTemplate("yMMMdjmz")
        let updated = String(format: Strings.updatedAtFormat, formatter.string(from: updatedAt))
        let live = OBALoc("stop_page.share.live_estimate", value: "Live estimate", comment: "Status of a shared departure based on a real-time prediction")
        let rows = departures.map { departure in
            let route = [departure.routeName, departure.headsign].compactMap { $0 }.joined(separator: " · ")
            let status = departure.isLive ? live : Strings.scheduledNotRealTime
            return "\(route) — \(formatter.string(from: departure.date)) (\(status))"
        }
        return ([stopName, updated, ""] + rows).joined(separator: "\n")
    }
}
