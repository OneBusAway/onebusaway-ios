//
//  RouteTimetableStop.swift
//  OBAKit
//
//  Copyright © Open Transit Software Foundation
//  This source code is licensed under the Apache 2.0 license found in the
//  LICENSE file in the root directory of this source tree.
//

import Foundation
import OBAKitCore

/// One stop visit in a route timetable. A loop can visit the same stop more than once.
nonisolated struct RouteTimetableStop: Identifiable, Equatable {
    struct ID: Hashable {
        let stopID: StopID
        let visit: Int
    }

    let id: ID
    let name: String
    let code: String?
    let isRepeated: Bool

    var title: String {
        guard isRepeated else { return name }
        let format = OBALoc("route_timetable.stop_visit_fmt", value: "%1$@ (visit %2$d)", comment: "A route timetable stop visited more than once. 1st argument is stop name, 2nd is visit number.")
        return String(format: format, name, id.visit)
    }

    func matches(_ query: String?) -> Bool {
        guard let query = String.normalizedSearchQuery(query) else { return true }
        return [name, code, id.stopID].compactMap { $0 }.contains { $0.localizedStandardContains(query) }
    }

    static func aligned(stopIDs: [StopID], referencesByID: [StopID: Stop]) -> [RouteTimetableStop] {
        let counts = Dictionary(stopIDs.map { ($0, 1) }, uniquingKeysWith: +)
        var visits: [StopID: Int] = [:]
        return stopIDs.map { id in
            let visit = visits[id, default: 0] + 1
            visits[id] = visit
            return RouteTimetableStop(
                id: ID(stopID: id, visit: visit),
                name: referencesByID[id]?.name ?? id,
                code: String.nilifyBlankValue(referencesByID[id]?.code),
                isRepeated: counts[id, default: 0] > 1
            )
        }
    }

    static func times(for stop: ID, in columns: [RouteTimetableStop], rows: [[Date?]]) -> [Date] {
        guard let column = columns.firstIndex(where: { $0.id == stop }) else { return [] }
        return rows.compactMap { $0.indices.contains(column) ? $0[column] : nil }.sorted()
    }
}
